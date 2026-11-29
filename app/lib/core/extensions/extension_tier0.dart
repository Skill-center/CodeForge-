/// The files a Tier 0 extension carries besides its themes — snippets, a
/// keymap, a file-icon set, a simple language — as the app reads them
/// (Phase 8 W3; docs/EXTENSION_API.md §4.1).
///
/// The same rules live in Kotlin
/// (`android/.../dev/codeforge/app/extensions/Tier0Content.kt`), which reads
/// every one of these files while the package is still in a staging folder,
/// so an extension that reaches the disk is one whose files this build has
/// already parsed. Dart reads them again when it loads an extension, because
/// the folder is still a folder on a device.
///
/// **No package ever hands us a pattern.** A language definition is lists of
/// literal words and literal delimiters, never a regular expression, and a
/// snippet body uses the editor's own `${name}` fields and nothing else.
/// Compiling a stranger's regular expression in the editor page would put a
/// catastrophic backtrack one keystroke away from the user's text, and no
/// amount of reviewing packages would find it. The cost — a language whose
/// tokens need context cannot be described here — is written down rather
/// than paid for in frozen frames.
///
/// Where Kotlin has to copy a vocabulary, Dart owns it: the commands a
/// keymap may bind are the editor protocol's own lists, imported. Only the
/// glyph names are repeated, because `core/` draws nothing and may not
/// import the design system; `extension_tier0_test.dart` holds [tier0Glyphs]
/// equal to `CfFileGlyphs.all` and holds Kotlin's copies equal to all of it.
library;

import 'dart:convert';

import '../editor/protocol.dart';
import '../errors/failure.dart';

/// Protocol commands that exist but are not keys: the host moves focus into
/// and out of the page itself, and a keymap that could steal it would be a
/// keymap that can take the keyboard away.
const Set<String> tier0UnbindableCommands = {'focus', 'blur'};

/// Keys the system owns. Some belong to the platform's text editing, some to
/// the editor's own structure; either way a package may not have them,
/// because a user who rebinds Escape cannot get out of the dialog that would
/// let them change it back.
const Set<String> tier0ReservedKeys = {
  'Escape',
  'Tab',
  'Shift-Tab',
  'Enter',
  'Shift-Enter',
  'Backspace',
  'Delete',
  'Mod-a',
  'Mod-c',
  'Mod-x',
  'Mod-v',
  'Mod-z',
  'Mod-Shift-z',
  'Mod-y',
  'Ctrl-a',
  'Ctrl-c',
  'Ctrl-x',
  'Ctrl-v',
  'Ctrl-z',
  'Ctrl-Shift-z',
  'Ctrl-y',
};

/// Modifiers a binding may carry, in the order they must be written.
const List<String> tier0Modifiers = ['Mod', 'Ctrl', 'Alt', 'Shift', 'Meta'];

/// Keys with a name rather than a character.
const Set<String> tier0NamedKeys = {
  'Enter',
  'Escape',
  'Tab',
  'Backspace',
  'Delete',
  'Space',
  'Home',
  'End',
  'PageUp',
  'PageDown',
  'ArrowLeft',
  'ArrowRight',
  'ArrowUp',
  'ArrowDown',
};

/// The glyphs the app draws — the keys of `CfFileGlyphs.all`, which `core/`
/// may not import. The test holds the two equal.
const Set<String> tier0Glyphs = {
  'file',
  'text',
  'dart',
  'javascript',
  'typescript',
  'python',
  'kotlin',
  'go',
  'rust',
  'cFamily',
  'java',
  'json',
  'yaml',
  'markdown',
  'markup',
  'css',
  'shell',
  'config',
  'image',
  'lock',
  'git',
};

/// What a keymap may bind: every app shortcut and editor command, less the
/// two the host owns.
final Set<String> tier0BindableCommands = Set<String>.unmodifiable(
  {...appShortcuts, ...editorCommands}..removeAll(tier0UnbindableCommands),
);

/// One completion a snippet file contributes.
final class Snippet {
  const Snippet({
    required this.prefix,
    required this.label,
    required this.description,
    required this.body,
    required this.fields,
  });

  final String prefix;
  final String label;
  final String? description;

  /// The body's lines, as written; a newline between them is implied.
  final List<String> body;

