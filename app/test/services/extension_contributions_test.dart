/// What the enabled extensions contribute, read from their folders
/// (Phase 8 W3), and the theme the app paints with.
library;

import 'dart:convert';

import 'package:codeforge/application/extension_contributions_controller.dart';
import 'package:codeforge/application/providers.dart';
import 'package:codeforge/application/settings_controller.dart';
import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:codeforge/core/extensions/extension_state.dart';
import 'package:codeforge/design_system/theme/extension_palette.dart';
import 'package:codeforge/design_system/tokens/colors.dart';
import 'package:codeforge/services/extensions/contribution_loader.dart';
import 'package:codeforge/services/settings/settings_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A theme file holding [colors].
String _themeFile(CfColors colors, {required bool dark, String name = 'Mid'}) {
  return jsonEncode(<String, Object?>{
    'schema': 1,
    'name': name,
    'dark': dark,
    'colors': extensionThemeColorsOf(colors),
  });
}

ExtensionManifest _manifest(
  String id, {
  required List<ThemeContribution> themes,
}) {
  return ExtensionManifest(
    id: id,
    version: '1.0.0',
    api: '1',
    displayName: 'Midnight',
    description: 'A theme.',
    publisher: 'tests',
    engines: '>=0.1',
    main: null,
    contributes: ExtensionContributions(themes: themes),
    permissions: const <String>[],
    activationEvents: const <String>[],
  );
}

InstalledExtension _installed(
  ExtensionManifest manifest, {
  ExtensionState state = ExtensionState.enabled,
  String root = '/ext',
}) {
  return InstalledExtension(
    manifest: manifest,
    entry: ExtensionEntry(
      id: manifest.id,
      version: manifest.version,
      state: state,
    ),
    root: root,
  );
}

/// A loader over a map of paths, so no test touches the disk.
ContributionLoader _loaderOver(Map<String, String> files) =>
    ContributionLoader(read: (path) => files[path]);

const ThemeContribution _midnight = ThemeContribution(
  id: 'midnight',
  label: 'Midnight',
  dark: true,
  path: 'themes/midnight.json',
);

