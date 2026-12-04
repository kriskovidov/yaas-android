import 'dart:io';
import 'package:flutter/services.dart';

class AndroidService {
  AndroidService._();

  static const _channel = MethodChannel('com.yaas.android/service');
  static String? activeUsbBridgeAddress;
  static void Function(List<Map<String, dynamic>>)? _usbHotplugListener;
  static bool _handlerRegistered = false;

  static void setUsbHotplugListener(
    void Function(List<Map<String, dynamic>>)? listener,
  ) {
    _usbHotplugListener = listener;
    if (!_handlerRegistered && Platform.isAndroid) {
      _handlerRegistered = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onUsbDevicesChanged') {
          final raw = call.arguments;
          if (raw is List) {
            final parsed = raw
                .whereType<Map<dynamic, dynamic>>()
                .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
                .toList();
            _usbHotplugListener?.call(parsed);
          }
        }
      });
    }
  }

  static Future<bool> isMetaQuestDevice() async {
    if (!Platform.isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('isMetaQuestDevice');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> requestUninstallSelf() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('requestUninstallSelf');
    } catch (_) {}
  }

  static Future<void> startDownloadService({
    String title = 'YAAS',
    String content = 'Downloading in background...',
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('startDownloadService', {
        'title': title,
        'content': content,
      });
    } catch (_) {}
  }

  static Future<void> updateProgress({
    String title = 'YAAS',
    String content = '',
    int progress = 0,
    int max = 100,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('updateDownloadProgress', {
        'title': title,
        'content': content,
        'progress': progress,
        'max': max,
      });
    } catch (_) {}
  }

  static Future<void> stopDownloadService() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('stopDownloadService');
    } catch (_) {}
  }

  static Future<String?> ensureBinaries() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('ensureBinaries');
    } catch (_) {
      return null;
    }
  }

  static Future<String?> getBinPath() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('getBinPath');
    } catch (_) {
      return null;
    }
  }

  static Future<void> acquireWakeLock() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('acquireWakeLock');
    } catch (_) {}
  }

  static Future<void> releaseWakeLock() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod('releaseWakeLock');
    } catch (_) {}
  }

  static Future<List<Map<String, dynamic>>> discoverNetworkQuests({
    int timeoutMs = 2600,
  }) async {
    if (!Platform.isAndroid) return const [];
    try {
      final res = await _channel.invokeListMethod<Map<dynamic, dynamic>>(
        'discoverNetworkQuests',
        {'timeoutMs': timeoutMs},
      );
      if (res == null) return const [];
      return res
          .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<List<Map<String, dynamic>>> listUsbAdbDevices() async {
    if (!Platform.isAndroid) return const [];
    try {
      final res = await _channel.invokeListMethod<Map<dynamic, dynamic>>(
        'listUsbAdbDevices',
      );
      if (res == null) return const [];
      return res
          .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<Map<String, dynamic>> connectUsbAdb([String? deviceName]) async {
    if (!Platform.isAndroid) return {'success': false, 'error': 'Not on Android'};
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'connectUsbAdb',
        deviceName != null ? {'deviceName': deviceName} : null,
      );
      if (res != null && res['success'] == true) {
        activeUsbBridgeAddress = res['address']?.toString();
      }
      return res ?? {'success': false, 'error': 'No response'};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  static Future<void> stopUsbBridge() async {
    if (!Platform.isAndroid) return;
    activeUsbBridgeAddress = null;
    try {
      await _channel.invokeMethod('stopUsbBridge');
    } catch (_) {}
  }

  static Future<Map<String, dynamic>> pairAdb(String target, String code) async {
    if (!Platform.isAndroid) return {'success': false, 'error': 'Not on Android'};
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'pairAdb',
        {'target': target, 'code': code},
      );
      return res ?? {'success': false, 'error': 'No response'};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  static Future<Map<String, dynamic>> connectAdb(String target) async {
    if (!Platform.isAndroid) return {'success': false, 'error': 'Not on Android'};
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'connectAdb',
        {'target': target},
      );
      return res ?? {'success': false, 'error': 'No response'};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  static Future<Map<String, dynamic>> disconnectAdb([String target = '']) async {
    if (!Platform.isAndroid) return {'success': false, 'error': 'Not on Android'};
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'disconnectAdb',
        {'target': target},
      );
      return res ?? {'success': false, 'error': 'No response'};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  static Future<Map<String, dynamic>> openFolder(String path) async {
    if (!Platform.isAndroid) return {'success': false, 'error': 'Not on Android'};
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'openFolder',
        {'path': path},
      );
      return res ?? {'success': false, 'error': 'No response'};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

  static Future<Map<String, dynamic>> downloadUrlText(String url) async {
    if (!Platform.isAndroid) return {'success': false, 'error': 'Not on Android'};
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>(
        'downloadUrlText',
        {'url': url},
      );
      return res ?? {'success': false, 'error': 'No response'};
    } catch (e) {
      return {'success': false, 'error': e.toString()};
    }
  }

}
