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
///  * [fileIconResolverProvider] — the chosen icon set, as the one
///    function the design system asks ([CfFileIconScope]).
///  * [resolvedKeymapProvider] — the keys the enabled keymaps get, and
///    the ones they could not have, to be shown rather than guessed at.
///  * [editorContributionsProvider] — the snippets, the keymap and the
///    languages the editor page is told about.
///
/// Together they are what "without a restart" means: the user picks a
/// theme, the setting changes, this rebuilds, `MaterialApp` repaints, and
/// the editor page — which takes its palette from the same `CfColors` —
/// follows in the same frame.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/editor/languages.dart';
import '../core/extensions/extension_keymap.dart';
import '../core/extensions/extension_state.dart';
import '../core/extensions/extension_tier0.dart';
import '../design_system/components/file_icon.dart';
import '../design_system/theme/extension_palette.dart';
import '../design_system/theme/theme.dart';
import '../design_system/tokens/file_glyphs.dart';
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

/// The icon set the explorer dresses files with, or null for CodeForge's
/// own glyphs.
///
/// A set that names a glyph the app does not have, or a PNG that is no
/// longer there, falls through to the app's own for that one file rather
/// than leaving a hole: `CfFileIconView` draws the glyph when the image
/// cannot be read, and this returns null when the name means nothing.
final fileIconResolverProvider = Provider<CfFileIconResolver?>((ref) {
  final chosen = ref.watch(settingsControllerProvider).iconExtension;
  if (chosen.isEmpty) {
    return null;
  }
  final set = ref.watch(extensionContributionsProvider).iconSetFor(chosen);
  if (set == null) {
    return null;
  }
  return (name) {
    final icon = set.file.forName(name);
    if (icon == null) {
      return null;
    }
    final asset = icon.asset;
    if (asset != null) {
      return CfFileIcon.asset(set.pathOf(asset));
    }
    final glyph = CfFileGlyphs.all[icon.glyph];
    return glyph == null ? null : CfFileIcon.glyph(glyph);
  };
});

/// The keys the enabled keymaps actually get, with what had to be said
/// about them (docs/EXTENSION_API.md §4.1).
final resolvedKeymapProvider = Provider<ResolvedKeymap>((ref) {
  final contributions = ref.watch(extensionContributionsProvider);
  if (contributions.keymaps.isEmpty) {
    return ResolvedKeymap.none;
  }
  return resolveKeymap([
    for (final keymap in contributions.keymaps)
      for (final binding in keymap.file.bindings)
        KeymapEntry(
          source: keymap.key,
          label: keymap.label,
          key: binding.key,
          command: binding.command,
        ),
  ]);
});

/// What the editor page is told about the extensions: the snippets it
/// should complete, the keys it should bind, and the languages it should
/// colour.
///
/// One object, so the page is configured once per change rather than
/// three times, and so a test can read exactly what it would be sent.
@immutable
final class EditorContributions {
  const EditorContributions({
    required this.snippets,
    required this.keymap,
    required this.languages,
  });

  static const EditorContributions none = EditorContributions(
    snippets: <String, List<Snippet>>{},
    keymap: <String, String>{},
    languages: <ContributedLanguage>[],
  );

  /// Language id → the snippets every enabled extension adds to it.
  final Map<String, List<Snippet>> snippets;

  /// Key → command, already resolved: a contested key is not in here.
  final Map<String, String> keymap;

  /// The languages extensions contribute, with their file extensions.
  final List<ContributedLanguage> languages;

  bool get isEmpty => snippets.isEmpty && keymap.isEmpty && languages.isEmpty;

  /// The contributed language a file at [path] is coloured by, or null.
  ///
  /// An extension may not take a file the editor already knows: a `.py`
  /// file stays Python whatever is installed, and a file kept as plain
  /// text for its size stays plain (core/editor/large_files.dart). Only a
  /// file that would otherwise show as plain text is offered around.
  ContributedLanguage? languageFor(
    String path, {
    required String language,
    required bool largeFile,
  }) {
    if (language != plainTextLanguage || largeFile) {
      return null;
    }
    final name = path.split('/').last.toLowerCase();
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) {
      return null;
    }
    final extension = name.substring(dot + 1);
    for (final contributed in languages) {
      if (contributed.extensions.contains(extension)) {
        return contributed;
      }
    }
    return null;
  }

  /// This as the page's `editor.contributions` payload
  /// (editor/src/protocol/types.ts).
  ///
  /// The page is told everything every time, so switching an extension
  /// off is the same message with less in it.
  Map<String, Object?> toPayload() => {
    'snippets': [
      for (final entry in snippets.entries)
        {
          'language': entry.key,
          'items': [
            for (final snippet in entry.value)
              {
                'prefix': snippet.prefix,
                'label': snippet.label,
                'description': ?snippet.description,
                'body': snippet.template,
              },
          ],
        },
    ],
    'keymap': [
      for (final entry in keymap.entries)
        {'key': entry.key, 'command': entry.value},
    ],
    'languages': [
      for (final language in languages)
        {
          'key': language.key,
          'label': language.label,
          'spec': _specPayload(language.spec),
        },
    ],
  };
}

/// A language specification as the page reads it. Only what it needs: the
/// page compiles word lists, and nothing else travels.
Map<String, Object?> _specPayload(LanguageSpec spec) {
  final blockComment = spec.blockComment;
  return {
    'name': spec.name,
    if (spec.caseInsensitive) 'caseInsensitive': true,
    'lineComment': ?spec.lineComment,
    if (blockComment != null) 'blockComment': blockComment,
    if (spec.keywords.isNotEmpty) 'keywords': spec.keywords,
    if (spec.types.isNotEmpty) 'types': spec.types,
    if (spec.constants.isNotEmpty) 'constants': spec.constants,
    if (spec.operators.isNotEmpty) 'operators': spec.operators,
    if (spec.strings.isNotEmpty)
      'strings': [
        for (final rule in spec.strings)
          {
            'start': rule.start,
            'end': rule.end,
            'escape': ?rule.escape,
            if (rule.multiline) 'multiline': true,
          },
      ],
    if (!spec.numbers) 'numbers': false,
    if (!spec.identifiers) 'identifiers': false,
    if (spec.brackets.isNotEmpty) 'brackets': spec.brackets,
    'indent': {
      'unit': spec.indentUnit,
      if (spec.indentIncrease.isNotEmpty) 'increase': spec.indentIncrease,
      if (spec.indentDecrease.isNotEmpty) 'decrease': spec.indentDecrease,
    },
  };
}

final editorContributionsProvider = Provider<EditorContributions>((ref) {
  final contributions = ref.watch(extensionContributionsProvider);
  final keymap = ref.watch(resolvedKeymapProvider);
  if (contributions.snippets.isEmpty &&
      contributions.languages.isEmpty &&
      keymap.bindings.isEmpty) {
    return EditorContributions.none;
  }
  final snippets = <String, List<Snippet>>{};
  for (final contributed in contributions.snippets) {
    snippets
        .putIfAbsent(contributed.language, () => <Snippet>[])
        .addAll(contributed.file.snippets);
  }
  return EditorContributions(
    snippets: Map<String, List<Snippet>>.unmodifiable({
      for (final entry in snippets.entries)
        entry.key: List<Snippet>.unmodifiable(entry.value),
    }),
    keymap: keymap.bindings,
    languages: contributions.languages,
  );
});
