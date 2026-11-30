/// Four extensions a device could really have (Phase 8 W4), shared by the
/// Extensions screen's widget tests, the accessibility gate and the
/// goldens so all three argue about the same device.
///
/// One of each state the screen sorts by: one running on granted
/// permissions, one that will not start until the user answers, one that
/// failed, and one built for another version of the app.
library;

import 'package:codeforge/core/extensions/extension_manifest.dart';
import 'package:codeforge/core/extensions/extension_state.dart';

/// A theme, on, asking for nothing: the simplest thing an extension is.
const InstalledExtension midnightTheme = InstalledExtension(
  manifest: ExtensionManifest(
    id: 'acme.midnight',
    version: '1.2.0',
    api: '1',
    displayName: 'Midnight',
    description: 'A quiet blue theme.',
    publisher: 'acme',
    engines: '>=0.1',
    main: null,
    contributes: ExtensionContributions(
      themes: [
        ThemeContribution(
          id: 'midnight',
          label: 'Midnight',
          dark: true,
          path: 'themes/midnight.json',
        ),
      ],
    ),
    permissions: <String>[],
    activationEvents: <String>[],
  ),
  entry: ExtensionEntry(
    id: 'acme.midnight',
    version: '1.2.0',
    state: ExtensionState.enabled,
  ),
  root: '/ext/acme.midnight',
  files: 3,
  bytes: 24576,
);

/// Snippets and a keymap, on, with both file permissions granted: the
/// row that can show a grant being taken back.
const InstalledExtension dartPack = InstalledExtension(
  manifest: ExtensionManifest(
    id: 'tools.dartpack',
    version: '0.4.1',
    api: '1',
    displayName: 'Dart Pack',
    description: 'Snippets and keys for Dart.',
    publisher: 'tools',
    engines: '>=0.1',
    main: null,
    contributes: ExtensionContributions(
      snippets: [
        SnippetContribution(language: 'dart', path: 'snippets/dart.json'),
      ],
      keymaps: [
        KeymapContribution(
          id: 'dartpack',
          label: 'Dart Pack keys',
          path: 'keymaps/dartpack.json',
        ),
      ],
    ),
    permissions: <String>['workspace.read', 'editor.write'],
    activationEvents: <String>[],
  ),
  entry: ExtensionEntry(
    id: 'tools.dartpack',
    version: '0.4.1',
    state: ExtensionState.enabled,
    grants: <String>{'workspace.read', 'editor.write'},
  ),
  root: '/ext/tools.dartpack',
  files: 5,
  bytes: 51200,
);

/// Installed, off, and waiting for an answer: it asks to change files.
const InstalledExtension tidyIcons = InstalledExtension(
  manifest: ExtensionManifest(
    id: 'tidy.icons',
    version: '2.0.0',
    api: '1',
    displayName: 'Tidy Icons',
    description: 'File icons for a tidy tree.',
    publisher: 'tidy',
    engines: '>=0.1',
    main: null,
    contributes: ExtensionContributions(
      fileIcons: [
        FileIconContribution(
          id: 'tidy',
          label: 'Tidy',
          path: 'icons/tidy.json',
        ),
      ],
    ),
    permissions: <String>['workspace.read', 'workspace.write'],
    activationEvents: <String>[],
  ),
  entry: ExtensionEntry(id: 'tidy.icons', version: '2.0.0'),
  root: '/ext/tidy.icons',
  files: 4,
  bytes: 32768,
);

/// It failed the last time it was read, and says why.
const InstalledExtension brokenLanguage = InstalledExtension(
  manifest: ExtensionManifest(
    id: 'odd.language',
    version: '0.1.0',
    api: '1',
    displayName: 'Odd Language',
    description: 'A language that does not load.',
    publisher: 'odd',
    engines: '>=0.1',
    main: null,
    contributes: ExtensionContributions(
      languages: [
        LanguageContribution(
          id: 'odd',
          label: 'Odd',
          path: 'languages/odd.json',
          extensions: <String>['.odd'],
        ),
      ],
    ),
    permissions: <String>[],
    activationEvents: <String>[],
  ),
  entry: ExtensionEntry(
    id: 'odd.language',
    version: '0.1.0',
    state: ExtensionState.failed,
    lastError: 'languages/odd.json: "tokens" is not a list',
  ),
  root: '/ext/odd.language',
  files: 2,
  bytes: 8192,
);

/// Built for an API this app does not have: kept, never started.
const InstalledExtension futureTooling = InstalledExtension(
  manifest: ExtensionManifest(
    id: 'future.tooling',
    version: '9.0.0',
    api: '2',
    displayName: 'Future Tooling',
    description: 'For a later CodeForge.',
    publisher: 'future',
    engines: '>=9.0',
    main: 'main.js',
    contributes: ExtensionContributions(
      commands: [
        CommandContribution(id: 'future.run', title: 'Run the future'),
      ],
    ),
    permissions: <String>['workspace.read'],
    activationEvents: <String>['onCommand:future.run'],
  ),
  entry: ExtensionEntry(
    id: 'future.tooling',
    version: '9.0.0',
    state: ExtensionState.incompatible,
  ),
  root: '/ext/future.tooling',
  files: 6,
  bytes: 65536,
);

/// A device with one of everything, in the order a register would hold
/// them — the screen is what sorts them.
const List<InstalledExtension> sampleExtensions = [
  midnightTheme,
  dartPack,
  tidyIcons,
  brokenLanguage,
  futureTooling,
];

/// A package on the device's storage, not installed yet: what the picker
/// hands back and the review dialog reads.
const ExtensionManifest pickedManifest = ExtensionManifest(
  id: 'acme.toolbelt',
  version: '1.0.0',
  api: '1',
  displayName: 'Toolbelt',
  description: 'Snippets for the everyday.',
  publisher: 'acme',
  engines: '>=0.1',
  main: null,
  contributes: ExtensionContributions(
    snippets: [
      SnippetContribution(language: 'dart', path: 'snippets/dart.json'),
    ],
  ),
  permissions: <String>['workspace.read'],
  activationEvents: <String>[],
);

/// Where that package sits, as a picker would name it.
const String pickedPath = '/storage/emulated/0/Download/toolbelt.cfext';
