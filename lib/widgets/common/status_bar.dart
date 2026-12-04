import 'dart:io';
import 'package:flutter/material.dart';
import 'package:proper_filesize/proper_filesize.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../src/bindings/signals/signals.dart' as signals;
import 'package:toastification/toastification.dart';
import '../../providers/device_state.dart';
import '../../providers/adb_state.dart';
import '../../src/l10n/app_localizations.dart';
import '../../providers/task_state.dart';
import '../../utils/android_service.dart';
import '../../utils/utils.dart';
import '../dialogs/task_list_dialog.dart';
import '../dialogs/connection_diagnostics_dialog.dart';
import 'animated_refresh_button.dart';
import 'no_device_connected_indicator.dart';

class StatusBar extends StatelessWidget {
  final bool transparentHeader;

  const StatusBar({
    super.key,
    this.transparentHeader = false,
  });

  Widget _buildConnectionStatus(
    BuildContext context,
    AdbStateProvider adbState,
    AppLocalizations l10n,
  ) {
    return Tooltip(
      message: l10n.statusAdb(adbState.statusDescription(context)),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            showDialog(
              context: context,
              builder: (context) => const ConnectionDiagnosticsDialog(),
            );
          },
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 3),
            child: Row(
              children: [
                Container(
                  width: 18,
                  height: 18,
                  decoration: BoxDecoration(
                    color: adbState.connectionColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 4),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDeviceInfo(
    BuildContext context,
    DeviceState deviceState,
    AppLocalizations l10n,
  ) {
    final isWireless = deviceState.isWireless;
    final name = deviceState.deviceName;
    final addr = deviceState.deviceSerial;
    final trueSerial = deviceState.deviceTrueSerial;

    final isUsbBridge = Platform.isAndroid &&
        (addr == AndroidService.activeUsbBridgeAddress ||
            addr.startsWith('127.0.0.1:'));
    final displayWireless = isWireless && !isUsbBridge;

    final tooltip = displayWireless
        ? l10n.statusDeviceInfoWireless(name, addr, trueSerial)
        : l10n.statusDeviceInfo(name, trueSerial);

    final label = (Platform.isAndroid || MediaQuery.sizeOf(context).width < 680)
        ? (isUsbBridge
            ? '$name · USB'
            : (displayWireless ? '$name · Wi-Fi' : '$name · USB'))
        : (displayWireless
            ? '$name · $addr ($trueSerial)'
            : isUsbBridge
                ? '$name · USB ($trueSerial)'
                : '$name · $addr');

    return _DeviceSwitcherLabel(
      tooltip: tooltip,
      label: label,
    );
  }

  Widget _buildBatteryStatus(
    BuildContext context,
    DeviceState deviceState,
    AppLocalizations l10n,
  ) {
    final chargingSuffix =
        deviceState.isCharging == true ? ' (${l10n.chargingLabel})' : '';
    return Tooltip(
      message: '${l10n.headset}: ${deviceState.batteryLevel}%$chargingSuffix\n'
          '${l10n.leftController}: ${deviceState.controllerBatteryLevel(deviceState.leftController)}%\n'
          '${l10n.rightController}: ${deviceState.controllerBatteryLevel(deviceState.rightController)}%\n'
          '${l10n.clickToCopyBatteryDetails}',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () async {
            final key = DateTime.now().millisecondsSinceEpoch.toString();
            signals.AdbRequest(
              command: const signals.AdbCommandGetBatteryDump(),
              commandKey: key,
            ).sendSignalToRust();

            try {
              final event = await signals.BatteryDumpResponse.rustSignalStream
                  .firstWhere((e) => e.message.commandKey == key)
                  .timeout(const Duration(seconds: 10));
              // Copy to clipboard
              if (context.mounted) {
                copyToClipboard(context, event.message.dump,
                    title: l10n.commonSuccess,
                    description: l10n.batteryDumpCopied);
              } else {
                Clipboard.setData(ClipboardData(text: event.message.dump));
              }
            } catch (_) {
              if (!context.mounted) return;
              toastification.show(
                type: ToastificationType.error,
                style: ToastificationStyle.flat,
                title: ToastText(l10n.commonError),
                description: ToastText(l10n.batteryDumpFailed),
                autoCloseDuration: const Duration(seconds: 3),
                backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
                borderSide: BorderSide.none,
                alignment: Alignment.bottomRight,
              );
            }
          },
          child: Row(
            children: [
              Icon(
                deviceState.isCharging == true
                    ? Icons.battery_charging_full
                    : Icons.battery_full,
                key: const ValueKey('headset-battery-icon'),
                size: 16,
              ),
              const SizedBox(width: 2),
              Text('${deviceState.batteryLevel}%'),
              const SizedBox(width: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStorageStatus(
    BuildContext context,
    DeviceState deviceState,
    AppLocalizations l10n,
  ) {
    if (deviceState.spaceInfo == null) {
      return const SizedBox.shrink();
    }
    final spaceInfo = deviceState.spaceInfo;
    final total = FileSize.fromBytes(spaceInfo!.total.toInt()).toString(
      unit: Unit.auto(size: spaceInfo.total.toInt(), baseType: BaseType.metric),
      decimals: 2,
    );
    final available = FileSize.fromBytes(spaceInfo.available.toInt()).toString(
      unit: Unit.auto(
        size: spaceInfo.available.toInt(),
        baseType: BaseType.metric,
      ),
      decimals: 2,
    );

    return Tooltip(
      message: l10n.storageTooltip(available, total),
      child: Row(
        children: [
          const Icon(Icons.sd_card, size: 16),
          const SizedBox(width: 2),
          Text(available),
          const SizedBox(width: 8),
        ],
      ),
    );
  }

  Widget _buildRefreshButton(AppLocalizations l10n) {
    return AnimatedRefreshButton(
      tooltip: l10n.refreshAllData,
      command: const signals.AdbCommandRefreshDevice(),
      commandType: signals.AdbCommandKind.refreshDevice,
      commandKey: 'refresh-all',
    );
  }

  Widget _buildTaskStatus(
    BuildContext context,
    TaskState taskState,
    AppLocalizations l10n,
  ) {
    final activeTasks = taskState.activeTasks;
    final recentTasks = taskState.recentTasks;
    final hasActiveTasks = activeTasks.isNotEmpty;
    final hasRecentTasks = recentTasks.isNotEmpty;
    final failedCount = taskState.failedTaskCount;

    if (Platform.isAndroid) {
      final label = hasActiveTasks
          ? l10n.activeTasks(activeTasks.length)
          : failedCount > 0
              ? l10n.failedTasks(failedCount)
              : l10n.viewTasks;
      final icon = hasActiveTasks
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              failedCount > 0
                  ? Icons.error_outline
                  : hasRecentTasks
                      ? Icons.task_alt
                      : Icons.check_circle_outline,
              size: 16,
              color: failedCount > 0
                  ? Theme.of(context).colorScheme.error
                  : Theme.of(context).colorScheme.onSurface,
            );

      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: FilledButton.tonalIcon(
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
            minimumSize: const Size(0, 32),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: () {
            final isMobile =
                Platform.isAndroid || MediaQuery.sizeOf(context).width < 680;
            if (isMobile) {
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => TaskListDialog(
                    initialTabIndex: hasActiveTasks ? 0 : 1,
                    asScreen: true,
                  ),
                ),
              );
            } else {
              showDialog(
                context: context,
                builder: (context) => TaskListDialog(
                  initialTabIndex: hasActiveTasks ? 0 : 1,
                ),
              );
            }
          },
          icon: icon,
          label: Text(label, style: const TextStyle(fontSize: 13)),
        ),
      );
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          final isMobile =
              Platform.isAndroid || MediaQuery.sizeOf(context).width < 680;
          if (isMobile) {
            Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => TaskListDialog(
                  initialTabIndex: hasActiveTasks ? 0 : 1,
                  asScreen: true,
                ),
              ),
            );
          } else {
            showDialog(
              context: context,
              builder: (context) => TaskListDialog(
                initialTabIndex: hasActiveTasks ? 0 : 1,
              ),
            );
          }
        },
        child: Row(
          children: [
            if (hasActiveTasks) ...[
              SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                ),
              ),
              const SizedBox(width: 8),
              Text(l10n.activeTasks(activeTasks.length)),
            ] else ...[
              Icon(
                failedCount > 0
                    ? Icons.error_outline
                    : hasRecentTasks
                        ? Icons.task_alt
                        : Icons.check_circle_outline,
                size: 16,
                color: failedCount > 0
                    ? Theme.of(context).colorScheme.error
                    : Theme.of(context).colorScheme.onSurface.withValues(
                          alpha: hasRecentTasks ? 1.0 : 0.5,
                        ),
              ),
              const SizedBox(width: 8),
              if (failedCount > 0) ...[
                Text(
                  l10n.failedTasks(failedCount),
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
              ] else ...[
                Text(
                  l10n.viewTasks,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Consumer2<DeviceState, AdbStateProvider>(
      builder: (context, deviceState, adbState, _) {
        final l10n = AppLocalizations.of(context);
        final isAndroid = Platform.isAndroid;
        return Container(
          height: transparentHeader ? 40 : (isAndroid ? 40 : 24),
          padding: EdgeInsets.symmetric(
            horizontal: transparentHeader ? 14 : (isAndroid ? 12 : 8),
          ),
          decoration: transparentHeader
              ? null
              : BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLowest,
                  border: Border(
                    top: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant,
                      width: 1,
                    ),
                    left: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant,
                      width: 1,
                    ),
                  ),
                ),
          child: Row(
            children: [
              // Left side
              _buildConnectionStatus(context, adbState, l10n),
              if (deviceState.isConnected) ...[
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: _buildDeviceInfo(context, deviceState, l10n),
                  ),
                ),
                if (!transparentHeader) ...[
                  _buildBatteryStatus(context, deviceState, l10n),
                  _buildStorageStatus(context, deviceState, l10n),
                  _buildRefreshButton(l10n),
                ],
              ] else ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l10n.noDeviceConnected,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: isAndroid
                        ? TextStyle(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                            fontSize: 12,
                          )
                        : null,
                  ),
                ),
              ],
              const SizedBox(width: 8),
              // Right side
              Consumer<TaskState>(
                builder: (context, taskState, _) =>
                    _buildTaskStatus(context, taskState, l10n),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DeviceSwitcherLabel extends StatefulWidget {
  final String tooltip;
  final String label;

  const _DeviceSwitcherLabel({required this.tooltip, required this.label});

  @override
  State<_DeviceSwitcherLabel> createState() => _DeviceSwitcherLabelState();
}

class _DeviceSwitcherLabelState extends State<_DeviceSwitcherLabel>
    with SingleTickerProviderStateMixin {
  final MenuController _menuController = MenuController();
  late AnimationController _animationController;
  late Animation<double> _fadeAnimation;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      duration: const Duration(milliseconds: 200),
      vsync: this,
    );
    _fadeAnimation = CurvedAnimation(
      parent: _animationController,
      curve: Curves.easeOut,
    );
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final adb = context.watch<AdbStateProvider>();
    final device = context.watch<DeviceState>();
    final devices = adb.availableDevices;
    final anyWireless = devices.any((e) {
      final isUsbBridge = Platform.isAndroid &&
          (e.serial == AndroidService.activeUsbBridgeAddress ||
              e.serial.startsWith('127.0.0.1:'));
      return e.isWireless && !isUsbBridge;
    });
    final current = device.isConnected &&
            devices.any((e) => e.serial == device.deviceSerial)
        ? device.deviceSerial
        : null;

    // Menu width is hardcoded because Flutter's MenuAnchor doesn't support
    // intrinsic width calculation well, and using LayoutBuilder causes issues
    // with menu positioning. The values accommodate typical device serials.
    final maxAllowedWidth = MediaQuery.sizeOf(context).width - 24;
    final menuWidth =
        (anyWireless ? 400.0 : 360.0).clamp(240.0, maxAllowedWidth);
    List<Widget> buildMenuItems() {
      final l10n = AppLocalizations.of(context);
      final header = <Widget>[
        SizedBox(
          width: menuWidth,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: Text(
              l10n.diagnosticsDevices,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
        ),
        SizedBox(width: menuWidth, child: const Divider(height: 8)),
      ];

      if (devices.isEmpty) {
        return [
          ...header,
          _AnimatedMenuItem(
            animation: _fadeAnimation,
            delay: 0,
            child: SizedBox(
              width: menuWidth,
              child: MenuItemButton(
                onPressed: null,
                leadingIcon: const Icon(Icons.devices_outlined, size: 18),
                child: Text(l10n.noDeviceConnected),
              ),
            ),
          ),
        ];
      }
      return [
        ...header,
        ...devices.asMap().entries.map((mapEntry) {
          final index = mapEntry.key;
          final entry = mapEntry.value;
          final serial = entry.serial;
          final isCurrent = serial == current;
          final isUsbBridge = Platform.isAndroid &&
              (serial == AndroidService.activeUsbBridgeAddress ||
                  serial.startsWith('127.0.0.1:'));
          final isWireless = entry.isWireless && !isUsbBridge;
          final isReady = entry.state == signals.AdbBriefState.device;
          final titleText = (entry.name != null && entry.name!.isNotEmpty)
              ? entry.name!
              : (isUsbBridge ? 'USB' : serial);
          final displaySerial =
              isUsbBridge ? (entry.trueSerial ?? 'USB') : serial;
          final subtitle = StringBuffer()
            ..write(displaySerial)
            ..write(isWireless && entry.trueSerial != null
                ? ' • ${entry.trueSerial}'
                : '')
            ..write(' • ')
            ..write(isWireless
                ? l10n.settingsConnectionWireless
                : l10n.settingsConnectionUsb);
          if (!isReady) {
            subtitle.write(' • ');
            final stateLabel = () {
              switch (entry.state) {
                case signals.AdbBriefState.unauthorized:
                  return l10n.statusAdbDeviceUnauthorized;
                case signals.AdbBriefState.offline:
                  return l10n.statusAdbStateOffline;
                case signals.AdbBriefState.bootloader:
                  return l10n.statusAdbStateBootloader;
                case signals.AdbBriefState.recovery:
                  return l10n.statusAdbStateRecovery;
                case signals.AdbBriefState.noPermissions:
                  return l10n.statusAdbStateNoPermissions;
                case signals.AdbBriefState.sideload:
                  return l10n.statusAdbStateSideload;
                case signals.AdbBriefState.authorizing:
                  return l10n.statusAdbStateAuthorizing;
                case signals.AdbBriefState.unknown:
                  return l10n.statusAdbStateUnknown;
                default:
                  return '';
              }
            }();
            if (!isReady && stateLabel.isNotEmpty) subtitle.write(stateLabel);
          }

          return _AnimatedMenuItem(
            animation: _fadeAnimation,
            delay: index,
            child: SizedBox(
                width: menuWidth,
                child: MenuItemButton(
                  onPressed: !isReady
                      ? null
                      : () {
                          if (serial != current) {
                            signals.AdbRequest(
                              command:
                                  signals.AdbCommandConnectTo(value: serial),
                              commandKey: 'select-device',
                            ).sendSignalToRust();
                          }
                          if (_menuController.isOpen) _menuController.close();
                        },
                  leadingIcon: Icon(
                    isWireless ? Icons.wifi_tethering : Icons.usb,
                    size: 18,
                  ),
                  trailingIcon:
                      isCurrent ? const Icon(Icons.check, size: 18) : null,
                  style: const ButtonStyle(
                    padding: WidgetStatePropertyAll(
                      EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(titleText),
                      const SizedBox(height: 2),
                      Text(
                        subtitle.toString(),
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                )),
          );
        }),
      ];
    }

    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Tooltip(
        message: widget.tooltip,
        child: MenuAnchor(
          controller: _menuController,
          style: MenuStyle(
            backgroundColor:
                WidgetStatePropertyAll(Theme.of(context).colorScheme.surface),
            elevation: const WidgetStatePropertyAll(8),
            shape: WidgetStatePropertyAll(
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(8))),
            alignment: Alignment.topCenter,
          ),
          alignmentOffset: Offset(-menuWidth / 2, 12),
          menuChildren: buildMenuItems(),
          builder: (context, controller, child) {
            // Trigger animation when menu opens
            if (controller.isOpen &&
                _animationController.status == AnimationStatus.dismissed) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                _animationController.forward();
              });
            } else if (!controller.isOpen) {
              _animationController.reverse();
            }

            return Material(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
              clipBehavior: Clip.antiAlias,
              color: Theme.of(context).colorScheme.surfaceContainerHigh,
              elevation: 8,
              child: InkWell(
                splashFactory: InkSplash.splashFactory,
                onTap: () {
                  if (Platform.isAndroid ||
                      MediaQuery.sizeOf(context).width < 680) {
                    _showTopDeviceSheet(context);
                  } else {
                    controller.isOpen ? controller.close() : controller.open();
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Icon(Icons.devices_outlined,
                      //     size: 16,
                      //     color:
                      //         Theme.of(context).colorScheme.onSurfaceVariant),
                      // const SizedBox(width: 6),
                      Text(
                        widget.label,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(Icons.arrow_drop_down,
                          size: 18,
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  void _showTopDeviceSheet(BuildContext context) {
    final adb = context.read<AdbStateProvider>();
    final device = context.read<DeviceState>();
    final devices = adb.availableDevices;
    final current = device.isConnected &&
            devices.any((e) => e.serial == device.deviceSerial)
        ? device.deviceSerial
        : null;
    final l10n = AppLocalizations.of(context);

    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (dialogContext, animation, secondaryAnimation) {
        final theme = Theme.of(dialogContext);
        final colors = theme.colorScheme;
        return Align(
          alignment: Alignment.topCenter,
          child: Material(
            color: colors.surfaceContainerLow,
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(24),
            ),
            elevation: 8,
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            l10n.diagnosticsDevices,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.of(dialogContext).pop(),
                        ),
                      ],
                    ),
                    const Divider(height: 8),
                    if (devices.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          l10n.noDeviceConnected,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 280),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: devices.length,
                          itemBuilder: (_, index) {
                            final entry = devices[index];
                            final serial = entry.serial;
                            final isCurrent = serial == current;
                            final isUsbBridge = Platform.isAndroid &&
                                (serial ==
                                        AndroidService.activeUsbBridgeAddress ||
                                    serial.startsWith('127.0.0.1:'));
                            final isWireless = entry.isWireless && !isUsbBridge;
                            final isReady =
                                entry.state == signals.AdbBriefState.device;
                            final titleText = (entry.name != null &&
                                    entry.name!.isNotEmpty)
                                ? entry.name!
                                : (isUsbBridge ? 'USB' : serial);
                            final subtitleText = isUsbBridge
                                ? '${entry.trueSerial ?? 'USB'} • ${l10n.settingsConnectionUsb}'
                                : '$serial • ${isWireless ? l10n.settingsConnectionWireless : l10n.settingsConnectionUsb}';
                            return ListTile(
                              dense: true,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              selected: isCurrent,
                              leading: Icon(
                                isWireless ? Icons.wifi_tethering : Icons.usb,
                                color: isCurrent ? colors.primary : null,
                              ),
                              title: Text(titleText),
                              subtitle: Text(subtitleText),
                              trailing: isCurrent
                                  ? Icon(Icons.check, color: colors.primary)
                                  : null,
                              onTap: !isReady
                                  ? null
                                  : () {
                                      if (serial != current) {
                                        signals.AdbRequest(
                                          command: signals.AdbCommandConnectTo(
                                              value: serial),
                                          commandKey: 'select-device',
                                        ).sendSignalToRust();
                                      }
                                      Navigator.of(dialogContext).pop();
                                    },
                            );
                          },
                        ),
                      ),
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      onPressed: () {
                        Navigator.of(dialogContext).pop();
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => Scaffold(
                              appBar: AppBar(
                                title: const Text('Подключение к устройству'),
                              ),
                              body: const SafeArea(
                                top: false,
                                child: ClipRect(
                                  child: NoDeviceConnectedIndicator(),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                      icon: const Icon(Icons.add),
                      label: const Text('Добавить устройство'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
      transitionBuilder: (_, animation, __, child) {
        final offset = Tween<Offset>(
          begin: const Offset(0, -1),
          end: Offset.zero,
        ).animate(CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
        ));
        return SlideTransition(position: offset, child: child);
      },
    );
  }

  void _showAddDeviceDialog(BuildContext context) {
    final ipCtrl = TextEditingController();
    final portCtrl = TextEditingController(text: '5555');
    showDialog<void>(
      context: context,
      builder: (ctx) {
        bool busy = false;
        String? err;
        return StatefulBuilder(
          builder: (c, setSt) => AlertDialog(
            title: const Text('Добавить устройство'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: ipCtrl,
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
                      width: 92,
                      child: TextField(
                        controller: portCtrl,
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
                if (err != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    err!,
                    style: Theme.of(c).textTheme.bodySmall?.copyWith(
                          color: Theme.of(c).colorScheme.error,
                        ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: busy ? null : () => Navigator.of(c).pop(),
                child: Text(AppLocalizations.of(c).commonCancel),
              ),
              FilledButton(
                onPressed: busy
                    ? null
                    : () async {
                        final ip = ipCtrl.text.trim();
                        final port = portCtrl.text.trim();
                        if (ip.isEmpty) return;
                        final target = '$ip:${port.isEmpty ? '5555' : port}';
                        setSt(() {
                          busy = true;
                          err = null;
                        });
                        final res = await AndroidService.connectAdb(target);
                        if (!c.mounted) return;
                        if (res['success'] == true ||
                            (res['output']?.toString() ?? '')
                                .contains('connected')) {
                          signals.AdbRequest(
                            command: signals.AdbCommandConnectTo(value: target),
                            commandKey: 'add_device_connect',
                          ).sendSignalToRust();
                          Navigator.of(c).pop();
                        } else {
                          setSt(() {
                            busy = false;
                            err = res['output']?.toString() ??
                                res['error']?.toString() ??
                                'Не удалось подключиться';
                          });
                        }
                      },
                child: const Text('Подключить'),
              ),
            ],
          ),
        );
      },
    ).whenComplete(() {
      ipCtrl.dispose();
      portCtrl.dispose();
    });
  }
}

class _AnimatedMenuItem extends StatelessWidget {
  final Animation<double> animation;
  final int delay;
  final Widget child;

  const _AnimatedMenuItem({
    required this.animation,
    required this.delay,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final delayedAnimation = CurvedAnimation(
      parent: animation,
      curve: Interval(
        delay * 0.05,
        1.0,
        curve: Curves.easeOut,
      ),
    );

    return FadeTransition(
      opacity: delayedAnimation,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, -0.2),
          end: Offset.zero,
        ).animate(delayedAnimation),
        child: child,
      ),
    );
  }
}
