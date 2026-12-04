package com.yaas.android

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StrictMode
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.yaas.android/service"
    private val ACTION_USB_PERMISSION = "com.yaas.android.USB_PERMISSION"
    private var wakeLock: PowerManager.WakeLock? = null
    private var usbAdbBridge: UsbAdbBridge? = null
    private var pendingUsbResult: MethodChannel.Result? = null
    private var pendingUsbDeviceName: String? = null
    private var methodChannel: MethodChannel? = null

    private val usbHotplugReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == UsbManager.ACTION_USB_DEVICE_ATTACHED ||
                intent.action == UsbManager.ACTION_USB_DEVICE_DETACHED
            ) {
                Handler(Looper.getMainLooper()).post {
                    methodChannel?.invokeMethod("onUsbDevicesChanged", listUsbAdbDevices())
                }
            }
        }
    }

    private val usbPermissionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == ACTION_USB_PERMISSION) {
                val granted = intent.getBooleanExtra(UsbManager.EXTRA_PERMISSION_GRANTED, false)
                @Suppress("DEPRECATION")
                val device: UsbDevice? = intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
                val res = pendingUsbResult
                val targetName = pendingUsbDeviceName
                pendingUsbResult = null
                pendingUsbDeviceName = null
                if (res != null) {
                    if (granted && device != null && (targetName == null || device.deviceName == targetName)) {
                        startUsbBridgeAndConnect(device, res)
                    } else {
                        res.success(mapOf("success" to false, "error" to "Разрешение на доступ к USB не выдано"))
                    }
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        @Suppress("DEPRECATION")
        window.statusBarColor = android.graphics.Color.TRANSPARENT
        @Suppress("DEPRECATION")
        window.navigationBarColor = android.graphics.Color.TRANSPARENT
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
            window.isStatusBarContrastEnforced = false
        }
        val filter = IntentFilter(ACTION_USB_PERMISSION)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(usbPermissionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(usbPermissionReceiver, filter)
        }
        val hotplugFilter = IntentFilter().apply {
            addAction(UsbManager.ACTION_USB_DEVICE_ATTACHED)
            addAction(UsbManager.ACTION_USB_DEVICE_DETACHED)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(usbHotplugReceiver, hotplugFilter, Context.RECEIVER_EXPORTED)
        } else {
            registerReceiver(usbHotplugReceiver, hotplugFilter)
        }
    }

    private fun isSystemPackage(pkg: String): Boolean {
        return try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getApplicationInfo(pkg, PackageManager.ApplicationInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                packageManager.getApplicationInfo(pkg, 0)
            }
            (info.flags and ApplicationInfo.FLAG_SYSTEM) != 0 ||
                (info.flags and ApplicationInfo.FLAG_UPDATED_SYSTEM_APP) != 0
        } catch (_: Throwable) {
            false
        }
    }

    private fun isMetaQuestDevice(): Boolean {
        val manufacturer = Build.MANUFACTURER.lowercase()
        val brand = Build.BRAND.lowercase()
        val model = Build.MODEL.lowercase()
        val device = Build.DEVICE.lowercase()
        val isOculusOrMeta = manufacturer == "oculus" || brand == "oculus" ||
            manufacturer == "meta" || brand == "meta"

        val hasOculusPlatform = isSystemPackage("com.oculus.os.platform") ||
            isSystemPackage("com.oculus.vrshell") ||
            isSystemPackage("com.oculus.systemutilities") ||
            isSystemPackage("com.oculus.guardian")

        val hasVrHardwareFeature = packageManager.hasSystemFeature("oculus.hardware.vr") ||
            packageManager.hasSystemFeature("oculus.hardware.standalone_vr") ||
            packageManager.hasSystemFeature("oculus.software.overlay_keyboard")

        val hasHorizonFramework = File("/system/framework/oculus-services.jar").exists() ||
            File("/system/etc/permissions/oculus.hardware.standalone_vr.xml").exists() ||
            File("/vendor/etc/permissions/oculus.hardware.vr.xml").exists()

        if (hasOculusPlatform || hasHorizonFramework) return true
        if (isOculusOrMeta && (hasVrHardwareFeature ||
                packageManager.hasSystemFeature("android.hardware.vr.headtracking") ||
                model.contains("quest") ||
                device in setOf("eureka", "panther", "hollywood", "seacliff", "monterey"))) {
            return true
        }
        return false
    }

    private fun runLocalAdb(args: List<String>): Pair<Int, String> {
        return try {
            val adbFile = File(applicationInfo.nativeLibraryDir, "libadb.so")
            if (!adbFile.exists()) {
                return Pair(-1, "libadb.so not found at ${adbFile.absolutePath}")
            }
            val pb = ProcessBuilder(listOf(adbFile.absolutePath) + args)
            pb.environment()["HOME"] = filesDir.absolutePath
            pb.environment()["TMPDIR"] = cacheDir.absolutePath
            val process = pb.start()
            val stdout = process.inputStream.bufferedReader().readText()
            val stderr = process.errorStream.bufferedReader().readText()
            val code = process.waitFor()
            val out = (stdout + "\n" + stderr).trim()
            Pair(code, out)
        } catch (e: Throwable) {
            Pair(-1, e.message ?: "Failed to execute adb")
        }
    }

    private fun downloadUrlText(urlStr: String): Map<String, Any> {
        return try {
            val url = URL(urlStr)
            val conn = url.openConnection() as HttpURLConnection
            conn.connectTimeout = 30000
            conn.readTimeout = 45000
            conn.setRequestProperty("User-Agent", "YAAS/1.0 (Android)")
            val code = conn.responseCode
            if (code in 200..299) {
                val text = conn.inputStream.bufferedReader().use { it.readText() }
                mapOf("success" to true, "data" to text)
            } else {
                val err = conn.errorStream?.bufferedReader()?.use { it.readText() } ?: "HTTP $code"
                mapOf("success" to false, "error" to "HTTP $code: $err")
            }
        } catch (e: Throwable) {
            mapOf("success" to false, "error" to (e.message ?: e.toString()))
        }
    }

    private fun openFolder(folderPath: String): Map<String, Any> {
        return try {
            val file = File(folderPath)
            if (!file.exists()) {
                file.mkdirs()
            }

            try {
                val builder = StrictMode.VmPolicy.Builder()
                StrictMode.setVmPolicy(builder.build())
            } catch (_: Throwable) {}

            val contentUri = try {
                FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            } catch (_: Throwable) {
                null
            }

            val fileUri = Uri.fromFile(file)
            val intents = mutableListOf<Intent>()

            if (contentUri != null) {
                intents.add(Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(contentUri, "resource/folder")
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION
                })
                intents.add(Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(contentUri, "*/*")
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION
                })
            }
            intents.add(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(fileUri, "resource/folder")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
            })
            intents.add(Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(fileUri, "*/*")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
            })

            for (intent in intents) {
                try {
                    val chooser = Intent.createChooser(intent, "Открыть папку").apply {
                        flags = Intent.FLAG_ACTIVITY_NEW_TASK
                    }
                    startActivity(chooser)
                    return mapOf("success" to true)
                } catch (_: Throwable) {}
            }

            val knownPackages = listOf(
                "com.google.android.documentsui",
                "com.android.documentsui",
                "com.sec.android.app.myfiles",
                "com.mi.android.globalFileexplorer",
                "com.estrongs.android.pop",
                "com.ghisler.android.TotalCommander",
                "pl.solidexplorer2",
                "com.alphainventor.filemanager"
            )
            for (pkg in knownPackages) {
                try {
                    val launchIntent = packageManager.getLaunchIntentForPackage(pkg)
                    if (launchIntent != null) {
                        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(launchIntent)
                        return mapOf("success" to true, "note" to "Открыт $pkg")
                    }
                } catch (_: Throwable) {}
            }

            mapOf("success" to false, "error" to "Не удалось найти диспетчер файлов для открытия папки")
        } catch (e: Throwable) {
            mapOf("success" to false, "error" to (e.message ?: e.toString()))
        }
    }

    private fun listUsbAdbDevices(): List<Map<String, Any>> {
        val usbManager = getSystemService(Context.USB_SERVICE) as? UsbManager ?: return emptyList()
        return usbManager.deviceList.values
            .filter { UsbAdbBridge.isAdbDevice(it) }
            .map { dev ->
                mapOf(
                    "deviceName" to dev.deviceName,
                    "productName" to (dev.productName ?: "Android / Quest USB"),
                    "manufacturerName" to (dev.manufacturerName ?: ""),
                    "vendorId" to dev.vendorId,
                    "productId" to dev.productId,
                    "hasPermission" to usbManager.hasPermission(dev),
                )
            }
    }

    private fun startUsbBridgeAndConnect(device: UsbDevice, result: MethodChannel.Result) {
        val usbManager = getSystemService(Context.USB_SERVICE) as? UsbManager
        if (usbManager == null) {
            result.success(mapOf("success" to false, "error" to "USB Manager недоступен"))
            return
        }
        val mainHandler = Handler(Looper.getMainLooper())
        thread {
            try {
                usbAdbBridge?.stop()
                val bridge = UsbAdbBridge(usbManager, device)
                val port = bridge.start()
                usbAdbBridge = bridge
                val target = "127.0.0.1:$port"
                val (ret, out) = runLocalAdb(listOf("connect", target))
                val success = out.contains("connected to") ||
                    out.contains("already connected") ||
                    out.contains("failed to authenticate")
                mainHandler.post {
                    result.success(
                        mapOf(
                            "success" to success,
                            "address" to target,
                            "output" to out,
                            "code" to ret,
                        ),
                    )
                }
            } catch (e: Throwable) {
                mainHandler.post {
                    result.success(mapOf("success" to false, "error" to (e.message ?: e.toString())))
                }
            }
        }
    }

    private fun connectUsbAdb(deviceName: String?, result: MethodChannel.Result) {
        val usbManager = getSystemService(Context.USB_SERVICE) as? UsbManager
        if (usbManager == null) {
            result.success(mapOf("success" to false, "error" to "USB Manager недоступен"))
            return
        }
        val adbDevices = usbManager.deviceList.values.filter { UsbAdbBridge.isAdbDevice(it) }
        val device = if (!deviceName.isNullOrBlank()) {
            adbDevices.firstOrNull { it.deviceName == deviceName }
        } else {
            adbDevices.firstOrNull()
        }
        if (device == null) {
            result.success(mapOf("success" to false, "error" to "USB-устройство с ADB не найдено. Проверьте кабель OTG и отладку на шлеме."))
            return
        }
        if (usbManager.hasPermission(device)) {
            startUsbBridgeAndConnect(device, result)
        } else {
            pendingUsbResult = result
            pendingUsbDeviceName = device.deviceName
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val permIntent = Intent(ACTION_USB_PERMISSION).apply {
                setPackage(packageName)
            }
            val pi = PendingIntent.getBroadcast(this, 0, permIntent, flags)
            usbManager.requestPermission(device, pi)
        }
    }

    private fun requestUninstallSelf() {
        try {
            val intent = Intent(Intent.ACTION_DELETE).apply {
                data = Uri.parse("package:$packageName")
                flags = Intent.FLAG_ACTIVITY_NEW_TASK
            }
            startActivity(intent)
        } catch (_: Throwable) {}
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        methodChannel = channel
        channel.setMethodCallHandler { call, result ->
            val mainHandler = Handler(Looper.getMainLooper())
            when (call.method) {
                "isMetaQuestDevice" -> {
                    result.success(isMetaQuestDevice())
                }
                "requestUninstallSelf" -> {
                    requestUninstallSelf()
                    result.success(true)
                }
                "startDownloadService" -> {
                    val title = call.argument<String>("title") ?: "YAAS"
                    val content = call.argument<String>("content") ?: "Downloading in background..."
                    val intent = Intent(this, DownloadForegroundService::class.java).apply {
                        action = DownloadForegroundService.ACTION_START
                        putExtra(DownloadForegroundService.EXTRA_TITLE, title)
                        putExtra(DownloadForegroundService.EXTRA_CONTENT, content)
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        startForegroundService(intent)
                    } else {
                        startService(intent)
                    }
                    result.success(true)
                }
                "stopDownloadService" -> {
                    val intent = Intent(this, DownloadForegroundService::class.java).apply {
                        action = DownloadForegroundService.ACTION_STOP
                    }
                    startService(intent)
                    result.success(true)
                }
                "updateDownloadProgress" -> {
                    val title = call.argument<String>("title") ?: "YAAS"
                    val content = call.argument<String>("content") ?: ""
                    val progress = call.argument<Int>("progress") ?: 0
                    val max = call.argument<Int>("max") ?: 100
                    val intent = Intent(this, DownloadForegroundService::class.java).apply {
                        action = DownloadForegroundService.ACTION_UPDATE
                        putExtra(DownloadForegroundService.EXTRA_TITLE, title)
                        putExtra(DownloadForegroundService.EXTRA_CONTENT, content)
                        putExtra(DownloadForegroundService.EXTRA_PROGRESS, progress)
                        putExtra(DownloadForegroundService.EXTRA_MAX, max)
                    }
                    startService(intent)
                    result.success(true)
                }
                "acquireWakeLock" -> {
                    if (wakeLock == null) {
                        val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
                        wakeLock = powerManager.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "YAAS:DownloadWakeLock")
                    }
                    if (wakeLock?.isHeld == false) {
                        wakeLock?.acquire(3 * 60 * 60 * 1000L)
                    }
                    result.success(true)
                }
                "releaseWakeLock" -> {
                    if (wakeLock?.isHeld == true) {
                        wakeLock?.release()
                    }
                    result.success(true)
                }
                "getBinPath" -> {
                    val binDir = File(filesDir, "bin")
                    if (!binDir.exists()) {
                        binDir.mkdirs()
                    }
                    result.success(binDir.absolutePath)
                }
                "ensureBinaries" -> {
                    val binDir = File(filesDir, "bin")
                    if (!binDir.exists()) {
                        binDir.mkdirs()
                    }
                    val binaryNames = listOf("7zz", "rclone")
                    for (binName in binaryNames) {
                        val targetFile = File(binDir, binName)
                        if (!targetFile.exists() || targetFile.length() == 0L) {
                            try {
                                assets.open("bin/$binName").use { input ->
                                    FileOutputStream(targetFile).use { output ->
                                        input.copyTo(output)
                                    }
                                }
                                targetFile.setExecutable(true, false)
                                targetFile.setReadable(true, false)
                            } catch (_: Exception) {}
                        } else {
                            targetFile.setExecutable(true, false)
                        }
                    }

                    val certFile = File(filesDir, "cacert.pem")
                    if (!certFile.exists() || certFile.length() == 0L) {
                        try {
                            assets.open("cacert.pem").use { input ->
                                FileOutputStream(certFile).use { output ->
                                    input.copyTo(output)
                                }
                            }
                        } catch (_: Exception) {}
                    }

                    result.success(binDir.absolutePath)
                }
                "getNativeLibraryDir" -> {
                    result.success(applicationInfo.nativeLibraryDir)
                }
                "discoverNetworkQuests" -> {
                    val timeout = (call.argument<Int>("timeoutMs") ?: 2600).toLong()
                    QuestNetworkDiscovery.discover(this, timeout) { targets ->
                        result.success(targets)
                    }
                }
                "listUsbAdbDevices" -> {
                    result.success(listUsbAdbDevices())
                }
                "connectUsbAdb" -> {
                    val deviceName = call.argument<String>("deviceName")
                    connectUsbAdb(deviceName, result)
                }
                "stopUsbBridge" -> {
                    usbAdbBridge?.stop()
                    usbAdbBridge = null
                    result.success(true)
                }
                "pairAdb" -> {
                    val target = call.argument<String>("target") ?: ""
                    val code = call.argument<String>("code") ?: ""
                    thread {
                        val (ret, out) = runLocalAdb(listOf("pair", target, code))
                        val success = out.contains("Successfully paired") || ret == 0
                        mainHandler.post {
                            result.success(mapOf("success" to success, "output" to out, "code" to ret))
                        }
                    }
                }
                "connectAdb" -> {
                    val target = call.argument<String>("target") ?: ""
                    thread {
                        val (ret, out) = runLocalAdb(listOf("connect", target))
                        val success = out.contains("connected to") || out.contains("already connected")
                        mainHandler.post {
                            result.success(mapOf("success" to success, "output" to out, "code" to ret))
                        }
                    }
                }
                "disconnectAdb" -> {
                    val target = call.argument<String>("target") ?: ""
                    thread {
                        val args = if (target.isEmpty()) listOf("disconnect") else listOf("disconnect", target)
                        val (ret, out) = runLocalAdb(args)
                        mainHandler.post {
                            result.success(mapOf("success" to (ret == 0), "output" to out))
                        }
                    }
                }
                "openFolder" -> {
                    val path = call.argument<String>("path") ?: ""
                    thread {
                        val res = openFolder(path)
                        mainHandler.post {
                            result.success(res)
                        }
                    }
                }
                "downloadUrlText" -> {
                    val url = call.argument<String>("url") ?: ""
                    thread {
                        val res = downloadUrlText(url)
                        mainHandler.post {
                            result.success(res)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        try {
            unregisterReceiver(usbPermissionReceiver)
        } catch (_: Throwable) {}
        try {
            unregisterReceiver(usbHotplugReceiver)
        } catch (_: Throwable) {}
        methodChannel = null
        usbAdbBridge?.stop()
        usbAdbBridge = null
        if (wakeLock?.isHeld == true) {
            wakeLock?.release()
        }
        super.onDestroy()
    }
}