  /// The `${name}` fields, in the order the editor will visit them.
  final List<String> fields;

  /// The body as the editor's snippet source.
  String get template => body.join('\n');
}

/// Snippets for one language.
///
/// The body's only syntax is the editor's own: `${name}` is a field, `${}`
/// is an unnamed one, and a backslash before a dollar is a dollar.
/// TextMate's numbered `${1:name}` is *not* read — CodeMirror visits fields
/// in the order they are written, so a file that numbered them would be
/// visited in an order it did not ask for. A numbered field is refused with
/// that explanation rather than silently reinterpreted.
final class SnippetFile {
  const SnippetFile(this.snippets);

  static const int schema = 1;
  static const int maxSnippets = 200;
  static const int maxPrefix = 32;
  static const int maxLabel = 60;
  static const int maxDescription = 200;
  static const int maxLines = 64;
  static const int maxLine = 200;
  static const int maxFields = 12;

  final List<Snippet> snippets;

  /// [text] as a snippet file, or an [ExtensionFailure] naming what is
  /// wrong. [where] is the path inside the extension.
  static Result<SnippetFile> parse(String text, {required String where}) {
    return _guard<SnippetFile>(where, () {
      final root = _document(text, where);
      _schemaIs(root, where, schema);
      _unknown(root, const {'schema', 'snippets'}, where);
      final entries = _objects(root, 'snippets', where, maxSnippets);
      if (entries.isEmpty) {
        throw _refuse('$where contributes no snippets');
      }
      final prefixes = <String>{};
      final snippets = <Snippet>[];
      for (final entry in entries) {
        _unknown(
          entry,
          const {'prefix', 'label', 'description', 'body'},
          'a snippet of $where',
        );
        final prefix = _text(entry, 'prefix', where, maxPrefix);
        if (!_prefix.hasMatch(prefix)) {
          throw _refuse('$where: "$prefix" is not a prefix a user could type');
        }
        if (!prefixes.add(prefix)) {
          throw _refuse('$where has the prefix "$prefix" twice');
        }
        final body = _strings(entry, 'body', where, maxLines);
        if (body.isEmpty) {
          throw _refuse('$where: the snippet "$prefix" has an empty body');
        }
        for (final line in body) {
          if (line.length > maxLine) {
            throw _refuse(
              '$where: a line of "$prefix" is longer than $maxLine characters',
            );
          }
          if (line.runes.any((rune) => _isControl(rune) && rune != 0x09)) {
            throw _refuse(
              '$where: a line of "$prefix" holds a control character',
            );
          }
        }
        snippets.add(
          Snippet(
            prefix: prefix,
            label: _text(entry, 'label', where, maxLabel),
            description: entry['description'] == null
                ? null
                : _text(entry, 'description', where, maxDescription),
            body: body,
            fields: fieldsOf(body.join('\n'), prefix, where),
          ),
        );
      }
      return SnippetFile(snippets);
    });
  }

  /// The `${name}` fields of [body], in order, with every other dollar
  /// refused.
  static List<String> fieldsOf(String body, String prefix, String where) {
    final found = <String>[];
    var at = 0;
    while (at < body.length) {
      final dollar = body.indexOf(r'$', at);
      if (dollar < 0) {
        break;
      }
      if (dollar > 0 && body[dollar - 1] == '\\') {
        at = dollar + 1;
        continue;
      }
      if (dollar + 1 >= body.length || body[dollar + 1] != '{') {
        throw _refuse(
          '$where: "$prefix" has a \$ that is not a field; write a backslash '
          'before a dollar you mean literally',
        );
      }
      final close = body.indexOf('}', dollar + 2);
      if (close < 0) {
        throw _refuse('$where: "$prefix" has a field that is never closed');
      }
      final name = body.substring(dollar + 2, close);
      if (name.isNotEmpty && !_field.hasMatch(name)) {
        throw _refuse(
          '$where: "$prefix" has the field "\${$name}"; fields are named, not '
          'numbered, and the editor visits them in the order they are written',
        );
      }
      found.add(name);
      at = close + 1;
    }
    if (found.length > maxFields) {
      throw _refuse(
        '$where: "$prefix" has ${found.length} fields, and $maxFields is the '
        'most',
      );
    }
    return found;
  }
}

/// One key bound to one command.
final class KeyBinding {
  const KeyBinding(this.key, this.command);

