/// A theme an extension contributes, as the app reads it (Phase 8 W3;
/// docs/EXTENSION_API.md §4.1).
///
/// The same rules live in Kotlin
/// (`android/.../dev/codeforge/app/extensions/ExtensionTheme.kt`), and for
/// the same reason the manifest's do: Kotlin decides whether a `.cfext` may
/// be unpacked, and Dart decides what the app will wear. The folder Dart
/// reads from was written by an installer that checked it, but it is still a
/// folder on a device, and an interrupted upgrade or a hand-edited file
/// could have left anything there. `extension_theme_test.dart` holds the two
/// vocabularies equal.
///
/// **The contrast gate is the point.** CodeForge refuses one of its own
/// themes in CI when a text colour falls below 4.5:1 on a surface it can
/// appear on (`test/design_system/contrast_test.dart`, UI_DESIGN_SYSTEM §8).
/// An extension's theme is held to exactly the same thirty-six pairs and the
/// same threshold, and a failing theme is refused with the pair and the
/// ratio named — "textSecondary on surfacePanel is 3.12:1" is something a
/// theme author can fix, and "rejected" is not.
///
/// Two details are deliberately stricter than the app's own test. A surface
/// must be opaque, because a package cannot know what would be behind a
/// see-through one. And a translucent foreground is measured composited over
/// the surface, which is what the eye gets; the app's own tokens are opaque
/// where it matters, so the two agree on them.
library;

import 'dart:convert';
import 'dart:math' as math;

import '../errors/failure.dart';

/// The one theme-file schema this build reads.
const int extensionThemeSchema = 1;

/// WCAG 2.x AA for body text, and the app's own floor.
const double extensionThemeMinContrast = 4.5;

/// The four surfaces a foreground can land on. Each must be opaque.
const List<String> extensionThemeSurfaces = [
  'surfaceBase',
  'surfacePanel',
  'surfaceRaised',
  'surfaceSunken',
];

/// Text and status colours, measured on every surface.
const List<String> extensionThemeForegrounds = [
  'textPrimary',
  'textSecondary',
  'accentEmber',
  'success',
  'warning',
  'danger',
  'info',
];

/// Code colours, measured on the editor's surface, which is the sunken one.
const List<String> extensionThemeSyntax = [
  'syntaxKeyword',
  'syntaxString',
  'syntaxNumber',
  'syntaxFunction',
  'syntaxType',
  'syntaxComment',
  'syntaxOperator',
];

/// Colours a theme must set but the gate does not measure: disabled text,
/// the two borders, and the accent's own wash. WCAG exempts disabled
/// controls and holds non-text contrast to a lower bar, so a theme that dims
/// these is making a choice rather than a mistake.
const List<String> extensionThemeUnmeasured = [
  'textDisabled',
  'borderSubtle',
  'borderStrong',
  'accentEmberSoft',
];

/// Every colour a theme must set: the fields of `CfColors`, in that order,
/// no more and no less. The four groups above partition this list exactly.
const List<String> extensionThemeColors = [
  'surfaceBase',
  'surfacePanel',
  'surfaceRaised',
  'surfaceSunken',
  'borderSubtle',
  'borderStrong',
  'textPrimary',
  'textSecondary',
  'textDisabled',
  'accentEmber',
  'accentEmberSoft',
  'onAccent',
  'success',
  'warning',
  'danger',
  'info',
  'syntaxKeyword',
  'syntaxString',
  'syntaxNumber',
  'syntaxFunction',
  'syntaxType',
  'syntaxComment',
  'syntaxOperator',
];

/// How many pairs [ExtensionTheme.audit] measures: seven foregrounds on four
/// surfaces, seven syntax colours on the sunken one, and the accent's own.
const int extensionThemePairs = 36;

const int _maxName = 60;

const Set<String> _topFields = {'schema', 'name', 'dark', 'colors'};

final RegExp _hex = RegExp(r'^#[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?$');

/// One measured pair, in the order the gate walks them.
final class ThemeContrast {
  const ThemeContrast(this.foreground, this.background, this.ratio);

  final String foreground;
  final String background;
  final double ratio;

  bool get passes => ratio >= extensionThemeMinContrast;

  /// `textSecondary on surfacePanel is 3.12:1`.
  @override
  String toString() =>
      '$foreground on $background is ${ratio.toStringAsFixed(2)}:1';
}

/// A contributed theme: a name, a brightness, and every colour of
/// [extensionThemeColors] as 0xAARRGGBB.
final class ExtensionTheme {
  const ExtensionTheme({
    required this.name,
    required this.dark,
    required this.colors,
  });

  final String name;
  final bool dark;

  /// Every key of [extensionThemeColors], as 0xAARRGGBB.
  final Map<String, int> colors;

  /// The colour at [key].
  int color(String key) => colors[key]!;

  /// Every pair the gate measures, in order.
  List<ThemeContrast> audit() {
    final measured = <ThemeContrast>[];
    for (final foreground in extensionThemeForegrounds) {
      for (final surface in extensionThemeSurfaces) {
        measured.add(_measure(foreground, surface));
      }
    }
    for (final token in extensionThemeSyntax) {
      measured.add(_measure(token, 'surfaceSunken'));
    }
    measured.add(_measure('onAccent', 'accentEmber'));
    return measured;
  }

  ThemeContrast _measure(String foreground, String background) {
    return ThemeContrast(
      foreground,
      background,
      contrastOf(color(foreground), color(background)),
    );
  }

