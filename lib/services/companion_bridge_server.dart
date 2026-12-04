import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../providers/adb_state.dart';
import '../providers/cloud_apps_state.dart';
import '../providers/device_state.dart';
import '../providers/task_state.dart';
import '../src/bindings/bindings.dart';
import '../utils/android_service.dart';

class PairedCompanionClient {
  final String id;
  final String name;
  final String token;
  final DateTime pairedAt;

  PairedCompanionClient({
    required this.id,
    required this.name,
    required this.token,
    required this.pairedAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'token': token,
        'pairedAt': pairedAt.toIso8601String(),
      };

  factory PairedCompanionClient.fromJson(Map<String, dynamic> json) {
    return PairedCompanionClient(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? 'Meta Quest',
      token: json['token']?.toString() ?? '',
      pairedAt: DateTime.tryParse(json['pairedAt']?.toString() ?? '') ??
          DateTime.now(),
    );
  }
}

class CompanionBridgeServer extends ChangeNotifier {
  static const int discoveryPort = 47832;
  static const int apiPort = 47833;
  static const String discoveryProbe = 'YAAS_DISCOVER_V1';

  final DeviceState deviceState;
  final AdbStateProvider adbState;
  final CloudAppsState cloudAppsState;
  final TaskState taskState;

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  final Set<WebSocket> _wsClients = {};
  final List<PairedCompanionClient> _pairedClients = [];

  bool _isRunning = false;
  bool _autoStartEnabled = true;
  String _pin = '';
  List<String> _localIps = const [];
  String? _lastError;

  bool get isRunning => _isRunning;
  bool get autoStartEnabled => _autoStartEnabled;
  String get pin => _pin;
  List<String> get localIps => List.unmodifiable(_localIps);
  List<PairedCompanionClient> get pairedClients =>
      List.unmodifiable(_pairedClients);
  String? get lastError => _lastError;

  CompanionBridgeServer({
    required this.deviceState,
    required this.adbState,
    required this.cloudAppsState,
    required this.taskState,
  }) {
    _pin = _generatePin();
    deviceState.addListener(_onStateChanged);
    taskState.addListener(_onStateChanged);
    adbState.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    deviceState.removeListener(_onStateChanged);
    taskState.removeListener(_onStateChanged);
    adbState.removeListener(_onStateChanged);
    stop();
    super.dispose();
  }

  Future<void> init() async {
    await _loadState();
    await refreshLocalIps();
    if (Platform.isAndroid && _autoStartEnabled) {
      await start();
    }
  }

  String _generatePin() {
    final rnd = Random.secure();
    final code = 100000 + rnd.nextInt(900000);
    return code.toString();
  }

  String _generateToken() {
    final rnd = Random.secure();
    final bytes = List<int>.generate(24, (_) => rnd.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  void regeneratePin() {
    _pin = _generatePin();
    notifyListeners();
  }

  Future<void> setEnabled(bool enabled) async {
    _autoStartEnabled = enabled;
    await _saveState();
    if (enabled) {
      await start();
    } else {
      await stop();
    }
    notifyListeners();
  }

  Future<void> revokeClient(String id) async {
    _pairedClients.removeWhere((c) => c.id == id);
    await _saveState();
    notifyListeners();
  }

  Future<void> refreshLocalIps() async {
    final ips = <String>[];
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
        includeLoopback: false,
      );
      for (final intf in interfaces) {
        final name = intf.name.toLowerCase();
        if (name.startsWith('tun') || name.startsWith('rmnet')) continue;
        for (final addr in intf.addresses) {
          if (!addr.isLoopback) {
            ips.add(addr.address);
          }
        }
      }
    } catch (_) {}
    _localIps = ips;
    notifyListeners();
  }

  Future<void> start() async {
    if (_isRunning) return;
    _lastError = null;
    try {
      await refreshLocalIps();

      _httpServer = await HttpServer.bind(InternetAddress.anyIPv4, apiPort);
      _httpServer!.listen(_handleHttpRequest);

      _udpSocket =
          await RawDatagramSocket.bind(InternetAddress.anyIPv4, discoveryPort);
      _udpSocket!.broadcastEnabled = true;
      _udpSocket!.listen((event) {
        if (event == RawSocketEvent.read) {
          final dg = _udpSocket?.receive();
          if (dg == null) return;
          final msg = utf8.decode(dg.data, allowMalformed: true).trim();
          if (msg.startsWith(discoveryProbe)) {
            final reply = jsonEncode(_buildInfoPayload());
            _udpSocket?.send(utf8.encode(reply), dg.address, dg.port);
          }
        }
      });

      _isRunning = true;
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      await stop();
    }
  }

