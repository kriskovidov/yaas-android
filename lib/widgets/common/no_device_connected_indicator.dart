import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_svg/svg.dart';
import '../../src/bindings/bindings.dart';
import '../../src/l10n/app_localizations.dart';
import '../../utils/android_service.dart';
import 'connection_diagnostics_button.dart';

class NoDeviceConnectedIndicator extends StatefulWidget {
  final bool showDiagnosticsButton;
  final bool centered;
  final Axis direction;
  final TextStyle? textStyle;
  final double spacing;

  const NoDeviceConnectedIndicator({
    super.key,
    this.showDiagnosticsButton = true,
    this.centered = true,
    this.direction = Axis.vertical,
    this.textStyle,
    this.spacing = 8.0,
  });

  @override
  State<NoDeviceConnectedIndicator> createState() =>
      _NoDeviceConnectedIndicatorState();
}

class _NoDeviceConnectedIndicatorState
    extends State<NoDeviceConnectedIndicator> {
  final TextEditingController _wifiIpController = TextEditingController();
  final TextEditingController _wifiPortController =
      TextEditingController(text: '5555');
  final TextEditingController _pairIpController = TextEditingController();
  final TextEditingController _pairPortController = TextEditingController();
  final TextEditingController _pairCodeController = TextEditingController();

  bool _isLoading = false;
  bool _isScanning = false;
  String? _statusMessage;
  bool _isStatusError = false;

  List<Map<String, dynamic>> _discoveredQuests = const [];
  List<Map<String, dynamic>> _usbDevices = const [];
  Timer? _usbPollTimer;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid && widget.direction == Axis.vertical) {
      AndroidService.setUsbHotplugListener((devices) {
        if (!mounted) return;
        setState(() {
          _usbDevices = devices;
        });
      });
      _scanNetwork();
      _refreshUsbDevices();
      _usbPollTimer = Timer.periodic(
        const Duration(milliseconds: 1200),
        (_) => _refreshUsbDevices(),
      );
    }
  }

  @override
  void dispose() {
    _usbPollTimer?.cancel();
    if (Platform.isAndroid && widget.direction == Axis.vertical) {
      AndroidService.setUsbHotplugListener(null);
    }
    _wifiIpController.dispose();
    _wifiPortController.dispose();
    _pairIpController.dispose();
    _pairPortController.dispose();
    _pairCodeController.dispose();
    super.dispose();
  }

  void _setMessage(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _statusMessage = message;
      _isStatusError = isError;
      _isLoading = false;
    });
  }

  Future<void> _scanNetwork() async {
    if (_isScanning) return;
    setState(() {
      _isScanning = true;
    });

    final results = await AndroidService.discoverNetworkQuests(timeoutMs: 2600);
    if (!mounted) return;

    setState(() {
      _isScanning = false;
      _discoveredQuests = results;
      final pairingTargets =
          results.where((r) => r['source'] == 'pairing').toList();
      if (pairingTargets.isNotEmpty && _pairIpController.text.isEmpty) {
        _pairIpController.text = pairingTargets.first['host']?.toString() ?? '';
        _pairPortController.text =
            pairingTargets.first['port']?.toString() ?? '';
      }
    });
  }

  Future<void> _refreshUsbDevices() async {
    final devices = await AndroidService.listUsbAdbDevices();
    if (!mounted) return;
    setState(() {
      _usbDevices = devices;
    });
  }

  Future<void> _connectAddress([String? explicitTarget]) async {
    late final String target;
    if (explicitTarget != null) {
      target = explicitTarget.trim();
    } else {
      final ip = _wifiIpController.text.trim();
      final port = _wifiPortController.text.trim();
      if (ip.isEmpty) {
        _setMessage('Укажите IP-адрес устройства', isError: true);
        return;
      }
      target = '$ip:${port.isEmpty ? '5555' : port}';
    }

    setState(() {
      _isLoading = true;
      _statusMessage = 'Подключение к $target…';
      _isStatusError = false;
    });

    final res = await AndroidService.connectAdb(target);
    final success = res['success'] as bool? ?? false;
    final out = res['output'] as String? ?? '';

    if (success || out.contains('connected')) {
      _setMessage(
          'Подключено к $target. Подтвердите отладку на шлеме при запросе.');
      AdbRequest(
        command: AdbCommandConnectTo(value: target),
        commandKey: 'wifi_connect',
      ).sendSignalToRust();
    } else {
      _setMessage(
        'Не удалось подключиться к $target: $out',
        isError: true,
      );
    }
  }

  Future<bool> _pairWireless() async {
    final ip = _pairIpController.text.trim();
    final port = _pairPortController.text.trim();
    final code = _pairCodeController.text.trim();

    if (ip.isEmpty || port.isEmpty || code.isEmpty) {
      _setMessage('Укажите IP-адрес, порт и 6-значный код сопряжения',
          isError: true);
      return false;
    }

    final target = '$ip:$port';
    setState(() {
      _isLoading = true;
      _statusMessage = 'Выполнение сопряжения с $target…';
      _isStatusError = false;
    });

    final res = await AndroidService.pairAdb(target, code);
    final success = res['success'] as bool? ?? false;
    final out = res['output'] as String? ?? '';

    if (success || out.contains('Successfully paired')) {
      _wifiIpController.text = ip;
      _wifiPortController.clear();
      _setMessage(
          'Сопряжение выполнено. Выберите устройство из списка ниже или укажите порт подключения.');
      _scanNetwork();
      return true;
    } else {
      _setMessage('Ошибка сопряжения: $out', isError: true);
      return false;
    }
  }

  Future<void> _showPairingDialog(
    BuildContext context,
    List<Map<String, dynamic>> pairingTargets,
  ) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        bool dialogBusy = false;
        String? dialogError;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: const Text('Первое сопряжение'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Настройки → Система → Для разработчиков → Отладка по Wi-Fi → Подключить устройство с помощью кода.',
                      style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                          ),
                    ),
                    if (pairingTargets.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: pairingTargets.map((q) {
                          final host = q['host']?.toString() ?? '';
                          final port = q['port']?.toString() ?? '';
                          final addr = q['address']?.toString() ?? '';
                          return ActionChip(
                            avatar: const Icon(Icons.link, size: 16),
                            label: Text(addr),
                            onPressed: () {
                              _pairIpController.text = host;
                              _pairPortController.text = port;
                            },
                          );
                        }).toList(),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _pairIpController,
                            keyboardType: TextInputType.url,
                            decoration: const InputDecoration(
                              labelText: 'IP-адрес',
                              hintText: '192.168.1.50',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        SizedBox(
                          width: 96,
                          child: TextField(
                            controller: _pairPortController,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Порт',
                              hintText: '37845',
                              isDense: true,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _pairCodeController,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: '6-значный код',
                        hintText: '123456',
                        isDense: true,
                      ),
                    ),
                    if (dialogError != null) ...[
                      const SizedBox(height: 10),
                      Text(
                        dialogError!,
                        style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                              color: Theme.of(ctx).colorScheme.error,
                            ),
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed:
                      dialogBusy ? null : () => Navigator.of(ctx).pop(),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: dialogBusy
                      ? null
                      : () async {
                          setDialogState(() {
                            dialogBusy = true;
                            dialogError = null;
                          });
                          final ok = await _pairWireless();
                          if (!ctx.mounted) return;
                          if (ok) {
                            Navigator.of(ctx).pop();
                          } else {
                            setDialogState(() {
                              dialogBusy = false;
                              dialogError = _statusMessage;
                            });
                          }
                        },
                  child: dialogBusy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Сопряжение'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Future<void> _connectUsb([String? deviceName]) async {
    setState(() {
      _isLoading = true;
      _statusMessage = 'Подключение по USB…';
      _isStatusError = false;
    });

    final res = await AndroidService.connectUsbAdb(deviceName);
    final success = res['success'] as bool? ?? false;
    final address = res['address']?.toString() ?? '';
    final err = res['error']?.toString() ?? res['output']?.toString() ?? '';

    if (success && address.isNotEmpty) {
      _setMessage(
          'USB-подключение инициировано. Подтвердите отладку на шлеме при запросе.');
      AdbRequest(
        command: AdbCommandConnectTo(value: address),
        commandKey: 'usb_otg_connect',
      ).sendSignalToRust();
    } else {
      _setMessage('Ошибка USB: $err', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    if (Platform.isAndroid && widget.direction == Axis.vertical) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      final connectTargets =
          _discoveredQuests.where((r) => r['source'] != 'pairing').toList();
      final pairingTargets =
          _discoveredQuests.where((r) => r['source'] == 'pairing').toList();

      return LayoutBuilder(
        builder: (context, constraints) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight - 28),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 16),
                Center(
                  child: SvgPicture.asset(
                    'assets/svg/headset.svg',
                    width: 60,
                    height: 60,
                    colorFilter: ColorFilter.mode(
                      colors.primary,
                      BlendMode.srcIn,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Подключение к устройству',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _wifiIpController,
                        keyboardType: TextInputType.url,
                        decoration: const InputDecoration(
                          labelText: 'IP-адрес',
                          hintText: '192.168.1.50',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 104,
                      child: TextField(
                        controller: _wifiPortController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Порт',
                          hintText: '5555',
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: _isLoading ? null : () => _connectAddress(),
                  child: _isLoading
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('Подключить'),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.center,
                  child: TextButton(
                    onPressed: () =>
                        _showPairingDialog(context, pairingTargets),
                    child: const Text('Первое сопряжение'),
                  ),
                ),
                if (_statusMessage != null) ...[
                  const SizedBox(height: 10),
                  Material(
                    color: _isStatusError
                        ? colors.errorContainer.withValues(alpha: 0.7)
                        : colors.secondaryContainer.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        _statusMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: _isStatusError
                              ? colors.onErrorContainer
                              : colors.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Обнаруженные устройства',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _isScanning
                          ? null
                          : () {
                              _scanNetwork();
                              _refreshUsbDevices();
                            },
                      icon: _isScanning
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                              ),
                            )
                          : const Icon(Icons.refresh, size: 18),
                      label: Text(_isScanning ? 'Поиск…' : 'Обновить'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (_usbDevices.isEmpty && connectTargets.isEmpty && !_isScanning)
                  Text(
                    'Устройства не найдены. Подключите шлем по USB или убедитесь, что он в одной сети Wi-Fi.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ..._usbDevices.map((dev) {
                  final devName = dev['deviceName']?.toString() ?? '';
                  final productName =
                      dev['productName']?.toString() ?? 'USB-устройство';
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Material(
                      color: colors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(12),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 2,
                        ),
                        leading: Icon(Icons.usb, color: colors.primary),
                        title: Text(productName),
                        subtitle: const Text('По проводу (USB)'),
                        onTap: _isLoading ? null : () => _connectUsb(devName),
                      ),
                    ),
                  );
                }),
                ...connectTargets.map((q) {
                  final addr = q['address']?.toString() ?? '';
                  final host = q['host']?.toString() ?? '';
                  final port = q['port']?.toString() ?? '5555';
                  final source = q['source']?.toString() ?? '';
                  final sourceLabel = switch (source) {
                    'hotspot' => 'Точка доступа',
                    'mdns' => 'Беспроводное',
                    _ => 'Порт 5555',
                  };
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Material(
                      color: colors.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(12),
                      child: ListTile(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 2,
                        ),
                        leading:
                            Icon(Icons.wifi_tethering, color: colors.primary),
                        title: Text(addr),
                        subtitle: Text(sourceLabel),
                        onTap: _isLoading
                            ? null
                            : () {
                                _wifiIpController.text = host;
                                _wifiPortController.text = port;
                                _connectAddress(addr);
                              },
                      ),
                    ),
                  );
                }),
              ],
            ),
                ),
              ),
            ),
          );
        },
      );
    }

    final text = Text(
      l10n.noDeviceConnected,
      style: widget.textStyle ??
          Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
    );

    if (!widget.showDiagnosticsButton) {
      return widget.centered ? Center(child: text) : text;
    }

    final button = ConnectionDiagnosticsButton(
      compact: widget.direction == Axis.horizontal,
    );

    final children = [
      text,
      SizedBox(
        width: widget.direction == Axis.horizontal ? widget.spacing : 0,
        height: widget.direction == Axis.vertical ? widget.spacing : 0,
      ),
      button,
    ];

    final content = widget.direction == Axis.horizontal
        ? Row(mainAxisSize: MainAxisSize.min, children: children)
        : Column(mainAxisSize: MainAxisSize.min, children: children);

    return widget.centered ? Center(child: content) : content;
  }
}
