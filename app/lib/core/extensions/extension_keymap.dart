/// Working out which keys the enabled keymaps actually get (Phase 8 W3;
/// docs/EXTENSION_API.md §4.1).
///
/// A keymap adds no behaviour: it only moves commands the app already has
/// onto other keys, and the installer has already refused the keys the
/// system owns (`tier0ReservedKeys`). What is left for this file is who
/// gets a key when more than one party wants it, and the rule has two
/// halves:
///
///  * **An extension may take one of CodeForge's own keys.** That is what
///    a keymap is for — a user who installs "Vim-ish keys" means it — and
///    refusing would leave keymaps nothing but the keys nobody wanted. The
///    move is reported ([KeymapNoteKind.replaced]) so it is never a
///    surprise: the panel can show "Mod-f was find".
///  * **Two extensions may not take the same key from each other.** There
///    is no honest way to choose between them: whichever won would win by
///    the order they happened to be installed in. The key goes to nobody,
///    CodeForge's own meaning stays, and both claims are named
///    ([KeymapNoteKind.contested]) so the user can switch one off.
///
/// Two keymaps that bind one key to the *same* command do not disagree, so
/// that is not contested; the binding applies once.
///
/// This is pure data in and data out, so it can be tested without a page,
/// a device or a frame.
library;

import 'extension_tier0.dart';

/// One key the app itself binds, and the command it runs.
///
/// Mirrors the page's own keymaps (`editor/src/editor/controller.ts`
/// `appKeymap`/`searchKeymap`, `editor/src/editor/lsp.ts`) and the
/// workbench's hardware shortcuts, in the same spelling a keymap file
/// uses. `test/core/extension_keymap_test.dart` reads the page's source
/// and holds this table to it, so a key added there and forgotten here is
/// a failing test rather than a keymap that quietly shadows it.
const Map<String, String> codeforgeKeys = {
  'Mod-s': 'save',
  'Mod-Shift-s': 'saveAs',
  'Mod-Shift-p': 'palette',
  'F1': 'palette',
  'Mod-w': 'closeTab',
  'Ctrl-Tab': 'nextTab',
  'Ctrl-Shift-Tab': 'previousTab',
  'Mod-n': 'newFile',
  'Mod-f': 'find',
  'Mod-h': 'replace',
  'Mod-g': 'gotoLine',
  'Mod-p': 'goToFile',
  'Mod-Shift-m': 'problems',
  'F3': 'findNext',
  'Shift-F3': 'findPrevious',
  'Mod-d': 'selectNextOccurrence',
  'Mod-Shift-l': 'selectAllOccurrences',
  'F12': 'goToDefinition',
  'F2': 'renameSymbol',
  'F8': 'nextProblem',
  'Shift-F8': 'previousProblem',
  // The workbench's own run keys (Phase 5 W4).
  'Ctrl-F5': 'runFile',
  'Shift-F5': 'stopRun',
};

/// One chord written one way.
///
/// `Mod` *is* `Ctrl` on Android and on the desktops this ships to, so a
/// keymap that writes `Ctrl-s` and the page's own `Mod-s` are the same
/// key and must be seen to be: otherwise a keymap could shadow a command
/// by spelling its key differently. Modifiers are also put back in the
/// one order the file format allows, so `Shift-Mod-k` and `Mod-Shift-k`
/// meet.
String normaliseKey(String key) {
  final parts = key.split('-');
  // A trailing '-' is the key itself ('Mod--'), so the base is the last
  // part, or the empty one before it.
  final base = parts.length >= 2 && parts.last.isEmpty ? '-' : parts.last;
  final named = parts
      .sublist(0, parts.length - (base == '-' ? 2 : 1))
      .map((part) => part == 'Ctrl' ? 'Mod' : part)
      .toSet();
  final ordered = [
    for (final modifier in tier0Modifiers)
      if (named.contains(modifier)) modifier,
  ];
  return [...ordered, base].join('-');
}

/// CodeForge's own keys, by their normalised chord.
final Map<String, String> _codeforgeByChord = Map<String, String>.unmodifiable({
  for (final entry in codeforgeKeys.entries)
    normaliseKey(entry.key): entry.value,
});

/// What CodeForge itself does with [key], or null when it is free.
String? codeforgeCommandFor(String key) => _codeforgeByChord[normaliseKey(key)];

/// One binding of one enabled keymap, flattened for [resolveKeymap].
final class KeymapEntry {
  const KeymapEntry({
    required this.source,
    required this.label,
    required this.key,
    required this.command,
  });

