/// What the enabled extensions actually contribute, read from the folders
/// the installer put them in (Phase 8 W3; docs/EXTENSION_API.md §4.1).
///
/// The installer already read every Tier 0 file once, before anything was
/// written (`android/…/extensions/Tier0Content.kt`), so a file that fails
/// here is news: the folder changed under us, or this build of the app is
/// stricter than the one that installed it. Either way the answer is the
/// same — that one file contributes nothing, the extension's others still
/// do, and the problem is kept so the user can be told.
///
/// Reading is synchronous on purpose. These are small files in the app's
/// own storage, and the alternative is a frame of the default theme before
/// the user's own arrives: a flash at every cold start, which is exactly
/// what the stores seeded at bootstrap avoid.
library;

import 'dart:io';

import '../../core/errors/failure.dart';
import '../../core/extensions/extension_state.dart';
import '../../core/extensions/extension_theme.dart';
import '../../core/extensions/extension_tier0.dart';
import '../../core/logging/logger.dart';

/// One theme an installed extension offers, read and measured.
final class ContributedTheme {
  const ContributedTheme({
    required this.extensionId,
    required this.id,
    required this.label,
    required this.theme,
  });

  /// The extension that carries it.
  final String extensionId;

  /// The id its manifest gave it, unique within that extension.
  final String id;

  /// What the user sees in the list.
  final String label;

  final ExtensionTheme theme;

  /// How the app names this theme in the settings: unique across every
  /// installed extension, because an extension's id is.
  String get key => '$extensionId/$id';

  bool get dark => theme.dark;
}

/// Snippets one extension contributes to one language.
final class ContributedSnippets {
  const ContributedSnippets({
    required this.extensionId,
    required this.language,
    required this.file,
  });

  final String extensionId;

  /// The language id they complete in — one the app has, or one this same
  /// extension contributes.
  final String language;

  final SnippetFile file;
}

/// A keymap one extension contributes. Every enabled keymap applies at
/// once: a keymap adds no behaviour, so two of them can only disagree
/// about a key, and that disagreement is shown rather than resolved
/// silently ([KeymapConflict]).
final class ContributedKeymap {
  const ContributedKeymap({
    required this.extensionId,
    required this.id,
    required this.label,
    required this.file,
  });

  final String extensionId;
  final String id;
  final String label;
  final KeymapFile file;

  String get key => '$extensionId/$id';
}

/// A file-icon set one extension contributes. Unlike snippets, a set is
/// *chosen*: two sets that both dress `.vue` would otherwise fight, and
/// the winner would depend on the order they were installed.
final class ContributedIconSet {
  const ContributedIconSet({
    required this.extensionId,
    required this.id,
    required this.label,
    required this.root,
    required this.file,
  });

  final String extensionId;
  final String id;
  final String label;

  /// The extension's folder, so an icon that names a PNG can be found.
  final String root;

  final IconSetFile file;

  String get key => '$extensionId/$id';

  /// The absolute path of [asset] inside this extension.
  String pathOf(String asset) => '$root/$asset';
}

/// A language one extension contributes: literal word lists, never a
/// pattern (docs/EXTENSION_API.md §4.1).
final class ContributedLanguage {
  const ContributedLanguage({
    required this.extensionId,
    required this.id,
    required this.label,
    required this.extensions,
    required this.spec,
  });

  final String extensionId;
  final String id;
  final String label;

  /// The file extensions it claims, without their dots.
  final List<String> extensions;

  final LanguageSpec spec;

  /// How the editor page names this language: unique across every
  /// installed extension, because an extension's id is.
  String get key => '$extensionId/$id';
}

/// A file an extension names and this build could not use.
final class ContributionProblem {
  const ContributionProblem({
    required this.extensionId,
    required this.path,
    required this.message,
  });

  final String extensionId;

  /// The path inside the extension's folder.
  final String path;

  /// What is wrong, in the words the reader used — the same sentence the
  /// installer would have refused the package with.
  final String message;

  @override
  String toString() => '$extensionId: $message';
}

/// Everything the enabled extensions contribute right now.
///
/// Not to be confused with `ExtensionContributions` in the manifest: that
/// is what a package *claims*, this is what the app could *read*.
final class LoadedContributions {
  const LoadedContributions({
    this.themes = const <ContributedTheme>[],
    this.snippets = const <ContributedSnippets>[],
    this.keymaps = const <ContributedKeymap>[],
    this.iconSets = const <ContributedIconSet>[],
    this.languages = const <ContributedLanguage>[],
    this.problems = const <ContributionProblem>[],
  });

  /// Nothing installed, or nothing enabled.
  static const LoadedContributions none = LoadedContributions();

  /// Every contributed theme, in the order the extensions were listed.
  final List<ContributedTheme> themes;

  /// Snippets, per extension and language; several extensions may add to
  /// one language and all of them do.
  final List<ContributedSnippets> snippets;

  /// Every enabled keymap; all of them apply.
  final List<ContributedKeymap> keymaps;

  /// Every contributed icon set; the user chooses one.
  final List<ContributedIconSet> iconSets;

  final List<ContributedLanguage> languages;

  /// The files that could not be read, if any.
  final List<ContributionProblem> problems;

  bool get isEmpty =>
      themes.isEmpty &&
      snippets.isEmpty &&
      keymaps.isEmpty &&
      iconSets.isEmpty &&
      languages.isEmpty;

