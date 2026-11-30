/// Goldens of a contributed theme, a contributed icon set and the
/// Extensions screen (Phase 8 W3 gate G3: "goldens for both themes";
/// Phase 8 W4 gate G4).
///
/// Both brightnesses, drawn through the whole path a device uses: a theme
/// file an extension carries, read by `ExtensionTheme.parse`, turned into
/// `CfColors` and handed to `CfTheme.from`. Nothing here builds a palette
/// by hand, so a change to the reader, to the colour roles or to the
/// components shows up as a changed picture.
///
/// The screen is drawn over a device with one extension in every state
/// (test/support/extension_samples.dart), because the states are the
/// screen: what failed, what is not for this version, what is waiting
/// for an answer, and what is simply on.
///
/// Baselines are generated on the CI Linux runner via the [bootstrap]
/// flow and committed, like the other golden suites.
@Tags(['golden'])
library;

import 'dart:convert';

import 'package:codeforge/core/errors/failure.dart';
import 'package:codeforge/core/extensions/extension_theme.dart';
import 'package:codeforge/design_system/components/file_icon.dart';
import 'package:codeforge/design_system/components/file_tree.dart';
import 'package:codeforge/design_system/theme/extension_palette.dart';
import 'package:codeforge/design_system/theme/theme.dart';
import 'package:codeforge/design_system/tokens/colors.dart';
import 'package:codeforge/design_system/tokens/file_glyphs.dart';
import 'package:codeforge/design_system/tokens/geometry.dart';
import 'package:codeforge/features/settings/dev_gallery_screen.dart';
import 'package:codeforge/features/settings/extensions_screen.dart';
import 'package:codeforge/services/settings/settings_model.dart';
import 'package:codeforge/services/shell/shell_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/extension_samples.dart';
import '../support/scripted_extension_service.dart';
import '../widget/test_harness.dart';

/// A dark theme an extension might ship: blues where CodeForge is warm.
final CfColors _midnight = CfColors.dark.copyWith(
  surfaceBase: const Color(0xFF0E1621),
  surfacePanel: const Color(0xFF14202E),
  surfaceSunken: const Color(0xFF0A111A),
  surfaceRaised: const Color(0xFF1B2A3B),
  borderSubtle: const Color(0xFF24374C),
  borderStrong: const Color(0xFF35506E),
  accentEmber: const Color(0xFF7FB3FF),
  accentEmberSoft: const Color(0x337FB3FF),
  syntaxKeyword: const Color(0xFF9FC6FF),
  syntaxString: const Color(0xFF8FD3B6),
  syntaxComment: const Color(0xFF7D8FA3),
);

/// And its light counterpart: paper, with the same blue.
final CfColors _daylight = CfColors.light.copyWith(
  surfaceBase: const Color(0xFFF7F9FC),
  surfacePanel: const Color(0xFFFFFFFF),
  surfaceSunken: const Color(0xFFEDF1F7),
  surfaceRaised: const Color(0xFFFFFFFF),
  borderSubtle: const Color(0xFFD8E0EB),
  borderStrong: const Color(0xFFA9BACE),
  accentEmber: const Color(0xFF1B63D8),
  accentEmberSoft: const Color(0x331B63D8),
  syntaxKeyword: const Color(0xFF1B4FBF),
  syntaxString: const Color(0xFF0F6B4F),
  // 4.77:1 on this theme's sunken surface; #66748A reads 4.18:1, which
  // the reader refuses, as it should.
  syntaxComment: const Color(0xFF5F6B7D),
);

/// The file an extension would carry, as JSON, read back the way the app
/// reads it on a device.
ThemeData _contributed(CfColors colors, {required bool dark}) {
  final file = jsonEncode(<String, Object?>{
    'schema': 1,
    'name': dark ? 'Midnight' : 'Daylight',
    'dark': dark,
    'colors': extensionThemeColorsOf(colors),
  });
  final parsed = ExtensionTheme.parse(
    file,
    where: 'themes/theme.json',
    dark: dark,
  );
  final failure = parsed.failureOrNull;
  expect(failure, isNull, reason: failure?.message);
  return CfTheme.from(
    cfColorsOf(parsed.valueOrNull!),
    dark ? Brightness.dark : Brightness.light,
  );
}