void main() {
  late CfColors midnight;

  setUp(() {
    midnight = CfColors.dark.copyWith(
      surfaceBase: const Color(0xFF101820),
      accentEmber: const Color(0xFF7FB3FF),
    );
  });

  group('the loader reads what is switched on', () {
    test('an enabled extension contributes its theme', () {
      final loader = _loaderOver({
        '/ext/themes/midnight.json': _themeFile(midnight, dark: true),
      });
      final loaded = loader.load([
        _installed(_manifest('tests.midnight', themes: [_midnight])),
      ]);
      expect(loaded.problems, isEmpty);
      expect(loaded.themes, hasLength(1));
      final theme = loaded.themes.single;
      expect(theme.key, 'tests.midnight/midnight');
      expect(theme.label, 'Midnight');
      expect(theme.dark, isTrue);
      expect(cfColorsOf(theme.theme).surfaceBase, const Color(0xFF101820));
      expect(loaded.themeFor('tests.midnight/midnight'), isNotNull);
      expect(loaded.themeFor('tests.midnight/nothing'), isNull);
    });

    test('a disabled extension contributes nothing', () {
      final loader = _loaderOver({
        '/ext/themes/midnight.json': _themeFile(midnight, dark: true),
      });
      final loaded = loader.load([
        _installed(
          _manifest('tests.midnight', themes: [_midnight]),
          state: ExtensionState.disabled,
        ),
      ]);
      expect(loaded.themes, isEmpty);
      expect(loaded.problems, isEmpty);
      expect(loaded.isEmpty, isTrue);
    });

    test('an extension with no folder under it is skipped', () {
      final loaded = _loaderOver({}).load([
        _installed(_manifest('tests.midnight', themes: [_midnight]), root: ''),
      ]);
      expect(loaded.themes, isEmpty);
      expect(loaded.problems, isEmpty);
    });

    test('a file the folder no longer carries is a problem, named', () {
      final loaded = _loaderOver({}).load([
        _installed(_manifest('tests.midnight', themes: [_midnight])),
      ]);
      expect(loaded.themes, isEmpty);
      expect(loaded.problems, hasLength(1));
      expect(loaded.problems.single.extensionId, 'tests.midnight');
      expect(loaded.problems.single.path, 'themes/midnight.json');
      expect(
        loaded.problems.single.message,
        contains('does not carry themes/midnight.json'),
      );
    });

    test('a theme this build refuses names the pair, and the rest load', () {
      final dim = midnight.copyWith(textSecondary: const Color(0xFF2A2F38));
      final loader = _loaderOver({
        '/ext/themes/midnight.json': _themeFile(midnight, dark: true),
        '/ext/themes/dim.json': _themeFile(dim, dark: true, name: 'Dim'),
      });
      final loaded = loader.load([
        _installed(
          _manifest(
            'tests.midnight',
            themes: [
              _midnight,
              const ThemeContribution(
                id: 'dim',
                label: 'Dim',
                dark: true,
                path: 'themes/dim.json',
              ),
            ],
          ),
        ),
      ]);
      expect(loaded.themes.map((theme) => theme.id), ['midnight']);
      expect(loaded.problems, hasLength(1));
      expect(loaded.problems.single.message, contains('textSecondary on'));
      expect(loaded.problems.single.message, contains('4.5:1'));
    });

    test('a file that disagrees with the manifest about dark is refused', () {
      final loader = _loaderOver({
        '/ext/themes/midnight.json': _themeFile(midnight, dark: false),
      });
      final loaded = loader.load([
        _installed(_manifest('tests.midnight', themes: [_midnight])),
      ]);
      expect(loaded.themes, isEmpty);
      expect(loaded.problems.single.message, contains('dark'));
    });

    test('two extensions keep their own keys', () {
      final loader = _loaderOver({
        '/one/themes/midnight.json': _themeFile(midnight, dark: true),
        '/two/themes/midnight.json': _themeFile(midnight, dark: true),
      });
      final loaded = loader.load([
        _installed(_manifest('tests.one', themes: [_midnight]), root: '/one'),
        _installed(_manifest('tests.two', themes: [_midnight]), root: '/two'),
      ]);
      expect(loaded.themes.map((theme) => theme.key), [
        'tests.one/midnight',
        'tests.two/midnight',
      ]);
    });
  });

  group('the app paints with the theme the user chose', () {
    late ProviderContainer container;
    late InMemorySettingsStore store;

    ProviderContainer build({
      List<InstalledExtension> installed = const <InstalledExtension>[],
      Map<String, String> files = const <String, String>{},
    }) {
      store = InMemorySettingsStore();
      final made = ProviderContainer.test(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          contributionLoaderProvider.overrideWithValue(_loaderOver(files)),
        ],
      );
      made.read(installedExtensionsProvider.notifier).replace(installed);
      return made;
    }

    test('nothing installed leaves the app with its own colours', () {
      container = build();
      final theme = container.read(appThemeProvider);
      expect(theme.isContributed, isFalse);
      expect(theme.mode, ThemeMode.dark);
      expect(theme.dark.extension<CfColors>(), CfColors.dark);
    });

    test('choosing a contributed theme repaints, with no restart', () async {
      container = build(
        installed: [
          _installed(_manifest('tests.midnight', themes: [_midnight])),
        ],
        files: {'/ext/themes/midnight.json': _themeFile(midnight, dark: true)},
      );
      expect(container.read(appThemeProvider).isContributed, isFalse);

      await container
          .read(settingsControllerProvider.notifier)
          .setThemeExtension('tests.midnight/midnight');

      final theme = container.read(appThemeProvider);
      expect(theme.isContributed, isTrue);
      expect(theme.contributed, 'tests.midnight/midnight');
      expect(theme.mode, ThemeMode.dark);
      final painted = theme.dark.extension<CfColors>()!;
      expect(painted.surfaceBase, const Color(0xFF101820));
      expect(painted.accentEmber, const Color(0xFF7FB3FF));
      // The editor's palette comes from the same object, so the page
      // follows without being told separately.
      expect(theme.dark.scaffoldBackgroundColor, const Color(0xFF101820));
      expect(store.load().themeExtension, 'tests.midnight/midnight');
    });

    test('switching the extension off puts the app back, at once', () async {
      final extension = _manifest('tests.midnight', themes: [_midnight]);
      container = build(
        installed: [_installed(extension)],
        files: {'/ext/themes/midnight.json': _themeFile(midnight, dark: true)},
      );
      await container
          .read(settingsControllerProvider.notifier)
          .setThemeExtension('tests.midnight/midnight');
      expect(container.read(appThemeProvider).isContributed, isTrue);

      container.read(installedExtensionsProvider.notifier).replace([
        _installed(extension, state: ExtensionState.disabled),
      ]);

      final theme = container.read(appThemeProvider);
      expect(theme.isContributed, isFalse);
      expect(theme.dark.extension<CfColors>(), CfColors.dark);
      // The choice is kept: switching the extension on brings it back.
      expect(store.load().themeExtension, 'tests.midnight/midnight');
    });

    test('a light theme fixes the mode to light', () async {
      final day = CfColors.light.copyWith(surfaceBase: const Color(0xFFFFFDF7));
      container = build(
        installed: [
          _installed(
            _manifest(
              'tests.day',
              themes: [
                const ThemeContribution(
                  id: 'day',
                  label: 'Day',
                  dark: false,
                  path: 'themes/day.json',
                ),
              ],
            ),
          ),
        ],
        files: {'/ext/themes/day.json': _themeFile(day, dark: false)},
      );
      await container
          .read(settingsControllerProvider.notifier)
          .setThemeExtension('tests.day/day');
      final theme = container.read(appThemeProvider);
      expect(theme.mode, ThemeMode.light);
      expect(
        theme.light.extension<CfColors>()!.surfaceBase,
        const Color(0xFFFFFDF7),
      );
    });

    test(
      'a key naming nothing installed is kept and simply not found',
      () async {
        container = build();
        await container
            .read(settingsControllerProvider.notifier)
            .setThemeExtension('tests.gone/midnight');
        expect(container.read(appThemeProvider).isContributed, isFalse);
        expect(store.load().themeExtension, 'tests.gone/midnight');
      },
    );
  });
}
