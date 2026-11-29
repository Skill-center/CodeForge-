/// A contributed theme and the contrast gate it has to pass (Phase 8 W3;
/// docs/EXTENSION_API.md §4.1).
///
/// The first group is the one that matters: CodeForge's own dark and light
/// themes, written out as an extension would write them, go through the gate
/// an extension's theme goes through. If the app ever ships a palette it
/// would refuse from a package, this test says so — the standard an
/// extension is held to is the standard the app holds itself to, and there
/// is no second, kinder threshold for our own colours.
///
/// The last group reads the Kotlin source. Kotlin runs this gate at install,
/// while the package is still in staging; Dart runs it again on what it
/// finds on disk. The two must measure the same pairs against the same
/// number, so the lists are compared rather than trusted.
library;

import 'dart:convert';
import 'dart:io';

import 'package:codeforge/core/errors/failure.dart';
import 'package:codeforge/core/extensions/extension_theme.dart';
import 'package:codeforge/design_system/tokens/colors.dart';
import 'package:codeforge/features/workbench/panels/editor_appearance.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Kotlin side of the same gate.
const String _kotlinTheme =
    'android/app/src/main/kotlin/dev/codeforge/app/extensions/'
    'ExtensionTheme.kt';

/// The app's own palette, written as a theme file would write it.
Map<String, Object?> _fromTokens(CfColors colors, {required bool dark}) {
  final table = <String, Object?>{
    'surfaceBase': cssHex(colors.surfaceBase),
    'surfacePanel': cssHex(colors.surfacePanel),
    'surfaceRaised': cssHex(colors.surfaceRaised),
    'surfaceSunken': cssHex(colors.surfaceSunken),
    'borderSubtle': cssHex(colors.borderSubtle),
    'borderStrong': cssHex(colors.borderStrong),
    'textPrimary': cssHex(colors.textPrimary),
    'textSecondary': cssHex(colors.textSecondary),
    'textDisabled': cssHex(colors.textDisabled),
    'accentEmber': cssHex(colors.accentEmber),
    'accentEmberSoft': cssHex(colors.accentEmberSoft),
    'onAccent': cssHex(colors.onAccent),
    'success': cssHex(colors.success),
    'warning': cssHex(colors.warning),
    'danger': cssHex(colors.danger),
    'info': cssHex(colors.info),
    'syntaxKeyword': cssHex(colors.syntaxKeyword),
    'syntaxString': cssHex(colors.syntaxString),
    'syntaxNumber': cssHex(colors.syntaxNumber),
    'syntaxFunction': cssHex(colors.syntaxFunction),
    'syntaxType': cssHex(colors.syntaxType),
    'syntaxComment': cssHex(colors.syntaxComment),
    'syntaxOperator': cssHex(colors.syntaxOperator),
  };
  return <String, Object?>{
    'schema': 1,
    'name': dark ? 'Forge Dark' : 'Forge Light',
    'dark': dark,
    'colors': table,
  };
}

/// The app's dark palette with [changes] applied to its colours.
Map<String, Object?> _with(Map<String, String> changes) {
  final theme = _fromTokens(CfColors.dark, dark: true);
  final colors = Map<String, Object?>.from(theme['colors']! as Map);
  colors.addAll(changes);
  theme['colors'] = colors;
  return theme;
}

ExtensionTheme _parsed(Map<String, Object?> theme) {
  final result = ExtensionTheme.parse(
    jsonEncode(theme),
    where: 'themes/forge.json',
  );
  final failure = result.failureOrNull;
  expect(failure, isNull, reason: failure?.message);
  return result.valueOrNull!;
}

/// The refusal [theme] earns, with its problem checked.
ExtensionFailure _refused(
  Map<String, Object?> theme, {
  ExtensionProblem problem = ExtensionProblem.malformed,
  bool? dark,
}) {
  final result = ExtensionTheme.parse(
    jsonEncode(theme),
    where: 'themes/forge.json',
    dark: dark,
  );
  final failure = result.failureOrNull;
  expect(failure, isA<ExtensionFailure>(), reason: 'this should be refused');
  final refusal = failure! as ExtensionFailure;
  expect(refusal.problem, problem);
  return refusal;
}

