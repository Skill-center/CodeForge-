/// Persisted user settings (schema v1). Fields added later decode with
/// their defaults from settings stored before them (Phase 6 W5: the
/// language servers' switches), so no migration is needed.
library;

import 'package:material_ui/material_ui.dart';

/// Which symbol-toolbar preset the workbench shows.
enum ToolbarPreset { standard, compact, none }

/// Longest stored [AppSettings.toolbarKeys]; anything longer is corrupt.
const int maxToolbarKeysLength = 400;

/// Longest stored [AppSettings.themeExtension]: an extension id is at most
/// 64 characters and a theme id is short, so anything longer is corrupt.
const int maxThemeKeyLength = 160;

@immutable
final class AppSettings {
  const AppSettings({
    this.themeMode = ThemeMode.dark,
    this.editorFontSize = 14,
    this.reducedMotion = false,
    this.toolbarPreset = ToolbarPreset.standard,
    this.toolbarKeys = '',
    this.welcomeSeen = false,
    this.showHiddenFiles = false,
    this.saveBeforeRun = true,
    this.pythonServer = true,
    this.typescriptServer = true,
    this.themeExtension = '',
    this.iconExtension = '',
  });

  final ThemeMode themeMode;
  final double editorFontSize;
  final bool reducedMotion;
  final ToolbarPreset toolbarPreset;

  /// The user's own symbol keys, separated by spaces; empty for the
  /// language presets.
  final String toolbarKeys;
  final bool welcomeSeen;
  final bool showHiddenFiles;

  /// Run saves unsaved changes first (Phase 5 W4).
  final bool saveBeforeRun;

  /// Python's language server, Pyright, runs (Phase 6 W5: Settings →
  /// Editor).
  final bool pythonServer;

  /// JavaScript's and TypeScript's language server runs (Phase 6 W5).
  final bool typescriptServer;

  /// The contributed theme the app paints with, as
  /// `<extension id>/<theme id>` (Phase 8 W3); empty for CodeForge's own.
  /// A key naming a theme that is not installed, or whose extension is
  /// switched off, is simply not found: the app paints with its own and
  /// keeps the choice, so removing an extension by mistake and putting it
  /// back does not lose it.
  final String themeExtension;

  /// The contributed file-icon set the explorer dresses files with, as
  /// `<extension id>/<set id>` (Phase 8 W3); empty for CodeForge's own
  /// glyphs. Kept when it names nothing installed, for the same reason
  /// [themeExtension] is.
  final String iconExtension;

  AppSettings copyWith({
    ThemeMode? themeMode,
    double? editorFontSize,
    bool? reducedMotion,
    ToolbarPreset? toolbarPreset,
    String? toolbarKeys,
    bool? welcomeSeen,
    bool? showHiddenFiles,
    bool? saveBeforeRun,
    bool? pythonServer,
    bool? typescriptServer,
    String? themeExtension,
    String? iconExtension,
  }) {
    return AppSettings(
      themeMode: themeMode ?? this.themeMode,
      editorFontSize: editorFontSize ?? this.editorFontSize,
      reducedMotion: reducedMotion ?? this.reducedMotion,
      toolbarPreset: toolbarPreset ?? this.toolbarPreset,
      toolbarKeys: toolbarKeys ?? this.toolbarKeys,
      welcomeSeen: welcomeSeen ?? this.welcomeSeen,
      showHiddenFiles: showHiddenFiles ?? this.showHiddenFiles,
      saveBeforeRun: saveBeforeRun ?? this.saveBeforeRun,
      pythonServer: pythonServer ?? this.pythonServer,
      typescriptServer: typescriptServer ?? this.typescriptServer,
      themeExtension: themeExtension ?? this.themeExtension,
      iconExtension: iconExtension ?? this.iconExtension,
    );
  }

  Map<String, Object?> toJson() => {
    'themeMode': themeMode.name,
    'editorFontSize': editorFontSize,
    'reducedMotion': reducedMotion,
    'toolbarPreset': toolbarPreset.name,
    'toolbarKeys': toolbarKeys,
    'welcomeSeen': welcomeSeen,
    'showHiddenFiles': showHiddenFiles,
    'saveBeforeRun': saveBeforeRun,
    'pythonServer': pythonServer,
    'typescriptServer': typescriptServer,
    'themeExtension': themeExtension,
    'iconExtension': iconExtension,
  };

  /// Tolerant decode: unknown/invalid values fall back to defaults instead
  /// of crashing (corrupt-prefs resilience, gate G5).
  static AppSettings fromJson(Map<String, Object?> json) {
    const defaults = AppSettings();
    final themeName = json['themeMode'];
    final themeMode = ThemeMode.values
        .where((m) => m.name == themeName)
        .firstOrNull;
    final fontSize = json['editorFontSize'];
    final presetName = json['toolbarPreset'];
    final preset = ToolbarPreset.values
        .where((p) => p.name == presetName)
        .firstOrNull;
    final keys = json['toolbarKeys'];
    final chosen = json['themeExtension'];
    final icons = json['iconExtension'];
    return AppSettings(
      themeMode: themeMode ?? defaults.themeMode,
      editorFontSize: fontSize is num
          ? fontSize.toDouble().clamp(10.0, 24.0).toDouble()
          : defaults.editorFontSize,
      reducedMotion: json['reducedMotion'] is bool
          ? json['reducedMotion']! as bool
          : defaults.reducedMotion,
      toolbarPreset: preset ?? defaults.toolbarPreset,
      toolbarKeys: keys is String && keys.length <= maxToolbarKeysLength
          ? keys
          : defaults.toolbarKeys,
      welcomeSeen: json['welcomeSeen'] is bool
          ? json['welcomeSeen']! as bool
          : defaults.welcomeSeen,
      showHiddenFiles: json['showHiddenFiles'] is bool
          ? json['showHiddenFiles']! as bool
          : defaults.showHiddenFiles,
      saveBeforeRun: json['saveBeforeRun'] is bool
          ? json['saveBeforeRun']! as bool
          : defaults.saveBeforeRun,
      pythonServer: json['pythonServer'] is bool
          ? json['pythonServer']! as bool
          : defaults.pythonServer,
      typescriptServer: json['typescriptServer'] is bool
          ? json['typescriptServer']! as bool
          : defaults.typescriptServer,
      themeExtension: chosen is String && chosen.length <= maxThemeKeyLength
          ? chosen
          : defaults.themeExtension,
      iconExtension: icons is String && icons.length <= maxThemeKeyLength
          ? icons
          : defaults.iconExtension,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.themeMode == themeMode &&
      other.editorFontSize == editorFontSize &&
      other.reducedMotion == reducedMotion &&
      other.toolbarPreset == toolbarPreset &&
      other.toolbarKeys == toolbarKeys &&
      other.welcomeSeen == welcomeSeen &&
      other.showHiddenFiles == showHiddenFiles &&
      other.saveBeforeRun == saveBeforeRun &&
      other.pythonServer == pythonServer &&
      other.typescriptServer == typescriptServer &&
      other.themeExtension == themeExtension &&
      other.iconExtension == iconExtension;

  @override
  int get hashCode => Object.hash(
    themeMode,
    editorFontSize,
    reducedMotion,
    toolbarPreset,
    toolbarKeys,
    welcomeSeen,
    showHiddenFiles,
    saveBeforeRun,
    pythonServer,
    typescriptServer,
    themeExtension,
    iconExtension,
  );
}
