import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import '../../utils/theme_utils.dart' as app_theme;
import 'package:file_picker/file_picker.dart';
import 'package:provider/provider.dart';
import '../../src/bindings/bindings.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../providers/settings_state.dart';
import '../../navigation.dart';
import '../../src/l10n/app_localizations.dart';
import '../../utils/utils.dart';
import '../../utils/sideload_utils.dart';
import '../../services/companion_bridge_server.dart';
import 'about_screen.dart';
import 'logs_screen.dart';
import '../common/page_scaffold.dart';
import '../common/selectable_link_text.dart';
import '../common/settings_tiles.dart';
import '../dialogs/downloader_setup_dialog.dart';

enum SettingTextField {
  rcloneRemoteName,
  adbPath,
  downloadsLocation,
  backupsLocation,
  bandwidthLimit,
}

// TODO: validate paths on input change
typedef StartupPageOption = ({
  String key,
  String Function(AppLocalizations l10n) label,
});

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const double _maxContentWidth = 1000;

  final Map<SettingTextField, TextEditingController> _textControllers = {};

  late Settings _originalSettings;
  late Settings _currentFormSettings;
  bool _hasChanges = false;
  SettingsState? _settingsState;
  bool _seedColorCustom = false;
  final TextEditingController _customColorController = TextEditingController();
  VoidCallback? _unregisterSaveErrorListener;
  final ValueNotifier<int> _formRevision = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();

    final settingsState = Provider.of<SettingsState>(context, listen: false);
    _settingsState = settingsState;
    _originalSettings = settingsState.settings;
    _currentFormSettings = _originalSettings.copyWith();

    for (final setting in SettingTextField.values) {
      _textControllers[setting] = TextEditingController();
    }
    _updateAllControllers();

    settingsState.addListener(_onSettingsProviderUpdated);
    _unregisterSaveErrorListener =
        settingsState.addSaveErrorListener(_onSettingsSaveError);
  }

  void _onSettingsSaveError(String error) {
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    SideloadUtils.showErrorToast(context, l10n.settingsSaveError(error));
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    _formRevision.value++;
  }

  @override
  void dispose() {
    _settingsState?.removeListener(_onSettingsProviderUpdated);
    _unregisterSaveErrorListener?.call();
    _formRevision.dispose();
    for (final controller in _textControllers.values) {
      controller.dispose();
    }
    _customColorController.dispose();
    super.dispose();
  }

  void _onSettingsProviderUpdated() {
    final settingsState = _settingsState;
    if (settingsState == null) return;

    final newSettings = settingsState.settings;
    // Only sync if form has no local edits to avoid stomping user input
    if (!_hasChanges && newSettings != _originalSettings) {
      setState(() {
        _originalSettings = newSettings.copyWith();
        _currentFormSettings = newSettings.copyWith();
        _updateAllControllers();
        _hasChanges = false;
      });
    }
  }

  void _updateSetting(SettingTextField field, String value,
      {bool updateController = false}) {
    setState(() {
      if (updateController) {
        _textControllers[field]?.text = value;
      }

      _currentFormSettings = switch (field) {
        SettingTextField.rcloneRemoteName =>
          _currentFormSettings.copyWith(rcloneRemoteName: value),
        SettingTextField.adbPath =>
          _currentFormSettings.copyWith(adbPath: value),
        SettingTextField.downloadsLocation =>
          _currentFormSettings.copyWith(downloadsLocation: value),
        SettingTextField.backupsLocation =>
          _currentFormSettings.copyWith(backupsLocation: value),
        SettingTextField.bandwidthLimit =>
          _currentFormSettings.copyWith(bandwidthLimit: value),
      };

      _checkForChanges();
    });
  }

  void _updateAllControllers() {
    for (final setting in SettingTextField.values) {
      _textControllers[setting]?.text = switch (setting) {
        SettingTextField.rcloneRemoteName =>
          _currentFormSettings.rcloneRemoteName,
        SettingTextField.adbPath => _currentFormSettings.adbPath,
        SettingTextField.downloadsLocation =>
          _currentFormSettings.downloadsLocation,
        SettingTextField.backupsLocation =>
          _currentFormSettings.backupsLocation,
        SettingTextField.bandwidthLimit => _currentFormSettings.bandwidthLimit,
      };
    }
  }

  void _checkForChanges() {
    final bool changed = _currentFormSettings != _originalSettings;
    if (changed != _hasChanges) {
      setState(() {
        _hasChanges = changed;
      });
    }
  }

  void _revertChanges() {
    setState(() {
      _currentFormSettings = _originalSettings.copyWith();
      _updateAllControllers();
      _hasChanges = false;
    });
  }

  void _resetToDefaults() {
    // Allow provider update callback to overwrite form fields with defaults
    setState(() {
      _hasChanges = false;
    });
    Provider.of<SettingsState>(context, listen: false).resetToDefaults();
  }

  void _saveSettings() {
    Provider.of<SettingsState>(context, listen: false)
        .save(_currentFormSettings);

    setState(() {
      _originalSettings = _currentFormSettings;
      _hasChanges = false;
    });
  }

  Future<bool> _confirmClearFavorites(AppLocalizations l10n) async {
    final res = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.clearFavoritesTitle),
        content: Text(l10n.clearFavoritesConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.commonConfirm),
          ),
        ],
      ),
    );
    return res ?? false;
  }

  Future<void> _pickPath(SettingTextField field, bool isDirectory,
      String currentValue, String label) async {
    String? path;

    if (!isDirectory) {
      path = await _pickFile(currentValue, label);
    } else {
      path = await _pickDirectory(currentValue, label);
    }

    if (path != null) {
      _updateSetting(field, path, updateController: true);
    }
  }

  Future<String?> _pickFile(String currentValue, String label) async {
    final l10n = AppLocalizations.of(context);
    String? initialDirectory;
    if (currentValue.isNotEmpty && File(currentValue).existsSync()) {
      initialDirectory = currentValue;
    }

    final result = await FilePicker.pickFile(
      dialogTitle: l10n.selectLabel(label),
      initialDirectory: initialDirectory,
    );
    return result?.path;
  }

  Future<String?> _pickDirectory(String currentValue, String label) async {
    final l10n = AppLocalizations.of(context);
    String? initialDirectory;
    if (currentValue.isNotEmpty && Directory(currentValue).existsSync()) {
      initialDirectory = currentValue;
    }

    return FilePicker.getDirectoryPath(
      dialogTitle: l10n.selectLabelDirectory(label),
      initialDirectory: initialDirectory,
    );
  }

  Future<void> _launchURL(String url) async {
    final uri = Uri.parse(url);
    if (!await launchUrl(uri)) {
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(l10n.couldNotOpenUrl(url)),
          ),
        );
      }
    }
  }

  Future<void> _showDownloaderSourcesDialog() async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => const DownloaderSetupDialog(),
    );
  }

  String _formatCleanupPolicy(
          AppLocalizations l10n, DownloadCleanupPolicy policy) =>
      switch (policy) {
        DownloadCleanupPolicy.deleteAfterInstall =>
          l10n.settingsCleanupDeleteAfterInstall,
        DownloadCleanupPolicy.keepOneVersion =>
          l10n.settingsCleanupKeepOneVersion,
        DownloadCleanupPolicy.keepTwoVersions =>
          l10n.settingsCleanupKeepTwoVersions,
        DownloadCleanupPolicy.keepAllVersions =>
          l10n.settingsCleanupKeepAllVersions,
      };

  String _formatDownloadMode(AppLocalizations l10n, DownloadMode mode) =>
      switch (mode) {
        DownloadMode.staged => l10n.settingsDownloadModeStaged,
        DownloadMode.streamed => l10n.settingsDownloadModeStreamed,
      };

  String _formatNavigationRailLabelVisibility(
    AppLocalizations l10n,
    NavigationRailLabelVisibility visibility,
  ) =>
      switch (visibility) {
        NavigationRailLabelVisibility.selected =>
          l10n.settingsNavigationRailLabelsSelected,
        NavigationRailLabelVisibility.all =>
          l10n.settingsNavigationRailLabelsAll,
      };

  String _formatConnectionKind(AppLocalizations l10n, ConnectionKind type) =>
      switch (type) {
        ConnectionKind.usb => l10n.settingsConnectionUsb,
        ConnectionKind.wireless => l10n.settingsConnectionWireless,
      };

  List<({
    String title,
    String subtitle,
    IconData icon,
    List<Widget> items,
  })> _buildCompactCategories(AppLocalizations l10n, List<Widget> sections) {
    return [
      (
        title: l10n.settingsSectionGeneral,
        subtitle:
            '${l10n.settingsSectionAppearance}, ${l10n.settingsSectionStorage}',
        icon: Icons.tune,
        items: [sections[0], sections[1], sections[2]],
      ),
      (
        title: l10n.settingsSectionAdb,
        subtitle: 'Режим подключения, mDNS, автобэкап',
        icon: Icons.adb,
        items: [sections[3]],
      ),
      if (Platform.isAndroid && sections.length > 5)
        (
          title: 'Мост для YAAS Companion',
          subtitle: 'Удалённое управление из VR, PIN и шлемы',
          icon: Icons.hub_outlined,
          items: [sections[4]],
        ),
      (
        title: l10n.settingsSectionDownloader,
        subtitle: 'Источники, серверы rclone, очистка',
        icon: Icons.cloud_outlined,
        items: [sections.last],
      ),
    ];
  }

  void _openCompactCategory(int index) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (routeCtx) => ValueListenableBuilder<int>(
          valueListenable: _formRevision,
          builder: (_, __, ___) {
            final routeL10n = AppLocalizations.of(routeCtx);
            final routeSettingsState = Provider.of<SettingsState>(routeCtx);
            final routeSections =
                _buildSettingsSections(routeL10n, routeSettingsState);
            final routeCategories =
                _buildCompactCategories(routeL10n, routeSections);
            if (index < 0 || index >= routeCategories.length) {
              return const SizedBox.shrink();
            }
            final cat = routeCategories[index];
            return PageScaffold(
              title: cat.title,
              standalone: true,
              onBack: () => Navigator.of(routeCtx).pop(),
              titleTrailing: _buildOverflowMenu(routeL10n),
              bottomBar: _buildSaveBar(routeL10n),
              body: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < cat.items.length; i++) ...[
                      if (i > 0)
                        const SizedBox(height: SettingsMetrics.sectionSpacing),
                      cat.items[i],
                    ],
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settingsState = Provider.of<SettingsState>(context);
    final l10n = AppLocalizations.of(context);
    final error = settingsState.error;

    if (error != null) {
      return PageScaffold(
        title: l10n.settingsTitle,
        body: _buildErrorView(l10n, error),
      );
    }

    if (settingsState.isLoading) {
      return PageScaffold(
        title: l10n.settingsTitle,
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    final sections = _buildSettingsSections(l10n, settingsState);
    final isCompact = MediaQuery.sizeOf(context).width < 680;

    if (isCompact) {
      final categories = _buildCompactCategories(l10n, sections);

      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      return PageScaffold(
        title: l10n.settingsTitle,
        titleTrailing: _buildOverflowMenu(l10n),
        bottomBar: _buildSaveBar(l10n),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
          children: [
            Material(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(SettingsMetrics.groupRadius),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < categories.length; i++) ...[
                    if (i > 0) const Divider(height: 1, indent: 56),
                    ListTile(
                      leading: Icon(categories[i].icon, color: colors.primary),
                      title: Text(categories[i].title),
                      subtitle: Text(
                        categories[i].subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _openCompactCategory(i),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 16),
            Material(
              color: colors.surfaceContainerLow,
              borderRadius: BorderRadius.circular(SettingsMetrics.groupRadius),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  ListTile(
                    leading: Icon(Icons.terminal, color: colors.primary),
                    title: Text(l10n.navLogs),
                    subtitle: const Text('Системные события и диагностика'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const LogsScreen(showBackButton: true),
                        ),
                      );
                    },
                  ),
                  const Divider(height: 1, indent: 56),
                  ListTile(
                    leading: Icon(Icons.info_outline, color: colors.primary),
                    title: Text(l10n.navAbout),
                    subtitle: const Text('Версия и информация о сборке'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => const AboutScreen(showBackButton: true),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return PageScaffold(
      title: l10n.settingsTitle,
      maxWidth: _maxContentWidth,
      actions: [_buildOverflowMenu(l10n)],
      bottomBar: _buildSaveBar(l10n),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          PageLayout.horizontalPadding,
          0,
          PageLayout.horizontalPadding,
          24,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxContentWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < sections.length; i++) ...[
                  if (i > 0)
                    const SizedBox(height: SettingsMetrics.sectionSpacing),
                  sections[i],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOverflowMenu(AppLocalizations l10n) {
    return PopupMenuButton<VoidCallback>(
      tooltip: l10n.commonMoreActions,
      position: PopupMenuPosition.under,
      icon: const Icon(Icons.more_vert),
      onSelected: (action) => action(),
      itemBuilder: (context) => [
        PopupMenuItem<VoidCallback>(
          value: _revertChanges,
          enabled: _hasChanges,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.undo),
            title: Text(l10n.settingsRevertChanges),
          ),
        ),
        PopupMenuItem<VoidCallback>(
          value: _resetToDefaults,
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.restart_alt),
            title: Text(l10n.settingsResetToDefaults),
          ),
        ),
      ],
    );
  }

  Widget _buildSaveBar(AppLocalizations l10n) {
    final theme = Theme.of(context);
    return AnimatedSize(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      alignment: Alignment.topCenter,
      child: !_hasChanges
          ? const SizedBox(width: double.infinity)
          : Material(
              color: theme.colorScheme.surfaceContainer,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  child: Center(
                    heightFactor: 1,
                    child: ConstrainedBox(
                      constraints:
                          const BoxConstraints(maxWidth: _maxContentWidth),
                      child: Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 16,
                        runSpacing: 8,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.edit_note,
                                  size: 20, color: theme.colorScheme.primary),
                              const SizedBox(width: 10),
                              Flexible(
                                child: Text(
                                  l10n.settingsUnsavedChanges,
                                  style: theme.textTheme.bodyMedium,
                                ),
                              ),
                            ],
                          ),
                          Wrap(
                            alignment: WrapAlignment.end,
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              TextButton(
                                onPressed: _revertChanges,
                                child: Text(l10n.settingsRevertChanges),
                              ),
                              FilledButton(
                                onPressed: _saveSettings,
                                child: Text(l10n.settingsSaveChanges),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _buildErrorView(AppLocalizations l10n, String error) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 40, color: theme.colorScheme.error),
            const SizedBox(height: 12),
            Text(l10n.settingsErrorLoading, style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(error, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildSettingsSections(
      AppLocalizations l10n, SettingsState settingsState) {
    return <Widget>[
      SettingsSection(
        title: l10n.settingsSectionAppearance,
        icon: Icons.palette_outlined,
        children: [
          _buildThemeSetting(l10n, settingsState),
          SettingSwitchTile(
            icon: Icons.format_color_fill,
            title: l10n.settingsUseSystemColor,
            value: settingsState.settings.useSystemColor,
            onChanged: (v) {
              settingsState.setUseSystemColor(v);
              setState(() {
                _currentFormSettings =
                    _currentFormSettings.copyWith(useSystemColor: v);
                _hasChanges = false;
              });
            },
          ),
          _buildSeedColorSelector(l10n, settingsState),
        ],
      ),
      SettingsSection(
        title: l10n.settingsSectionGeneral,
        icon: Icons.tune,
        children: [
          SettingChoiceTile<String>(
            icon: Icons.translate,
            title: l10n.settingsLanguage,
            value: settingsState.settings.localeCode.isEmpty
                ? 'system'
                : settingsState.settings.localeCode,
            choices: [
              SettingChoice(value: 'system', label: l10n.settingsSystemDefault),
              SettingChoice(value: 'en', label: l10n.languageEnglish),
              SettingChoice(value: 'ru', label: l10n.languageRussian),
            ],
            onChanged: settingsState.setLocaleCode,
          ),
          SettingChoiceTile<NavigationRailLabelVisibility>(
            icon: Icons.label_outline,
            title: l10n.settingsNavigationRailLabels,
            value: _currentFormSettings.navigationRailLabelVisibility,
            choices: NavigationRailLabelVisibility.values
                .map((visibility) => SettingChoice(
                      value: visibility,
                      label: _formatNavigationRailLabelVisibility(
                          l10n, visibility),
                    ))
                .toList(),
            onChanged: (value) {
              setState(() => _currentFormSettings = _currentFormSettings
                  .copyWith(navigationRailLabelVisibility: value));
              _checkForChanges();
            },
          ),
          SettingChoiceTile<String>(
            icon: Icons.launch,
            title: l10n.settingsStartupPage,
            value: _currentFormSettings.startupPageKey,
            choices: _computeStartupPageOptions(settingsState, l10n)
                .map((page) =>
                    SettingChoice(value: page.key, label: page.label(l10n)))
                .toList(),
            onChanged: (value) {
              setState(() => _currentFormSettings =
                  _currentFormSettings.copyWith(startupPageKey: value));
              _checkForChanges();
            },
          ),
          Consumer<SettingsState>(builder: (context, settings, _) {
            final hasFavorites = settings.favoritePackages.isNotEmpty;
            return SettingTile(
              icon: Icons.star_outline,
              title: l10n.settingsFavorites,
              enabled: hasFavorites,
              trailing: TextButton.icon(
                icon: const Icon(Icons.delete_outline, size: 18),
                onPressed: hasFavorites
                    ? () async {
                        final confirmed = await _confirmClearFavorites(l10n);
                        if (!confirmed) return;
                        settings.clearFavorites();
                      }
                    : null,
                label: Text(l10n.commonClear),
              ),
            );
          }),
        ],
      ),
      SettingsSection(
        title: l10n.settingsSectionStorage,
        icon: Icons.folder_outlined,
        children: [
          _buildPathSetting(
            field: SettingTextField.downloadsLocation,
            icon: Icons.download_outlined,
            label: l10n.settingsDownloadsLocation,
            isDirectory: true,
            currentValue: _currentFormSettings.downloadsLocation,
          ),
          _buildPathSetting(
            field: SettingTextField.backupsLocation,
            icon: Icons.inventory_2_outlined,
            label: l10n.settingsBackupsLocation,
            isDirectory: true,
            currentValue: _currentFormSettings.backupsLocation,
          ),
        ],
      ),
      SettingsSection(
        title: l10n.settingsSectionAdb,
        icon: Icons.phonelink_setup_outlined,
        children: [
          if (!Platform.isAndroid)
            _buildPathSetting(
              field: SettingTextField.adbPath,
              icon: Icons.terminal,
              label: l10n.settingsAdbPath,
              isDirectory: false,
              currentValue: _currentFormSettings.adbPath,
            ),
          _buildConnectionKindSetting(l10n),
          SettingSwitchTile(
            icon: Icons.wifi_tethering,
            title: l10n.settingsMdnsAutoConnect,
            description: l10n.settingsMdnsAutoConnectHelp,
            value: _currentFormSettings.mdnsAutoConnect,
            onChanged: (v) {
              setState(() {
                _currentFormSettings =
                    _currentFormSettings.copyWith(mdnsAutoConnect: v);
                _checkForChanges();
              });
            },
          ),
          SettingSwitchTile(
            icon: Icons.autorenew,
            title: l10n.settingsAutoReinstallOnConflict,
            description: l10n.settingsAutoReinstallOnConflictHelp,
            value: _currentFormSettings.autoReinstallOnConflict,
            onChanged: (v) {
              setState(() {
                _currentFormSettings =
                    _currentFormSettings.copyWith(autoReinstallOnConflict: v);
                _checkForChanges();
              });
            },
          ),
          SettingSwitchTile(
            icon: Icons.backup_outlined,
            title: l10n.settingsAutoBackupOnUninstall,
            description: l10n.settingsAutoBackupOnUninstallHelp,
            value: _currentFormSettings.autoBackupOnUninstall,
            onChanged: (v) {
              setState(() {
                _currentFormSettings =
                    _currentFormSettings.copyWith(autoBackupOnUninstall: v);
                _checkForChanges();
              });
            },
          ),
        ],
      ),
      if (Platform.isAndroid) _buildCompanionBridgeSection(context),
      SettingsSection(
        title: l10n.settingsSectionDownloader,
        icon: Icons.cloud_outlined,
        children: [
          if (settingsState.isDownloaderInitializing)
            _buildDownloaderInitTile(l10n, settingsState),
          if (!settingsState.isDownloaderInitializing &&
              settingsState.downloaderError != null)
            _buildDownloaderErrorBanner(l10n, settingsState.downloaderError!),
          _buildDownloaderSourceSummary(l10n, settingsState),
          if (settingsState.isDownloaderAvailable) ...[
            if (settingsState.downloaderSupportsRemoteSelection)
              _buildRcloneRemoteSelector(l10n),
            if (settingsState.downloaderSupportsBandwidthLimit)
              _buildTextSetting(
                field: SettingTextField.bandwidthLimit,
                icon: Icons.speed_outlined,
                label: l10n.settingsBandwidthLimit,
                description: InkWell(
                  onTap: () => _launchURL(
                      'https://rclone.org/docs/#bwlimit-bwtimetable'),
                  child: Text(
                    l10n.settingsBandwidthHelper,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: Theme.of(context).colorScheme.primary,
                          decoration: TextDecoration.underline,
                        ),
                  ),
                ),
              ),
            SettingChoiceTile<DownloadCleanupPolicy>(
              icon: Icons.auto_delete_outlined,
              title: l10n.settingsDownloadsCleanup,
              value: _currentFormSettings.cleanupPolicy,
              choices: DownloadCleanupPolicy.values
                  .map((policy) => SettingChoice(
                        value: policy,
                        label: _formatCleanupPolicy(l10n, policy),
                      ))
                  .toList(),
              onChanged: (value) {
                setState(() => _currentFormSettings =
                    _currentFormSettings.copyWith(cleanupPolicy: value));
                _checkForChanges();
              },
            ),
            if (_currentFormSettings.cleanupPolicy ==
                    DownloadCleanupPolicy.keepOneVersion ||
                _currentFormSettings.cleanupPolicy ==
                    DownloadCleanupPolicy.keepTwoVersions)
              SettingChoiceTile<DownloadCleanupTiming>(
                icon: Icons.schedule,
                title: l10n.settingsCleanupTiming,
                value: _currentFormSettings.cleanupTiming,
                choices: DownloadCleanupTiming.values
                    .map((timing) => SettingChoice(
                          value: timing,
                          label: switch (timing) {
                            DownloadCleanupTiming.afterInstall =>
                              l10n.settingsCleanupAfterInstall,
                            DownloadCleanupTiming.afterDownload =>
                              l10n.settingsCleanupAfterDownload,
                          },
                        ))
                    .toList(),
                onChanged: (value) {
                  setState(() => _currentFormSettings =
                      _currentFormSettings.copyWith(cleanupTiming: value));
                  _checkForChanges();
                },
              ),
            if (settingsState.downloaderSupportsDownloadModeSelection)
              _buildDownloadModeSetting(l10n),
            SettingSwitchTile(
              icon: Icons.description_outlined,
              title: l10n.settingsWriteLegacyReleaseJson,
              description: l10n.settingsWriteLegacyReleaseJsonHelp,
              value: _currentFormSettings.writeLegacyReleaseJson,
              onChanged: (v) {
                setState(() {
                  _currentFormSettings =
                      _currentFormSettings.copyWith(writeLegacyReleaseJson: v);
                  _checkForChanges();
                });
              },
            ),
          ],
        ],
      ),
    ];
  }

  List<StartupPageOption> _computeStartupPageOptions(
      SettingsState settingsState, AppLocalizations l10n) {
    final all = AppPageRegistry.pages
        .map((page) => (key: page.key, label: page.label))
        .toList(growable: false);
    if (settingsState.isDownloaderAvailable) return all;
    return all
        .where((e) => e.key != 'download' && e.key != 'downloads')
        .toList(growable: false);
  }

  Widget _buildThemeSetting(
      AppLocalizations l10n, SettingsState settingsState) {
    return SettingTile(
      icon: Icons.brightness_6_outlined,
      title: l10n.settingsTheme,
      content: Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<ThemePreference>(
          showSelectedIcon: false,
          segments: [
            ButtonSegment(
              value: ThemePreference.auto,
              icon: const Icon(Icons.brightness_auto),
              label: Text(l10n.themeAuto),
            ),
            ButtonSegment(
              value: ThemePreference.light,
              icon: const Icon(Icons.light_mode_outlined),
              label: Text(l10n.themeLight),
            ),
            ButtonSegment(
              value: ThemePreference.dark,
              icon: const Icon(Icons.dark_mode_outlined),
              label: Text(l10n.themeDark),
            ),
          ],
          selected: {_currentFormSettings.themePreference},
          onSelectionChanged: (selection) {
            final value = selection.first;
            settingsState.setThemePreference(value);
            setState(() {
              _currentFormSettings =
                  _currentFormSettings.copyWith(themePreference: value);
              _hasChanges = false;
            });
          },
        ),
      ),
    );
  }

  Widget _buildConnectionKindSetting(AppLocalizations l10n) {
    return SettingTile(
      icon: Icons.cable_outlined,
      title: l10n.settingsPreferredConnection,
      content: Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<ConnectionKind>(
          showSelectedIcon: false,
          segments: ConnectionKind.values
              .map((kind) => ButtonSegment(
                    value: kind,
                    icon: Icon(kind == ConnectionKind.usb
                        ? Icons.usb
                        : Icons.wifi_outlined),
                    label: Text(_formatConnectionKind(l10n, kind)),
                  ))
              .toList(),
          selected: {_currentFormSettings.preferredConnectionType},
          onSelectionChanged: (selection) {
            setState(() => _currentFormSettings = _currentFormSettings.copyWith(
                preferredConnectionType: selection.first));
            _checkForChanges();
          },
        ),
      ),
    );
  }

  Widget _buildDownloaderInitTile(
    AppLocalizations l10n,
    SettingsState settingsState,
  ) {
    return SettingTile(
      icon: Icons.downloading,
      title: l10n.preparingDownloader,
      description: settingsState.isDownloaderInitDownloadActive
          ? Text(l10n.downloadingRcloneFiles)
          : null,
      trailing: const SizedBox(
        width: 20,
        height: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      footer:
          LinearProgressIndicator(value: settingsState.downloaderInitProgress),
    );
  }

  Widget _buildDownloaderErrorBanner(
    AppLocalizations l10n,
    String error,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 14, 8, 8),
        decoration: BoxDecoration(
          color: colors.errorContainer.withValues(alpha: 0.2),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.error.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.error_outline, size: 20, color: colors.error),
                const SizedBox(width: 10),
                Flexible(
                  child: buildCopyableText(
                    context,
                    error,
                    style: TextStyle(color: colors.onSurface),
                  ),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: () =>
                    const RetryDownloaderInitRequest().sendSignalToRust(),
                icon: const Icon(Icons.refresh, size: 18),
                label: Text(l10n.retry),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPathSetting({
    required SettingTextField field,
    required IconData icon,
    required String label,
    required bool isDirectory,
    required String currentValue,
  }) {
    final l10n = AppLocalizations.of(context);
    return _buildTextSetting(
      field: field,
      icon: icon,
      label: label,
      suffixIcon: IconButton(
        icon: const Icon(Icons.folder_open, size: 20),
        tooltip: l10n.settingsBrowse,
        onPressed: () => _pickPath(field, isDirectory, currentValue, label),
      ),
    );
  }

  Widget _buildTextSetting({
    required SettingTextField field,
    required IconData icon,
    required String label,
    Widget? description,
    Widget? suffixIcon,
  }) {
    return SettingTile(
      icon: icon,
      title: label,
      description: description,
      content: Semantics(
        label: label,
        child: TextField(
          controller: _textControllers[field],
          decoration: settingsInputDecoration(context, suffixIcon: suffixIcon),
          onChanged: (value) => _updateSetting(field, value),
        ),
      ),
    );
  }

  Widget _buildDownloadModeSetting(AppLocalizations l10n) {
    return SettingChoiceTile<DownloadMode>(
      icon: Icons.sync_alt,
      title: l10n.settingsDownloadMode,
      description: l10n.settingsDownloadModeHelp,
      value: _currentFormSettings.downloadMode,
      choices: DownloadMode.values
          .map((mode) => SettingChoice(
                value: mode,
                label: _formatDownloadMode(l10n, mode),
              ))
          .toList(),
      onChanged: (value) {
        setState(() => _currentFormSettings =
            _currentFormSettings.copyWith(downloadMode: value));
        _checkForChanges();
      },
    );
  }

  Widget _buildRcloneRemoteSelector(AppLocalizations l10n) {
    final settingsState = _settingsState!;
    final remotes = settingsState.rcloneRemotes;
    final currentRemote = _currentFormSettings.rcloneRemoteName;
    final error = settingsState.remotesError;
    final colors = Theme.of(context).colorScheme;

    return SettingChoiceTile<String>(
      icon: Icons.cloud_queue,
      title: l10n.settingsRcloneRemote,
      value: remotes.contains(currentRemote) ? currentRemote : null,
      placeholder: currentRemote.isEmpty ? null : currentRemote,
      choices: remotes
          .map((remote) => SettingChoice(value: remote, label: remote))
          .toList(),
      onChanged: settingsState.isRemotesLoading || remotes.isEmpty
          ? null
          : (value) => _updateSetting(
                SettingTextField.rcloneRemoteName,
                value,
                updateController: true,
              ),
      trailing: settingsState.isRemotesLoading
          ? const SizedBox(
              width: 36,
              height: 36,
              child: Center(
                child: SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          : IconButton(
              onPressed: settingsState.refreshRcloneRemotes,
              tooltip: l10n.refresh,
              icon: const Icon(Icons.refresh, size: 20),
            ),
      footer: error != null
          ? _statusText(
              icon: Icons.error_outline,
              color: colors.error,
              text: '${l10n.settingsFailedToLoadRemotes}: $error',
              copyable: true,
            )
          : !settingsState.isRemotesLoading && remotes.isEmpty
              ? _statusText(
                  icon: Icons.info_outline,
                  color: colors.onSurfaceVariant,
                  text: l10n.settingsNoRemotesFound,
                )
              : null,
    );
  }

  Widget _buildDownloaderSourceSummary(
    AppLocalizations l10n,
    SettingsState settingsState,
  ) {
    final selectedSource = settingsState.activeDownloaderConfig;
    return SettingTile(
      icon: Icons.cloud_download_outlined,
      title: l10n.settingsDownloaderSource,
      value: selectedSource?.displayName ?? l10n.downloaderSourceNoSelection,
      description:
          selectedSource != null && selectedSource.description.isNotEmpty
              ? SelectableLinkText(text: selectedSource.description)
              : null,
      content: Align(
        alignment: Alignment.centerLeft,
        child: FilledButton.tonalIcon(
          onPressed: _showDownloaderSourcesDialog,
          icon: const Icon(Icons.link, size: 18),
          label: Text(l10n.installDownloaderConfigFromUrl),
        ),
      ),
      footer: settingsState.downloaderSourcesError == null
          ? null
          : _statusText(
              icon: Icons.error_outline,
              color: Theme.of(context).colorScheme.error,
              text: settingsState.downloaderSourcesError!,
              copyable: true,
            ),
    );
  }

  Widget _buildSeedColorSelector(
      AppLocalizations l10n, SettingsState settingsState) {
    final currentKey = _currentFormSettings.seedColorKey;
    final isCustomColor = app_theme.isHexColor(currentKey);
    final shouldUseCustom = _seedColorCustom || isCustomColor;
    final enabled = !settingsState.settings.useSystemColor;

    // Initialize custom color text field if needed
    if (isCustomColor && !_seedColorCustom) {
      final hex = currentKey.substring(app_theme.kCustomColorKey.length);
      _customColorController.text = hex.toUpperCase();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {
          _seedColorCustom = true;
        });
      });
    }

    void applySeedKey(String key) {
      settingsState.setSeedColorKey(key);
      setState(() {
        _currentFormSettings = _currentFormSettings.copyWith(seedColorKey: key);
        _hasChanges = false;
      });
    }

    final swatches = <Widget>[
      for (final key in app_theme.kSeedColorPalette.keys)
        _ColorSwatchButton(
          color: app_theme.seedFromKey(key),
          tooltip: app_theme.seedLabel(l10n, key),
          selected: !shouldUseCustom && currentKey == key,
          enabled: enabled,
          onPressed: () {
            setState(() => _seedColorCustom = false);
            applySeedKey(key);
          },
        ),
      _ColorSwatchButton(
        color: isCustomColor ? app_theme.seedFromKey(currentKey) : null,
        icon: Icons.colorize,
        tooltip: l10n.settingsCustomInput,
        selected: shouldUseCustom,
        enabled: enabled,
        onPressed: () => setState(() => _seedColorCustom = true),
      ),
    ];

    final hexInvalid = _customColorController.text.isNotEmpty &&
        app_theme.parseHexColor(_customColorController.text) == null;

    return SettingTile(
      icon: Icons.color_lens_outlined,
      title: l10n.settingsSeedColor,
      enabled: enabled,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(spacing: 10, runSpacing: 10, children: swatches),
          if (shouldUseCustom) ...[
            const SizedBox(height: 14),
            SizedBox(
              width: 220,
              child: Semantics(
                label: l10n.settingsCustomInput,
                child: TextField(
                  controller: _customColorController,
                  enabled: enabled,
                  decoration: settingsInputDecoration(
                    context,
                    hintText: 'FF5733',
                    prefixText: '#',
                    errorText: hexInvalid ? l10n.settingsInvalidHexColor : null,
                  ),
                  onChanged: (value) {
                    final normalized =
                        value.replaceAll('#', '').trim().toUpperCase();
                    if (app_theme.parseHexColor(normalized) != null) {
                      applySeedKey('${app_theme.kCustomColorKey}$normalized');
                    } else {
                      setState(() {});
                    }
                  },
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              l10n.settingsCustomColorHint,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildCompanionBridgeSection(BuildContext context) {
    final bridge = context.watch<CompanionBridgeServer>();
    final ipsText = bridge.localIps.isEmpty
        ? 'Нет активных IP'
        : bridge.localIps.map((ip) => '$ip:${CompanionBridgeServer.apiPort}').join(', ');

    return SettingsSection(
      title: 'Мост для YAAS Companion',
      icon: Icons.hub_outlined,
      children: [
        SettingSwitchTile(
          icon: Icons.cast_connected,
          title: 'Сервер-мост для Quest Companion',
          description: bridge.isRunning
              ? 'Активен ($ipsText)'
              : (bridge.lastError != null
                  ? 'Ошибка: ${bridge.lastError}'
                  : 'Отключён'),
          value: bridge.autoStartEnabled,
          onChanged: (v) => bridge.setEnabled(v),
        ),
        if (bridge.isRunning) ...[
          SettingTile(
            icon: Icons.pin_outlined,
            title: 'PIN-код сопряжения: ${bridge.pin}',
            description: Text(
              'Введите этот 6-значный код в YAAS Companion на шлеме при первом подключении.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            trailing: FilledButton.tonalIcon(
              onPressed: () {
                bridge.regeneratePin();
              },
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Новый PIN'),
            ),
          ),
          if (bridge.pairedClients.isNotEmpty)
            SettingTile(
              icon: Icons.devices_other_outlined,
              title: 'Подключённые шлемы (${bridge.pairedClients.length})',
              description: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: bridge.pairedClients.map((client) {
                  return Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            client.name,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        TextButton(
                          onPressed: () => bridge.revokeClient(client.id),
                          child: const Text('Отозвать'),
                        ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
        ],
      ],
    );
  }

  Widget _statusText(
      {required IconData icon,
      required Color color,
      required String text,
      bool copyable = false}) {
    final style =
        TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w600);
    return Row(
      children: [
        Icon(icon, color: color, size: 18),
        const SizedBox(width: 6),
        Flexible(
          child: copyable
              ? buildCopyableText(
                  context,
                  text,
                  style: style,
                )
              : Text(text, style: style),
        ),
      ],
    );
  }
}

/// A circular color option used by the accent color picker.
class _ColorSwatchButton extends StatelessWidget {
  const _ColorSwatchButton({
    required this.selected,
    required this.enabled,
    required this.onPressed,
    required this.tooltip,
    this.color,
    this.icon,
  });

  final Color? color;
  final IconData? icon;
  final String tooltip;
  final bool selected;
  final bool enabled;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final swatchColor = color ?? colors.surfaceContainerHighest;
    final contentColor =
        ThemeData.estimateBrightnessForColor(swatchColor) == Brightness.dark
            ? Colors.white
            : Colors.black;

    return Tooltip(
      message: tooltip,
      child: Opacity(
        opacity: enabled ? 1 : 0.4,
        child: Material(
          color: swatchColor,
          shape: CircleBorder(
            side: selected
                ? BorderSide(color: colors.onSurface, width: 2)
                : BorderSide(color: colors.outlineVariant, width: 1),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? onPressed : null,
            child: SizedBox(
              width: 36,
              height: 36,
              child: Center(
                child: selected
                    ? Icon(Icons.check, size: 20, color: contentColor)
                    : icon == null
                        ? null
                        : Icon(icon, size: 18, color: contentColor),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