  Future<void> stop() async {
    for (final ws in _wsClients.toList()) {
      try {
        await ws.close();
      } catch (_) {}
    }
    _wsClients.clear();
    try {
      await _httpServer?.close(force: true);
    } catch (_) {}
    _httpServer = null;
    try {
      _udpSocket?.close();
    } catch (_) {}
    _udpSocket = null;
    if (_isRunning) {
      _isRunning = false;
      notifyListeners();
    }
  }

  Map<String, dynamic> _buildInfoPayload() {
    return {
      'protocol': 1,
      'host_type': 'android',
      'host_name': Platform.localHostname.isNotEmpty
          ? Platform.localHostname
          : 'YAAS Android',
      'api_port': apiPort,
      'requires_pin': true,
      'device_connected': deviceState.isConnected,
      'device_name': deviceState.isConnected ? deviceState.deviceName : null,
    };
  }

  String _adbStateName(AdbState state) {
    return switch (state) {
      AdbStateServerNotRunning() => 'serverNotRunning',
      AdbStateServerStarting() => 'serverStarting',
      AdbStateNoDevices() => 'noDevices',
      AdbStateDevicesAvailable() => 'devicesAvailable',
      AdbStateDeviceUnauthorized() => 'deviceUnauthorized',
      AdbStateDeviceConnected() => 'deviceConnected',
      AdbStateServerStartFailed() => 'serverStartFailed',
      _ => 'unknown',
    };
  }

  Map<String, dynamic> _buildStatusPayload() {
    return {
      'adb_state': _adbStateName(adbState.state),
      'device_connected': deviceState.isConnected,
      'device_name': deviceState.deviceName,
      'device_serial': deviceState.deviceSerial,
      'is_wireless': deviceState.isWireless,
      'battery_level': deviceState.batteryLevel,
      'is_charging': deviceState.isCharging,
      'active_tasks': taskState.activeTasks.length,
      'cloud_apps_count': cloudAppsState.apps.length,
      'cloud_loading': cloudAppsState.isLoading,
    };
  }

  void _onStateChanged() {
    if (_wsClients.isEmpty) return;
    final payload = jsonEncode({
      'event': 'state_changed',
      'status': _buildStatusPayload(),
      'tasks': _serializeTasks(),
    });
    for (final ws in _wsClients.toList()) {
      try {
        ws.add(payload);
      } catch (_) {
        _wsClients.remove(ws);
      }
    }
  }

  List<Map<String, dynamic>> _serializeTasks() {
    final all = [...taskState.activeTasks, ...taskState.recentTasks.take(15)];
    return all
        .map((t) => {
              'task_id': t.taskId,
              'kind': t.kind.name,
              'name': t.taskName,
              'status': t.status.name,
              'total_progress': t.totalProgress,
              'current_step': t.currentStep,
              'total_steps': t.totalSteps,
              'step_progress': t.stepProgress,
              'message': t.message,
            })
        .toList();
  }

  bool _isAuthorized(HttpRequest req) {
    final auth = req.headers.value(HttpHeaders.authorizationHeader);
    String? token;
    if (auth != null && auth.startsWith('Bearer ')) {
      token = auth.substring(7).trim();
    } else {
      token = req.uri.queryParameters['token'];
    }
    if (token == null || token.isEmpty) return false;
    return _pairedClients.any((c) => c.token == token);
  }

  Future<Map<String, dynamic>> _readJsonBody(HttpRequest req) async {
    final body = await utf8.decoder.bind(req).join();
    if (body.trim().isEmpty) return {};
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : {};
  }

  Future<void> _sendJson(
    HttpResponse res,
    int statusCode,
    Object data,
  ) async {
    res.statusCode = statusCode;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(data));
    await res.close();
  }

