/// The extensions register (Phase 8 W2; docs/EXTENSION_API.md §8): what the
/// app remembers about an installed extension — on or off, what was granted
/// and what failed — survives a restart, and a store it cannot read turns
/// everything off rather than running something the user never allowed.
library;

import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:codeforge/core/extensions/extension_state.dart';
import 'package:codeforge/services/extensions/extension_register.dart';
import 'package:flutter_test/flutter_test.dart';

ExtensionEntry _entry({
  String id = 'forge.midnight',
  String version = '1.2.0',
  ExtensionState state = ExtensionState.enabled,
  Set<String> grants = const <String>{'workspace.read'},
  String? lastError,
}) {
  return ExtensionEntry(
    id: id,
    version: version,
    state: state,
    grants: grants,
    lastError: lastError,
  );
}

ExtensionManifest _manifest({
  List<String> permissions = const <String>['workspace.read'],
}) {
  const contributes = ExtensionContributions(
    commands: <CommandContribution>[
      CommandContribution(id: 'py.runFile', title: 'Run Python File'),
    ],
  );
  return ExtensionManifest(
    id: 'forge.midnight',
    version: '1.2.0',
    api: extensionApiVersion,
    displayName: 'Midnight',
    description: 'A dark theme.',
    publisher: 'forge',
    engines: '>=0.1',
    main: 'extension.js',
    contributes: contributes,
    permissions: permissions,
    activationEvents: const <String>['onCommand:py.runFile'],
  );
}

void main() {
  group('the envelope', () {
    test('a register survives a round trip', () {
      final written = <String, ExtensionEntry>{
        'forge.midnight': _entry(),
        'forge.runner': _entry(
          id: 'forge.runner',
          version: '2.0.0',
          state: ExtensionState.failed,
          grants: const <String>{'workspace.read', 'editor.write'},
          lastError: 'its host stopped answering',
        ),
      };
      final read = decodeRegister(encodeRegister(written));

      expect(read.keys.toList(), ['forge.midnight', 'forge.runner']);
      expect(read['forge.midnight']!.state, ExtensionState.enabled);
      expect(read['forge.midnight']!.grants, {'workspace.read'});
      expect(read['forge.midnight']!.lastError, isNull);
      final runner = read['forge.runner']!;
      expect(runner.state, ExtensionState.failed);
      expect(runner.version, '2.0.0');
      expect(runner.grants, {'workspace.read', 'editor.write'});
      expect(runner.lastError, 'its host stopped answering');
    });

    test('an empty store is an empty register', () {
      expect(decodeRegister(null), isEmpty);
      expect(decodeRegister(''), isEmpty);
      final nothing = encodeRegister(<String, ExtensionEntry>{});
      expect(decodeRegister(nothing), isEmpty);
    });

    test('a corrupt store turns everything off, and does not throw', () {
      expect(decodeRegister('{'), isEmpty);
      expect(decodeRegister('[]'), isEmpty);
      expect(decodeRegister('{"schemaVersion":1}'), isEmpty);
    });

    test('a store from a later build is not guessed at', () {
      const later =
          '{"schemaVersion":2,"extensions":['
          '{"id":"forge.midnight","version":"1.2.0","state":"enabled"}]}';
      expect(decodeRegister(later), isEmpty);
    });

    test('one unreadable line does not take the others with it', () {
      const mixed =
          '{"schemaVersion":1,"extensions":['
          '{"id":"forge.midnight","version":"1.2.0","state":"enabled"},'
          '{"version":"1.0.0","state":"enabled"},'
          '"not a line",'
          '{"id":"forge.runner","version":"2.0.0","state":"disabled"}]}';
      final read = decodeRegister(mixed);
      expect(read.keys.toSet(), {'forge.midnight', 'forge.runner'});
    });
  });

  group('what a stored line may say', () {
    test('a state this build does not know is off, never on', () {
      const unknown =
          '{"schemaVersion":1,"extensions":['
          '{"id":"forge.midnight","version":"1.2.0","state":"running"}]}';
      final read = decodeRegister(unknown);
      expect(read['forge.midnight']!.state, ExtensionState.disabled);
      expect(ExtensionState.fromCode(null), ExtensionState.disabled);
      expect(ExtensionState.fromCode(7), ExtensionState.disabled);
      expect(
        ExtensionState.fromCode('incompatible'),
        ExtensionState.incompatible,
      );
    });

    test('a grant that is not a permission is dropped', () {
      const smuggled =
          '{"schemaVersion":1,"extensions":['
          '{"id":"forge.midnight","version":"1.2.0","state":"enabled",'
          '"grants":["workspace.read","terminal.spawn","network",7]}]}';
      final read = decodeRegister(smuggled);
      expect(read['forge.midnight']!.grants, {'workspace.read'});
    });

    test('the grants are written in one order, so the store is stable', () {
      final entry = _entry(
        grants: const <String>{'editor.write', 'workspace.read'},
      );
      final other = _entry(
        grants: const <String>{'workspace.read', 'editor.write'},
      );
      expect(
        encodeRegister(<String, ExtensionEntry>{'forge.midnight': entry}),
        encodeRegister(<String, ExtensionEntry>{'forge.midnight': other}),
      );
    });
  });

  group('the store', () {
    test('writes once per change, and reads back what it wrote', () async {
      final register = InMemoryExtensionRegister();
      expect(register.load(), isEmpty);

      await register.save(<String, ExtensionEntry>{'forge.midnight': _entry()});
      expect(register.writes, 1);
      expect(register.load()['forge.midnight']!.grants, {'workspace.read'});

      final off = register.load();
      off['forge.midnight'] = off['forge.midnight']!.copyWith(
        state: ExtensionState.disabled,
      );
      await register.save(off);
      expect(register.writes, 2);
      expect(register.load()['forge.midnight']!.state, ExtensionState.disabled);
    });

    test('what was loaded is a copy, not the store itself', () {
      final register = InMemoryExtensionRegister(<String, ExtensionEntry>{
        'forge.midnight': _entry(),
      });
      register.load().remove('forge.midnight');
      expect(register.load().keys, ['forge.midnight']);
    });
  });

  group('an entry', () {
    test('changes one thing at a time', () {
      final entry = _entry();
      final failed = entry.copyWith(
        state: ExtensionState.failed,
        lastError: 'the theme was refused: 3.1:1 on Surface',
      );
      expect(failed.id, entry.id);
      expect(failed.version, entry.version);
      expect(failed.grants, entry.grants);
      expect(failed.state, ExtensionState.failed);
      expect(failed.lastError, contains('3.1:1'));
      expect(failed.copyWith(clearError: true).lastError, isNull);
    });
  });

  group('an installed extension', () {
    test('says what it still waits for', () {
      final waiting = InstalledExtension(
        manifest: _manifest(
          permissions: const <String>['workspace.read', 'editor.write'],
        ),
        entry: _entry(grants: const <String>{'workspace.read'}),
        files: 4,
        bytes: 2048,
      );
      expect(waiting.id, 'forge.midnight');
      expect(waiting.state, ExtensionState.enabled);
      expect(waiting.ungranted, {'editor.write'});
      expect(waiting.needsHost, isTrue);

      final granted = InstalledExtension(
        manifest: _manifest(),
        entry: _entry(grants: const <String>{'workspace.read'}),
      );
      expect(granted.ungranted, isEmpty);
    });
  });
}
