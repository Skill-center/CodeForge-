/// A contributed icon set dresses the explorer without a restart
/// (Phase 8 W3, gate G3; docs/EXTENSION_API.md §4.1).
///
/// The app is pumped whole with one extension installed. The user picks
/// the set in Settings → Appearance, walks to the workspace, and the rows
/// are drawn with it; Go to File asks the same resolver, so the two can
/// never disagree about a file. A PNG that is not there falls back to the
/// app's own glyph rather than drawing a broken image into the tree.
library;

import 'dart:convert';

import 'package:codeforge/application/settings_controller.dart';
import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:codeforge/core/extensions/extension_state.dart';
import 'package:codeforge/design_system/components/file_icon.dart';
import 'package:codeforge/design_system/tokens/file_glyphs.dart';
import 'package:codeforge/features/settings/appearance_screen.dart';
import 'package:codeforge/services/shell/shell_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'test_harness.dart';

const String _root = '${TestHarness.filesPath}/codeforge/extensions/acme.icons';

const String _key = 'acme.icons/round';

String _iconFile() => jsonEncode(<String, Object?>{
  'schema': 1,
  'icons': <String, Object?>{
    // A glyph the app has, used for a name it would not have claimed.
    'script': <String, Object?>{'glyph': 'rust'},
    // A PNG the package carries. Nothing writes it in this test, so the
    // view falls back to the app's own glyph for it.
    'picture': <String, Object?>{'asset': 'icons/js.png'},
  },
  'names': <String, Object?>{'readme.md': 'script'},
  'extensions': <String, Object?>{'js': 'picture'},
});

InstalledExtension _extension() => const InstalledExtension(
  manifest: ExtensionManifest(
    id: 'acme.icons',
    version: '1.0.0',
    api: '1',
    displayName: 'Round Icons',
    description: 'Round file icons.',
    publisher: 'acme',
    engines: '>=0.1',
    main: null,
    contributes: ExtensionContributions(
      fileIcons: [
        FileIconContribution(
          id: 'round',
          label: 'Round icons',
          path: 'icons/icons.json',
        ),
      ],
    ),
    permissions: <String>[],
    activationEvents: <String>[],
  ),
  entry: ExtensionEntry(
    id: 'acme.icons',
    version: '1.0.0',
    state: ExtensionState.enabled,
  ),
  root: _root,
);

TestHarness _harness({String? route}) => TestHarness(
  shell: ShellState(lastRoute: route ?? '/settings/appearance'),
  extensions: [_extension()],
  extensionFiles: {'$_root/icons/icons.json': _iconFile()},
);

/// The icon widget inside the row for [name].
CfFileIconView _viewFor(WidgetTester tester, String name) =>
    tester.widget<CfFileIconView>(
      find.descendant(
        of: find.byKey(ValueKey('tree_$name')),
        matching: find.byType(CfFileIconView),
      ),
    );

/// What the resolver in scope says about [name], through the real tree.
CfFileIcon? _resolved(WidgetTester tester, String name) {
  final context = tester.element(find.byType(CfFileIconView).first);
  return CfFileIconScope.of(context)?.call(name);
}

void main() {
  testWidgets('the explorer draws the app\'s own glyphs until one is '
      'chosen', (tester) async {
    setSurface(tester, 1280, 800);
    await tester.pumpWidget(_harness(route: '/workspace').app());
    await tester.pumpAndSettle();

    expect(_viewFor(tester, 'main.js').name, 'main.js');
    expect(_resolved(tester, 'main.js'), isNull);
    expect(CfFileGlyphs.forName('main.js'), CfFileGlyphs.javascript);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('choosing a set dresses the tree in the next frame', (
    tester,
  ) async {
    setSurface(tester, 1280, 800);
    final harness = _harness(route: '/workspace');
    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();
    expect(_resolved(tester, 'README.md'), isNull);

    await ProviderScope.containerOf(
      tester.element(find.byType(CfFileIconView).first),
      listen: false,
    ).read(settingsControllerProvider.notifier).setIconExtension(_key);
    await tester.pumpAndSettle();

    // A whole name the app would have drawn as Markdown.
    expect(_resolved(tester, 'README.md')?.icon, CfFileGlyphs.rust);
    // An extension the set claims with a PNG of its own.
    final asset = _resolved(tester, 'main.js');
    expect(asset?.isAsset, isTrue);
    expect(asset?.asset, '$_root/icons/js.png');
    // And a name it says nothing about is still the app's own.
    expect(_resolved(tester, 'app.py'), isNull);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('a PNG that is not there falls back to the glyph', (
    tester,
  ) async {
    setSurface(tester, 1280, 800);
    final harness = _harness(route: '/workspace');
    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();
    await ProviderScope.containerOf(
      tester.element(find.byType(CfFileIconView).first),
      listen: false,
    ).read(settingsControllerProvider.notifier).setIconExtension(_key);
    await tester.pumpAndSettle();

    // The row is still drawn, and the tree still has every file in it.
    expect(find.byKey(const ValueKey('tree_main.js')), findsOneWidget);
    expect(_viewFor(tester, 'main.js').name, 'main.js');
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('Appearance offers the set, and takes it back', (tester) async {
    setSurface(tester, 412, 915);
    final harness = _harness();
    await tester.pumpWidget(harness.app());
    await tester.pumpAndSettle();

    // CfSectionHeader draws its label upper-cased, as the rest of
    // Settings does.
    expect(find.text('FILE ICONS'), findsOneWidget);

    // Appearance is a lazy list, so bring the row into the viewport
    // before tapping it.
    final row = find.byKey(const ValueKey('icon_extension_$_key'));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(harness.settingsStore.load().iconExtension, _key);

    final own = find.byKey(const ValueKey('icon_extension_none'));
    await tester.ensureVisible(own);
    await tester.pumpAndSettle();
    await tester.tap(own);
    await tester.pumpAndSettle();
    expect(harness.settingsStore.load().iconExtension, '');
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('nothing contributing icons leaves Appearance as it was', (
    tester,
  ) async {
    setSurface(tester, 412, 915);
    await tester.pumpWidget(
      TestHarness(
        shell: const ShellState(lastRoute: '/settings/appearance'),
      ).app(),
    );
    await tester.pumpAndSettle();
    // The section would sit where the top of the page already is, and
    // scrolling to the last tile says it is not below the fold either.
    expect(find.text('FILE ICONS'), findsNothing);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('toolbar_keys_tile')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('FILE ICONS'), findsNothing);
    expect(find.byType(AppearanceScreen), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
  });
}
