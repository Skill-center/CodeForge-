/// The extension manifest's rules (Phase 8 W2; docs/EXTENSION_API.md §3),
/// on the Dart side, and the two sides held equal: Kotlin refuses a package
/// at install, Dart refuses what it finds on disk, and a manifest that one
/// accepts the other must accept too. The last test reads the Kotlin source
/// and compares the vocabularies that have to match — the API version, the
/// permissions, the problem codes and the manifest's fields — so the two
/// cannot drift apart without a red test.
library;

import 'dart:convert';
import 'dart:io';

import 'package:codeforge/core/errors/failure.dart';
import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:flutter_test/flutter_test.dart';

/// The codes the app answers with itself: no host under `flutter test`,
/// and a code from a build we do not know. The installer never says these.
const Set<ExtensionProblem> _dartsOwn = <ExtensionProblem>{
  ExtensionProblem.unavailable,
  // The register's rule, not the installer's (W4): an extension that is
  // still waiting for a permission does not start.
  ExtensionProblem.notGranted,
  ExtensionProblem.unknown,
};

/// The Kotlin side of the same rules.
const String _kotlinManifest =
    'android/app/src/main/kotlin/dev/codeforge/app/extensions/'
    'ExtensionManifest.kt';

Map<String, Object?> _valid() => <String, Object?>{
  'id': 'forge.python-snippets',
  'version': '1.0.0',
  'api': '1',
  'displayName': 'Python Snippets',
  'description': 'Snippets for Python, and a command to run the open file.',
  'publisher': 'forge',
  'engines': <String, Object?>{'codeforge': '>=0.1'},
  'main': 'extension.js',
  'contributes': <String, Object?>{
    'snippets': <Object?>[
      <String, Object?>{'language': 'python', 'path': 'snippets.json'},
    ],
    'commands': <Object?>[
      <String, Object?>{
        'id': 'py.runFile',
        'title': 'Run Python File',
        'category': 'Python',
      },
    ],
  },
  'permissions': <Object?>['workspace.read'],
  'activationEvents': <Object?>['onLanguage:python', 'onCommand:py.runFile'],
};

ExtensionManifest _parsed(Map<String, Object?> manifest) {
  final result = ExtensionManifest.parse(jsonEncode(manifest));
  final failure = result.failureOrNull;
  expect(failure, isNull, reason: failure?.message);
  return result.valueOrNull!;
}

/// Parses [manifest] and expects a refusal of [problem]; returns the
/// message, so a test can say what the user is told.
String _refused(Map<String, Object?> manifest, ExtensionProblem problem) {
  final result = ExtensionManifest.parse(jsonEncode(manifest));
  final failure = result.failureOrNull;
  expect(failure, isA<ExtensionFailure>(), reason: 'it was accepted');
  final refusal = failure! as ExtensionFailure;
  expect(refusal.problem, problem, reason: refusal.message);
  expect(refusal.kind, 'extension');
  return refusal.message;
}

/// [manifest] with [key] set to [value] — or removed, when [value] is null.
Map<String, Object?> _with(String key, Object? value) {
  final manifest = _valid();
  if (value == null) {
    manifest.remove(key);
  } else {
    manifest[key] = value;
  }
  return manifest;
}

/// [manifest] with its `contributes` replaced.
Map<String, Object?> _contributing(Map<String, Object?> contributes) {
  final manifest = _valid();
  manifest['contributes'] = contributes;
  return manifest;
}

/// The quoted strings of the first group of [pattern] in [kotlin].
Set<String> _quoted(String kotlin, String pattern) {
  final match = RegExp(pattern).firstMatch(kotlin);
  expect(match, isNotNull, reason: 'the Kotlin side no longer has $pattern');
  final quoted = <String>{};
  for (final entry in RegExp('"([^"]+)"').allMatches(match!.group(1)!)) {
    quoted.add(entry.group(1)!);
  }
  return quoted;
}

