/// Accessibility gates (docs/phases/PHASE_1_PLAN.md §4):
///  * G3 — text scale 1.3 on every route at every gate size without overflow
///    (any RenderFlex overflow fails the test).
///  * G7 — every tappable element is labelled and offers a ≥ 48 dp target.
/// TalkBack itself is spot-checked by hand at phase exit; everything a
/// machine can check is asserted here.
library;

import 'dart:async';

import 'package:codeforge/application/documents/document_controller.dart';
import 'package:codeforge/application/editor/find_controller.dart';
import 'package:codeforge/application/git/git_panel_controller.dart';
import 'package:codeforge/core/editor/large_files.dart';
import 'package:codeforge/core/errors/failure.dart';
import 'package:codeforge/core/files/workspace_location.dart';
import 'package:codeforge/core/git/git_models.dart';
import 'package:codeforge/design_system/components/dialogs.dart';
import 'package:codeforge/design_system/components/file_tree.dart';
import 'package:codeforge/design_system/components/workbench_chrome.dart';
import 'package:codeforge/design_system/tokens/geometry.dart';
import 'package:codeforge/features/settings/about_screen.dart';
import 'package:codeforge/features/settings/appearance_screen.dart';
import 'package:codeforge/features/settings/developer/log_viewer_screen.dart';
import 'package:codeforge/features/settings/extensions_screen.dart';
import 'package:codeforge/features/settings/source_control_settings_screen.dart';
import 'package:codeforge/features/workbench/panels/editor_pane.dart';
import 'package:codeforge/services/settings/settings_model.dart';
import 'package:codeforge/services/shell/shell_state.dart';
import 'package:codeforge/services/storage/session_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/extension_samples.dart';
import '../support/fake_storage_broker.dart';
import '../support/memory_file_service.dart';
import '../support/memory_project_storage.dart';
import '../support/scripted_extension_service.dart';
import '../support/scripted_git_service.dart';
import 'test_harness.dart';
import 'workbench_dialogs.dart';

/// The G3 gate surfaces (same as workbench_layout_test).
const List<(double, double)> _gateSizes = [
  (360, 800),
  (412, 915),
  (800, 1280),
  (1280, 800),
  (800, 360),
];

final class _Scenario {
  const _Scenario(this.name, this.shell, {this.settings});

  final String name;
  final ShellState shell;
  final AppSettings? settings;
}

const List<_Scenario> _scenarios = [
  _Scenario('first-run home + welcome', ShellState(), settings: AppSettings()),
  _Scenario('home', ShellState()),
  _Scenario(
    'workspace + terminal',
    ShellState(lastRoute: '/workspace', terminalStop: TerminalStop.half),
  ),
  _Scenario('settings', ShellState(lastRoute: '/settings')),
];

const _settings = _Scenario('settings', ShellState(lastRoute: '/settings'));
const _workspace = _Scenario('workspace', ShellState(lastRoute: '/workspace'));

