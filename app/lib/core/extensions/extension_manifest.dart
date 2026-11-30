/// An extension's manifest, as the app reads it (Phase 8 W2;
/// docs/EXTENSION_API.md §3).
///
/// The same rules live in Kotlin
/// (`android/.../dev/codeforge/app/extensions/ExtensionManifest.kt`),
/// because the two sides need them at different moments: Kotlin decides
/// whether a `.cfext` may be unpacked at all, and Dart decides what an
/// installed extension may contribute to the app it is now part of. Neither
/// trusts the other's answer — the installer validates what arrives from a
/// file picker, and the app validates what it finds on disk, which an
/// interrupted upgrade or a hand-edited folder could have left in any state.
/// `extension_manifest_test.dart` holds the two vocabularies equal.
///
/// Two rules are worth saying out loud, because they are what keep a
/// forward-compatible package from half-installing:
///
///   * **An unknown field is a refusal.** A manifest written for a later API
///     is refused whole, with the field named. The alternative — ignore what
///     we do not know — installs exactly the half of an extension that does
///     not work.
///   * **The permissions are a closed set.** [ExtensionManifest.permissions]
///     may hold only the three of v1. `terminal.spawn` and `network` are not
///     in the vocabulary, so a package asking for either is refused here
///     rather than quietly stripped and run anyway.
library;

import 'dart:convert';

import '../errors/failure.dart';
import '../version.dart';

/// The one API version this build speaks.
const String extensionApiVersion = '1';

/// What an extension may ask for in v1 (EXTENSION_API §5, §9). Nothing else
/// exists: there is no `terminal.spawn` and no `network`.
const Set<String> extensionPermissions = {
  'workspace.read',
  'workspace.write',
  'editor.write',
};

/// The manifest's name inside a `.cfext` package.
const String extensionManifestName = 'extension.json';

/// A package's file suffix (ExtensionInstaller.SUFFIX). The picker checks
/// it before anything is copied: a file named otherwise is not one of
/// these, whatever its provider says its type is.
const String extensionPackageSuffix = '.cfext';

/// What the picker offers. A `.cfext` has no registered type on Android,
/// so filtering by one would hide the very file the user came for; the
/// suffix above is the filter, and it is checked on the way back.
const String extensionPackageMimeType = '*/*';

/// The most a package file may be (ExtensionPackage.MAX_PACKAGE_BYTES):
/// a bigger one is refused before it is copied anywhere.
const int maxExtensionPackageBytes = 16 * 1024 * 1024;

const int _maxDisplayName = 60;
const int _maxDescription = 200;
const int _maxList = 64;

final RegExp _id = RegExp(r'^[a-z][a-z0-9]*(\.[a-z0-9][a-z0-9-]*)+$');
final RegExp _version = RegExp(
  r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-[0-9A-Za-z.-]+)?$',
);
final RegExp _publisher = RegExp(r'^[a-z][a-z0-9-]*$');
final RegExp _name = RegExp(r'^[a-z][a-z0-9+#.-]*$');
final RegExp _command = RegExp(r'^[a-z][A-Za-z0-9]*(\.[A-Za-z0-9]+)+$');
final RegExp _engines = RegExp(
  r'^>=(0|[1-9]\d*)\.(0|[1-9]\d*)(\.(0|[1-9]\d*))?$',
);
final RegExp _fileExtension = RegExp(r'^\.[A-Za-z0-9][A-Za-z0-9.+-]*$');

const Set<String> _topFields = {
  'id',
  'version',
  'api',
  'displayName',
  'description',
  'publisher',
  'engines',
  'main',
  'contributes',
  'permissions',
  'activationEvents',
};

const Set<String> _contributionFields = {
  'themes',
  'snippets',
  'commands',
  'languages',
  'fileIcons',
  'keymaps',
  'views',
};

/// A command an extension contributes: it joins the app's own registry, so
/// it appears in the palette and nowhere else special.
final class CommandContribution {
  const CommandContribution({
    required this.id,
    required this.title,
    this.category,
  });

  final String id;
  final String title;
  final String? category;
}

/// Snippets for one language, in a file the package carries.
final class SnippetContribution {
  const SnippetContribution({required this.language, required this.path});

  final String language;
  final String path;
}

