/// The bridge between a contributed theme and the app's colours
/// (Phase 8 W3): CfColors out to a theme file, and back again.
library;

import 'dart:convert';

import 'package:codeforge/core/errors/failure.dart';
import 'package:codeforge/core/extensions/extension_theme.dart';
import 'package:codeforge/design_system/theme/extension_palette.dart';
import 'package:codeforge/design_system/tokens/colors.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

String _file(CfColors colors, {required bool dark, String name = 'Forge'}) {
  return jsonEncode(<String, Object?>{
    'schema': extensionThemeSchema,
    'name': name,
    'dark': dark,
    'colors': extensionThemeColorsOf(colors),
  });
}

ExtensionTheme _parse(String text) {
  final parsed = ExtensionTheme.parse(text, where: 'themes/forge.json');
  final theme = parsed.valueOrNull;
  expect(
    theme,
    isNotNull,
    reason: parsed.failureOrNull?.message ?? 'no failure given',
  );
  return theme!;
}

void main() {
  group("the app's own palette is a theme, and comes back whole", () {
    test('dark survives the round trip, colour for colour', () {
      final theme = _parse(_file(CfColors.dark, dark: true));
      expect(theme.dark, isTrue);
      expect(
        extensionThemeColorsOf(cfColorsOf(theme)),
        extensionThemeColorsOf(CfColors.dark),
      );
    });

    test('light survives the round trip, colour for colour', () {
      final theme = _parse(_file(CfColors.light, dark: false));
      expect(theme.dark, isFalse);
      expect(
        extensionThemeColorsOf(cfColorsOf(theme)),
        extensionThemeColorsOf(CfColors.light),
      );
    });

    test('both pass the gate every contributed theme meets', () {
      for (final dark in [true, false]) {
        final theme = _parse(
          _file(dark ? CfColors.dark : CfColors.light, dark: dark),
        );
        for (final pair in theme.audit()) {
          expect(pair.passes, isTrue, reason: '$pair');
        }
      }
    });

    test('every colour the set holds is written, and only those', () {
      expect(extensionThemeColorsOf(CfColors.dark).keys, extensionThemeColors);
    });

    test('every colour is written the way a theme file writes one', () {
      final written = extensionThemeColorsOf(CfColors.dark);
      expect(written['surfaceBase'], '#0F1115');
      final hex = RegExp(r'^#[0-9A-F]{6}([0-9A-F]{2})?$');
      for (final entry in written.entries) {
        expect(entry.value, matches(hex), reason: entry.key);
      }
    });
  });

  group("a contributed palette is the app's palette", () {
    testWidgets('CfColors.of reads the contributed colours', (tester) async {
      final midnight = CfColors.dark.copyWith(
        surfaceBase: const Color(0xFF101820),
        accentEmber: const Color(0xFF7FB3FF),
      );
      final theme = _parse(_file(midnight, dark: true));
      late CfColors seen;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: [cfColorsOf(theme)]),
          home: Builder(
            builder: (context) {
              seen = CfColors.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(seen.surfaceBase, const Color(0xFF101820));
      expect(seen.accentEmber, const Color(0xFF7FB3FF));
      expect(seen.textPrimary, CfColors.dark.textPrimary);
    });
  });
}
