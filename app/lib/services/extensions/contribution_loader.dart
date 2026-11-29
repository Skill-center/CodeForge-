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
    this.problems = const <ContributionProblem>[],
  });

  /// Nothing installed, or nothing enabled.
  static const LoadedContributions none = LoadedContributions();

  /// Every contributed theme, in the order the extensions were listed.
  final List<ContributedTheme> themes;

  /// The files that could not be read, if any.
  final List<ContributionProblem> problems;

  bool get isEmpty => themes.isEmpty;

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
    final problems = <ContributionProblem>[];
    for (final extension in installed) {
      if (extension.state != ExtensionState.enabled ||
          extension.root.isEmpty) {
        continue;
      }
      for (final contribution in extension.manifest.contributes.themes) {
        final where = contribution.path;
        final text = _read('${extension.root}/$where');
        if (text == null) {
          problems.add(
            _problem(
              extension.id,
              where,
              'the extension does not carry $where',
            ),
          );
          continue;
        }
        final parsed = ExtensionTheme.parse(
          text,
          where: where,
          dark: contribution.dark,
        );
        final theme = parsed.valueOrNull;
        if (theme == null) {
          problems.add(
            _problem(
              extension.id,
              where,
              parsed.failureOrNull?.message ?? '$where could not be read',
            ),
          );
          continue;
        }
        themes.add(
          ContributedTheme(
            extensionId: extension.id,
            id: contribution.id,
            label: contribution.label,
            theme: theme,
          ),
        );
      }
    }
    return LoadedContributions(
      themes: List<ContributedTheme>.unmodifiable(themes),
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