/// A theme: a full colour set in a file the package carries.
final class ThemeContribution {
  const ThemeContribution({
    required this.id,
    required this.label,
    required this.dark,
    required this.path,
  });

  final String id;
  final String label;

  /// Whether it is a dark theme; the app offers it in that slot.
  final bool dark;
  final String path;
}

/// A language definition: tokens, comments and brackets, with the file
/// extensions it claims.
final class LanguageContribution {
  const LanguageContribution({
    required this.id,
    required this.label,
    required this.path,
    required this.extensions,
  });

  final String id;
  final String label;
  final String path;
  final List<String> extensions;
}

/// A file-icon set: names and extensions mapped onto glyphs or assets.
final class FileIconContribution {
  const FileIconContribution({
    required this.id,
    required this.label,
    required this.path,
  });

  final String id;
  final String label;
  final String path;
}

/// A keymap preset: other keys for commands the app already has.
final class KeymapContribution {
  const KeymapContribution({
    required this.id,
    required this.label,
    required this.path,
  });

  final String id;
  final String label;
  final String path;
}

/// A view an extension draws, in the panel it names (Tier 1).
final class ViewContribution {
  const ViewContribution({
    required this.id,
    required this.title,
    required this.panel,
  });

  final String id;
  final String title;
  final String panel;
}

/// Everything an extension contributes. Empty lists are the normal case.
final class ExtensionContributions {
  const ExtensionContributions({
    this.themes = const <ThemeContribution>[],
    this.snippets = const <SnippetContribution>[],
    this.commands = const <CommandContribution>[],
    this.languages = const <LanguageContribution>[],
    this.fileIcons = const <FileIconContribution>[],
    this.keymaps = const <KeymapContribution>[],
    this.views = const <ViewContribution>[],
  });

  final List<ThemeContribution> themes;
  final List<SnippetContribution> snippets;
  final List<CommandContribution> commands;
  final List<LanguageContribution> languages;
  final List<FileIconContribution> fileIcons;
  final List<KeymapContribution> keymaps;
  final List<ViewContribution> views;

  bool get isEmpty =>
      themes.isEmpty &&
      snippets.isEmpty &&
      commands.isEmpty &&
      languages.isEmpty &&
      fileIcons.isEmpty &&
      keymaps.isEmpty &&
      views.isEmpty;

  /// True when something here needs code to run, and so a host process and
  /// a `main` (ADR-0017).
  bool get needsHost => commands.isNotEmpty || views.isNotEmpty;

  /// Every path the package must carry for these contributions.
  List<String> paths() => <String>[
    for (final theme in themes) theme.path,
    for (final snippet in snippets) snippet.path,
    for (final language in languages) language.path,
    for (final icons in fileIcons) icons.path,
    for (final keymap in keymaps) keymap.path,
  ];
}

/// An extension's `extension.json`, parsed and checked.
final class ExtensionManifest {
  const ExtensionManifest({
    required this.id,
    required this.version,
    required this.api,
    required this.displayName,
    required this.description,
    required this.publisher,
    required this.engines,
    required this.main,
    required this.contributes,
    required this.permissions,
    required this.activationEvents,
  });

  final String id;
  final String version;
  final String api;
  final String displayName;
  final String description;
  final String publisher;

  /// `engines.codeforge`, as written: `>=0.1`.
  final String engines;

  /// The one JavaScript file the host runs; null for a Tier 0 extension.
  final String? main;

  final ExtensionContributions contributes;
  final List<String> permissions;
  final List<String> activationEvents;

  /// 0 when nothing here runs code, 1 when something does (ADR-0017).
  int get tier => contributes.needsHost ? 1 : 0;

  /// [text] as a manifest, or an [ExtensionFailure] naming what is wrong.
  /// [codeforgeVersion] is the build's version, which `engines.codeforge`
  /// must accept; it defaults to the app's own.
  static Result<ExtensionManifest> parse(
    String text, {
    String codeforgeVersion = appVersion,
  }) {
    try {
      final document = jsonDecode(text);
      if (document is! Map<String, Object?>) {
        throw _refuse('$extensionManifestName is not an object');
      }
      return Ok<ExtensionManifest>(_parse(document, codeforgeVersion));
    } on ExtensionFailure catch (failure) {
      return Err<ExtensionManifest>(failure);
    } on FormatException catch (error) {
      return Err<ExtensionManifest>(
        ExtensionFailure(
          '$extensionManifestName is not JSON: ${error.message}',
          problem: ExtensionProblem.malformed,
          cause: error,
        ),
      );
    }
  }

