/// What the enabled extensions contribute, and the theme the app paints
/// with (Phase 8 W3; docs/EXTENSION_API.md §4.1).
///
/// Three providers, in a line:
///
///  * [installedExtensionsProvider] — what is installed. Empty without an
///    installer under the app (`flutter test`); W4's panel fills it from
///    the service, and a test sets it directly.
///  * [extensionContributionsProvider] — their Tier 0 files, read from
///    disk. It watches the list, so installing, enabling, disabling or
///    removing an extension re-reads at once.
///  * [appThemeProvider] — the two [ThemeData]s and the mode the root
///    widget uses. A contributed theme replaces the slot of its own
///    brightness and fixes the mode to it: a theme that was written dark
///    is not shown in a light frame.
///
/// Together they are what "without a restart" means: the user picks a
/// theme, the setting changes, this rebuilds, `MaterialApp` repaints, and
/// the editor page — which takes its palette from the same `CfColors` —
/// follows in the same frame.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/extensions/extension_state.dart';
import '../design_system/theme/extension_palette.dart';
import '../design_system/theme/theme.dart';
import '../services/extensions/contribution_loader.dart';
import 'settings_controller.dart';

/// The extensions installed on this device, with their state and their
/// folders. Overridden at bootstrap where there is an installer; empty
/// otherwise, which is the honest answer in a test and on the desktop.
final class InstalledExtensions extends Notifier<List<InstalledExtension>> {
  InstalledExtensions([this._initial = const <InstalledExtension>[]]);

  final List<InstalledExtension> _initial;

  @override
  List<InstalledExtension> build() {
    ref.keepAlive();
    return _initial;
  }

  /// Replaces the list — after an install, a removal, or a switch.
  void replace(Iterable<InstalledExtension> extensions) {
    state = List<InstalledExtension>.unmodifiable(extensions);
  }
}

final installedExtensionsProvider =
    NotifierProvider<InstalledExtensions, List<InstalledExtension>>(
      InstalledExtensions.new,
    );

/// The loader, so a test can read from a folder of its own making.
final contributionLoaderProvider = Provider<ContributionLoader>(
  (ref) => ContributionLoader(),
);

/// The Tier 0 files of the extensions that are switched on.
final extensionContributionsProvider = Provider<LoadedContributions>((ref) {
  final installed = ref.watch(installedExtensionsProvider);
  if (installed.isEmpty) {
    return LoadedContributions.none;
  }
  return ref.watch(contributionLoaderProvider).load(installed);
});

/// The theme the app paints with: the app's own, or a contributed one.
@immutable
final class AppTheme {
  const AppTheme({
    required this.light,
    required this.dark,
    required this.mode,
    this.contributed = '',
  });

  final ThemeData light;
  final ThemeData dark;
  final ThemeMode mode;

  /// The key of the contributed theme in use, or empty for CodeForge's own.
  final String contributed;

  bool get isContributed => contributed.isNotEmpty;
}

/// The app's own two themes, with the user's mode.
AppTheme _own(ThemeMode mode) =>
    AppTheme(light: CfTheme.light(), dark: CfTheme.dark(), mode: mode);

final appThemeProvider = Provider<AppTheme>((ref) {
  final settings = ref.watch(settingsControllerProvider);
  final chosen = settings.themeExtension;
  if (chosen.isEmpty) {
    return _own(settings.themeMode);
  }
  // A key that names nothing installed is not an error: the extension may
  // be switched off, or waiting to be put back. The app paints with its
  // own and keeps the choice.
  final theme = ref.watch(extensionContributionsProvider).themeFor(chosen);
  if (theme == null) {
    return _own(settings.themeMode);
  }
  final colors = cfColorsOf(theme.theme);
  final brightness = theme.dark ? Brightness.dark : Brightness.light;
  final built = CfTheme.from(colors, brightness);
  return AppTheme(
    light: theme.dark ? CfTheme.light() : built,
    dark: theme.dark ? built : CfTheme.dark(),
    mode: theme.dark ? ThemeMode.dark : ThemeMode.light,
    contributed: theme.key,
  );
});