/// The workbench with the Source control panel over a repository with
/// work in every group, its branches and its history open (Phase 7 W4).
Future<void> _pumpSourceControl(WidgetTester tester) async {
  final git = ScriptedGitService(
    status: const GitStatus(
      branch: GitBranchState(
        head: 'feature/login',
        oid: 'a1b2c3d4e5f6a7b8c9d0a1b2c3d4e5f6a7b8c9d0',
        upstream: 'origin/feature/login',
        ahead: 2,
        behind: 1,
      ),
      files: [
        GitFileStatus(
          path: 'lib/login.dart',
          kind: GitEntryKind.tracked,
          index: GitChange.modified,
        ),
        GitFileStatus(
          path: 'lib/app.dart',
          kind: GitEntryKind.tracked,
          workTree: GitChange.modified,
        ),
        GitFileStatus(path: 'new.dart', kind: GitEntryKind.untracked),
        GitFileStatus(
          path: 'README.md',
          kind: GitEntryKind.conflicted,
          conflict: GitConflict.bothModified,
        ),
      ],
    ),
  );
  git.branchesValue = [
    GitBranch(
      name: 'feature/login',
      ref: 'refs/heads/feature/login',
      kind: GitBranchKind.local,
      oid: 'b' * 40,
      current: true,
      subject: 'Add the login screen',
    ),
    GitBranch(
      name: 'main',
      ref: 'refs/heads/main',
      kind: GitBranchKind.local,
      oid: 'c' * 40,
      subject: 'Move the greeting into its own file',
    ),
  ];
  git.commits = [
    GitCommit(
      hash: 'a' * 40,
      parents: const [],
      authorName: 'Ada Lovelace',
      authorEmail: 'ada@example.com',
      authoredAt: DateTime.utc(2026, 11, 5, 14, 3),
      subject: 'Add the login screen',
    ),
  ];
  git.identityValue = const GitIdentity(
    name: 'Ada Lovelace',
    email: 'ada@example.com',
  );
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    TestHarness(
      shell: const ShellState(
        lastRoute: '/workspace',
        activity: ShellActivity.git,
      ),
      git: git,
    ).app(),
  );
  await tester.pumpAndSettle();
  // On a phone the panel opens as a sheet from the activity bar.
  if (find.byKey(const ValueKey('git_panel')).evaluate().isEmpty) {
    await tester.tap(find.byKey(const ValueKey('activity_git')));
    await tester.pumpAndSettle();
  }
  final container = ProviderScope.containerOf(
    tester.element(find.byType(EditorPane)),
    listen: false,
  );
  final panel = container.read(gitPanelControllerProvider.notifier);
  panel.toggle(GitPanelSection.branches);
  panel.toggle(GitPanelSection.history);
  await tester.pumpAndSettle();
}

Future<void> _pump(WidgetTester tester, _Scenario scenario) async {
  // A fresh container per pump: a replaced ProviderScope keeps the old one.
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    TestHarness(settings: scenario.settings, shell: scenario.shell).app(),
  );
  await tester.pumpAndSettle();
}

const _lostUri =
    'content://com.android.externalstorage.documents/tree/primary%3Alost';