  static ExtensionManifest _parse(
    Map<String, Object?> root,
    String codeforgeVersion,
  ) {
    _unknown(root, _topFields, extensionManifestName);

    final api = _string(root, 'api');
    if (api != extensionApiVersion) {
      throw ExtensionFailure(
        'this extension speaks API $api; this app speaks '
        '$extensionApiVersion',
        problem: ExtensionProblem.incompatible,
      );
    }
    final id = _string(root, 'id');
    if (!_id.hasMatch(id) || id.length > 64) {
      throw _refuse(
        '"$id" is not an id: it is reverse-DNS, as com.example.thing',
      );
    }
    final publisher = _string(root, 'publisher');
    if (!_publisher.hasMatch(publisher)) {
      throw _refuse('"$publisher" is not a publisher');
    }
    if (!id.startsWith('$publisher.')) {
      throw _refuse('the id $id does not begin with the publisher $publisher');
    }
    final version = _string(root, 'version');
    if (!_version.hasMatch(version)) {
      throw _refuse('"$version" is not a version: it is SemVer, as 1.0.0');
    }
    final displayName = _text(root, 'displayName', _maxDisplayName);
    final description = _text(root, 'description', _maxDescription);

    final engines = root['engines'];
    if (engines is! Map<String, Object?>) {
      throw _refuse('no engines');
    }
    _unknown(engines, const <String>{'codeforge'}, 'engines');
    final wanted = _string(engines, 'codeforge');
    if (!_engines.hasMatch(wanted)) {
      throw _refuse('engines.codeforge is ">=0.1", not "$wanted"');
    }
    if (!satisfies(wanted, codeforgeVersion)) {
      throw ExtensionFailure(
        'this extension needs CodeForge $wanted, and this is '
        '$codeforgeVersion',
        problem: ExtensionProblem.incompatible,
      );
    }

    final contributes = _contributions(root);
    if (contributes.isEmpty) {
      throw _refuse('this extension contributes nothing');
    }
    final declaredMain = root['main'];
    String? main;
    if (declaredMain != null) {
      if (declaredMain is! String) {
        throw _refuse('main is not a path');
      }
      main = _relative(declaredMain, 'main');
    }
    if (contributes.needsHost && main == null) {
      throw _refuse(
        'this extension contributes commands or a view, which need code, '
        'and names no main',
      );
    }
    if (!contributes.needsHost && main != null) {
      throw _refuse(
        'this extension names main and contributes nothing that runs code',
      );
    }

    final permissions = _strings(root, 'permissions');
    for (final permission in permissions) {
      if (!extensionPermissions.contains(permission)) {
        final known = (extensionPermissions.toList()..sort()).join(', ');
        throw _refuse(
          '"$permission" is not a permission this version has: $known',
        );
      }
    }
    if (permissions.toSet().length != permissions.length) {
      throw _refuse('a permission is asked for twice');
    }

    final events = _strings(root, 'activationEvents');
    final commandIds = <String>{};
    for (final command in contributes.commands) {
      commandIds.add(command.id);
    }
    for (final event in events) {
      if (event == 'onStartupFinished') {
        continue;
      }
      if (event.startsWith('onCommand:')) {
        final command = event.substring('onCommand:'.length);
        if (!commandIds.contains(command)) {
          throw _refuse(
            '$event names a command this extension does not contribute',
          );
        }
        continue;
      }
      if (event.startsWith('onLanguage:')) {
        final language = event.substring('onLanguage:'.length);
        if (!_name.hasMatch(language)) {
          throw _refuse('$event does not name a language');
        }
        continue;
      }
      throw _refuse(
        '"$event" is not an activation event: onStartupFinished, '
        'onCommand:<id> or onLanguage:<id>',
      );
    }
    if (contributes.needsHost && events.isEmpty) {
      throw _refuse(
        'this extension runs code and names no activationEvents, so it '
        'could never start',
      );
    }

    return ExtensionManifest(
      id: id,
      version: version,
      api: api,
      displayName: displayName,
      description: description,
      publisher: publisher,
      engines: wanted,
      main: main,
      contributes: contributes,
      permissions: permissions,
      activationEvents: events,
    );
  }