/// The quoted strings of the first group of [pattern] in [kotlin], in order.
List<String> _quoted(String kotlin, String pattern) {
  final match = RegExp(pattern, dotAll: true).firstMatch(kotlin);
  expect(match, isNotNull, reason: 'the Kotlin side no longer has $pattern');
  return [
    for (final entry in RegExp('"([^"]+)"').allMatches(match!.group(1)!))
      entry.group(1)!,
  ];
}

void main() {
  group('the app holds itself to the gate', () {
    test('Forge Dark passes every pair an extension must pass', () {
      final theme = _parsed(_fromTokens(CfColors.dark, dark: true));
      expect(theme.name, 'Forge Dark');
      expect(theme.dark, isTrue);
      expect(theme.colors.length, extensionThemeColors.length);
      final audit = theme.audit();
      expect(audit, hasLength(extensionThemePairs));
      for (final pair in audit) {
        expect(pair.passes, isTrue, reason: '$pair');
      }
    });

    test('Forge Light passes every pair an extension must pass', () {
      final theme = _parsed(_fromTokens(CfColors.light, dark: false));
      expect(theme.dark, isFalse);
      for (final pair in theme.audit()) {
        expect(pair.passes, isTrue, reason: '$pair');
      }
    });

    test('the groups partition the colours a theme must set', () {
      expect(
        <String>{
          ...extensionThemeSurfaces,
          ...extensionThemeForegrounds,
          ...extensionThemeSyntax,
          ...extensionThemeUnmeasured,
          'onAccent',
        },
        extensionThemeColors.toSet(),
      );
      expect(
        extensionThemeColors.length,
        extensionThemeSurfaces.length +
            extensionThemeForegrounds.length +
            extensionThemeSyntax.length +
            extensionThemeUnmeasured.length +
            1,
      );
    });

    test('the colours are the fields of CfColors, in that order', () {
      final source = File(
        'lib/design_system/tokens/colors.dart',
      ).readAsStringSync();
      final constructor = RegExp(
        r'const CfColors\(\{(.*?)\n  \}\);',
        dotAll: true,
      ).firstMatch(source);
      expect(constructor, isNotNull);
      final fields = [
        for (final field
            in RegExp(r'required this\.(\w+)').allMatches(
              constructor!.group(1)!,
            ))
          field.group(1)!,
      ];
      expect(fields, extensionThemeColors);
    });
  });

  group('the gate refuses what cannot be read', () {
    test('a text colour below 4.5:1 is refused with the pair named', () {
      final failure = _refused(_with({'textSecondary': '#3A3F4A'}));
      expect(failure.message, contains('textSecondary on surfaceBase is'));
      expect(failure.message, matches(RegExp(r'is \d+\.\d\d:1')));
      expect(failure.message, contains('4.5:1'));
      expect(failure.message, contains('Forge Dark'));
    });

    test('a syntax colour is measured on the editor surface', () {
      final failure = _refused(_with({'syntaxComment': '#15181E'}));
      expect(failure.message, contains('syntaxComment on surfaceSunken'));
    });

    test('the accent has to carry its own text', () {
      final failure = _refused(_with({'onAccent': '#FF9A6B'}));
      expect(failure.message, contains('onAccent on accentEmber'));
    });

    test('a see-through foreground is measured over the surface', () {
      // White at 12% over near-black reads as dark grey, and the eye is
      // right: ignoring the alpha would score this 19:1.
      expect(contrastOf(0xFFFFFFFF, 0xFF0B0D10), greaterThan(18));
      final failure = _refused(_with({'syntaxComment': '#FFFFFF20'}));
      expect(failure.message, contains('syntaxComment on surfaceSunken'));
    });

    test('a see-through surface is refused outright', () {
      final failure = _refused(_with({'surfacePanel': '#16192080'}));
      expect(failure.message, contains('surfacePanel is see-through'));
    });
  });

  group('the file itself has to be right', () {
    test('a missing colour is named', () {
      final theme = _fromTokens(CfColors.dark, dark: true);
      final colors = Map<String, Object?>.from(theme['colors']! as Map)
        ..remove('syntaxType');
      theme['colors'] = colors;
      expect(_refused(theme).message, contains('does not set syntaxType'));
    });

    test('a colour this version does not know is a refusal', () {
      final theme = _fromTokens(CfColors.dark, dark: true);
      final colors = Map<String, Object?>.from(theme['colors']! as Map);
      colors['surfaceGlass'] = '#112233';
      theme['colors'] = colors;
      expect(_refused(theme).message, contains('surfaceGlass'));
    });

    test('a field this version does not know is a refusal', () {
      final theme = _fromTokens(CfColors.dark, dark: true);
      theme['author'] = 'someone';
      expect(_refused(theme).message, contains('author'));
    });

    test('a colour that is not a hex triple is refused', () {
      final failure = _refused(_with({'info': 'cornflowerblue'}));
      expect(failure.message, contains('#RRGGBB'));
    });

    test('a later schema is incompatible, not malformed', () {
      final theme = _fromTokens(CfColors.dark, dark: true);
      theme['schema'] = 2;
      final failure = _refused(theme, problem: ExtensionProblem.incompatible);
      expect(failure.message, contains('this app reads 1'));
    });

    test('a theme that disagrees with its manifest is refused', () {
      final theme = _fromTokens(CfColors.dark, dark: true);
      final failure = _refused(theme, dark: false);
      expect(failure.message, contains('light'));
      expect(failure.message, contains('dark'));
    });

    test('a nameless theme is refused', () {
      final theme = _fromTokens(CfColors.dark, dark: true)..remove('name');
      expect(_refused(theme).message, contains('does not name itself'));
    });

    test('a name that is too long is refused', () {
      final theme = _fromTokens(CfColors.dark, dark: true);
      theme['name'] = 'a' * 61;
      expect(_refused(theme).message, contains('60'));
    });

    test('text that is not JSON is refused', () {
      final result = ExtensionTheme.parse('{nope', where: 'themes/x.json');
      final failure = result.failureOrNull! as ExtensionFailure;
      expect(failure.problem, ExtensionProblem.malformed);
      expect(failure.message, contains('is not JSON'));
    });
  });

  group('the arithmetic is WCAG 2.x', () {
    test('black on white is 21:1, and the ratio is symmetric', () {
      expect(contrastOf(0xFF000000, 0xFFFFFFFF), closeTo(21, 0.01));
      expect(contrastOf(0xFFFFFFFF, 0xFF000000), closeTo(21, 0.01));
    });

    test('a colour on itself is 1:1', () {
      expect(contrastOf(0xFF336699, 0xFF336699), closeTo(1, 0.0001));
    });

    test('luminance is the WCAG one', () {
      expect(luminanceOf(0xFFFFFFFF), closeTo(1, 0.0001));
      expect(luminanceOf(0xFF000000), closeTo(0, 0.0001));
      expect(luminanceOf(0xFF808080), closeTo(0.2158, 0.001));
    });

    test('both hex lengths read, with alpha last as CSS writes it', () {
      expect(argbOf('#FF7A45'), 0xFFFF7A45);
      expect(argbOf('#FF7A4524'), 0x24FF7A45);
    });

    test('an opaque colour is its own composite', () {
      expect(flattenOver(0xFF123456, 0xFFFFFFFF), 0xFF123456);
      expect(flattenOver(0x00123456, 0xFF204060), 0xFF204060);
    });
  });

  group('the two sides measure the same thing', () {
    late String kotlin;

    setUpAll(() {
      // `flutter test` runs with the package root (app/) as the working
      // directory.
      kotlin = File(_kotlinTheme).readAsStringSync();
    });

    test('the colours a theme must set are the same list, in order', () {
      expect(
        _quoted(kotlin, r'val COLORS = listOf\((.*?)\)'),
        extensionThemeColors,
      );
    });

    test('the measured groups are the same lists', () {
      expect(
        _quoted(kotlin, r'val SURFACES = listOf\((.*?)\)'),
        extensionThemeSurfaces,
      );
      expect(
        _quoted(kotlin, r'val FOREGROUNDS = listOf\((.*?)\)'),
        extensionThemeForegrounds,
      );
      expect(
        _quoted(kotlin, r'val SYNTAX = listOf\((.*?)\)'),
        extensionThemeSyntax,
      );
      expect(
        _quoted(kotlin, r'val UNMEASURED = listOf\((.*?)\)'),
        extensionThemeUnmeasured,
      );
    });

    test('the threshold, the schema and the pair count agree', () {
      expect(
        kotlin,
        contains('const val MIN_CONTRAST = $extensionThemeMinContrast'),
      );
      expect(kotlin, contains('const val SCHEMA = ${extensionThemeSchema}L'));
      expect(kotlin, contains('const val PAIRS = $extensionThemePairs'));
    });
  });
}