  final String key;
  final String command;
}

/// A keymap: other keys for commands the app already has.
///
/// A keymap adds no behaviour. It may only name a command the editor
/// protocol already has, so the worst it can do is move something the user
/// could already do. What it may not do is take a key the system owns
/// ([tier0ReservedKeys]).
final class KeymapFile {
  const KeymapFile(this.bindings);

  static const int schema = 1;
  static const int maxBindings = 128;

  final List<KeyBinding> bindings;

  /// [text] as a keymap, or an [ExtensionFailure] naming what is wrong.
  static Result<KeymapFile> parse(String text, {required String where}) {
    return _guard<KeymapFile>(where, () {
      final root = _document(text, where);
      _schemaIs(root, where, schema);
      _unknown(root, const {'schema', 'bindings'}, where);
      final entries = _objects(root, 'bindings', where, maxBindings);
      if (entries.isEmpty) {
        throw _refuse('$where binds nothing');
      }
      final keys = <String>{};
      final bindings = <KeyBinding>[];
      final bindable = tier0BindableCommands;
      for (final entry in entries) {
        _unknown(entry, const {'key', 'command'}, 'a binding of $where');
        final key = _text(entry, 'key', where, 40);
        checkKey(key, where);
        if (!keys.add(key)) {
          throw _refuse('$where binds $key twice');
        }
        final command = _text(entry, 'command', where, 40);
        if (tier0UnbindableCommands.contains(command)) {
          throw _refuse(
            '$where binds $key to $command, which belongs to the host and is '
            'not a key',
          );
        }
        if (!bindable.contains(command)) {
          throw _refuse(
            '$where binds $key to "$command", which is not a command this app '
            'has',
          );
        }
        bindings.add(KeyBinding(key, command));
      }
      return KeymapFile(bindings);
    });
  }

  /// `Mod-Shift-p`, `Ctrl-Alt-ArrowUp`, `F5`: modifiers in the order of
  /// [tier0Modifiers], each at most once, then one key.
  static void checkKey(String key, String where) {
    if (tier0ReservedKeys.contains(key)) {
      throw _refuse('$where binds $key, which the system owns');
    }
    final parts = key.split('-');
    // A key can be the `-` character itself, which splitting eats.
    final dash = key.endsWith('--');
    final base = dash ? '-' : parts.last;
    final modifiers = dash
        ? parts.sublist(0, parts.length - 2)
        : parts.sublist(0, parts.length - 1);
    var order = -1;
    final seen = <String>{};
    for (final modifier in modifiers) {
      final index = tier0Modifiers.indexOf(modifier);
      if (index < 0) {
        throw _refuse('$where: "$modifier" of $key is not a modifier');
      }
      if (!seen.add(modifier)) {
        throw _refuse('$where: $key names $modifier twice');
      }
      if (index <= order) {
        throw _refuse(
          '$where: the modifiers of $key are out of order; they are written '
          '${tier0Modifiers.join('-')}-key',
        );
      }
      order = index;
    }
    if (seen.contains('Mod') && seen.contains('Ctrl')) {
      throw _refuse(
        '$where: $key names both Mod and Ctrl, and Mod is Ctrl here',
      );
    }
    final isKey =
        tier0NamedKeys.contains(base) ||
        _function.hasMatch(base) ||
        _character.hasMatch(base);
    if (!isKey) {
      throw _refuse(
        '$where: "$base" of $key is not a key; letters are written in lower '
        'case',
      );
    }
    final bare = seen.isEmpty || (seen.length == 1 && seen.contains('Shift'));
    if (bare && !_function.hasMatch(base)) {
      throw _refuse(
        '$where: $key needs a modifier, or it would fire while typing',
      );
    }
  }
}

/// One icon: the app's own glyph, or a PNG the package carries.
final class IconSetIcon {
  const IconSetIcon({this.glyph, this.asset});

  final String? glyph;
  final String? asset;
}

/// A file-icon set: a small table of icons, and the names and extensions
/// that take them.
///
/// The table is indirect on purpose — `icons` says what an icon *is* once,
/// and `names` and `extensions` point at it — so a set that dresses forty
/// extensions in one glyph says the glyph once and cannot disagree with
/// itself about it.
final class IconSetFile {
  const IconSetFile({
    required this.icons,
    required this.names,
    required this.extensions,
  });