  /// Whether [version] satisfies an `engines.codeforge` of `>=x.y[.z]`.
  static bool satisfies(String engines, String version) {
    final wanted = _numbers(engines.replaceFirst('>=', ''));
    final have = _numbers(version);
    final length = wanted.length > have.length ? wanted.length : have.length;
    for (var index = 0; index < length; index++) {
      final a = index < have.length ? have[index] : 0;
      final b = index < wanted.length ? wanted[index] : 0;
      if (a != b) {
        return a > b;
      }
    }
    return true;
  }

  static List<int> _numbers(String version) {
    final numbers = <int>[];
    for (final part in version.split('-').first.split('.')) {
      numbers.add(int.tryParse(part) ?? 0);
    }
    return numbers;
  }

  static ExtensionContributions _contributions(Map<String, Object?> root) {
    final contributes = root['contributes'];
    if (contributes == null) {
      throw _refuse('no contributes');
    }
    if (contributes is! Map<String, Object?>) {
      throw _refuse('contributes is not an object');
    }
    _unknown(contributes, _contributionFields, 'contributes');

    final themes = <ThemeContribution>[];
    for (final theme in _objects(contributes, 'themes')) {
      _unknown(theme, const <String>{'id', 'label', 'dark', 'path'}, 'a theme');
      final dark = theme['dark'];
      if (dark is! bool) {
        throw _refuse('a theme does not say whether it is dark');
      }
      final contribution = ThemeContribution(
        id: _nameOf(theme, 'id', 'a theme'),
        label: _text(theme, 'label', _maxDisplayName),
        dark: dark,
        path: _relative(_string(theme, 'path'), "a theme's path"),
      );
      themes.add(contribution);
    }

    final snippets = <SnippetContribution>[];
    for (final snippet in _objects(contributes, 'snippets')) {
      _unknown(snippet, const <String>{'language', 'path'}, 'a snippet file');
      final contribution = SnippetContribution(
        language: _nameOf(snippet, 'language', 'a snippet file'),
        path: _relative(_string(snippet, 'path'), "a snippet file's path"),
      );
      snippets.add(contribution);
    }

    final commands = <CommandContribution>[];
    for (final command in _objects(contributes, 'commands')) {
      _unknown(command, const <String>{'id', 'title', 'category'}, 'a command');
      final id = _string(command, 'id');
      if (!_command.hasMatch(id)) {
        throw _refuse('"$id" is not a command id, as py.runFile');
      }
      final category = command['category'];
      if (category != null) {
        if (category is! String || category.length > _maxDisplayName) {
          throw _refuse("a command's category is not a short title");
        }
      }
      final contribution = CommandContribution(
        id: id,
        title: _text(command, 'title', _maxDisplayName),
        category: category as String?,
      );
      commands.add(contribution);
    }

    final languages = <LanguageContribution>[];
    for (final language in _objects(contributes, 'languages')) {
      _unknown(language, const <String>{
        'id',
        'label',
        'path',
        'extensions',
      }, 'a language');
      final suffixes = <String>[];
      for (final suffix in _strings(language, 'extensions')) {
        if (!_fileExtension.hasMatch(suffix)) {
          throw _refuse('"$suffix" is not a file extension, as .py');
        }
        suffixes.add(suffix);
      }
      final contribution = LanguageContribution(
        id: _nameOf(language, 'id', 'a language'),
        label: _text(language, 'label', _maxDisplayName),
        path: _relative(_string(language, 'path'), "a language's path"),
        extensions: suffixes,
      );
      languages.add(contribution);
    }

    final fileIcons = <FileIconContribution>[];
    for (final icons in _objects(contributes, 'fileIcons')) {
      _unknown(icons, const <String>{'id', 'label', 'path'}, 'a file-icon set');
      final contribution = FileIconContribution(
        id: _nameOf(icons, 'id', 'a file-icon set'),
        label: _text(icons, 'label', _maxDisplayName),
        path: _relative(_string(icons, 'path'), "a file-icon set's path"),
      );
      fileIcons.add(contribution);
    }

    final keymaps = <KeymapContribution>[];
    for (final keymap in _objects(contributes, 'keymaps')) {
      _unknown(keymap, const <String>{'id', 'label', 'path'}, 'a keymap');
      final contribution = KeymapContribution(
        id: _nameOf(keymap, 'id', 'a keymap'),
        label: _text(keymap, 'label', _maxDisplayName),
        path: _relative(_string(keymap, 'path'), "a keymap's path"),
      );
      keymaps.add(contribution);
    }

    final views = <ViewContribution>[];
    for (final view in _objects(contributes, 'views')) {
      _unknown(view, const <String>{'id', 'title', 'panel'}, 'a view');
      final contribution = ViewContribution(
        id: _nameOf(view, 'id', 'a view'),
        title: _text(view, 'title', _maxDisplayName),
        panel: _nameOf(view, 'panel', 'a view'),
      );
      views.add(contribution);
    }

    return ExtensionContributions(
      themes: themes,
      snippets: snippets,
      commands: commands,
      languages: languages,
      fileIcons: fileIcons,
      keymaps: keymaps,
      views: views,
    );
  }

