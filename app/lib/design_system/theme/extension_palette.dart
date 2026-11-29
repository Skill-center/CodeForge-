/// A contributed theme as the app's own colours (Phase 8 W3;
/// docs/EXTENSION_API.md §4.1).
///
/// This is the whole bridge between an extension and the way the app looks:
/// [ExtensionTheme] is pure data, read and measured in `core/` where no
/// widget can reach it, and here it becomes a [CfColors] — the one object
/// every surface, every piece of text and the editor page itself take their
/// colours from. There is no second path: a contributed theme reaches the
/// editor because the editor reads `CfColors.of(context)` like everything
/// else (`features/workbench/panels/editor_appearance.dart`).
library;

import 'package:material_ui/material_ui.dart';

import '../../core/extensions/extension_theme.dart';
import '../tokens/colors.dart';

/// [theme]'s twenty-three colours as the app's colour set.
///
/// Every key is present — the reader refuses a theme that is missing one or
/// carries one too many — so this never guesses and never falls back.
CfColors cfColorsOf(ExtensionTheme theme) {
  Color at(String key) => Color(theme.color(key));
  return CfColors(
    surfaceBase: at('surfaceBase'),
    surfacePanel: at('surfacePanel'),
    surfaceRaised: at('surfaceRaised'),
    surfaceSunken: at('surfaceSunken'),
    borderSubtle: at('borderSubtle'),
    borderStrong: at('borderStrong'),
    textPrimary: at('textPrimary'),
    textSecondary: at('textSecondary'),
    textDisabled: at('textDisabled'),
    accentEmber: at('accentEmber'),
    accentEmberSoft: at('accentEmberSoft'),
    onAccent: at('onAccent'),
    success: at('success'),
    warning: at('warning'),
    danger: at('danger'),
    info: at('info'),
    syntaxKeyword: at('syntaxKeyword'),
    syntaxString: at('syntaxString'),
    syntaxNumber: at('syntaxNumber'),
    syntaxFunction: at('syntaxFunction'),
    syntaxType: at('syntaxType'),
    syntaxComment: at('syntaxComment'),
    syntaxOperator: at('syntaxOperator'),
  );
}

/// [colors] as the `colors` object of a theme file: every key of
/// [extensionThemeColors] as `#RRGGBB`, or `#RRGGBBAA` when translucent.
///
/// The app's own palette is therefore a theme an extension could ship, and
/// the tests hold it to the same gate a stranger's theme meets.
Map<String, String> extensionThemeColorsOf(CfColors colors) {
  final byName = <String, Color>{
    'surfaceBase': colors.surfaceBase,
    'surfacePanel': colors.surfacePanel,
    'surfaceRaised': colors.surfaceRaised,
    'surfaceSunken': colors.surfaceSunken,
    'borderSubtle': colors.borderSubtle,
    'borderStrong': colors.borderStrong,
    'textPrimary': colors.textPrimary,
    'textSecondary': colors.textSecondary,
    'textDisabled': colors.textDisabled,
    'accentEmber': colors.accentEmber,
    'accentEmberSoft': colors.accentEmberSoft,
    'onAccent': colors.onAccent,
    'success': colors.success,
    'warning': colors.warning,
    'danger': colors.danger,
    'info': colors.info,
    'syntaxKeyword': colors.syntaxKeyword,
    'syntaxString': colors.syntaxString,
    'syntaxNumber': colors.syntaxNumber,
    'syntaxFunction': colors.syntaxFunction,
    'syntaxType': colors.syntaxType,
    'syntaxComment': colors.syntaxComment,
    'syntaxOperator': colors.syntaxOperator,
  };
  final written = <String, String>{};
  for (final name in extensionThemeColors) {
    written[name] = _hex(byName[name]!);
  }
  return written;
}

/// `#RRGGBB`, or `#RRGGBBAA` when translucent — alpha last, as CSS writes
/// it and as a theme file writes it.
String _hex(Color color) {
  final argb = color.toARGB32();
  String byte(int shift) =>
      ((argb >> shift) & 0xFF).toRadixString(16).padLeft(2, '0').toUpperCase();
  final rgb = '#${byte(16)}${byte(8)}${byte(0)}';
  return byte(24) == 'FF' ? rgb : '$rgb${byte(24)}';
}
