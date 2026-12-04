import 'dart:io';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../utils/android_service.dart';
import '../../utils/theme_utils.dart' as app_theme;

class QuestBlockedApp extends StatelessWidget {
  const QuestBlockedApp({super.key});

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        final lightScheme = lightDynamic ??
            ColorScheme.fromSeed(
              seedColor: const Color(0xFF6750A4),
              brightness: Brightness.light,
            );
        final darkScheme = darkDynamic ??
            ColorScheme.fromSeed(
              seedColor: const Color(0xFF6750A4),
              brightness: Brightness.dark,
            );

        return MaterialApp(
          title: 'YAAS',
          debugShowCheckedModeBanner: false,
          theme: app_theme.buildAppTheme(lightScheme),
          darkTheme: app_theme.buildAppTheme(darkScheme),
          themeMode: ThemeMode.system,
          home: const QuestBlockedScreen(),
        );
      },
    );
  }
}

class QuestBlockedScreen extends StatelessWidget {
  const QuestBlockedScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      backgroundColor: colors.surface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Card(
                elevation: 0,
                color: colors.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(24),
                  side: BorderSide(
                    color: colors.error.withValues(alpha: 0.35),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 68,
                        height: 68,
                        decoration: BoxDecoration(
                          color: colors.errorContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          Icons.block_rounded,
                          size: 36,
                          color: colors.onErrorContainer,
                        ),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        'Запуск на Meta Quest запрещён',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: colors.onSurface,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Эта версия YAAS предназначена исключительно для смартфонов и планшетов Android. '
                        'Использование автономного загрузчика напрямую на гарнитуре Meta Quest запрещено политикой безопасности.\n\n'
                        'Пожалуйста, удалите это приложение со шлема. Для работы из VR используйте YAAS Companion в связке с ПК или смартфоном.',
                        textAlign: TextAlign.center,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                          height: 1.45,
                        ),
                      ),
                      const SizedBox(height: 24),
                      Wrap(
                        spacing: 12,
                        runSpacing: 12,
                        alignment: WrapAlignment.center,
                        children: [
                          OutlinedButton.icon(
                            onPressed: () => AndroidService.requestUninstallSelf(),
                            icon: const Icon(Icons.delete_outline),
                            label: const Text('Удалить приложение'),
                          ),
                          FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: colors.error,
                              foregroundColor: colors.onError,
                            ),
                            onPressed: () {
                              SystemNavigator.pop();
                              exit(0);
                            },
                            icon: const Icon(Icons.exit_to_app),
                            label: const Text('Выйти'),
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
      ),
    );
  }
}
