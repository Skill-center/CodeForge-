/// What the enabled extensions contribute, read from their folders
/// (Phase 8 W3), and the theme the app paints with.
library;

import 'dart:convert';

import 'package:codeforge/application/extension_contributions_controller.dart';
import 'package:codeforge/application/providers.dart';
import 'package:codeforge/application/settings_controller.dart';
import 'package:codeforge/core/extensions/extension_keymap.dart';
import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:codeforge/core/extensions/extension_state.dart';
import 'package:codeforge/design_system/theme/extension_palette.dart';
import 'package:codeforge/design_system/tokens/colors.dart';
import 'package:codeforge/design_system/tokens/file_glyphs.dart';
import 'package:codeforge/services/extensions/contribution_loader.dart';
import 'package:codeforge/services/settings/settings_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A theme file holding [colors].
String _themeFile(CfColors colors, {required bool dark, String name = 'Mid'}) {
  return jsonEncode(<String, Object?>{
    'schema': 1,
    'name': name,
    'dark': dark,
    'colors': extensionThemeColorsOf(colors),
  });
}

ExtensionManifest _manifest(
  String id, {
  List<ThemeContribution> themes = const <ThemeContribution>[],
  List<SnippetContribution> snippets = const <SnippetContribution>[],
  List<KeymapContribution> keymaps = const <KeymapContribution>[],
  List<FileIconContribution> fileIcons = const <FileIconContribution>[],
  List<LanguageContribution> languages = const <LanguageContribution>[],
}) {
  return ExtensionManifest(
    id: id,
    version: '1.0.0',
    api: '1',
    displayName: 'Midnight',
    description: 'A theme.',
    publisher: 'tests',
    engines: '>=0.1',
    main: null,
    contributes: ExtensionContributions(
      themes: themes,
      snippets: snippets,
      keymaps: keymaps,
      fileIcons: fileIcons,
      languages: languages,
    ),
    permissions: const <String>[],
    activationEvents: const <String>[],
  );
}

/// A snippet file for one language.
String _snippetFile({String prefix = 'def'}) => jsonEncode(<String, Object?>{
  'schema': 1,
  'snippets': <Object?>[
    <String, Object?>{
      'prefix': prefix,
      'label': 'function',
      'description': 'A function with a body.',
      'body': <Object?>['def \${name}():', '\t\${body}'],
    },
  ],
});

String _keymapFile(List<List<String>> bindings) => jsonEncode(<String, Object?>{
  'schema': 1,
  'bindings': <Object?>[
    for (final binding in bindings)
      <String, Object?>{'key': binding[0], 'command': binding[1]},
  ],
});

String _iconFile() => jsonEncode(<String, Object?>{
  'schema': 1,
  'icons': <String, Object?>{
    'vue': <String, Object?>{'asset': 'icons/vue.png'},
    'settings': <String, Object?>{'glyph': 'config'},
    'unknown': <String, Object?>{'glyph': 'nothing-like-this'},
  },
  'names': <String, Object?>{'dockerfile': 'settings', 'odd.txt': 'unknown'},
  'extensions': <String, Object?>{'vue': 'vue'},
});

String _languageFile() => jsonEncode(<String, Object?>{
  'schema': 1,
  'name': 'toml',
  'lineComment': '#',
  'keywords': <Object?>['true', 'false'],
  'strings': <Object?>[
    <String, Object?>{'start': '"', 'end': '"', 'escape': '\\'},
  ],
  'brackets': <Object?>['[]', '{}'],
});

const SnippetContribution _pythonSnippets = SnippetContribution(
  language: 'python',
  path: 'snippets/python.json',
);

const KeymapContribution _keys = KeymapContribution(
  id: 'vim',
  label: 'Vim-ish keys',
  path: 'keymaps/vim.json',
);

const FileIconContribution _icons = FileIconContribution(
  id: 'round',
  label: 'Round icons',
  path: 'icons/icons.json',
);

