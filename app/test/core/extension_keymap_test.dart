/// Who gets a key when more than one party wants it (Phase 8 W3, gate G3;
/// docs/EXTENSION_API.md §4.1).
///
/// Two rules, and the whole file is about them: an extension may take one
/// of CodeForge's keys and is seen to, and two extensions may not take one
/// from each other, so nobody gets it and both are named. The last group
/// reads the editor page's own sources and holds [codeforgeKeys] to them,
/// because a key added to the page and forgotten here would be a key an
/// extension could quietly shadow.
library;

import 'dart:io';

import 'package:codeforge/core/extensions/extension_keymap.dart';
import 'package:codeforge/core/extensions/extension_tier0.dart';
import 'package:flutter_test/flutter_test.dart';

/// The page's keymaps. `flutter test` runs with app/ as the working
/// directory.
const String _controller = '../editor/src/editor/controller.ts';
const String _lsp = '../editor/src/editor/lsp.ts';

KeymapEntry _entry(
  String source,
  String label,
  String key,
  String command,
) => KeymapEntry(source: source, label: label, key: key, command: command);

void main() {
  group('a chord is one chord however it is written', () {
    test('Ctrl is Mod here, and the modifiers have one order', () {
      expect(normaliseKey('Ctrl-s'), 'Mod-s');
      expect(normaliseKey('Shift-Mod-k'), 'Mod-Shift-k');
      expect(normaliseKey('Ctrl-Shift-Tab'), 'Mod-Shift-Tab');
      expect(normaliseKey('Mod-Ctrl-x'), 'Mod-x');
      expect(normaliseKey('F5'), 'F5');
      // The key itself may be a dash.
      expect(normaliseKey('Mod--'), 'Mod--');
    });

    test('CodeForge\'s own keys are found by either spelling', () {
      expect(codeforgeCommandFor('Mod-s'), 'save');
      expect(codeforgeCommandFor('Ctrl-s'), 'save');
      expect(codeforgeCommandFor('Mod-Tab'), 'nextTab');
      expect(codeforgeCommandFor('Mod-k'), isNull);
    });
  });

  group('an extension may take a key from CodeForge, and is seen to', () {
    test('a free key is simply bound', () {
      final resolved = resolveKeymap([
        _entry('acme.keys/vim', 'Vim-ish keys', 'Mod-k', 'palette'),
      ]);
      expect(resolved.bindings, {'Mod-k': 'palette'});
      expect(resolved.notes, isEmpty);
      expect(resolved.contested, isEmpty);
    });

    test('one of CodeForge\'s keys moves, and says so', () {
      final resolved = resolveKeymap([
        _entry('acme.keys/vim', 'Vim-ish keys', 'Mod-f', 'problems'),
      ]);
      expect(resolved.bindings, {'Mod-f': 'problems'});
      expect(resolved.notes, hasLength(1));
      final note = resolved.notes.single;
      expect(note.kind, KeymapNoteKind.replaced);
      expect(note.replaced, 'find');
      expect(
        note.message,
        'Mod-f was find; "Vim-ish keys" uses it for problems.',
      );
      expect(resolved.contested, isEmpty);
    });

    test('binding a key to what it already did is not news', () {
      final resolved = resolveKeymap([
        _entry('acme.keys/vim', 'Vim-ish keys', 'Ctrl-s', 'save'),
      ]);
      expect(resolved.bindings, isEmpty);
      expect(resolved.notes, isEmpty);
      expect(resolved.isEmpty, isTrue);
    });

    test('two keymaps that agree are not a disagreement', () {
      final resolved = resolveKeymap([
        _entry('acme.keys/vim', 'Vim-ish keys', 'Mod-k', 'palette'),
        _entry('zen.keys/zen', 'Zen keys', 'Ctrl-k', 'palette'),
      ]);
      expect(resolved.bindings, {'Mod-k': 'palette'});
      expect(resolved.contested, isEmpty);
    });
  });

  group('two extensions may not take a key from each other', () {
    test('neither gets it, and both are named', () {
      final resolved = resolveKeymap([
        _entry('acme.keys/vim', 'Vim-ish keys', 'Mod-k', 'save'),
        _entry('zen.keys/zen', 'Zen keys', 'Mod-k', 'palette'),
      ]);
      expect(resolved.bindings, isEmpty);
      expect(resolved.contested, hasLength(1));
      final note = resolved.contested.single;
      expect(note.claims.map((claim) => claim.source), [
        'acme.keys/vim',
        'zen.keys/zen',
      ]);
      expect(
        note.message,
        'Mod-k is claimed by "Vim-ish keys" (save) and "Zen keys" '
        '(palette), so it does nothing until one of them is switched off.',
      );
    });

    test('a contested key CodeForge was using stays CodeForge\'s', () {
      final resolved = resolveKeymap([
        _entry('acme.keys/vim', 'Vim-ish keys', 'Mod-f', 'save'),
        _entry('zen.keys/zen', 'Zen keys', 'Ctrl-f', 'palette'),
      ]);
      expect(resolved.bindings, isEmpty);
      expect(
        resolved.contested.single.message,
        contains("so it stays CodeForge's find until"),
      );
    });

    test('three claims read as a list', () {
      final resolved = resolveKeymap([
        _entry('a.keys/one', 'One', 'Mod-j', 'save'),
        _entry('b.keys/two', 'Two', 'Mod-j', 'palette'),
        _entry('c.keys/three', 'Three', 'Mod-j', 'find'),
      ]);
      const expected =
          'Mod-j is claimed by "One" (save), "Two" (palette) and '
          '"Three" (find),';
      expect(resolved.contested.single.message, startsWith(expected));
    });

    test('the keys that are free are still bound', () {
      final resolved = resolveKeymap([
        _entry('a.keys/one', 'One', 'Mod-j', 'save'),
        _entry('b.keys/two', 'Two', 'Mod-j', 'palette'),
        _entry('a.keys/one', 'One', 'Mod-m', 'gotoLine'),
      ]);
      expect(resolved.bindings, {'Mod-m': 'gotoLine'});
      expect(resolved.contested, hasLength(1));
      // Notes come in key order, so a panel lists them the same way twice.
      expect(resolved.notes.map((note) => note.key), ['Mod-j']);
    });
  });

  group('the page and this table say the same thing', () {
    late String controller;
    late String lsp;

    setUpAll(() {
      controller = File(_controller).readAsStringSync();
      lsp = File(_lsp).readAsStringSync();
    });

    /// Every `key: '…'` the page's own keymaps bind.
    Set<String> keysOf(String source) {
      final keys = RegExp(r"key: '([^']+)'").allMatches(source);
      return {for (final match in keys) normaliseKey(match.group(1)!)};
    }

    test('every key the page binds is known here or reserved', () {
      final reserved = tier0ReservedKeys.map(normaliseKey).toSet();
      final known = codeforgeKeys.keys.map(normaliseKey).toSet();
      for (final key in {...keysOf(controller), ...keysOf(lsp)}) {
        expect(
          known.contains(key) || reserved.contains(key),
          isTrue,
          reason:
              '$key is bound by the editor page but is neither in '
              'codeforgeKeys nor reserved, so an extension could take it '
              'without anyone being told',
        );
      }
    });

    test('nothing here is a key the system owns', () {
      final reserved = tier0ReservedKeys.map(normaliseKey).toSet();
      for (final key in codeforgeKeys.keys) {
        expect(
          reserved.contains(normaliseKey(key)),
          isFalse,
          reason:
              '$key is reserved, so no keymap can reach it and it does not '
              'belong in a table about keys that can be taken',
        );
      }
    });

    test('the searching keys the page handles with shift are both here', () {
      // `{ key: 'F3', run: findNext, shift: findPrevious }` is two keys.
      expect(controller, contains("key: 'F3'"));
      expect(controller, contains('shift: COMMANDS.findPrevious'));
      expect(codeforgeKeys['F3'], 'findNext');
      expect(codeforgeKeys['Shift-F3'], 'findPrevious');
    });

    test('a command a keymap may bind is a command the protocol has', () {
      // The table describes what CodeForge does with a key; a keymap can
      // only name a bindable command, and most of these are one. The ones
      // that are not are the page's own editing commands, which no keymap
      // can reach anyway.
      const pageOwn = {
        'selectAllOccurrences',
        'nextProblem',
        'previousProblem',
        'runFile',
        'stopRun',
      };
      for (final command in codeforgeKeys.values.toSet()) {
        final known =
            tier0BindableCommands.contains(command) ||
            pageOwn.contains(command);
        expect(
          known,
          isTrue,
          reason: '$command is neither bindable nor one of the page\'s own',
        );
      }
    });
  });
}