  static const int schema = 1;
  static const int maxIcons = 64;
  static const int maxRules = 256;

  /// An icon's local name → a glyph of [tier0Glyphs] or a carried asset.
  final Map<String, IconSetIcon> icons;

  /// A whole file name, lower case → an icon's local name.
  final Map<String, String> names;

  /// A file extension without its dot, lower case → an icon's local name.
  final Map<String, String> extensions;

  /// Every asset this set names, for the caller to find and measure.
  List<String> assets() => [
    for (final icon in icons.values)
      if (icon.asset != null) icon.asset!,
  ];

  /// The icon for a file called [name], or null when this set has nothing to
  /// say about it. Whole names win over extensions, as the app's own glyphs
  /// do.
  IconSetIcon? forName(String name) {
    final lower = name.toLowerCase();
    final byName = names[lower];
    if (byName != null) {
      return icons[byName];
    }
    final dot = lower.lastIndexOf('.');
    if (dot < 0) {
      return null;
    }
    final byExtension = extensions[lower.substring(dot + 1)];
    return byExtension == null ? null : icons[byExtension];
  }

  /// [text] as a file-icon set, or an [ExtensionFailure].
  static Result<IconSetFile> parse(String text, {required String where}) {
    return _guard<IconSetFile>(where, () {
      final root = _document(text, where);
      _schemaIs(root, where, schema);
      _unknown(root, const {'schema', 'icons', 'names', 'extensions'}, where);

      final table = root['icons'];
      if (table is! Map<String, Object?>) {
        throw _refuse('$where has no icons object');
      }
      if (table.isEmpty) {
        throw _refuse('$where defines no icons');
      }
      if (table.length > maxIcons) {
        throw ExtensionFailure(
          '$where defines ${table.length} icons, and $maxIcons is the most',
          problem: ExtensionProblem.tooLarge,
        );
      }
      final icons = <String, IconSetIcon>{};
      for (final entry in table.entries) {
        final name = entry.key;
        if (!_local.hasMatch(name)) {
          throw _refuse('$where: "$name" is not an icon name');
        }
        final icon = entry.value;
        if (icon is! Map<String, Object?>) {
          throw _refuse('$where: the icon "$name" is not an object');
        }
        _unknown(icon, const {'glyph', 'asset'}, 'the icon "$name" of $where');
        final glyph = _optionalText(icon, 'glyph', '$where: "$name"');
        final asset = _optionalText(icon, 'asset', '$where: "$name"');
        if ((glyph == null) == (asset == null)) {
          throw _refuse(
            '$where: the icon "$name" is one glyph or one asset, not both and '
            'not neither',
          );
        }
        if (glyph != null && !tier0Glyphs.contains(glyph)) {
          throw _refuse('$where: "$glyph" is not a glyph this app draws');
        }
        if (asset != null) {
          _relative(asset, '$where: the icon "$name"');
          if (!asset.endsWith('.png')) {
            throw _refuse(
              '$where: the icon "$name" is $asset, and an icon asset is a '
              '.png',
            );
          }
        }
        icons[name] = IconSetIcon(glyph: glyph, asset: asset);
      }

      final defined = icons.keys.toSet();
      final names = _rules(root, 'names', where, defined, _wholeName);
      final extensions = _rules(
        root,
        'extensions',
        where,
        defined,
        _fileSuffix,
      );
      if (names.isEmpty && extensions.isEmpty) {
        throw _refuse('$where maps no name and no extension onto an icon');
      }
      for (final name in icons.keys) {
        if (!names.containsValue(name) && !extensions.containsValue(name)) {
          throw _refuse('$where: the icon "$name" is never used');
        }
      }
      return IconSetFile(icons: icons, names: names, extensions: extensions);
    });
  }

  static String _wholeName(String key, String where) {
    if (!_fileName.hasMatch(key)) {
      throw _refuse('$where: "$key" is not a file name');
    }
    return key.toLowerCase();
  }

  static String _fileSuffix(String key, String where) {
    if (!_extension.hasMatch(key)) {
      throw _refuse(
        '$where: "$key" is not a file extension; write it without its dot',
      );
    }
    return key;
  }