/// Four rows of a tree, dressed by a contributed icon set: two names it
/// claims, two it leaves to CodeForge.
Widget _tree() {
  CfFileIcon? resolve(String name) {
    if (name == 'README.md') return const CfFileIcon.glyph(CfFileGlyphs.rust);
    if (name.endsWith('.js')) {
      return const CfFileIcon.glyph(CfFileGlyphs.typescript);
    }
    return null;
  }

  const names = ['README.md', 'main.js', 'app.py', 'notes.txt'];
  return CfFileIconScope(
    resolve: resolve,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final name in names)
          CfTreeRow(
            node: CfFileNode(name: name, path: name, isFile: true),
            depth: 0,
            expanded: false,
            onTap: () {},
          ),
      ],
    ),
  );
}

/// The page colour painted behind the gallery, and what the picture is of.
const Key _backdrop = ValueKey('gallery_backdrop');

const AppSettings _lightSettings = AppSettings(
  welcomeSeen: true,
  themeMode: ThemeMode.light,
);

/// Settings → Extensions over the sample device, opened the way a user
/// opens it: through the settings row, so the page's own chrome is in
/// the picture.
Future<void> _openExtensions(WidgetTester tester, {required bool dark}) async {
  await tester.pumpWidget(
    TestHarness(
      settings: dark ? null : _lightSettings,
      shell: const ShellState(lastRoute: '/settings'),
      extensions: sampleExtensions,
      extensionService: ScriptedExtensionService(
        installed: sampleExtensions,
        // The picked file has to be one this service can read, or the
        // review dialog never opens and there is nothing to picture.
        packages: const {pickedPath: pickedManifest},
      ),
      extensionFilePicker: () async => const Ok<String?>(pickedPath),
    ).app(),
  );
  await tester.pumpAndSettle();
  final tile = find.byKey(const ValueKey('settings_extensions'));
  await tester.scrollUntilVisible(
    tile,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
  expect(find.byType(ExtensionsScreen), findsOneWidget);
  expect(tester.takeException(), isNull);
}

void main() {
  for (final dark in [true, false]) {
    final name = dark ? 'dark' : 'light';

    testWidgets('a contributed theme paints the gallery, $name', (
      tester,
    ) async {
      setSurface(tester, 412, 2800);
      final theme = _contributed(dark ? _midnight : _daylight, dark: dark);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme,
          home: Scaffold(
            body: SingleChildScrollView(
              // The gallery is taller than the viewport, so the picture is
              // of the body rather than the scaffold; this paints the
              // theme's own page colour behind it, which the scaffold
              // would have.
              child: ColoredBox(
                key: _backdrop,
                color: theme.scaffoldBackgroundColor,
                child: const GalleryBody(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byKey(_backdrop),
        matchesGoldenFile('extensions/theme_gallery_$name.png'),
      );
    });

    testWidgets('a contributed icon set dresses the tree, $name', (
      tester,
    ) async {
      setSurface(tester, 412, 300);
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: _contributed(dark ? _midnight : _daylight, dark: dark),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(CfSpacing.sm),
              child: _tree(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(Scaffold),
        matchesGoldenFile('extensions/icon_set_$name.png'),
      );
    });

    testWidgets('the extensions screen, $name', (tester) async {
      // Tall enough for every row: the states are the point of the
      // picture, and a clipped one would hide the ones at the bottom.
      setSurface(tester, 412, 1800);
      await _openExtensions(tester, dark: dark);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('extensions/screen_$name.png'),
      );
      await tester.pump(const Duration(milliseconds: 500));
    });

    testWidgets('the dialog that asks for a permission, $name', (tester) async {
      setSurface(tester, 412, 915);
      await _openExtensions(tester, dark: dark);
      await tester.tap(find.byKey(const ValueKey('extensions_install')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('extension_grant_dialog')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile('extensions/grant_dialog_$name.png'),
      );
      await tester.pump(const Duration(milliseconds: 500));
    });
  }
}
