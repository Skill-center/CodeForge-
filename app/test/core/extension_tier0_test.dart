/// The Tier 0 files an extension carries besides its themes — snippets, a
/// keymap, a file-icon set, a simple language (Phase 8 W3;
/// docs/EXTENSION_API.md §4.1).
///
/// Kotlin reads all of these at install, while the package is still in a
/// staging folder; Dart reads them again when it loads an extension. The
/// last group holds the two vocabularies equal, and holds Dart's own copy of
/// the glyph names equal to the design system's, because `core/` may not
/// import the design system and a copy that drifts is a copy that lies.
library;

import 'dart:convert';
import 'dart:io';

import 'package:codeforge/core/editor/protocol.dart';
import 'package:codeforge/core/errors/failure.dart';
import 'package:codeforge/core/extensions/extension_tier0.dart';
import 'package:codeforge/design_system/tokens/file_glyphs.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Kotlin side of the same readers.
const String _kotlinTier0 =
    'android/app/src/main/kotlin/dev/codeforge/app/extensions/'
    'Tier0Content.kt';

Map<String, Object?> _snippets() => <String, Object?>{
  'schema': 1,
  'snippets': <Object?>[
    <String, Object?>{
      'prefix': 'def',
      'label': 'function',
      'description': 'A function with a body.',
      'body': <Object?>['def \${name}(\${arguments}):', '\t\${body}'],
    },
  ],
};

Map<String, Object?> _keymap() => <String, Object?>{
  'schema': 1,
  'bindings': <Object?>[
    <String, Object?>{'key': 'Mod-Alt-s', 'command': 'save'},
    <String, Object?>{'key': 'Ctrl-Shift-7', 'command': 'toggleComment'},
    <String, Object?>{'key': 'F5', 'command': 'findNext'},
  ],
};

Map<String, Object?> _icons() => <String, Object?>{
  'schema': 1,
  'icons': <String, Object?>{
    'vue': <String, Object?>{'asset': 'icons/vue.png'},
    'settings': <String, Object?>{'glyph': 'config'},
  },
  'names': <String, Object?>{'Dockerfile': 'settings'},
  'extensions': <String, Object?>{'vue': 'vue'},
};

Map<String, Object?> _language() => <String, Object?>{
  'schema': 1,
  'name': 'toml',
  'lineComment': '#',
  'keywords': <Object?>['true', 'false'],
  'strings': <Object?>[
    <String, Object?>{'start': '"', 'end': '"', 'escape': '\\'},
  ],
  'brackets': <Object?>['[]', '{}'],
  'indent': <String, Object?>{
    'unit': 2,
    'increase': <Object?>['['],
    'decrease': <Object?>[']'],
  },
};

T _ok<T>(Result<T> result) {
  final failure = result.failureOrNull;
  expect(failure, isNull, reason: failure?.message);
  return result.valueOrNull as T;
}

ExtensionFailure _err<T>(
  Result<T> result, {
  ExtensionProblem problem = ExtensionProblem.malformed,
}) {
  final failure = result.failureOrNull;
  expect(failure, isA<ExtensionFailure>(), reason: 'this should be refused');
  final refusal = failure! as ExtensionFailure;
  expect(refusal.problem, problem);
  return refusal;
}

Result<SnippetFile> _readSnippets(Map<String, Object?> file) =>
    SnippetFile.parse(jsonEncode(file), where: 'snippets/python.json');

Result<KeymapFile> _readKeymap(Map<String, Object?> file) =>
    KeymapFile.parse(jsonEncode(file), where: 'keymaps/vim.json');

Result<IconSetFile> _readIcons(Map<String, Object?> file) =>
    IconSetFile.parse(jsonEncode(file), where: 'icons/set.json');

Result<LanguageSpec> _readLanguage(Map<String, Object?> file) =>
    LanguageSpec.parse(jsonEncode(file), where: 'languages/toml.json');

/// The quoted strings of the first group of [pattern] in [kotlin], in order.
List<String> _quoted(String kotlin, String pattern) {
  final match = RegExp(pattern, dotAll: true).firstMatch(kotlin);
  expect(match, isNotNull, reason: 'the Kotlin side no longer has $pattern');
  return [
    for (final entry in RegExp('"([^"]+)"').allMatches(match!.group(1)!))
      entry.group(1)!,
  ];
}