  static Map<String, String> _rules(
    Map<String, Object?> root,
    String key,
    String where,
    Set<String> icons,
    String Function(String, String) normalise,
  ) {
    final value = root[key];
    if (value == null) {
      return const {};
    }
    if (value is! Map<String, Object?>) {
      throw _refuse('$where: $key is not an object');
    }
    if (value.length > maxRules) {
      throw ExtensionFailure(
        '$where: $key has ${value.length} entries, and $maxRules is the most',
        problem: ExtensionProblem.tooLarge,
      );
    }
    final out = <String, String>{};
    for (final entry in value.entries) {
      final icon = entry.value;
      if (icon is! String) {
        throw _refuse('$where: $key.${entry.key} does not name an icon');
      }
      if (!icons.contains(icon)) {
        throw _refuse(
          '$where: $key.${entry.key} names the icon "$icon", which is not '
          'defined',
        );
      }
      final normalised = normalise(entry.key, where);
      if (out.containsKey(normalised)) {
        throw _refuse('$where: $key has "$normalised" twice');
      }
      out[normalised] = icon;
    }
    return out;
  }
}

/// One kind of string literal in a contributed language.
final class LanguageStringRule {
  const LanguageStringRule({
    required this.start,
    required this.end,
    required this.escape,
    required this.multiline,
  });

  final String start;
  final String end;
  final String? escape;
  final bool multiline;
}

/// A simple language: what makes a token, written as lists of literal words
/// and literal delimiters.
///
/// The page compiles this into a CodeMirror `StreamLanguage`. Nothing here
/// is a pattern and nothing here is code, which is the whole point: a
/// language definition can be read by a reviewer in a minute and cannot
/// spend a frame. The price is that it cannot describe a language whose
/// tokens need context — a here-document, a nested template — and such a
/// language wants a real grammar, which Tier 0 does not have.
final class LanguageSpec {
  const LanguageSpec({
    required this.name,
    required this.caseInsensitive,
    required this.lineComment,
    required this.blockComment,
    required this.keywords,
    required this.types,
    required this.constants,
    required this.operators,
    required this.strings,
    required this.numbers,
    required this.identifiers,
    required this.brackets,
    required this.indentUnit,
    required this.indentIncrease,
    required this.indentDecrease,
  });

  static const int schema = 1;
  static const int maxWords = 512;
  static const int maxWord = 40;
  static const int maxStrings = 8;
  static const int maxBrackets = 8;
  static const int maxDelimiter = 4;

  final String name;
  final bool caseInsensitive;
  final String? lineComment;

  /// The opening and closing of a block comment, or null.
  final List<String>? blockComment;

  final List<String> keywords;
  final List<String> types;
  final List<String> constants;
  final List<String> operators;
  final List<LanguageStringRule> strings;
  final bool numbers;
  final bool identifiers;
  final List<String> brackets;
  final int indentUnit;
  final List<String> indentIncrease;
  final List<String> indentDecrease;

  /// True when the specification would colour nothing at all.
  bool get isSilent =>
      keywords.isEmpty &&
      types.isEmpty &&
      constants.isEmpty &&
      strings.isEmpty &&
      lineComment == null &&
      blockComment == null &&
      !numbers;