  /// The keymap it came from, as `<extension id>/<keymap id>`.
  final String source;

  /// The keymap's name, for the message.
  final String label;

  final String key;
  final String command;
}

/// Why a key is worth telling the user about.
enum KeymapNoteKind {
  /// A keymap took a key CodeForge was using. The keymap has it.
  replaced,

  /// Two keymaps wanted the same key for different commands. Neither has
  /// it.
  contested,
}

/// One claim on one key.
final class KeymapClaim {
  const KeymapClaim({
    required this.source,
    required this.label,
    required this.command,
  });

  final String source;
  final String label;
  final String command;
}

/// Something the user should be told about one key.
final class KeymapNote {
  const KeymapNote({
    required this.key,
    required this.kind,
    required this.claims,
    this.replaced,
  });

  final String key;
  final KeymapNoteKind kind;

  /// Who wanted the key, in the order the keymaps were read.
  final List<KeymapClaim> claims;

  /// CodeForge's own command for this key, when there was one.
  final String? replaced;

  /// One line a panel can show as it is.
  String get message {
    if (kind == KeymapNoteKind.replaced) {
      final claim = claims.first;
      return '$key was $replaced; "${claim.label}" uses it for '
          '${claim.command}.';
    }
    final names = claims
        .map((claim) => '"${claim.label}" (${claim.command})')
        .toList();
    final who = names.length == 2
        ? '${names[0]} and ${names[1]}'
        : '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
    final kept = replaced == null
        ? 'it does nothing'
        : 'it stays CodeForge\'s $replaced';
    return '$key is claimed by $who, so $kept until one of them is '
        'switched off.';
  }

  @override
  String toString() => message;
}

/// What the enabled keymaps add up to.
final class ResolvedKeymap {
  const ResolvedKeymap({required this.bindings, required this.notes});

  static const ResolvedKeymap none = ResolvedKeymap(
    bindings: <String, String>{},
    notes: <KeymapNote>[],
  );

  /// Key → command, for the keys the extensions actually get. Keys
  /// CodeForge keeps are not in here: the page and the workbench already
  /// bind those themselves.
  final Map<String, String> bindings;

  /// Every key worth a word, in key order.
  final List<KeymapNote> notes;

  bool get isEmpty => bindings.isEmpty && notes.isEmpty;

  /// The notes a panel shows first: a key nobody got.
  List<KeymapNote> get contested => [
    for (final note in notes)
      if (note.kind == KeymapNoteKind.contested) note,
  ];
}

/// Who gets what, given every binding of every enabled keymap.
ResolvedKeymap resolveKeymap(Iterable<KeymapEntry> entries) {
  final claims = <String, List<KeymapClaim>>{};
  for (final entry in entries) {
    // Everything downstream speaks in normalised chords: it is what the
    // app binds, and the one spelling the user is shown.
    final list = claims.putIfAbsent(
      normaliseKey(entry.key),
      () => <KeymapClaim>[],
    );
    // The same extension listing a key twice is impossible (the file is
    // refused at install), but two keymaps may agree, and agreement is
    // not a disagreement.
    if (list.any(
      (claim) => claim.command == entry.command && claim.source == entry.source,
    )) {
      continue;
    }
    list.add(
      KeymapClaim(
        source: entry.source,
        label: entry.label,
        command: entry.command,
      ),
    );
  }

  final bindings = <String, String>{};
  final notes = <KeymapNote>[];
  final chords = claims.keys.toList()..sort();
  for (final chord in chords) {
    final list = claims[chord]!;
    final own = _codeforgeByChord[chord];
    final commands = {for (final claim in list) claim.command};
    if (commands.length > 1) {
      notes.add(
        KeymapNote(
          key: chord,
          kind: KeymapNoteKind.contested,
          claims: List<KeymapClaim>.unmodifiable(list),
          replaced: own,
        ),
      );
      continue;
    }
    final command = list.first.command;
    if (own == command) {
      // A keymap that binds a key to what it already did is a no-op, not
      // news.
      continue;
    }
    bindings[chord] = command;
    if (own != null) {
      notes.add(
        KeymapNote(
          key: chord,
          kind: KeymapNoteKind.replaced,
          claims: List<KeymapClaim>.unmodifiable(list),
          replaced: own,
        ),
      );
    }
  }
  return ResolvedKeymap(
    bindings: Map<String, String>.unmodifiable(bindings),
    notes: List<KeymapNote>.unmodifiable(notes),
  );
}