  /// Refuses a key this version does not know: a manifest from a later API
  /// must not half-install.
  static void _unknown(
    Map<String, Object?> map,
    Set<String> allowed,
    String where,
  ) {
    for (final key in map.keys) {
      if (!allowed.contains(key)) {
        throw _refuse('$where has a field this version does not know: $key');
      }
    }
  }

  static List<Map<String, Object?>> _objects(
    Map<String, Object?> map,
    String key,
  ) {
    final value = map[key];
    if (value == null) {
      return const <Map<String, Object?>>[];
    }
    if (value is! List<Object?>) {
      throw _refuse('contributes.$key is not a list');
    }
    if (value.length > _maxList) {
      throw ExtensionFailure(
        'contributes.$key has ${value.length} entries, and $_maxList is '
        'the most',
        problem: ExtensionProblem.tooLarge,
      );
    }
    final objects = <Map<String, Object?>>[];
    for (final item in value) {
      if (item is! Map<String, Object?>) {
        throw _refuse('an entry of contributes.$key is not an object');
      }
      objects.add(item);
    }
    return objects;
  }

  static String _string(Map<String, Object?> map, String key) {
    final value = map[key];
    if (value is! String) {
      throw _refuse('$key is missing, or is not text');
    }
    return value;
  }

  static String _nameOf(Map<String, Object?> map, String key, String where) {
    final value = _string(map, key);
    if (!_name.hasMatch(value)) {
      throw _refuse('$where: "$value" is not a name');
    }
    return value;
  }

  static String _text(Map<String, Object?> map, String key, int limit) {
    final value = _string(map, key);
    if (value.isEmpty || value.length > limit) {
      throw _refuse('$key is empty or longer than $limit characters');
    }
    for (final unit in value.runes) {
      if (unit < 0x20 || unit == 0x7f) {
        throw _refuse('$key holds a control character');
      }
    }
    return value;
  }

  static List<String> _strings(Map<String, Object?> map, String key) {
    final value = map[key];
    if (value == null) {
      return const <String>[];
    }
    if (value is! List<Object?>) {
      throw _refuse('$key is not a list');
    }
    if (value.length > _maxList) {
      throw ExtensionFailure(
        '$key has ${value.length} entries, and $_maxList is the most',
        problem: ExtensionProblem.tooLarge,
      );
    }
    final strings = <String>[];
    for (final item in value) {
      if (item is! String) {
        throw _refuse('an entry of $key is not text');
      }
      strings.add(item);
    }
    return strings;
  }

  /// A plain relative path inside the package: no root, no `..`, no
  /// backslash. The installer refuses these in the zip as well; this is the
  /// manifest's own copy of the rule, for the paths it names.
  static String _relative(String path, String where) {
    var plain = path.isNotEmpty && !path.startsWith('/');
    if (path.contains('\\') || path.contains('//')) {
      plain = false;
    }
    for (final part in path.split('/')) {
      if (part.isEmpty || part == '.' || part == '..') {
        plain = false;
      }
    }
    if (!plain) {
      throw ExtensionFailure(
        '$where is not a plain relative path: "$path"',
        problem: ExtensionProblem.unsafe,
      );
    }
    return path;
  }

  static ExtensionFailure _refuse(String message) =>
      ExtensionFailure(message, problem: ExtensionProblem.malformed);
}