  /// [text] as a language definition, or an [ExtensionFailure].
  static Result<LanguageSpec> parse(String text, {required String where}) {
    return _guard<LanguageSpec>(where, () {
      final root = _document(text, where);
      _schemaIs(root, where, schema);
      _unknown(root, _languageFields, where);

      final name = _text(root, 'name', where, 40);
      if (!_languageName.hasMatch(name)) {
        throw _refuse('$where: "$name" is not a language id');
      }
      final strings = <LanguageStringRule>[];
      for (final rule in _objects(root, 'strings', where, maxStrings)) {
        _unknown(
          rule,
          const {'start', 'end', 'escape', 'multiline'},
          'a string rule of $where',
        );
        final escape = rule['escape'];
        strings.add(
          LanguageStringRule(
            start: _delimiter(_text(rule, 'start', where, maxDelimiter), where),
            end: _delimiter(_text(rule, 'end', where, maxDelimiter), where),
            escape: escape == null
                ? null
                : _delimiter(
                    _text(rule, 'escape', where, maxDelimiter),
                    where,
                  ),
            multiline: _flag(rule, 'multiline', where, false),
          ),
        );
      }
      final brackets = <String>[];
      for (final pair in _delimiters(root, 'brackets', where, maxBrackets)) {
        if (pair.length != 2) {
          throw _refuse('$where: "$pair" is not a bracket pair, as ()');
        }
        brackets.add(pair);
      }

      var unit = 2;
      var increase = const <String>[];
      var decrease = const <String>[];
      final indent = root['indent'];
      if (indent != null) {
        if (indent is! Map<String, Object?>) {
          throw _refuse('$where: indent is not an object');
        }
        _unknown(
          indent,
          const {'unit', 'increase', 'decrease'},
          'the indent of $where',
        );
        final declared = indent['unit'];
        if (declared != null && declared is! int) {
          throw _refuse('$where: the indent unit is not a number');
        }
        unit = declared as int? ?? 2;
        if (unit < 1 || unit > 8) {
          throw _refuse('$where: an indent unit is 1 to 8 spaces, not $unit');
        }
        increase = _delimiters(indent, 'increase', where, maxBrackets);
        decrease = _delimiters(indent, 'decrease', where, maxBrackets);
      }

      final written = _optionalText(root, 'lineComment', where);
      final spec = LanguageSpec(
        name: name,
        caseInsensitive: _flag(root, 'caseInsensitive', where, false),
        lineComment: written == null ? null : _delimiter(written, where),
        blockComment: _blockComment(root, where),
        keywords: _words(root, 'keywords', where),
        types: _words(root, 'types', where),
        constants: _words(root, 'constants', where),
        operators: _delimiters(root, 'operators', where, maxWords),
        strings: strings,
        numbers: _flag(root, 'numbers', where, true),
        identifiers: _flag(root, 'identifiers', where, true),
        brackets: brackets,
        indentUnit: unit,
        indentIncrease: increase,
        indentDecrease: decrease,
      );
      if (spec.isSilent) {
        throw _refuse(
          '$where colours nothing: it has no keywords, strings, comments or '
          'numbers',
        );
      }
      return spec;
    });
  }

  static List<String>? _blockComment(Map<String, Object?> root, String where) {
    final value = root['blockComment'];
    if (value == null) {
      return null;
    }
    if (value is! List || value.length != 2) {
      throw _refuse('$where: blockComment is [open, close]');
    }
    final open = value[0];
    final close = value[1];
    if (open is! String || close is! String) {
      throw _refuse('$where: blockComment is [open, close]');
    }
    return [_delimiter(open, where), _delimiter(close, where)];
  }

  static List<String> _words(
    Map<String, Object?> root,
    String key,
    String where,
  ) {
    final list = _strings(root, key, where, maxWords);
    final seen = <String>{};
    for (final word in list) {
      if (word.length > maxWord || !_word.hasMatch(word)) {
        throw _refuse('$where: "$word" of $key is not one word');
      }
      if (!seen.add(word)) {
        throw _refuse('$where: $key holds "$word" twice');
      }
    }
    return list;
  }

  static List<String> _delimiters(
    Map<String, Object?> root,
    String key,
    String where,
    int limit,
  ) {
    return [
      for (final value in _strings(root, key, where, limit))
        _delimiter(value, where),
    ];
  }

  static String _delimiter(String value, String where) {
    if (value.isEmpty || value.length > maxDelimiter) {
      throw _refuse(
        '$where: "$value" is not a delimiter of 1 to $maxDelimiter characters',
      );
    }
    if (value.runes.any((rune) => _isControl(rune) || rune == 0x20)) {
      throw _refuse(
        '$where: a delimiter holds a space or a control character',
      );
    }
    return value;
  }
}

const Set<String> _languageFields = {
  'schema',
  'name',
  'caseInsensitive',
  'lineComment',
  'blockComment',
  'keywords',
  'types',
  'constants',
  'operators',
  'strings',
  'numbers',
  'identifiers',
  'brackets',
  'indent',
};

final RegExp _prefix = RegExp(r'^[A-Za-z_][A-Za-z0-9_.+-]*$');
final RegExp _field = RegExp(r'^[A-Za-z_][A-Za-z0-9_ -]*$');
final RegExp _character = RegExp(r"^[a-z0-9`\-=\[\]\\;',./]$");
final RegExp _function = RegExp(r'^F([1-9]|1[0-2])$');
final RegExp _local = RegExp(r'^[a-z][a-z0-9-]*$');
final RegExp _extension = RegExp(r'^[a-z0-9][a-z0-9.+-]*$');
final RegExp _fileName = RegExp(r'^[^/\\]{1,64}$');
final RegExp _languageName = RegExp(r'^[a-z][a-z0-9+#.-]*$');
final RegExp _word = RegExp(r'^\S+$');