/// Home with recents in every status (Phase 3 W3): a project, one whose
/// folder is gone, a folder and a folder no longer granted, each with a
/// long name.
Future<void> _pumpHomeWithRecents(WidgetTester tester) async {
  const project = ProjectLocation(
    id: 'project-a',
    name: 'a-project-with-a-rather-long-name',
    folder: 'a-project-with-a-rather-long-name',
  );
  const gone = ProjectLocation(id: 'project-g', name: 'gone', folder: 'gone');
  const folder = FolderLocation(
    treeUri:
        'content://com.android.externalstorage.documents/tree/'
        'primary%3ADocuments%2Fa-folder-with-a-rather-long-name',
    name: 'a-folder-with-a-rather-long-name',
  );
  const lost = FolderLocation(treeUri: _lostUri, name: 'lost');
  final sessions = MemorySessionStore();
  for (final workspace in <WorkspaceLocation>[project, gone, folder, lost]) {
    await sessions.touchWorkspace(
      workspace,
      displayPath: displayPathOf(workspace),
    );
  }
  final broker = FakeStorageBroker()
    ..addTree(folder.treeUri, folder.name)
    ..addTree(_lostUri, 'lost', grant: false);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    TestHarness(
      sessionStore: sessions,
      broker: broker,
      projects: MemoryProjectStorage()..add(project.folder),
    ).app(),
  );
  await tester.pumpAndSettle();
  // Home is a lazy list: on short screens the recents are below what it
  // builds until it scrolls there.
  final recents = find.byKey(const ValueKey('recents'));
  await tester.scrollUntilVisible(
    recents,
    120,
    scrollable: find
        .ancestor(
          of: find.byKey(const ValueKey('new_project')),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
  expect(recents, findsOneWidget);
  expect(find.byKey(const ValueKey('recent_project-a')), findsOneWidget);
}

/// Let the shell's debounced persistence timer fire before teardown.
Future<void> _flush(WidgetTester tester) =>
    tester.pump(const Duration(milliseconds: 500));

typedef _SettingsPage = ({String title, Type screen});

const List<_SettingsPage> _settingsPages = [
  (title: 'Appearance', screen: AppearanceScreen),
  (title: 'About CodeForge', screen: AboutScreen),
  // Settings → Source control (Phase 7 W2).
  (title: 'Source control', screen: SourceControlSettingsScreen),
  // Settings → Developer (Phase 3 W6).
  (title: 'Log viewer', screen: LogViewerScreen),
  // Settings → Extensions (Phase 8 W4), with nothing installed.
  (title: 'Extensions', screen: ExtensionsScreen),
];

/// Settings → Extensions over a device with one of every state (Phase 8
/// W4): a failed one, one for another version, one waiting for an answer
/// and two that work, with grants that can be taken back and an installer
/// that offers its button.
Future<void> _pumpExtensions(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpWidget(
    TestHarness(
      shell: const ShellState(lastRoute: '/settings'),
      extensions: sampleExtensions,
      extensionService: ScriptedExtensionService(
        installed: sampleExtensions,
        // The picked file has to be one this service can read, or the
        // review dialog never opens and there is nothing to picture.
        packages: const {pickedPath: pickedManifest},
      ),
      extensionFilePicker: () async => const Ok<String?>(pickedPath),
    ).app(),
  );
  await tester.pumpAndSettle();
  final tile = find.byKey(const ValueKey('settings_extensions'));
  await tester.scrollUntilVisible(
    tile,
    120,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
  expect(find.byType(ExtensionsScreen), findsOneWidget);
}

/// Settings scrolled to its Privacy section (Phase 3 W1): the backup row.
Future<void> _pumpPrivacy(WidgetTester tester) async {
  await _pump(tester, _settings);
  final backup = find.byKey(const ValueKey('settings_backup'));
  await tester.scrollUntilVisible(
    backup,
    120,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(backup);
  await tester.pumpAndSettle();
  expect(backup, findsOneWidget);
}

Future<void> _openSettingsPage(WidgetTester tester, _SettingsPage page) async {
  await _pump(tester, _settings);
  final tile = find.text(page.title);
  await tester.scrollUntilVisible(
    tile,
    120,
    scrollable: find.byType(Scrollable).first,
  );
  // Built is not the same as on screen (lists build ahead of the viewport):
  // bring the tile fully into view before tapping, then prove the
  // destination really opened, so a missed tap cannot make a check vacuous.
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
  expect(
    find.byType(page.screen),
    findsOneWidget,
    reason: 'opened ${page.title}',
  );
}

Future<void> _openPalette(WidgetTester tester) async {
  await _pump(tester, _workspace);
  await tester.tap(find.byKey(const ValueKey('palette_button')));
  await tester.pumpAndSettle();
}

bool _insideMaterialButton(Element element) {
  var inside = false;
  element.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    // Material buttons pad their own tap target outside the InkWell; the
    // stock guideline below measures those through their semantics node.
    if (widget is ButtonStyleButton || widget is SegmentedButton<Object?>) {
      inside = true;
      return false;
    }
    return true;
  });
  return inside;
}

/// The status strip is a 24 dp information bar (UI_DESIGN_SYSTEM.md,
/// *Chrome metrics*), not a control surface. Its chips are shortcuts to
/// actions that each have a ≥ 48 dp control of their own — the activity
/// bar's Source control item for the branch chip (Phase 7 W4), the Run
/// panel for the run chip, the palette's *Show Problems* for the problems
/// chip, Settings for the language server's restart — so the direct sweep
/// below skips them. A chip fills the bar's height, so the whole cell is
/// the target, and the bar lies on the bottom edge of the screen, where
/// Flutter's own guideline stops measuring. Their labels are still
/// checked by the stock guidelines, and the tests of each feature prove
/// the shortcut works.
bool _insideStatusStrip(Element element) {
  var inside = false;
  element.visitAncestorElements((ancestor) {
    if (ancestor.widget is CfStatusStrip) {
      inside = true;
      return false;
    }
    return true;
  });
  return inside;
}

String _describe(Element element) {
  final key = element.widget.key;
  if (key is ValueKey<String>) return key.value;
  // Unkeyed InkWells (e.g. inside CfIconButton): name the nearest keyed or
  // tooltipped ancestor a few levels up.
  String? owner;
  var depth = 0;
  element.visitAncestorElements((ancestor) {
    final widget = ancestor.widget;
    final ancestorKey = widget.key;
    if (ancestorKey is ValueKey<String>) {
      owner = ancestorKey.value;
    } else if (widget is Tooltip && widget.message != null) {
      owner = 'tooltip "${widget.message}"';
    }
    return owner == null && ++depth < 8;
  });
  if (owner != null) return owner!;
  String? text;
  void visit(Element child) {
    if (text != null) return;
    final widget = child.widget;
    if (widget is Text && widget.data != null) {
      text = widget.data;
      return;
    }
    child.visitChildren(visit);
  }

  element.visitChildren(visit);
  return text != null ? '"$text"' : element.widget.toStringShort();
}

/// Flutter's stock guidelines plus a stricter size sweep. The stock
/// androidTapTargetGuideline skips any target that touches the edge of a
/// scrollable or of the screen (it might be partially scrolled away) —
/// which would exempt every tab, tree row, palette row and the top bar —
/// so every enabled InkWell is also measured directly.
Future<void> _expectAccessibleTargets(WidgetTester tester) async {
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));

  final failures = <String>[];
  final inkWells = find.byWidgetPredicate(
    (widget) => widget is InkWell && widget.onTap != null,
  );
  for (final element in inkWells.evaluate()) {
    if (_insideMaterialButton(element) || _insideStatusStrip(element)) {
      continue;
    }
    final size = (element.renderObject! as RenderBox).size;
    const min = CfSpacing.minTouchTarget - 0.01;
    if (size.width < min || size.height < min) {
      failures.add(
        '${_describe(element)}: '
        '${size.width.toStringAsFixed(1)}x${size.height.toStringAsFixed(1)}',
      );
    }
  }
  expect(failures, isEmpty, reason: 'tap targets below 48x48 dp');
}