  /// The theme called [key] (`<extension id>/<theme id>`), or null when
  /// nothing installed offers it — an extension the user removed, or one
  /// they switched off.
  ContributedTheme? themeFor(String key) {
    for (final theme in themes) {
      if (theme.key == key) {
        return theme;
      }
    }
    return null;
  }

  /// The icon set called [key], or null when nothing offers it.
  ContributedIconSet? iconSetFor(String key) {
    for (final set in iconSets) {
      if (set.key == key) {
        return set;
      }
    }
    return null;
  }

  /// The snippets for [language], from every extension that adds any.
  List<Snippet> snippetsFor(String language) => [
    for (final contributed in snippets)
      if (contributed.language == language) ...contributed.file.snippets,
  ];

  /// Every binding of every enabled keymap, in order.
  List<KeyBinding> bindings() => [
    for (final keymap in keymaps) ...keymap.file.bindings,
  ];
}

/// Reads one file of an extension; null when it is not there.
typedef ExtensionFileReader = String? Function(String path);

/// Reads the Tier 0 files of the extensions that are switched on.
final class ContributionLoader {
  ContributionLoader({ExtensionFileReader? read}) : _read = read ?? _file;

  final ExtensionFileReader _read;

  static String? _file(String path) {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  /// What [installed] contributes. An extension that is not
  /// [ExtensionState.enabled] contributes nothing, and one whose folder the
  /// app does not know (`root` empty, as in `flutter test`) is skipped.
  LoadedContributions load(Iterable<InstalledExtension> installed) {
    final themes = <ContributedTheme>[];
    final snippets = <ContributedSnippets>[];
    final keymaps = <ContributedKeymap>[];
    final iconSets = <ContributedIconSet>[];
    final languages = <ContributedLanguage>[];
    final problems = <ContributionProblem>[];
    for (final extension in installed) {
      if (extension.state != ExtensionState.enabled || extension.root.isEmpty) {
        continue;
      }
      final id = extension.id;
      final contributes = extension.manifest.contributes;

      // Reads one contributed file, or records why it could not be.
      T? read<T>(String path, Result<T> Function(String text) parse) {
        final text = _read('${extension.root}/$path');
        if (text == null) {
          problems.add(
            _problem(id, path, 'the extension does not carry $path'),
          );
          return null;
        }
        final parsed = parse(text);
        final value = parsed.valueOrNull;
        if (value == null) {
          problems.add(
            _problem(
              id,
              path,
              parsed.failureOrNull?.message ?? '$path could not be read',
            ),
          );
        }
        return value;
      }

      for (final contribution in contributes.themes) {
        final theme = read<ExtensionTheme>(
          contribution.path,
          (text) => ExtensionTheme.parse(
            text,
            where: contribution.path,
            dark: contribution.dark,
          ),
        );
        if (theme != null) {
          themes.add(
            ContributedTheme(
              extensionId: id,
              id: contribution.id,
              label: contribution.label,
              theme: theme,
            ),
          );
        }
      }

      for (final contribution in contributes.snippets) {
        final file = read<SnippetFile>(
          contribution.path,
          (text) => SnippetFile.parse(text, where: contribution.path),
        );
        if (file != null) {
          snippets.add(
            ContributedSnippets(
              extensionId: id,
              language: contribution.language,
              file: file,
            ),
          );
        }
      }

      for (final contribution in contributes.keymaps) {
        final file = read<KeymapFile>(
          contribution.path,
          (text) => KeymapFile.parse(text, where: contribution.path),
        );
        if (file != null) {
          keymaps.add(
            ContributedKeymap(
              extensionId: id,
              id: contribution.id,
              label: contribution.label,
              file: file,
            ),
          );
        }
      }

      for (final contribution in contributes.fileIcons) {
        final file = read<IconSetFile>(
          contribution.path,
          (text) => IconSetFile.parse(text, where: contribution.path),
        );
        if (file != null) {
          iconSets.add(
            ContributedIconSet(
              extensionId: id,
              id: contribution.id,
              label: contribution.label,
              root: extension.root,
              file: file,
            ),
          );
        }
      }

      for (final contribution in contributes.languages) {
        final spec = read<LanguageSpec>(
          contribution.path,
          (text) => LanguageSpec.parse(text, where: contribution.path),
        );
        if (spec != null) {
          languages.add(
            ContributedLanguage(
              extensionId: id,
              id: contribution.id,
              label: contribution.label,
              extensions: contribution.extensions,
              spec: spec,
            ),
          );
        }
      }
    }
    return LoadedContributions(
      themes: List<ContributedTheme>.unmodifiable(themes),
      snippets: List<ContributedSnippets>.unmodifiable(snippets),
      keymaps: List<ContributedKeymap>.unmodifiable(keymaps),
      iconSets: List<ContributedIconSet>.unmodifiable(iconSets),
      languages: List<ContributedLanguage>.unmodifiable(languages),
      problems: List<ContributionProblem>.unmodifiable(problems),
    );
  }

  static ContributionProblem _problem(
    String extensionId,
    String path,
    String message,
  ) {
    appLogger.warn(
      'extensions',
      'contribution_unreadable',
      fields: {'extension': extensionId, 'path': path, 'error': message},
    );
    return ContributionProblem(
      extensionId: extensionId,
      path: path,
      message: message,
    );
  }
}
