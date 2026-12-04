import 'dart:io';
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../providers/app_state.dart';
import '../../src/l10n/app_localizations.dart';
import '../../utils/utils.dart';
import '../common/app_update_section.dart';
import '../common/page_scaffold.dart';

class AboutScreen extends StatefulWidget {
  final bool showBackButton;

  const AboutScreen({super.key, this.showBackButton = false});

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  late Future<PackageInfo> _pkgInfo;

  @override
  void initState() {
    super.initState();
    _pkgInfo = PackageInfo.fromPlatform();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final core = context.watch<AppState>().coreVersionInfo;
    final commitHash = core?.gitCommitHash ?? core?.gitCommitHashShort ?? '';
    final dirtySuffix = core?.gitDirty == true ? ' (dirty)' : '';
    final channel = switch (core?.releaseChannel) {
      'stable' => l10n.buildChannelStable,
      'nightly' => l10n.buildChannelNightly,
      _ => l10n.buildChannelDevelopment,
    };
    final ciBuild = core?.runNumber != null && core?.runAttempt != null
        ? l10n.ciBuildIdentity(core!.runNumber!, core.runAttempt!)
        : null;

    return PageScaffold(
      title: l10n.navAbout,
      standalone: widget.showBackButton,
      onBack:
          widget.showBackButton ? () => Navigator.of(context).pop() : null,
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          PageLayout.horizontalPadding,
          0,
          PageLayout.horizontalPadding,
          16,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FutureBuilder<PackageInfo>(
              future: _pkgInfo,
              builder: (context, snapshot) {
                final version = core?.appVersion ??
                    snapshot.data?.version ??
                    l10n.aboutUnknown;
                final build =
                    core?.buildNumber ?? snapshot.data?.buildNumber ?? '';
                return Text(
                    'YAAS $version${build.isNotEmpty ? "+$build" : ''}');
              },
            ),
            const SizedBox(height: 4),
            if (core != null) ...[
              Text(ciBuild == null ? channel : '$channel · $ciBuild'),
              const SizedBox(height: 4),
              Row(
                children: [
                  Text('${l10n.aboutCommit} '),
                  if (commitHash.isNotEmpty)
                    Flexible(
                      child: buildCopyableText(
                        context,
                        '${core.gitCommitHashShort ?? commitHash}$dirtySuffix',
                        copyText: '$commitHash$dirtySuffix',
                        tooltipMessage: l10n.clickToCopyFullSha,
                        style: const TextStyle(fontFamily: 'monospace'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    )
                  else
                    Text(l10n.aboutUnknown,
                        style: const TextStyle(fontFamily: 'monospace')),
                ],
              ),
            ] else
              Text(l10n.aboutBuildInfoLoading),
            if (!Platform.isAndroid && core?.releaseChannel == 'development') ...[
              const SizedBox(height: 16),
              const AppUpdateSection(),
            ],
            if (Platform.isAndroid) ...[
              const SizedBox(height: 16),
              Card(
                elevation: 0,
                color: Theme.of(context).colorScheme.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: Theme.of(context)
                        .colorScheme
                        .outlineVariant
                        .withValues(alpha: 0.5),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.vrpano_outlined,
                            size: 22,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'YAAS Android Edition',
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(fontWeight: FontWeight.bold),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Версия YAAS для смартфонов и планшетов Android для установки приложений на Meta Quest по Wi-Fi (включая точку доступа) и USB OTG.',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                      ),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        icon: const Icon(Icons.open_in_browser, size: 16),
                        label: const Text('Официальный репозиторий YAAS'),
                        onPressed: () async {
                          final uri = Uri.parse(
                              'https://github.com/skrimix/yaas');
                          await launchUrl(uri,
                              mode: LaunchMode.externalApplication);
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ],
            if (core != null) ...[
              const SizedBox(height: 16),
              Text(l10n.aboutCoreDetails,
                  style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 8),
              Text(l10n.aboutBuiltAt(core.builtTimeUtc)),
              const SizedBox(height: 4),
              Text(l10n.aboutBuildProfile(core.profile)),
              const SizedBox(height: 4),
              Text(l10n.aboutCompiler(core.rustcVersion)),
            ],
          ],
        ),
      ),
    );
  }
}
