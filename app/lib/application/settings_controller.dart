/// Settings controller: synchronous Notifier seeded from the store,
/// write-through persistence on every mutation.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/logging/logger.dart';
import '../core/lsp/lsp_models.dart';
import '../services/settings/settings_model.dart';
import 'providers.dart';

final class SettingsController extends Notifier<AppSettings> {
  @override
  AppSettings build() {
    // Riverpod 3 auto-disposes by default; settings must live for the app's
    // lifetime so debounced/pending writes are never dropped.
    ref.keepAlive();
    return ref.watch(settingsStoreProvider).load();
  }

  Future<void> _persist(AppSettings next) async {
    state = next;
    try {
      await ref.read(settingsStoreProvider).save(next);
    } on Object catch (error) {
      // Persistence failure must not lose the in-memory state or crash.
      appLogger.error(
        'settings',
        'persist_failed',
        fields: {'error': '$error'},
      );
    }
  }

  Future<void> setThemeMode(ThemeMode mode) =>
      _persist(state.copyWith(themeMode: mode));

  /// Paints with a theme an extension contributes (Phase 8 W3), keyed
  /// `<extension id>/<theme id>`; empty goes back to CodeForge's own.
  /// Nothing is validated here: a key that names nothing installed simply
  /// finds nothing, and the app paints with its own.
  Future<void> setThemeExtension(String key) => _persist(
    state.copyWith(themeExtension: key.length <= maxThemeKeyLength ? key : ''),
  );

  /// Dresses the explorer with a contributed icon set (Phase 8 W3), keyed
  /// `<extension id>/<set id>`; empty goes back to CodeForge's own glyphs.
  Future<void> setIconExtension(String key) => _persist(
    state.copyWith(iconExtension: key.length <= maxThemeKeyLength ? key : ''),
  );

  Future<void> setEditorFontSize(double size) => _persist(
    state.copyWith(editorFontSize: size.clamp(10.0, 24.0).toDouble()),
  );

  Future<void> setReducedMotion(bool value) =>
      _persist(state.copyWith(reducedMotion: value));

  Future<void> setToolbarPreset(ToolbarPreset preset) =>
      _persist(state.copyWith(toolbarPreset: preset));

  /// Keeps the user's own symbol keys; blank brings the presets back.
  Future<void> setToolbarKeys(String keys) {
    final trimmed = keys.trim();
    return _persist(
      state.copyWith(
        toolbarKeys: trimmed.length <= maxToolbarKeysLength
            ? trimmed
            : trimmed.substring(0, maxToolbarKeysLength),
      ),
    );
  }

  Future<void> setWelcomeSeen() => _persist(state.copyWith(welcomeSeen: true));

  Future<void> setShowHiddenFiles(bool value) =>
      _persist(state.copyWith(showHiddenFiles: value));

  Future<void> setSaveBeforeRun(bool value) =>
      _persist(state.copyWith(saveBeforeRun: value));

  /// Turns [server]'s language server on or off (Phase 6 W5).
  Future<void> setLanguageServer(LspServerId server, bool on) =>
      _persist(switch (server) {
        LspServerId.pyright => state.copyWith(pythonServer: on),
        LspServerId.typescript => state.copyWith(typescriptServer: on),
      });
}

final settingsControllerProvider =
    NotifierProvider<SettingsController, AppSettings>(SettingsController.new);