const LanguageContribution _toml = LanguageContribution(
  id: 'toml',
  label: 'TOML',
  path: 'languages/toml.json',
  extensions: <String>['toml'],
);

InstalledExtension _installed(
  ExtensionManifest manifest, {
  ExtensionState state = ExtensionState.enabled,
  String root = '/ext',
}) {
  return InstalledExtension(
    manifest: manifest,
    entry: ExtensionEntry(
      id: manifest.id,
      version: manifest.version,
      state: state,
    ),
    root: root,
  );
}

/// A loader over a map of paths, so no test touches the disk.
ContributionLoader _loaderOver(Map<String, String> files) =>
    ContributionLoader(read: (path) => files[path]);

const ThemeContribution _midnight = ThemeContribution(
  id: 'midnight',
  label: 'Midnight',
  dark: true,
  path: 'themes/midnight.json',
);

void main() {
  late CfColors midnight;

  setUp(() {
    midnight = CfColors.dark.copyWith(
      surfaceBase: const Color(0xFF101820),
      accentEmber: const Color(0xFF7FB3FF),
    );
  });

  group('the loader reads what is switched on', () {
    test('an enabled extension contributes its theme', () {
      final loader = _loaderOver({
        '/ext/themes/midnight.json': _themeFile(midnight, dark: true),
      });
      final loaded = loader.load([
        _installed(_manifest('tests.midnight', themes: [_midnight])),
      ]);
      expect(loaded.problems, isEmpty);
      expect(loaded.themes, hasLength(1));
      final theme = loaded.themes.single;
      expect(theme.key, 'tests.midnight/midnight');
      expect(theme.label, 'Midnight');
      expect(theme.dark, isTrue);
      expect(cfColorsOf(theme.theme).surfaceBase, const Color(0xFF101820));
      expect(loaded.themeFor('tests.midnight/midnight'), isNotNull);
      expect(loaded.themeFor('tests.midnight/nothing'), isNull);
    });

    test('a disabled extension contributes nothing', () {
      final loader = _loaderOver({
        '/ext/themes/midnight.json': _themeFile(midnight, dark: true),
      });
      final loaded = loader.load([
        _installed(
          _manifest('tests.midnight', themes: [_midnight]),
          state: ExtensionState.disabled,
        ),
      ]);
      expect(loaded.themes, isEmpty);
      expect(loaded.problems, isEmpty);
      expect(loaded.isEmpty, isTrue);
    });

    test('an extension with no folder under it is skipped', () {
      final loaded = _loaderOver({}).load([
        _installed(_manifest('tests.midnight', themes: [_midnight]), root: ''),
      ]);
      expect(loaded.themes, isEmpty);
      expect(loaded.problems, isEmpty);
    });

    test('a file the folder no longer carries is a problem, named', () {
      final loaded = _loaderOver({}).load([
        _installed(_manifest('tests.midnight', themes: [_midnight])),
      ]);
      expect(loaded.themes, isEmpty);
      expect(loaded.problems, hasLength(1));
      expect(loaded.problems.single.extensionId, 'tests.midnight');
      expect(loaded.problems.single.path, 'themes/midnight.json');
      expect(
        loaded.problems.single.message,
        contains('does not carry themes/midnight.json'),
      );
    });

    test('a theme this build refuses names the pair, and the rest load', () {
      final dim = midnight.copyWith(textSecondary: const Color(0xFF2A2F38));
      final loader = _loaderOver({
        '/ext/themes/midnight.json': _themeFile(midnight, dark: true),
        '/ext/themes/dim.json': _themeFile(dim, dark: true, name: 'Dim'),
      });
      final loaded = loader.load([
        _installed(
          _manifest(
            'tests.midnight',
            themes: [
              _midnight,
              const ThemeContribution(
                id: 'dim',
                label: 'Dim',
                dark: true,
                path: 'themes/dim.json',
              ),
            ],
          ),
        ),
      ]);
      expect(loaded.themes.map((theme) => theme.id), ['midnight']);
      expect(loaded.problems, hasLength(1));
      expect(loaded.problems.single.message, contains('textSecondary on'));
      expect(loaded.problems.single.message, contains('4.5:1'));
    });

    test('a file that disagrees with the manifest about dark is refused', () {
      final loader = _loaderOver({
        '/ext/themes/midnight.json': _themeFile(midnight, dark: false),
      });
      final loaded = loader.load([
        _installed(_manifest('tests.midnight', themes: [_midnight])),
      ]);
      expect(loaded.themes, isEmpty);
      expect(loaded.problems.single.message, contains('dark'));
    });

    test('two extensions keep their own keys', () {
      final loader = _loaderOver({
        '/one/themes/midnight.json': _themeFile(midnight, dark: true),
        '/two/themes/midnight.json': _themeFile(midnight, dark: true),
      });
      final loaded = loader.load([
        _installed(_manifest('tests.one', themes: [_midnight]), root: '/one'),
        _installed(_manifest('tests.two', themes: [_midnight]), root: '/two'),
      ]);
      expect(loaded.themes.map((theme) => theme.key), [
        'tests.one/midnight',
        'tests.two/midnight',
      ]);
    });
  });

  group('the app paints with the theme the user chose', () {
    late ProviderContainer container;
    late InMemorySettingsStore store;

    ProviderContainer build({
      List<InstalledExtension> installed = const <InstalledExtension>[],
      Map<String, String> files = const <String, String>{},
    }) {
      store = InMemorySettingsStore();
      final made = ProviderContainer.test(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          contributionLoaderProvider.overrideWithValue(_loaderOver(files)),
        ],
      );
      made.read(installedExtensionsProvider.notifier).replace(installed);
      return made;
    }

    test('nothing installed leaves the app with its own colours', () {
      container = build();
      final theme = container.read(appThemeProvider);
      expect(theme.isContributed, isFalse);
      expect(theme.mode, ThemeMode.dark);
      expect(theme.dark.extension<CfColors>(), CfColors.dark);
    });

    test('choosing a contributed theme repaints, with no restart', () async {
      container = build(
        installed: [
          _installed(_manifest('tests.midnight', themes: [_midnight])),
        ],
        files: {'/ext/themes/midnight.json': _themeFile(midnight, dark: true)},
      );
      expect(container.read(appThemeProvider).isContributed, isFalse);

      await container
          .read(settingsControllerProvider.notifier)
          .setThemeExtension('tests.midnight/midnight');

      final theme = container.read(appThemeProvider);
      expect(theme.isContributed, isTrue);
      expect(theme.contributed, 'tests.midnight/midnight');
      expect(theme.mode, ThemeMode.dark);
      final painted = theme.dark.extension<CfColors>()!;
      expect(painted.surfaceBase, const Color(0xFF101820));
      expect(painted.accentEmber, const Color(0xFF7FB3FF));
      // The editor's palette comes from the same object, so the page
      // follows without being told separately.
      expect(theme.dark.scaffoldBackgroundColor, const Color(0xFF101820));
      expect(store.load().themeExtension, 'tests.midnight/midnight');
    });

    test('switching the extension off puts the app back, at once', () async {
      final extension = _manifest('tests.midnight', themes: [_midnight]);
      container = build(
        installed: [_installed(extension)],
        files: {'/ext/themes/midnight.json': _themeFile(midnight, dark: true)},
      );
      await container
          .read(settingsControllerProvider.notifier)
          .setThemeExtension('tests.midnight/midnight');
      expect(container.read(appThemeProvider).isContributed, isTrue);

      container.read(installedExtensionsProvider.notifier).replace([
        _installed(extension, state: ExtensionState.disabled),
      ]);

      final theme = container.read(appThemeProvider);
      expect(theme.isContributed, isFalse);
      expect(theme.dark.extension<CfColors>(), CfColors.dark);
      // The choice is kept: switching the extension on brings it back.
      expect(store.load().themeExtension, 'tests.midnight/midnight');
    });

    test('a light theme fixes the mode to light', () async {
      final day = CfColors.light.copyWith(surfaceBase: const Color(0xFFFFFDF7));
      container = build(
        installed: [
          _installed(
            _manifest(
              'tests.day',
              themes: [
                const ThemeContribution(
                  id: 'day',
                  label: 'Day',
                  dark: false,
                  path: 'themes/day.json',
                ),
              ],
            ),
          ),
        ],
        files: {'/ext/themes/day.json': _themeFile(day, dark: false)},
      );
      await container
          .read(settingsControllerProvider.notifier)
          .setThemeExtension('tests.day/day');
      final theme = container.read(appThemeProvider);
      expect(theme.mode, ThemeMode.light);
      expect(
        theme.light.extension<CfColors>()!.surfaceBase,
        const Color(0xFFFFFDF7),
      );
    });

    test(
      'a key naming nothing installed is kept and simply not found',
      () async {
        container = build();
        await container
            .read(settingsControllerProvider.notifier)
            .setThemeExtension('tests.gone/midnight');
        expect(container.read(appThemeProvider).isContributed, isFalse);
        expect(store.load().themeExtension, 'tests.gone/midnight');
      },
    );
  });

  group('the loader reads the other four kinds', () {
    final everything = _manifest(
      'tests.kit',
      snippets: [_pythonSnippets],
      keymaps: [_keys],
      fileIcons: [_icons],
      languages: [_toml],
    );

    Map<String, String> files() => {
      '/ext/snippets/python.json': _snippetFile(),
      '/ext/keymaps/vim.json': _keymapFile([
        ['Mod-Alt-s', 'save'],
      ]),
      '/ext/icons/icons.json': _iconFile(),
      '/ext/languages/toml.json': _languageFile(),
    };

    test('snippets, a keymap, icons and a language all arrive', () {
      final loader = _loaderOver(files());
      final loaded = loader.load([_installed(everything)]);

      expect(loaded.problems, isEmpty);
      expect(loaded.isEmpty, isFalse);
      expect(loaded.snippets.single.language, 'python');
      expect(loaded.snippetsFor('python').single.prefix, 'def');
      expect(loaded.snippetsFor('dart'), isEmpty);
      expect(loaded.keymaps.single.key, 'tests.kit/vim');
      expect(loaded.bindings().single.key, 'Mod-Alt-s');
      expect(loaded.iconSets.single.label, 'Round icons');
      expect(loaded.iconSetFor('tests.kit/round'), isNotNull);
      expect(loaded.iconSetFor('tests.kit/none'), isNull);
      expect(loaded.languages.single.id, 'toml');
      expect(loaded.languages.single.extensions, ['toml']);
      expect(loaded.languages.single.spec.lineComment, '#');
    });

    test('an asset is found inside the extension that carries it', () {
      final loader = _loaderOver(files());
      final set = loader.load([_installed(everything)]).iconSets.single;
      expect(set.root, '/ext');
      expect(set.pathOf('icons/vue.png'), '/ext/icons/vue.png');
      expect(set.file.forName('App.vue')?.asset, 'icons/vue.png');
      expect(set.file.forName('Dockerfile')?.glyph, 'config');
      expect(set.file.forName('notes.md'), isNull);
    });

    test('one unreadable file does not take the others with it', () {
      final broken = files();
      broken['/ext/keymaps/vim.json'] = '{"schema": 1, "bindings": []}';
      broken.remove('/ext/languages/toml.json');
      final loader = _loaderOver(broken);
      final loaded = loader.load([_installed(everything)]);

      expect(loaded.snippets, hasLength(1));
      expect(loaded.iconSets, hasLength(1));
      expect(loaded.keymaps, isEmpty);
      expect(loaded.languages, isEmpty);
      expect(loaded.problems, hasLength(2));
      expect(
        loaded.problems.map((problem) => problem.message),
        containsAll(<Matcher>[
          contains('binds nothing'),
          contains('does not carry languages/toml.json'),
        ]),
      );
    });

    test('two extensions both add to one language', () {
      final other = _manifest('tests.more', snippets: [_pythonSnippets]);
      final loader = _loaderOver({
        ...files(),
        '/other/snippets/python.json': _snippetFile(prefix: 'cls'),
      });
      final loaded = loader.load([
        _installed(everything),
        _installed(other, root: '/other'),
      ]);
      expect(loaded.snippetsFor('python').map((snippet) => snippet.prefix), [
        'def',
        'cls',
      ]);
    });
  });

  group('what the explorer and the editor are given', () {
    late ProviderContainer container;
    late InMemorySettingsStore store;

    ProviderContainer build({
      List<InstalledExtension> installed = const <InstalledExtension>[],
      Map<String, String> files = const <String, String>{},
    }) {
      store = InMemorySettingsStore();
      final made = ProviderContainer.test(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          contributionLoaderProvider.overrideWithValue(_loaderOver(files)),
        ],
      );
      made.read(installedExtensionsProvider.notifier).replace(installed);
      return made;
    }

    test('no icon set chosen leaves the app\'s own glyphs alone', () {
      container = build(
        installed: [
          _installed(_manifest('tests.kit', fileIcons: [_icons])),
        ],
        files: {'/ext/icons/icons.json': _iconFile()},
      );
      expect(container.read(fileIconResolverProvider), isNull);
    });

    test('the chosen set answers only for the names it knows', () async {
      container = build(
        installed: [
          _installed(_manifest('tests.kit', fileIcons: [_icons])),
        ],
        files: {'/ext/icons/icons.json': _iconFile()},
      );
      await container
          .read(settingsControllerProvider.notifier)
          .setIconExtension('tests.kit/round');

      final resolve = container.read(fileIconResolverProvider);
      expect(resolve, isNotNull);
      expect(resolve!('App.vue')?.asset, '/ext/icons/vue.png');
      expect(resolve('Dockerfile')?.icon, CfFileGlyphs.config);
      expect(resolve('notes.md'), isNull);
      // A glyph this build does not have falls through to the app's own
      // rather than drawing a hole.
      expect(resolve('odd.txt'), isNull);
      expect(store.load().iconExtension, 'tests.kit/round');
    });

    test('a set that is no longer installed simply does not answer', () async {
      container = build();
      await container
          .read(settingsControllerProvider.notifier)
          .setIconExtension('tests.gone/round');
      expect(container.read(fileIconResolverProvider), isNull);
      expect(store.load().iconExtension, 'tests.gone/round');
    });

    test('the editor is told the snippets, the keys and the languages', () {
      container = build(
        installed: [
          _installed(
            _manifest(
              'tests.kit',
              snippets: [_pythonSnippets],
              keymaps: [_keys],
              languages: [_toml],
            ),
          ),
        ],
        files: {
          '/ext/snippets/python.json': _snippetFile(),
          '/ext/keymaps/vim.json': _keymapFile([
            ['Mod-Alt-s', 'save'],
            ['Mod-f', 'problems'],
          ]),
          '/ext/languages/toml.json': _languageFile(),
        },
      );

      final editor = container.read(editorContributionsProvider);
      expect(editor.isEmpty, isFalse);
      expect(editor.snippets['python']!.single.prefix, 'def');
      expect(editor.keymap, {'Mod-Alt-s': 'save', 'Mod-f': 'problems'});
      expect(editor.languages.single.id, 'toml');

      // Taking one of CodeForge's keys is allowed, and reported.
      final resolved = container.read(resolvedKeymapProvider);
      expect(resolved.notes.single.kind, KeymapNoteKind.replaced);
      expect(resolved.notes.single.replaced, 'find');
    });

    test('two keymaps that disagree leave the key to nobody', () {
      container = build(
        installed: [
          _installed(_manifest('tests.one', keymaps: [_keys])),
          _installed(_manifest('tests.two', keymaps: [_keys]), root: '/two'),
        ],
        files: {
          '/ext/keymaps/vim.json': _keymapFile([
            ['Mod-Alt-s', 'save'],
          ]),
          '/two/keymaps/vim.json': _keymapFile([
            ['Mod-Alt-s', 'palette'],
          ]),
        },
      );

      expect(container.read(editorContributionsProvider).keymap, isEmpty);
      final contested = container.read(resolvedKeymapProvider).contested;
      expect(contested.single.key, 'Mod-Alt-s');
      expect(contested.single.claims, hasLength(2));
    });

    test('nothing contributed is nothing sent', () {
      container = build();
      expect(
        container.read(editorContributionsProvider),
        same(EditorContributions.none),
      );
      expect(container.read(resolvedKeymapProvider), same(ResolvedKeymap.none));
    });

    test('the page is sent word lists, never a pattern and never code', () {
      container = build(
        installed: [
          _installed(
            _manifest(
              'tests.kit',
              snippets: [_pythonSnippets],
              keymaps: [_keys],
              languages: [_toml],
            ),
          ),
        ],
        files: {
          '/ext/snippets/python.json': _snippetFile(),
          '/ext/keymaps/vim.json': _keymapFile([
            ['Mod-Alt-s', 'save'],
          ]),
          '/ext/languages/toml.json': _languageFile(),
        },
      );

      final payload = container.read(editorContributionsProvider).toPayload();
      // The shape editor/src/protocol/validate.ts checks.
      expect(payload['snippets'], [
        {
          'language': 'python',
          'items': [
            {
              'prefix': 'def',
              'label': 'function',
              'description': 'A function with a body.',
              // The lines as one body, tabs and fields as written.
              'body': 'def \${name}():\n\t\${body}',
            },
          ],
        },
      ]);
      expect(payload['keymap'], [
        {'key': 'Mod-Alt-s', 'command': 'save'},
      ]);
      final languages = payload['languages']! as List<Object?>;
      final language = languages.single! as Map<String, Object?>;
      final spec = language['spec']! as Map<String, Object?>;
      expect(language['key'], 'tests.kit/toml');
      expect(language['label'], 'TOML');
      expect(spec['name'], 'toml');
      expect(spec['keywords'], ['true', 'false']);
      expect(spec['lineComment'], '#');
      expect(spec['strings'], [
        {'start': '"', 'end': '"', 'escape': '\\'},
      ]);
      expect(spec['indent'], {'unit': 2});
      // Nothing in the payload is a pattern or a path.
      expect(jsonEncode(payload), isNot(contains('/ext/')));
    });

    test('a contributed language only takes a file the editor leaves', () {
      container = build(
        installed: [
          _installed(_manifest('tests.kit', languages: [_toml])),
        ],
        files: {'/ext/languages/toml.json': _languageFile()},
      );
      final editor = container.read(editorContributionsProvider);
      ContributedLanguage? forFile(String path) =>
          editor.languageFor(path, language: 'plaintext', largeFile: false);

      expect(forFile('app/Config.TOML')?.key, 'tests.kit/toml');
      expect(forFile('deep/path/pyproject.toml')?.key, 'tests.kit/toml');
      expect(forFile('notes.md'), isNull);
      // No extension at all, a trailing dot, and a dotfile.
      expect(forFile('toml'), isNull);
      expect(forFile('archive.toml.'), isNull);
      expect(forFile('.toml'), isNull);
      // A language the editor has stays its own, whatever is installed.
      expect(
        editor.languageFor('main.py', language: 'python', largeFile: false),
        isNull,
      );
      // Size beats colour: a file held as plain text stays plain.
      expect(
        editor.languageFor('big.toml', language: 'plaintext', largeFile: true),
        isNull,
      );
    });

    test('nothing contributed is an empty payload, not a missing one', () {
      container = build();
      expect(container.read(editorContributionsProvider).toPayload(), {
        'snippets': <Object?>[],
        'keymap': <Object?>[],
        'languages': <Object?>[],
      });
    });
  });
}
