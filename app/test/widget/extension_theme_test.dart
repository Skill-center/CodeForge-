/// A contributed theme takes effect, and goes, without a restart
/// (Phase 8 W3, gate G3; docs/EXTENSION_API.md §4.1).
///
/// The app is pumped whole, with one extension installed. The user walks to
/// Settings → Appearance and taps the theme; every surface repaints in the
/// frames that follow, and the editor page — which takes its palette from
/// the same `CfColors` — is reconfigured with it. Nothing restarts, and
/// nothing is reloaded from disk twice.
library;

import 'dart:convert';

import 'package:codeforge/application/settings_controller.dart';
import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:codeforge/core/extensions/extension_state.dart';
import 'package:codeforge/design_system/theme/extension_palette.dart';
import 'package:codeforge/design_system/tokens/colors.dart';
import 'package:codeforge/features/settings/appearance_screen.dart';
import 'package:codeforge/features/workbench/panels/editor_appearance.dart';
import 'package:codeforge/features/workbench/workbench_screen.dart';
import 'package:codeforge/services/shell/shell_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'test_harness.dart';

const String _root =
    '/data/user/0/dev.codeforge.app/files/codeforge/'
    'extensions/acme.midnight';

/// How the settings name this theme: the extension's id, then the theme's.
const String _key = 'acme.midnight/midnight';

final CfColors _midnight = CfColors.dark.copyWith(
  surfaceBase: const Color(0xFF101820),
  surfacePanel: const Color(0xFF16202B),
  accentEmber: const Color(0xFF7FB3FF),
);

String _themeFile(CfColors colors, {required bool dark}) => jsonEncode({
  'schema': 1,
  'name': 'Midnight',
  'dark': dark,
  'colors': extensionThemeColorsOf(colors),
});

InstalledExtension _extension() {
  return const InstalledExtension(
    manifest: ExtensionManifest(
      id: 'acme.midnight',
      version: '1.0.0',
      api: '1',
      displayName: 'Midnight',
      description: 'A quiet blue theme.',
      publisher: 'acme',
      engines: '>=0.1',
      main: null,
      contributes: ExtensionContributions(
        themes: [
          ThemeContribution(
            id: 'midnight',
            label: 'Midnight',
            dark: true,
            path: 'themes/midnight.json',
          ),
        ],
      ),
      permissions: <String>[],
      activationEvents: <String>[],
    ),
    entry: ExtensionEntry(
      id: 'acme.midnight',
      version: '1.0.0',
      state: ExtensionState.enabled,
    ),
    root: _root,
  );
}

TestHarness _harness() => TestHarness(
  shell: const ShellState(lastRoute: '/settings/appearance'),
  extensions: [_extension()],
  extensionFiles: {
    '$_root/themes/midnight.json': _themeFile(_midnight, dark: true),
  },
);

/// The colours the app is painting with right now.
CfColors _painted(WidgetTester tester) {
  final context = tester.element(find.byType(AppearanceScreen));
  return CfColors.of(context);
}

void main() {
  testWidgets('the editor page is repainted with it, by the one path', (
    tester,
  ) async {
    setSurface(tester, 1280, 800);
    final harness = TestHarness(
      extensions: [_extension()],
      extensionFiles: {
        '$_root/themes/midnight.json': _themeFile(_midnight, dark: true),
      },
    );
    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();
    await openDemoWorkspace(tester);

    final page = harness.editorSurface;
    expect(
      (page.configuration!['palette']! as Map<String, Object?>)['background'],
      cssHex(CfColors.dark.surfaceSunken),
    );

    // The user picks the theme in Settings; the page is not told separately.
    await ProviderScope.containerOf(
      tester.element(find.byType(WorkbenchScreen)),
      listen: false,
    ).read(settingsControllerProvider.notifier).setThemeExtension(_key);
    await tester.pumpAndSettle();

    final palette = page.configuration!['palette']! as Map<String, Object?>;
    expect(palette['background'], cssHex(_midnight.surfaceSunken));
    expect(palette['cursor'], cssHex(_midnight.accentEmber));
    expect(palette['dark'], isTrue);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('a contributed theme paints the app the moment it is tapped', (
    tester,
  ) async {
    setSurface(tester, 412, 915);
    final harness = _harness();
    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();

    expect(_painted(tester).surfaceBase, CfColors.dark.surfaceBase);

    final row = find.byKey(const ValueKey('theme_extension_$_key'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();

    final painted = _painted(tester);
    expect(painted.surfaceBase, const Color(0xFF101820));
    expect(painted.accentEmber, const Color(0xFF7FB3FF));
    expect(harness.settingsStore.load().themeExtension, _key);
    expect(
      find.byKey(const ValueKey('theme_extension_active')),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('and goes again, back to the app\'s own', (tester) async {
    setSurface(tester, 412, 915);
    final harness = _harness();
    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();

    final row = find.byKey(const ValueKey('theme_extension_$_key'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(_painted(tester).surfaceBase, const Color(0xFF101820));

    final own = find.byKey(const ValueKey('theme_extension_none'));
    await tester.ensureVisible(own);
    await tester.pumpAndSettle();
    await tester.tap(own);
    await tester.pumpAndSettle();

    expect(_painted(tester).surfaceBase, CfColors.dark.surfaceBase);
    expect(harness.settingsStore.load().themeExtension, '');
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('the app it was chosen in starts with it painted', (
    tester,
  ) async {
    setSurface(tester, 412, 915);
    final harness = _harness();
    await harness.settingsStore.save(
      harness.settingsStore.load().copyWith(themeExtension: _key),
    );
    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();

    // No frame of the default theme first: the files are read where the
    // stores are, before the first build.
    expect(_painted(tester).surfaceBase, const Color(0xFF101820));
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('nothing installed leaves Appearance as it was', (tester) async {
    setSurface(tester, 412, 915);
    await tester.pumpWidget(
      TestHarness(
        shell: const ShellState(lastRoute: '/settings/appearance'),
      ).app(),
    );
    await tester.pumpAndSettle();
    expect(find.text('From an extension'), findsNothing);
    expect(find.byKey(const ValueKey('theme_extension_none')), findsNothing);
    expect(_painted(tester).surfaceBase, CfColors.dark.surfaceBase);
    await tester.pump(const Duration(milliseconds: 500));
  });
}
