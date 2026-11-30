/// What an extension adds to the editor, from the workbench down to the
/// page (Phase 8 W3, gate G3; docs/EXTENSION_API.md §4.1).
///
/// The app is pumped whole with one extension installed, which contributes
/// snippets, a keymap and a language. The scripted page records what it was
/// told: the snippets it should complete, the keys it was given, and the
/// language it should colour a `.toml` file with. Switching the extension
/// off sends the same message with nothing in it, and the file goes back to
/// plain text — without a restart, which is what the gate asks.
library;

import 'dart:convert';

import 'package:codeforge/application/documents/document_controller.dart';
import 'package:codeforge/application/extension_contributions_controller.dart';
import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:codeforge/core/extensions/extension_state.dart';
import 'package:codeforge/features/workbench/workbench_screen.dart';
import 'package:codeforge/services/shell/shell_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fake_editor_surface.dart';
import 'test_harness.dart';

const String _root = '${TestHarness.filesPath}/codeforge/extensions/acme.toml';

String _languageFile() => jsonEncode(<String, Object?>{
  'schema': 1,
  'name': 'toml',
  'lineComment': '#',
  'keywords': <Object?>['true', 'false'],
  'strings': <Object?>[
    <String, Object?>{'start': '"', 'end': '"', 'escape': '\\'},
  ],
  'brackets': <Object?>['[]', '{}'],
  'indent': <String, Object?>{'unit': 2},
});

String _snippetFile() => jsonEncode(<String, Object?>{
  'schema': 1,
  'snippets': <Object?>[
    <String, Object?>{
      'prefix': 'tbl',
      'label': 'table',
      'body': <Object?>[r'[${name}]'],
    },
  ],
});

String _keymapFile() => jsonEncode(<String, Object?>{
  'schema': 1,
  'bindings': <Object?>[
    <String, Object?>{'key': 'Mod-Alt-t', 'command': 'toggleComment'},
  ],
});

InstalledExtension _extension({
  ExtensionState state = ExtensionState.enabled,
}) => InstalledExtension(
  manifest: const ExtensionManifest(
    id: 'acme.toml',
    version: '1.0.0',
    api: '1',
    displayName: 'TOML',
    description: 'TOML for CodeForge.',
    publisher: 'acme',
    engines: '>=0.1',
    main: null,
    contributes: ExtensionContributions(
      snippets: [SnippetContribution(language: 'toml', path: 'snip/toml.json')],
      keymaps: [
        KeymapContribution(
          id: 'toml',
          label: 'TOML keys',
          path: 'keys/toml.json',
        ),
      ],
      languages: [
        LanguageContribution(
          id: 'toml',
          label: 'TOML',
          path: 'lang/toml.json',
          extensions: ['toml'],
        ),
      ],
    ),
    permissions: <String>[],
    activationEvents: <String>[],
  ),
  entry: ExtensionEntry(id: 'acme.toml', version: '1.0.0', state: state),
  root: _root,
);

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(WorkbenchScreen)),
  listen: false,
);

/// The [field] of a contributions message, as objects.
List<Map<String, Object?>> _list(Map<String, Object?> sent, String field) {
  return <Map<String, Object?>>[
    for (final entry in sent[field]! as List<Object?>)
      entry! as Map<String, Object?>,
  ];
}

/// What the status strip's language chip says.
String _chip(WidgetTester tester) {
  final label = find.descendant(
    of: find.byKey(const ValueKey('status_language')),
    matching: find.byType(Text),
  );
  return tester.widget<Text>(label.first).data ?? '';
}

/// The page's document for [path], or null when it has none.
FakeDocument? _page(WidgetTester tester, TestHarness harness, String path) {
  final docId = _container(
    tester,
  ).read(documentControllerProvider).documents[path]?.docId;
  return docId == null ? null : harness.editorSurface.documents[docId];
}

Future<TestHarness> _pump(WidgetTester tester, {bool installed = true}) async {
  setSurface(tester, 1280, 800);
  final harness = TestHarness(
    shell: const ShellState(lastRoute: '/workspace'),
    extensions: installed ? [_extension()] : const <InstalledExtension>[],
    extensionFiles: {
      '$_root/lang/toml.json': _languageFile(),
      '$_root/snip/toml.json': _snippetFile(),
      '$_root/keys/toml.json': _keymapFile(),
    },
  );
  harness.files.putText('server.toml', '[server]\nport = 8080\n');
  await tester.pumpWidget(harness.app());
  await tester.pumpAndSettle();
  return harness;
}

void main() {
  testWidgets('the page is told the snippets, the keys and the language', (
    tester,
  ) async {
    final harness = await _pump(tester);
    final contributions = harness.editorSurface.contributions;

    expect(contributions, isNotNull);
    expect(contributions!['keymap'], [
      {'key': 'Mod-Alt-t', 'command': 'toggleComment'},
    ]);
    final snippets = _list(contributions, 'snippets').single;
    expect(snippets['language'], 'toml');
    final language = _list(contributions, 'languages').single;
    expect(language['key'], 'acme.toml/toml');
    // Word lists, and no pattern and no code with them.
    final spec = language['spec']! as Map<String, Object?>;
    expect(spec['keywords'], ['true', 'false']);
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('a file the editor has no language for opens in the '
      'extension\'s, and says so', (tester) async {
    final harness = await _pump(tester);

    await tester.tap(find.byKey(const ValueKey('tree_server.toml')));
    await tester.pumpAndSettle();

    final doc = _page(tester, harness, 'server.toml');
    expect(doc, isNotNull);
    // The protocol language stays one the page knows; the contributed key
    // travels beside it, so a page without the extension shows plain text.
    expect(doc!.language, 'plaintext');
    expect(doc.contributedLanguage, 'acme.toml/toml');
    expect(_chip(tester), 'toml');
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('switching the extension off puts the open file back to '
      'plain text', (tester) async {
    final harness = await _pump(tester);
    await tester.tap(find.byKey(const ValueKey('tree_server.toml')));
    await tester.pumpAndSettle();
    expect(
      _page(tester, harness, 'server.toml')?.contributedLanguage,
      'acme.toml/toml',
    );

    _container(tester)
        .read(installedExtensionsProvider.notifier)
        .replace([_extension(state: ExtensionState.disabled)]);
    await tester.pumpAndSettle();

    expect(_page(tester, harness, 'server.toml')?.contributedLanguage, isNull);
    expect(harness.editorSurface.contributions, {
      'snippets': <Object?>[],
      'keymap': <Object?>[],
      'languages': <Object?>[],
    });
    expect(_chip(tester), 'plaintext');
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets('nothing installed tells the page nothing at all', (
    tester,
  ) async {
    final harness = await _pump(tester, installed: false);
    await tester.tap(find.byKey(const ValueKey('tree_server.toml')));
    await tester.pumpAndSettle();

    final doc = _page(tester, harness, 'server.toml');
    expect(harness.editorSurface.contributions, isNull);
    expect(doc?.language, 'plaintext');
    expect(doc?.contributedLanguage, isNull);
    await tester.pump(const Duration(milliseconds: 500));
  });
}