/// Runs [body], turning the two things that go wrong into an [Err].
Result<T> _guard<T>(String where, T Function() body) {
  try {
    return Ok<T>(body());
  } on ExtensionFailure catch (failure) {
    return Err<T>(failure);
  } on FormatException catch (error) {
    return Err<T>(
      ExtensionFailure(
        '$where is not JSON: ${error.message}',
        problem: ExtensionProblem.malformed,
        cause: error,
      ),
    );
  }
}

Map<String, Object?> _document(String text, String where) {
  final parsed = jsonDecode(text);
  if (parsed is! Map<String, Object?>) {
    throw _refuse('$where is not an object');
  }
  return parsed;
}

void _schemaIs(Map<String, Object?> root, String where, int expected) {
  final schema = root['schema'];
  if (schema is! int) {
    throw _refuse('$where does not say which schema it is');
  }
  if (schema != expected) {
    throw ExtensionFailure(
      '$where is schema $schema; this app reads $expected',
      problem: ExtensionProblem.incompatible,
    );
  }
}

void _unknown(Map<String, Object?> map, Set<String> allowed, String where) {
  for (final key in map.keys) {
    if (!allowed.contains(key)) {
      throw _refuse('$where has a field this version does not know: $key');
    }
  }
}

String _text(Map<String, Object?> map, String key, String where, int limit) {
  final value = map[key];
  if (value is! String) {
    throw _refuse('$where: $key is missing, or is not text');
  }
  if (value.isEmpty || value.length > limit) {
    throw _refuse('$where: $key is empty or longer than $limit characters');
  }
  if (value.runes.any(_isControl)) {
    throw _refuse('$where: $key holds a control character');
  }
  return value;
}

bool _flag(
  Map<String, Object?> map,
  String key,
  String where,
  bool fallback,
) {
  final value = map[key];
  if (value == null) {
    return fallback;
  }
  if (value is! bool) {
    throw _refuse('$where: $key is true or false');
  }
  return value;
}

List<String> _strings(
  Map<String, Object?> map,
  String key,
  String where,
  int limit,
) {
  final value = map[key];
  if (value == null) {
    return const [];
  }
  if (value is! List) {
    throw _refuse('$where: $key is not a list');
  }
  if (value.length > limit) {
    throw ExtensionFailure(
      '$where: $key has ${value.length} entries, and $limit is the most',
      problem: ExtensionProblem.tooLarge,
    );
  }
  final strings = <String>[];
  for (final item in value) {
    if (item is! String) {
      throw _refuse('$where: an entry of $key is not text');
    }
    strings.add(item);
  }
  return strings;
}

/// [key] when it is text, null when it is absent, and a refusal when it is
/// there but is not text.
String? _optionalText(Map<String, Object?> map, String key, String where) {
  final value = map[key];
  if (value == null) {
    return null;
  }
  if (value is! String) {
    throw _refuse('$where: $key is not text');
  }
  return value;
}

List<Map<String, Object?>> _objects(
  Map<String, Object?> map,
  String key,
  String where,
  int limit,
) {
  final value = map[key];
  if (value == null) {
    return const [];
  }
  if (value is! List) {
    throw _refuse('$where: $key is not a list');
  }
  if (value.length > limit) {
    throw ExtensionFailure(
      '$where: $key has ${value.length} entries, and $limit is the most',
      problem: ExtensionProblem.tooLarge,
    );
  }
  final objects = <Map<String, Object?>>[];
  for (final item in value) {
    if (item is! Map<String, Object?>) {
      throw _refuse('$where: an entry of $key is not an object');
    }
    objects.add(item);
  }
  return objects;
}

void _relative(String path, String where) {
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
}

bool _isControl(int rune) => rune < 0x20 || (rune >= 0x7F && rune <= 0x9F);

ExtensionFailure _refuse(String message) =>
    ExtensionFailure(message, problem: ExtensionProblem.malformed);