  Future<void> _handleHttpRequest(HttpRequest req) async {
    try {
      final path = req.uri.path;
      final method = req.method;

      if (path == '/api/v1/info' && method == 'GET') {
        await _sendJson(req.response, HttpStatus.ok, _buildInfoPayload());
        return;
      }

      if (path == '/api/v1/pair' && method == 'POST') {
        final body = await _readJsonBody(req);
        final providedPin = body['pin']?.toString().trim() ?? '';
        final clientName = body['client_name']?.toString().trim() ?? 'Meta Quest';
        final adbPort = int.tryParse(body['adb_port']?.toString() ?? '');

        if (providedPin != _pin) {
          await _sendJson(
            req.response,
            HttpStatus.unauthorized,
            {'error': 'Неверный PIN-код'},
          );
          return;
        }

        final token = _generateToken();
        final client = PairedCompanionClient(
          id: DateTime.now().millisecondsSinceEpoch.toString(),
          name: clientName.isEmpty ? 'Meta Quest' : clientName,
          token: token,
          pairedAt: DateTime.now(),
        );
        _pairedClients.add(client);
        await _saveState();
        notifyListeners();

        // Smart-connect ADB if Companion reported its ADB port
        final remoteIp = req.connectionInfo?.remoteAddress.address;
        if (remoteIp != null && adbPort != null && adbPort > 0) {
          unawaited(_smartConnectAdb('$remoteIp:$adbPort'));
        }

        await _sendJson(req.response, HttpStatus.ok, {
          'token': token,
          'host': _buildInfoPayload(),
        });
        return;
      }

      if (!_isAuthorized(req)) {
        await _sendJson(
          req.response,
          HttpStatus.unauthorized,
          {'error': 'Unauthorized'},
        );
        return;
      }

      if (path == '/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        _wsClients.add(ws);
        ws.listen(
          (_) {},
          onDone: () => _wsClients.remove(ws),
          onError: (_) => _wsClients.remove(ws),
        );
        return;
      }

      if (path == '/api/v1/status' && method == 'GET') {
        await _sendJson(req.response, HttpStatus.ok, _buildStatusPayload());
        return;
      }

      if (path == '/api/v1/adb/connect' && method == 'POST') {
        final body = await _readJsonBody(req);
        final adbPort = int.tryParse(body['port']?.toString() ?? '') ?? 5555;
        final remoteIp = req.connectionInfo?.remoteAddress.address;
        if (remoteIp == null) {
          await _sendJson(
            req.response,
            HttpStatus.badRequest,
            {'error': 'Remote IP unknown'},
          );
          return;
        }
        final target = '$remoteIp:$adbPort';
        final res = await _smartConnectAdb(target);
        await _sendJson(req.response, HttpStatus.ok, res);
        return;
      }

      if (path == '/api/v1/apps/installed' && method == 'GET') {
        final packages = deviceState.device?.installedPackages ?? const [];
        final list = packages
            .map((p) => {
                  'package_name': p.packageName,
                  'label': p.label,
                  'version_name': p.versionName,
                  'version_code': p.versionCode.toInt(),
                })
            .toList();
        await _sendJson(req.response, HttpStatus.ok, {'apps': list});
        return;
      }

      if (path == '/api/v1/apps/uninstall' && method == 'POST') {
        final body = await _readJsonBody(req);
        final pkg = body['package_name']?.toString() ?? '';
        final skipBackup = body['skip_backup'] == true;
        if (pkg.isEmpty) {
          await _sendJson(
            req.response,
            HttpStatus.badRequest,
            {'error': 'package_name required'},
          );
          return;
        }
        AdbRequest(
          command: AdbCommandUninstallPackage(
            packageName: pkg,
            skipBackup: skipBackup,
          ),
          commandKey: 'bridge_uninstall_$pkg',
        ).sendSignalToRust();
        await _sendJson(req.response, HttpStatus.ok, {'started': true});
        return;
      }

      if (path == '/api/v1/apps/cloud' && method == 'GET') {
        final list = cloudAppsState.apps
            .map((a) => {
                  'app_name': a.appName,
                  'full_name': a.fullName,
                  'package_name': a.packageName,
                  'true_package_name': a.truePackageName,
                  'version_code': a.versionCode.toInt(),
                  'size': a.size.toInt(),
                  'last_updated': a.lastUpdated,
                })
            .toList();
        await _sendJson(req.response, HttpStatus.ok, {
          'is_loading': cloudAppsState.isLoading,
          'error': cloudAppsState.error,
          'apps': list,
        });
        return;
      }

      if (path == '/api/v1/apps/cloud/refresh' && method == 'POST') {
        cloudAppsState.refresh();
        await _sendJson(req.response, HttpStatus.ok, {'refreshing': true});
        return;
      }

      if (path == '/api/v1/apps/install' && method == 'POST') {
        final body = await _readJsonBody(req);
        final fullName = body['full_name']?.toString() ?? '';
        final truePkg = body['true_package_name']?.toString() ?? '';
        final clearData = body['clear_data'] == true;
        if (fullName.isEmpty || truePkg.isEmpty) {
          await _sendJson(
            req.response,
            HttpStatus.badRequest,
            {'error': 'full_name and true_package_name required'},
          );
          return;
        }
        TaskRequest(
          task: TaskDownloadInstall(
            fullName: fullName,
            truePackageName: truePkg,
            clearData: clearData,
          ),
        ).sendSignalToRust();
        await _sendJson(req.response, HttpStatus.ok, {'started': true});
        return;
      }

      if (path == '/api/v1/apps/download' && method == 'POST') {
        final body = await _readJsonBody(req);
        final fullName = body['full_name']?.toString() ?? '';
        final truePkg = body['true_package_name']?.toString() ?? '';
        if (fullName.isEmpty || truePkg.isEmpty) {
          await _sendJson(
            req.response,
            HttpStatus.badRequest,
            {'error': 'full_name and true_package_name required'},
          );
          return;
        }
        TaskRequest(
          task: TaskDownload(field0: fullName, field1: truePkg),
        ).sendSignalToRust();
        await _sendJson(req.response, HttpStatus.ok, {'started': true});
        return;
      }

      if (path == '/api/v1/tasks' && method == 'GET') {
        await _sendJson(req.response, HttpStatus.ok, {'tasks': _serializeTasks()});
        return;
      }

      if (path == '/api/v1/tasks/cancel' && method == 'POST') {
        final body = await _readJsonBody(req);
        final taskId = int.tryParse(body['task_id']?.toString() ?? '');
        if (taskId == null) {
          await _sendJson(
            req.response,
            HttpStatus.badRequest,
            {'error': 'task_id required'},
          );
          return;
        }
        TaskCancelRequest(
          taskId: Uint64.fromBigInt(BigInt.from(taskId)),
        ).sendSignalToRust();
        await _sendJson(req.response, HttpStatus.ok, {'cancelling': true});
        return;
      }

      if (path == '/api/v1/backups/create' && method == 'POST') {
        final body = await _readJsonBody(req);
        final pkg = body['package_name']?.toString() ?? '';
        final displayName = body['display_name']?.toString() ?? pkg;
        if (pkg.isEmpty) {
          await _sendJson(
            req.response,
            HttpStatus.badRequest,
            {'error': 'package_name required'},
          );
          return;
        }
        TaskRequest(
          task: TaskBackupApp(
            packageName: pkg,
            displayName: displayName,
            backupApk: body['backup_apk'] != false,
            backupData: body['backup_data'] != false,
            backupObb: body['backup_obb'] != false,
            backupNameAppend: body['suffix']?.toString(),
          ),
        ).sendSignalToRust();
        await _sendJson(req.response, HttpStatus.ok, {'started': true});
        return;
      }

      await _sendJson(
        req.response,
        HttpStatus.notFound,
        {'error': 'Not found'},
      );
    } catch (e) {
      try {
        await _sendJson(
          req.response,
          HttpStatus.internalServerError,
          {'error': e.toString()},
        );
      } catch (_) {}
    }
  }

  Future<Map<String, dynamic>> _smartConnectAdb(String target) async {
    final res = await AndroidService.connectAdb(target);
    if (res['success'] == true) {
      AdbRequest(
        command: AdbCommandConnectTo(value: target),
        commandKey: 'companion_smart_connect',
      ).sendSignalToRust();
    }
    return res;
  }

  Future<File> _stateFile() async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/companion_bridge.json');
  }

  Future<void> _loadState() async {
    try {
      final file = await _stateFile();
      if (!await file.exists()) return;
      final data = jsonDecode(await file.readAsString());
      if (data is Map<String, dynamic>) {
        _autoStartEnabled = data['enabled'] != false;
        final clients = data['clients'];
        if (clients is List) {
          _pairedClients
            ..clear()
            ..addAll(
              clients
                  .whereType<Map<String, dynamic>>()
                  .map(PairedCompanionClient.fromJson),
            );
        }
      }
    } catch (_) {}
  }

  Future<void> _saveState() async {
    try {
      final file = await _stateFile();
      await file.writeAsString(jsonEncode({
        'enabled': _autoStartEnabled,
        'clients': _pairedClients.map((c) => c.toJson()).toList(),
      }));
    } catch (_) {}
  }
}