void main() {
  group('a manifest that is right', () {
    test('parses into what the app needs, and nothing more', () {
      final manifest = _parsed(_valid());
      expect(manifest.id, 'forge.python-snippets');
      expect(manifest.publisher, 'forge');
      expect(manifest.version, '1.0.0');
      expect(manifest.api, extensionApiVersion);
      expect(manifest.engines, '>=0.1');
      expect(manifest.main, 'extension.js');
      expect(manifest.permissions, ['workspace.read']);
      expect(manifest.contributes.snippets.single.language, 'python');
      expect(manifest.contributes.commands.single.id, 'py.runFile');
      expect(manifest.contributes.commands.single.category, 'Python');
      expect(manifest.contributes.themes, isEmpty);
    });

    test('a command or a view makes it Tier 1; JSON alone is Tier 0', () {
      expect(_parsed(_valid()).tier, 1);
      expect(_parsed(_valid()).contributes.needsHost, isTrue);

      final theme = _contributing(<String, Object?>{
        'themes': <Object?>[
          <String, Object?>{
            'id': 'midnight',
            'label': 'Midnight',
            'dark': true,
            'path': 'themes/midnight.json',
          },
        ],
      });
      theme.remove('main');
      theme.remove('activationEvents');
      final parsed = _parsed(theme);
      expect(parsed.tier, 0);
      expect(parsed.contributes.needsHost, isFalse);
      expect(parsed.contributes.themes.single.dark, isTrue);
      expect(parsed.contributes.paths(), ['themes/midnight.json']);
    });

    test('no permissions and no activation events is a complete Tier 0', () {
      final icons = _contributing(<String, Object?>{
        'fileIcons': <Object?>[
          <String, Object?>{
            'id': 'forge',
            'label': 'Forge Icons',
            'path': 'icons.json',
          },
        ],
      });
      icons
        ..remove('main')
        ..remove('permissions')
        ..remove('activationEvents');
      final parsed = _parsed(icons);
      expect(parsed.permissions, isEmpty);
      expect(parsed.activationEvents, isEmpty);
      expect(parsed.tier, 0);
    });
  });

  group('a field this version does not know', () {
    test('is refused, not ignored, and named', () {
      final message = _refused(
        _with('sponsor', 'https://example.invalid'),
        ExtensionProblem.malformed,
      );
      expect(message, contains('sponsor'));
      expect(message, contains('does not know'));
    });

    test('is refused inside contributes and inside an entry', () {
      final unknownGroup = _contributing(<String, Object?>{
        'debuggers': <Object?>[],
      });
      expect(
        _refused(unknownGroup, ExtensionProblem.malformed),
        contains('debuggers'),
      );

      final unknownKey = _contributing(<String, Object?>{
        'snippets': <Object?>[
          <String, Object?>{
            'language': 'python',
            'path': 'snippets.json',
            'scope': 'global',
          },
        ],
      });
      expect(
        _refused(unknownKey, ExtensionProblem.malformed),
        contains('scope'),
      );
    });
  });

  group('identity', () {
    test('the id is reverse-DNS and begins with the publisher', () {
      _refused(_with('id', 'snippets'), ExtensionProblem.malformed);
      _refused(_with('id', 'Forge.Snippets'), ExtensionProblem.malformed);
      _refused(_with('id', '../etc/passwd'), ExtensionProblem.malformed);
      expect(
        _refused(_with('id', 'other.snippets'), ExtensionProblem.malformed),
        contains('does not begin with the publisher'),
      );
    });

    test('the version is SemVer', () {
      _refused(_with('version', '1.0'), ExtensionProblem.malformed);
      _refused(_with('version', 'v1.0.0'), ExtensionProblem.malformed);
      _refused(_with('version', '01.0.0'), ExtensionProblem.malformed);
      expect(_parsed(_with('version', '1.0.0-beta.1')).version, '1.0.0-beta.1');
    });

    test('what the user reads is short, present and plain text', () {
      _refused(_with('displayName', ''), ExtensionProblem.malformed);
      _refused(_with('displayName', 'x' * 61), ExtensionProblem.malformed);
      _refused(_with('description', 'y' * 201), ExtensionProblem.malformed);
      final control = _with('displayName', 'Bad\u0007Name');
      expect(
        _refused(control, ExtensionProblem.malformed),
        contains('control character'),
      );
    });
  });

  group('what this build speaks', () {
    test('another api version is incompatible, not malformed', () {
      final other = _with('api', '2');
      final message = _refused(other, ExtensionProblem.incompatible);
      expect(message, contains('API 2'));
      expect(message, contains(extensionApiVersion));
    });

    test('engines.codeforge must be a >= range, and must be satisfied', () {
      _refused(
        _with('engines', <String, Object?>{'codeforge': '^0.1'}),
        ExtensionProblem.malformed,
      );
      _refused(
        _with('engines', <String, Object?>{'vscode': '>=1.0'}),
        ExtensionProblem.malformed,
      );
      final message = _refused(
        _with('engines', <String, Object?>{'codeforge': '>=9.0'}),
        ExtensionProblem.incompatible,
      );
      expect(message, contains('>=9.0'));
    });

    test('the comparison is by number, not by text', () {
      expect(ExtensionManifest.satisfies('>=0.9', '0.10.0'), isTrue);
      expect(ExtensionManifest.satisfies('>=0.10', '0.9.0'), isFalse);
      expect(ExtensionManifest.satisfies('>=1.0', '1.0.0'), isTrue);
      expect(ExtensionManifest.satisfies('>=1.0.1', '1.0.0'), isFalse);
      expect(ExtensionManifest.satisfies('>=0.1', '0.1.0'), isTrue);
    });
  });

  group('permissions', () {
    test('are exactly the three of v1', () {
      expect(extensionPermissions, {
        'workspace.read',
        'workspace.write',
        'editor.write',
      });
    });

    test('anything else is refused, not stripped', () {
      for (final asked in <String>[
        'terminal.spawn',
        'network',
        'workspace.*',
        'WORKSPACE.READ',
      ]) {
        final message = _refused(
          _with('permissions', <Object?>[asked]),
          ExtensionProblem.malformed,
        );
        expect(message, contains(asked));
        expect(message, contains('workspace.read'));
      }
    });

    test('one is asked for once', () {
      _refused(
        _with('permissions', <Object?>['workspace.read', 'workspace.read']),
        ExtensionProblem.malformed,
      );
    });
  });

  group('code and the events that start it', () {
    test('a command without a main could never run', () {
      expect(
        _refused(_with('main', null), ExtensionProblem.malformed),
        contains('names no main'),
      );
    });

    test('a main without code to run is a mistake', () {
      final theme = _contributing(<String, Object?>{
        'themes': <Object?>[
          <String, Object?>{
            'id': 'midnight',
            'label': 'Midnight',
            'dark': true,
            'path': 'themes/midnight.json',
          },
        ],
      });
      theme.remove('activationEvents');
      expect(
        _refused(theme, ExtensionProblem.malformed),
        contains('nothing that runs code'),
      );
    });

    test('main stays inside the package', () {
      _refused(_with('main', '/usr/bin/node'), ExtensionProblem.unsafe);
      _refused(_with('main', '../../etc/passwd'), ExtensionProblem.unsafe);
      _refused(_with('main', r'dir\main.js'), ExtensionProblem.unsafe);
    });

    test('an activation event is one of the three forms', () {
      _refused(
        _with('activationEvents', <Object?>['*']),
        ExtensionProblem.malformed,
      );
      _refused(
        _with('activationEvents', <Object?>['onCommand:py.other']),
        ExtensionProblem.malformed,
      );
      expect(
        _parsed(
          _with('activationEvents', <Object?>['onStartupFinished']),
        ).activationEvents,
        ['onStartupFinished'],
      );
    });

    test('code with no activation event could never start', () {
      expect(
        _refused(
          _with('activationEvents', <Object?>[]),
          ExtensionProblem.malformed,
        ),
        contains('could never start'),
      );
    });
  });

  group('contributions', () {
    test('an extension that contributes nothing is refused', () {
      expect(
        _refused(
          _contributing(const <String, Object?>{}),
          ExtensionProblem.malformed,
        ),
        contains('contributes nothing'),
      );
    });

    test('a contributed path stays inside the package', () {
      final escaping = _contributing(<String, Object?>{
        'snippets': <Object?>[
          <String, Object?>{'language': 'python', 'path': '../../../etc/hosts'},
        ],
      });
      escaping.remove('main');
      escaping.remove('activationEvents');
      _refused(escaping, ExtensionProblem.unsafe);
    });

    test('a theme says whether it is dark', () {
      final theme = _contributing(<String, Object?>{
        'themes': <Object?>[
          <String, Object?>{
            'id': 'midnight',
            'label': 'Midnight',
            'path': 'themes/midnight.json',
          },
        ],
      });
      theme.remove('main');
      theme.remove('activationEvents');
      expect(_refused(theme, ExtensionProblem.malformed), contains('dark'));
    });

    test('a command id looks like one', () {
      final command = _contributing(<String, Object?>{
        'commands': <Object?>[
          <String, Object?>{'id': 'run file', 'title': 'Run'},
        ],
      });
      command['activationEvents'] = <Object?>['onStartupFinished'];
      _refused(command, ExtensionProblem.malformed);
    });

    test('a language claims file extensions that look like them', () {
      final language = _contributing(<String, Object?>{
        'languages': <Object?>[
          <String, Object?>{
            'id': 'forge',
            'label': 'Forge',
            'path': 'forge.json',
            'extensions': <Object?>['forge'],
          },
        ],
      });
      language
        ..remove('main')
        ..remove('activationEvents');
      expect(
        _refused(language, ExtensionProblem.malformed),
        contains('is not a file extension'),
      );
    });

    test('a list has a ceiling', () {
      final many = _contributing(<String, Object?>{
        'snippets': <Object?>[
          for (var index = 0; index < 65; index++)
            <String, Object?>{'language': 'python', 'path': 'snip$index.json'},
        ],
      });
      many
        ..remove('main')
        ..remove('activationEvents');
      _refused(many, ExtensionProblem.tooLarge);
    });
  });

  group('what is not a manifest at all', () {
    test('is refused with its reason', () {
      final notJson = ExtensionManifest.parse('{');
      expect(notJson.failureOrNull, isA<ExtensionFailure>());
      expect(
        (notJson.failureOrNull! as ExtensionFailure).problem,
        ExtensionProblem.malformed,
      );

      final notObject = ExtensionManifest.parse('[]');
      expect(
        (notObject.failureOrNull! as ExtensionFailure).message,
        contains('not an object'),
      );

      final empty = ExtensionManifest.parse('{}');
      expect(empty.failureOrNull, isA<ExtensionFailure>());
    });
  });

  group('the two sides say the same thing', () {
    late String kotlin;

    setUpAll(() {
      // `flutter test` runs with the package root (app/) as the working
      // directory.
      kotlin = File(_kotlinManifest).readAsStringSync();
    });

    test('the API version and the permissions are the same set', () {
      expect(kotlin, contains('const val API = "$extensionApiVersion"'));
      final named = _quoted(kotlin, r'val PERMISSIONS = setOf\(([^)]*)\)');
      expect(named, extensionPermissions);
    });

    test('every problem code exists on both sides', () {
      final codes = <String>{};
      final entries = RegExp(r'\n    [A-Z_]+\("([a-z_]+)"\)');
      for (final entry in entries.allMatches(kotlin)) {
        codes.add(entry.group(1)!);
      }
      expect(codes, isNotEmpty);
      for (final code in codes) {
        expect(
          ExtensionProblem.fromCode(code),
          isNot(ExtensionProblem.unknown),
          reason: 'Kotlin refuses with "$code" and Dart does not know it',
        );
      }
      for (final problem in ExtensionProblem.values) {
        if (_dartsOwn.contains(problem)) {
          continue;
        }
        expect(
          codes,
          contains(problem.code),
          reason: 'Dart knows "${problem.code}" and Kotlin does not',
        );
      }
    });

    test("the manifest's fields are the same set", () {
      final named = _quoted(kotlin, r'private val TOP = setOf\(([^)]*)\)');
      expect(named, _valid().keys.toSet());
      expect(kotlin, contains('const val MANIFEST = "$extensionManifestName"'));
    });
  });
}
