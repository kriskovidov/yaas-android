package com.yaas.android

import android.hardware.usb.UsbConstants
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbDeviceConnection
import android.hardware.usb.UsbEndpoint
import android.hardware.usb.UsbInterface
import android.hardware.usb.UsbManager
import java.io.EOFException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.thread

/**
 * Bridges an Android UsbDevice (ADB interface 0xFF/0x42/0x01) to a local TCP port
 * on 127.0.0.1 so the bundled adb server can `adb connect 127.0.0.1:<port>`.
 */
class UsbAdbBridge(
    private val usbManager: UsbManager,
    private val device: UsbDevice,
) {
    private var serverSocket: ServerSocket? = null
    private var connection: UsbDeviceConnection? = null
    private var adbInterface: UsbInterface? = null
    private val running = AtomicBoolean(false)

    var localPort: Int = -1
        private set

    companion object {
        private const val ADB_CLASS = 0xFF
        private const val ADB_SUBCLASS = 0x42
        private const val ADB_PROTOCOL = 0x01
        private const val HEADER_SIZE = 24
        private const val USB_TIMEOUT_MS = 5000

        fun findAdbInterface(device: UsbDevice): UsbInterface? {
            for (i in 0 until device.interfaceCount) {
                val intf = device.getInterface(i)
                if (intf.interfaceClass == ADB_CLASS &&
                    intf.interfaceSubclass == ADB_SUBCLASS &&
                    intf.interfaceProtocol == ADB_PROTOCOL
                ) {
                    return intf
                }
            }
            return null
        }

        fun isAdbDevice(device: UsbDevice): Boolean = findAdbInterface(device) != null
    }

    fun start(): Int {
        val intf = findAdbInterface(device)
            ?: throw IllegalStateException("Устройство не имеет интерфейса ADB")

        var epIn: UsbEndpoint? = null
        var epOut: UsbEndpoint? = null
        for (i in 0 until intf.endpointCount) {
            val ep = intf.getEndpoint(i)
            if (ep.type == UsbConstants.USB_ENDPOINT_XFER_BULK) {
                if (ep.direction == UsbConstants.USB_DIR_IN) {
                    epIn = ep
                } else {
                    epOut = ep
                }
            }
        }
        if (epIn == null || epOut == null) {
            throw IllegalStateException("Не найдены Bulk IN/OUT endpoints ADB")
        }

        val conn = usbManager.openDevice(device)
            ?: throw IllegalStateException("Не удалось открыть USB-устройство (нет прав)")
        if (!conn.claimInterface(intf, true)) {
            conn.close()
            throw IllegalStateException("Не удалось захватить USB-интерфейс ADB")
        }

        adbInterface = intf
        connection = conn

        val srv = ServerSocket(0, 2, InetAddress.getByName("127.0.0.1"))
        serverSocket = srv
        localPort = srv.localPort
        running.set(true)

        val inEndpoint = epIn
        val outEndpoint = epOut

        thread(isDaemon = true, name = "UsbAdbAccept") {
            while (running.get()) {
                val client: Socket = try {
                    srv.accept()
                } catch (_: Throwable) {
                    break
                }
                handleClient(client, conn, inEndpoint, outEndpoint)
            }
        }

        return localPort
    }

    private fun handleClient(
        socket: Socket,
        conn: UsbDeviceConnection,
        epIn: UsbEndpoint,
        epOut: UsbEndpoint,
    ) {
        socket.tcpNoDelay = true
        val sessionActive = AtomicBoolean(true)
        val input = socket.getInputStream()
        val output = socket.getOutputStream()

        // TCP -> USB
        val tcpToUsb = thread(isDaemon = true, name = "TcpToUsbAdb") {
            try {
                while (running.get() && sessionActive.get()) {
                    val header = readExact(input, HEADER_SIZE)
                    val len = ByteBuffer.wrap(header, 12, 4).order(ByteOrder.LITTLE_ENDIAN).int
                    writeBulk(conn, epOut, header, header.size)
                    if (len > 0) {
                        val payload = readExact(input, len)
                        writeBulk(conn, epOut, payload, payload.size)
                    } else if (len == 0) {
                        // ADB USB requires zero-length packet if header size is multiple of maxPacketSize
                        if (HEADER_SIZE % epOut.maxPacketSize == 0) {
                            conn.bulkTransfer(epOut, ByteArray(0), 0, USB_TIMEOUT_MS)
                        }
                    }
                }
            } catch (_: Throwable) {
            } finally {
                sessionActive.set(false)
                try { socket.close() } catch (_: Throwable) {}
            }
        }

        // USB -> TCP
        try {
            val buf = ByteArray(maxOf(epIn.maxPacketSize, 16384))
            while (running.get() && sessionActive.get()) {
                val read = conn.bulkTransfer(epIn, buf, buf.size, 200)
                if (read > 0) {
                    output.write(buf, 0, read)
                    output.flush()
                }
            }
        } catch (_: Throwable) {
        } finally {
            sessionActive.set(false)
            try { socket.close() } catch (_: Throwable) {}
            try { tcpToUsb.interrupt() } catch (_: Throwable) {}
        }
    }

    private fun readExact(input: InputStream, length: Int): ByteArray {
        val data = ByteArray(length)
        var offset = 0
        while (offset < length) {
            val read = input.read(data, offset, length - offset)
            if (read < 0) throw EOFException("Stream closed")
            offset += read
        }
        return data
    }

    private fun writeBulk(conn: UsbDeviceConnection, epOut: UsbEndpoint, data: ByteArray, length: Int) {
        var offset = 0
        while (offset < length) {
            val chunk = minOf(length - offset, 16384)
            val slice = if (offset == 0 && chunk == data.size) data else data.copyOfRange(offset, offset + chunk)
            val sent = conn.bulkTransfer(epOut, slice, chunk, USB_TIMEOUT_MS)
            if (sent < 0) {
                throw IllegalStateException("USB bulkTransfer failed")
            }
            offset += sent
        }
    }

    fun stop() {
        running.set(false)
        try { serverSocket?.close() } catch (_: Throwable) {}
        try {
            adbInterface?.let { connection?.releaseInterface(it) }
        } catch (_: Throwable) {}
        try { connection?.close() } catch (_: Throwable) {}
        serverSocket = null
        adbInterface = null
        connection = null
        localPort = -1
    }
}