void main() {
  group('snippets', () {
    test('a good file parses, with its fields in order', () {
      final file = _ok(_readSnippets(_snippets()));
      expect(file.snippets, hasLength(1));
      final snippet = file.snippets.single;
      expect(snippet.prefix, 'def');
      expect(snippet.fields, ['name', 'arguments', 'body']);
      expect(snippet.template, contains('\n'));
    });

    test('a numbered field is refused, and told why', () {
      final file = _snippets();
      (file['snippets']! as List).first = <String, Object?>{
        'prefix': 'def',
        'label': 'function',
        'body': <Object?>[r'def ${1:name}():'],
      };
      final failure = _err(_readSnippets(file));
      expect(failure.message, contains('named, not numbered'));
      expect(failure.message, contains('the order they are written'));
    });

    test('a lone dollar is refused and an escaped one is not', () {
      final file = _snippets();
      (file['snippets']! as List).first = <String, Object?>{
        'prefix': 'cost',
        'label': 'a price',
        'body': <Object?>[r'total = $amount'],
      };
      expect(_err(_readSnippets(file)).message, contains('is not a field'));
      (file['snippets']! as List).first = <String, Object?>{
        'prefix': 'cost',
        'label': 'a price',
        'body': <Object?>[r'total = \$amount'],
      };
      expect(_ok(_readSnippets(file)).snippets.single.fields, isEmpty);
    });

    test('a field that is never closed is refused', () {
      final file = _snippets();
      (file['snippets']! as List).first = <String, Object?>{
        'prefix': 'open',
        'label': 'open',
        'body': <Object?>[r'${name'],
      };
      expect(_err(_readSnippets(file)).message, contains('never closed'));
    });

    test('the same prefix twice is refused', () {
      final file = _snippets();
      final list = file['snippets']! as List;
      list.add(Map<String, Object?>.from(list.first as Map));
      expect(_err(_readSnippets(file)).message, contains('twice'));
    });

    test('an empty file and an empty body are both refused', () {
      final file = _snippets();
      file['snippets'] = <Object?>[];
      expect(_err(_readSnippets(file)).message, contains('no snippets'));
      final other = _snippets();
      (other['snippets']! as List).first = <String, Object?>{
        'prefix': 'x',
        'label': 'x',
        'body': <Object?>[],
      };
      expect(_err(_readSnippets(other)).message, contains('empty body'));
    });

    test('a field this version does not know is a refusal', () {
      final file = _snippets();
      (file['snippets']! as List).first = <String, Object?>{
        'prefix': 'x',
        'label': 'x',
        'body': <Object?>['x'],
        'scope': 'python',
      };
      expect(_err(_readSnippets(file)).message, contains('scope'));
    });

    test('too many snippets is a size refusal', () {
      final file = _snippets();
      file['snippets'] = <Object?>[
        for (var index = 0; index <= SnippetFile.maxSnippets; index++)
          <String, Object?>{
            'prefix': 'p$index',
            'label': 'x',
            'body': <Object?>['x'],
          },
      ];
      _err(_readSnippets(file), problem: ExtensionProblem.tooLarge);
    });
  });

  group('keymaps', () {
    test('a good keymap parses', () {
      final file = _ok(_readKeymap(_keymap()));
      expect(file.bindings, hasLength(3));
      expect(file.bindings.first.command, 'save');
    });

    test('a key the system owns is refused', () {
      for (final key in ['Escape', 'Mod-c', 'Tab']) {
        final file = _keymap();
        (file['bindings']! as List).first = <String, Object?>{
          'key': key,
          'command': 'save',
        };
        expect(
          _err(_readKeymap(file)).message,
          contains('the system owns'),
          reason: key,
        );
      }
    });

    test('a command this app does not have is refused', () {
      final file = _keymap();
      (file['bindings']! as List).first = <String, Object?>{
        'key': 'Mod-Alt-q',
        'command': 'launchMissiles',
      };
      expect(_err(_readKeymap(file)).message, contains('launchMissiles'));
    });

    test("the host's own focus and blur are not keys", () {
      final file = _keymap();
      (file['bindings']! as List).first = <String, Object?>{
        'key': 'Mod-Alt-q',
        'command': 'focus',
      };
      expect(_err(_readKeymap(file)).message, contains('belongs to the host'));
    });

    test('modifiers are written in one order, once each', () {
      final file = _keymap();
      (file['bindings']! as List).first = <String, Object?>{
        'key': 'Shift-Mod-q',
        'command': 'save',
      };
      expect(_err(_readKeymap(file)).message, contains('out of order'));
      final twice = _keymap();
      (twice['bindings']! as List).first = <String, Object?>{
        'key': 'Alt-Alt-q',
        'command': 'save',
      };
      expect(_err(_readKeymap(twice)).message, contains('twice'));
    });

    test('Mod and Ctrl are the same key here, so both is a mistake', () {
      final file = _keymap();
      (file['bindings']! as List).first = <String, Object?>{
        'key': 'Mod-Ctrl-q',
        'command': 'save',
      };
      expect(_err(_readKeymap(file)).message, contains('Mod is Ctrl'));
    });

    test('a bare letter would fire while typing, and is refused', () {
      final file = _keymap();
      (file['bindings']! as List).first = <String, Object?>{
        'key': 'q',
        'command': 'save',
      };
      expect(_err(_readKeymap(file)).message, contains('needs a modifier'));
    });

    test('a function key alone is allowed', () {
      KeymapFile.checkKey('F9', 'keymaps/x.json');
      KeymapFile.checkKey('Mod-Alt-ArrowUp', 'keymaps/x.json');
      KeymapFile.checkKey('Mod--', 'keymaps/x.json');
    });

    test('an upper-case letter is not how a key is written', () {
      final file = _keymap();
      (file['bindings']! as List).first = <String, Object?>{
        'key': 'Mod-Q',
        'command': 'save',
      };
      expect(_err(_readKeymap(file)).message, contains('lower case'));
    });

    test('the same key twice is a keymap arguing with itself', () {
      final file = _keymap();
      (file['bindings']! as List).add(<String, Object?>{
        'key': 'Mod-Alt-s',
        'command': 'undo',
      });
      expect(_err(_readKeymap(file)).message, contains('twice'));
    });
  });

  group('file icons', () {
    test('a good set parses and resolves names before extensions', () {
      final set = _ok(_readIcons(_icons()));
      expect(set.assets(), ['icons/vue.png']);
      expect(set.forName('dockerfile')!.glyph, 'config');
      expect(set.forName('DOCKERFILE')!.glyph, 'config');
      expect(set.forName('App.vue')!.asset, 'icons/vue.png');
      expect(set.forName('notes.txt'), isNull);
      expect(set.forName('README'), isNull);
    });

    test('an icon is one glyph or one asset, never both or neither', () {
      final both = _icons();
      (both['icons']! as Map)['vue'] = <String, Object?>{
        'glyph': 'markup',
        'asset': 'icons/vue.png',
      };
      expect(_err(_readIcons(both)).message, contains('not both'));
      final neither = _icons();
      (neither['icons']! as Map)['vue'] = <String, Object?>{};
      expect(_err(_readIcons(neither)).message, contains('not neither'));
    });

    test('a glyph the app does not draw is refused', () {
      final file = _icons();
      (file['icons']! as Map)['settings'] = <String, Object?>{
        'glyph': 'hologram',
      };
      expect(_err(_readIcons(file)).message, contains('hologram'));
    });

    test('an asset is a plain relative .png', () {
      final escaping = _icons();
      (escaping['icons']! as Map)['vue'] = <String, Object?>{
        'asset': '../../etc/passwd.png',
      };
      _err(_readIcons(escaping), problem: ExtensionProblem.unsafe);
      final svg = _icons();
      (svg['icons']! as Map)['vue'] = <String, Object?>{
        'asset': 'icons/vue.svg',
      };
      expect(_err(_readIcons(svg)).message, contains('.png'));
    });

    test('a rule pointing at an icon that is not defined is refused', () {
      final file = _icons();
      (file['extensions']! as Map)['vue'] = 'missing';
      expect(_err(_readIcons(file)).message, contains('not defined'));
    });

    test('an icon nothing uses is a mistake worth saying', () {
      final file = _icons();
      (file['icons']! as Map)['spare'] = <String, Object?>{'glyph': 'file'};
      expect(_err(_readIcons(file)).message, contains('never used'));
    });

    test('an extension is written without its dot', () {
      final file = _icons();
      file['extensions'] = <String, Object?>{'.vue': 'vue'};
      expect(_err(_readIcons(file)).message, contains('without its dot'));
    });

    test('a set that maps nothing is refused', () {
      final file = _icons();
      file.remove('names');
      file['extensions'] = <String, Object?>{};
      expect(_err(_readIcons(file)).message, contains('maps no name'));
    });
  });

  group('simple languages', () {
    test('a good definition parses', () {
      final spec = _ok(_readLanguage(_language()));
      expect(spec.name, 'toml');
      expect(spec.keywords, ['true', 'false']);
      expect(spec.lineComment, '#');
      expect(spec.strings.single.escape, '\\');
      expect(spec.brackets, ['[]', '{}']);
      expect(spec.indentUnit, 2);
      expect(spec.numbers, isTrue);
      expect(spec.isSilent, isFalse);
    });

    test('a definition that colours nothing is refused', () {
      final file = <String, Object?>{
        'schema': 1,
        'name': 'blank',
        'numbers': false,
      };
      expect(_err(_readLanguage(file)).message, contains('colours nothing'));
    });

    test('a keyword is one word, and never a pattern', () {
      final file = _language();
      file['keywords'] = <Object?>[r'(a|b)+ c'];
      expect(_err(_readLanguage(file)).message, contains('is not one word'));
    });

    test('the same keyword twice is refused', () {
      final file = _language();
      file['keywords'] = <Object?>['true', 'true'];
      expect(_err(_readLanguage(file)).message, contains('twice'));
    });

    test('a bracket is a pair of characters', () {
      final file = _language();
      file['brackets'] = <Object?>['((('];
      expect(_err(_readLanguage(file)).message, contains('bracket pair'));
    });

    test('an indent unit is 1 to 8 spaces', () {
      final file = _language();
      (file['indent']! as Map)['unit'] = 0;
      expect(_err(_readLanguage(file)).message, contains('1 to 8'));
    });

    test('a delimiter is short and has no spaces', () {
      final file = _language();
      file['lineComment'] = '// ';
      expect(_err(_readLanguage(file)).message, contains('a space'));
    });

    test('a block comment is an opening and a closing', () {
      final file = _language();
      file['blockComment'] = <Object?>['/*'];
      expect(_err(_readLanguage(file)).message, contains('[open, close]'));
    });

    test('a field this version does not know is a refusal', () {
      final file = _language();
      file['grammar'] = 'toml.wasm';
      expect(_err(_readLanguage(file)).message, contains('grammar'));
    });

    test('a later schema is incompatible, not malformed', () {
      final file = _language();
      file['schema'] = 7;
      _err(_readLanguage(file), problem: ExtensionProblem.incompatible);
    });
  });

  group('the two sides know the same words', () {
    late String kotlin;

    setUpAll(() {
      // `flutter test` runs with the package root (app/) as the working
      // directory.
      kotlin = File(_kotlinTier0).readAsStringSync();
    });

    test('Dart owns the command lists, and Kotlin copies them exactly', () {
      final copied = _quoted(kotlin, r'val COMMANDS = setOf\((.*?)\)').toSet();
      expect(copied, tier0BindableCommands);
      expect(
        _quoted(kotlin, r'val UNBINDABLE = setOf\((.*?)\)').toSet(),
        tier0UnbindableCommands,
      );
      expect(
        copied.intersection(tier0UnbindableCommands),
        isEmpty,
        reason: "the host's own commands are not keys",
      );
      expect(
        copied.union(tier0UnbindableCommands),
        <String>{...appShortcuts, ...editorCommands},
      );
    });

    test("the glyph names are the design system's, on both sides", () {
      expect(tier0Glyphs, CfFileGlyphs.all.keys.toSet());
      expect(
        _quoted(kotlin, r'val GLYPHS = setOf\((.*?)\)').toSet(),
        tier0Glyphs,
      );
    });

    test('the languages the editor already has are the same list', () {
      expect(
        _quoted(kotlin, r'val LANGUAGES = setOf\((.*?)\)').toSet(),
        editorLanguageIds.toSet(),
      );
    });

    test('the keys and modifiers are the same sets', () {
      expect(
        _quoted(kotlin, r'val RESERVED = setOf\((.*?)\)').toSet(),
        tier0ReservedKeys,
      );
      expect(
        _quoted(kotlin, r'val MODIFIERS = listOf\((.*?)\)'),
        tier0Modifiers,
      );
      expect(
        _quoted(kotlin, r'val NAMED_KEYS = setOf\((.*?)\)').toSet(),
        tier0NamedKeys,
      );
    });

    test('the caps are the same numbers', () {
      final caps = <String, int>{
        'MAX_SNIPPETS': SnippetFile.maxSnippets,
        'MAX_PREFIX': SnippetFile.maxPrefix,
        'MAX_LINES': SnippetFile.maxLines,
        'MAX_FIELDS': SnippetFile.maxFields,
        'MAX_BINDINGS': KeymapFile.maxBindings,
        'MAX_ICONS': IconSetFile.maxIcons,
        'MAX_RULES': IconSetFile.maxRules,
        'MAX_WORDS': LanguageSpec.maxWords,
        'MAX_WORD': LanguageSpec.maxWord,
        'MAX_STRINGS': LanguageSpec.maxStrings,
        'MAX_BRACKETS': LanguageSpec.maxBrackets,
        'MAX_DELIMITER': LanguageSpec.maxDelimiter,
      };
      for (final cap in caps.entries) {
        expect(
          kotlin,
          contains('const val ${cap.key} = ${cap.value}'),
          reason: '${cap.key} differs between the two sides',
        );
      }
    });
  });
}