void main() {
  group('G3 text scale 1.3', () {
    for (final scenario in _scenarios) {
      testWidgets('${scenario.name}: no overflow at any gate size', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = 1.3;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        for (final (width, height) in _gateSizes) {
          setSurface(tester, width, height);
          await _pump(tester, scenario);
          expect(
            tester.takeException(),
            isNull,
            reason: '${scenario.name} at ${width.toInt()}x${height.toInt()}',
          );
        }
        await _flush(tester);
      });
    }

    testWidgets('source control panel: no overflow at any gate size', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (width, height) in _gateSizes) {
        setSurface(tester, width, height);
        await _pumpSourceControl(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'source control at ${width.toInt()}x${height.toInt()}',
        );
      }
      await _flush(tester);
    });

    testWidgets('settings privacy: no overflow at any gate size', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (width, height) in _gateSizes) {
        setSurface(tester, width, height);
        await _pumpPrivacy(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'privacy at ${width.toInt()}x${height.toInt()}',
        );
      }
      await _flush(tester);
    });

    testWidgets('home with recents: no overflow at any gate size', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (width, height) in _gateSizes) {
        setSurface(tester, width, height);
        await _pumpHomeWithRecents(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'home with recents at ${width.toInt()}x${height.toInt()}',
        );
      }
      await _flush(tester);
    });

    testWidgets('settings sub-pages and palette: no overflow at any size', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (width, height) in _gateSizes) {
        setSurface(tester, width, height);
        final at = '${width.toInt()}x${height.toInt()}';
        for (final page in _settingsPages) {
          await _openSettingsPage(tester, page);
          expect(
            tester.takeException(),
            isNull,
            reason: '${page.title} at $at',
          );
        }
        await _openPalette(tester);
        expect(tester.takeException(), isNull, reason: 'palette at $at');
      }
      await _flush(tester);
    });

    testWidgets('extensions, one row in every state: no overflow', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      for (final (width, height) in _gateSizes) {
        setSurface(tester, width, height);
        await _pumpExtensions(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'extensions at ${width.toInt()}x${height.toInt()}',
        );
      }
      await _flush(tester);
    });
  });

  group('G7 labels and 48 dp targets', () {
    for (final scenario in _scenarios) {
      for (final (width, height) in _gateSizes) {
        testWidgets('${scenario.name} at ${width.toInt()}x${height.toInt()}', (
          tester,
        ) async {
          final semantics = tester.ensureSemantics();
          setSurface(tester, width, height);
          await _pump(tester, scenario);
          await _expectAccessibleTargets(tester);
          await _flush(tester);
          semantics.dispose();
        });
      }
    }

    for (final (width, height) in _gateSizes) {
      testWidgets('home with recents at ${width.toInt()}x${height.toInt()}', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        setSurface(tester, width, height);
        await _pumpHomeWithRecents(tester);
        await _expectAccessibleTargets(tester);
        await _flush(tester);
        semantics.dispose();
      });
    }

    testWidgets('workbench chrome is actually covered by the sweep', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 1280, 800);
      await _pump(tester, _workspace);
      // Docked explorer rows, an open tab with its close button, top bar.
      expect(find.byType(CfTreeRow), findsWidgets);
      expect(find.byType(CfTabStrip), findsOneWidget);
      expect(find.byKey(const ValueKey('tab_close_main.js')), findsOneWidget);
      expect(find.byKey(const ValueKey('terminal_toggle')), findsOneWidget);
      await _expectAccessibleTargets(tester);
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets('large-file banner (W7)', (tester) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      final harness = TestHarness(
        shell: const ShellState(lastRoute: '/workspace'),
        files: MemoryFileService()
          ..putText('big.js', 'x' * (plainTextAboveChars + 1)),
      );
      await tester.pumpWidget(harness.app());
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(EditorPane)),
        listen: false,
      );
      unawaited(
        container.read(documentControllerProvider.notifier).open('big.js'),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('large_file_notice')), findsOneWidget);
      await _expectAccessibleTargets(tester);
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets('find and replace bar (G8)', (tester) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      await _pump(tester, _workspace);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(EditorPane)),
        listen: false,
      );
      unawaited(
        container.read(findControllerProvider.notifier).open(replace: true),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('find_query')), 'lang');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('find_replace_all')), findsOneWidget);
      await _expectAccessibleTargets(tester);
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets('dialogs and the file menu (G8)', (tester) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      await _pump(tester, _workspace);
      for (final dialog in [...workbenchDialogs, ...homeDialogs]) {
        unawaited(dialog.open(tester.element(find.byType(EditorPane))));
        await tester.pumpAndSettle();
        expect(
          find.byKey(ValueKey(dialog.confirm)),
          findsOneWidget,
          reason: dialog.name,
        );
        await _expectAccessibleTargets(tester);
        Navigator.of(tester.element(find.byType(CfAlertDialog))).pop();
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byKey(const ValueKey('editor_menu')));
      await tester.pumpAndSettle();
      final newFile = find.byKey(const ValueKey('menu_new_file'));
      expect(newFile, findsOneWidget);
      await _expectAccessibleTargets(tester);
      Navigator.of(tester.element(newFile)).pop();
      await tester.pumpAndSettle();

      // The toolbar keys, from Settings > Appearance.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(TestHarness().wrap(const AppearanceScreen()));
      await tester.pumpAndSettle();
      final tile = find.byKey(const ValueKey('toolbar_keys_tile'));
      await tester.scrollUntilVisible(tile, 200);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('toolbar_keys_save')), findsOneWidget);
      await _expectAccessibleTargets(tester);
      Navigator.of(tester.element(find.byType(CfAlertDialog))).pop();
      await tester.pumpAndSettle();
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets("the explorer's menu (Phase 3 W4)", (tester) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 1280, 800);
      await _pump(tester, _workspace);
      await tester.longPress(find.byKey(const ValueKey('tree_main.js')));
      await tester.pumpAndSettle();
      final rename = find.byKey(const ValueKey('explorer_menu_rename'));
      expect(rename, findsOneWidget);
      expect(
        find.byKey(const ValueKey('explorer_menu_delete')),
        findsOneWidget,
      );
      await _expectAccessibleTargets(tester);
      Navigator.of(tester.element(rename)).pop();
      await tester.pumpAndSettle();
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets("a recent's actions, for a project and a lost folder (W3)", (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      await _pumpHomeWithRecents(tester);
      const lost = FolderLocation(treeUri: _lostUri, name: 'lost');
      for (final (id, action) in [
        ('project-a', 'recent_delete'),
        (lost.id, 'recent_reconnect'),
      ]) {
        final menu = find.byKey(ValueKey('recent_menu_$id'));
        await tester.ensureVisible(menu);
        await tester.pumpAndSettle();
        await tester.tap(menu);
        await tester.pumpAndSettle();
        final item = find.byKey(ValueKey(action));
        expect(item, findsOneWidget, reason: id);
        await _expectAccessibleTargets(tester);
        Navigator.of(tester.element(item)).pop();
        await tester.pumpAndSettle();
      }
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets('settings: privacy (Phase 3 W1)', (tester) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      await _pumpPrivacy(tester);
      await _expectAccessibleTargets(tester);
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets('settings sub-pages', (tester) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      for (final page in _settingsPages) {
        await _openSettingsPage(tester, page);
        await _expectAccessibleTargets(tester);
      }
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets('settings: extensions, and what one may do (Phase 8 W4)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      await _pumpExtensions(tester);
      await _expectAccessibleTargets(tester);

      // The dialog that asks for a permission is part of the screen: it
      // is where the only irreversible answer on it is given.
      await tester.tap(find.byKey(const ValueKey('extensions_install')));
      await tester.pumpAndSettle();
      final dialog = find.byKey(const ValueKey('extension_grant_dialog'));
      expect(dialog, findsOneWidget);
      await _expectAccessibleTargets(tester);
      Navigator.of(tester.element(dialog)).pop();
      await tester.pumpAndSettle();
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets('command palette', (tester) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      await _openPalette(tester);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is InkWell &&
              widget.key is ValueKey<String> &&
              (widget.key! as ValueKey<String>).value.startsWith('palette_'),
        ),
        findsWidgets,
      );
      await _expectAccessibleTargets(tester);
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets('go to file', (tester) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      await _openPalette(tester);
      await tester.enterText(
        find.byKey(const ValueKey('palette_input')),
        'go to file',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('palette_file.goTo')));
      await tester.pumpAndSettle();
      // Every match is one node: its name and its folder, and the tap.
      expect(find.bySemanticsLabel('greeting.dart, in src'), findsOneWidget);
      await _expectAccessibleTargets(tester);
      await _flush(tester);
      semantics.dispose();
    });

    // The status strip's branch chip is a shortcut into this panel, not a
    // control of its own: the sweep skips the 24 dp strip (see
    // _insideStatusStrip), git_chip_test proves the chip's words and
    // colour, and git_panel_test proves the tap opens the panel — which
    // the activity bar also does, at 48 dp.
    testWidgets('the Source control panel (Phase 7 W4)', (tester) async {
      final semantics = tester.ensureSemantics();
      for (final (width, height) in [(412.0, 915.0), (1280.0, 800.0)]) {
        setSurface(tester, width, height);
        await _pumpSourceControl(tester);
        expect(find.byKey(const ValueKey('git_panel')), findsOneWidget);
        expect(
          find.byKey(const ValueKey('git_file_lib/login.dart')),
          findsOneWidget,
        );
        await _expectAccessibleTargets(tester);
      }
      await _flush(tester);
      semantics.dispose();
    });

    testWidgets('settings switch row is one labelled node', (tester) async {
      final semantics = tester.ensureSemantics();
      setSurface(tester, 412, 915);
      await _pump(tester, _settings);
      // getSemantics walks up to the node the Switch is merged into. Two
      // rows have switches since Phase 3 W1 (motion and backup).
      final node = tester.getSemantics(
        find.descendant(
          of: find.byKey(const ValueKey('settings_reduced_motion')),
          matching: find.byType(Switch),
        ),
      );
      expect(
        node,
        isSemantics(
          hasTapAction: true,
          hasToggledState: true,
          isToggled: false,
        ),
      );
      expect(node.getSemanticsData().label, contains('Reduced motion'));
      await _flush(tester);
      semantics.dispose();
    });
  });
}