  /// [text] as a theme, or an [ExtensionFailure] naming what is wrong.
  /// [where] is the path inside the extension, so a package with four themes
  /// says which one. Pass the manifest's [dark] to have the file held to
  /// what the manifest promised.
  static Result<ExtensionTheme> parse(
    String text, {
    required String where,
    bool? dark,
  }) {
    try {
      final document = jsonDecode(text);
      if (document is! Map<String, Object?>) {
        throw _refuse('$where is not an object');
      }
      return Ok<ExtensionTheme>(_parse(document, where, dark));
    } on ExtensionFailure catch (failure) {
      return Err<ExtensionTheme>(failure);
    } on FormatException catch (error) {
      return Err<ExtensionTheme>(
        ExtensionFailure(
          '$where is not JSON: ${error.message}',
          problem: ExtensionProblem.malformed,
          cause: error,
        ),
      );
    }
  }

  static ExtensionTheme _parse(
    Map<String, Object?> root,
    String where,
    bool? dark,
  ) {
    for (final key in root.keys) {
      if (!_topFields.contains(key)) {
        throw _refuse('$where has a field this version does not know: $key');
      }
    }
    final schema = root['schema'];
    if (schema is! int) {
      throw _refuse('$where does not say which schema it is');
    }
    if (schema != extensionThemeSchema) {
      throw ExtensionFailure(
        '$where is theme schema $schema; this app reads '
        '$extensionThemeSchema',
        problem: ExtensionProblem.incompatible,
      );
    }
    final name = root['name'];
    if (name is! String) {
      throw _refuse('$where does not name itself');
    }
    if (name.isEmpty || name.length > _maxName || name.runes.any(_isControl)) {
      throw _refuse(
        '$where has a name that is empty, longer than $_maxName characters, '
        'or not plain text',
      );
    }
    final isDark = root['dark'];
    if (isDark is! bool) {
      throw _refuse('$where does not say whether it is dark');
    }
    if (dark != null && isDark != dark) {
      throw _refuse(
        'the manifest calls $where ${_word(dark)} and the file calls itself '
        '${_word(isDark)}',
      );
    }

    final table = root['colors'];
    if (table is! Map<String, Object?>) {
      throw _refuse('$where has no colors object');
    }
    for (final key in table.keys) {
      if (!extensionThemeColors.contains(key)) {
        throw _refuse(
          '$where colors has a field this version does not know: $key',
        );
      }
    }
    final colors = <String, int>{};
    for (final key in extensionThemeColors) {
      final value = table[key];
      if (value is! String) {
        throw _refuse(
          '$where does not set $key, and a theme sets every colour',
        );
      }
      if (!_hex.hasMatch(value)) {
        throw _refuse(
          '$where: $key is "$value", and a colour is #RRGGBB or #RRGGBBAA',
        );
      }
      colors[key] = argbOf(value);
    }
    for (final surface in extensionThemeSurfaces) {
      if (_alpha(colors[surface]!) != 0xFF) {
        throw _refuse(
          '$where: $surface is see-through, and a surface must be solid',
        );
      }
    }

    final theme = ExtensionTheme(name: name, dark: isDark, colors: colors);
    for (final pair in theme.audit()) {
      if (!pair.passes) {
        throw _refuse(
          'the theme "$name" is not readable: $pair, and text must reach '
          '$extensionThemeMinContrast:1 (docs/UI_DESIGN_SYSTEM.md §8)',
        );
      }
    }
    return theme;
  }

  static String _word(bool dark) => dark ? 'dark' : 'light';

  static bool _isControl(int rune) =>
      rune < 0x20 || (rune >= 0x7F && rune <= 0x9F);

  static ExtensionFailure _refuse(String message) =>
      ExtensionFailure(message, problem: ExtensionProblem.malformed);
}

/// The WCAG 2.x contrast ratio of two 0xAARRGGBB colours, [a] over [b].
double contrastOf(int a, int b) {
  final first = luminanceOf(flattenOver(a, b));
  final second = luminanceOf(b);
  final high = math.max(first, second);
  final low = math.min(first, second);
  return (high + 0.05) / (low + 0.05);
}

/// [color] composited over the opaque [background]; an opaque colour is
/// itself.
int flattenOver(int color, int background) {
  final alpha = _alpha(color);
  if (alpha == 0xFF) {
    return color;
  }
  final weight = alpha / 255.0;
  int mix(int shift) {
    final front = (color >> shift) & 0xFF;
    final back = (background >> shift) & 0xFF;
    return (front * weight + back * (1 - weight)).toInt().clamp(0, 255);
  }

  return (0xFF << 24) | (mix(16) << 16) | (mix(8) << 8) | mix(0);
}

/// WCAG relative luminance of an opaque 0xAARRGGBB colour.
double luminanceOf(int argb) {
  double channel(int shift) {
    final value = ((argb >> shift) & 0xFF) / 255.0;
    return value <= 0.04045
        ? value / 12.92
        : math.pow((value + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0);
}

/// `#RRGGBB` or `#RRGGBBAA` (CSS order) as 0xAARRGGBB.
int argbOf(String hex) {
  final digits = hex.substring(1);
  final rgb = int.parse(digits.substring(0, 6), radix: 16);
  final alpha = digits.length == 8
      ? int.parse(digits.substring(6, 8), radix: 16)
      : 0xFF;
  return (alpha << 24) | rgb;
}

int _alpha(int argb) => (argb >> 24) & 0xFF;
