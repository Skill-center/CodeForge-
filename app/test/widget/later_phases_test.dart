/// What the app still says is to come (Phase 3 W7, rewritten in Phase 8
/// W4): Settings and the workbench's panels name ROADMAP's phases, and
/// nothing built already is listed as coming.
///
/// Phase 8 W4 took the last two promises out of this file's subject:
/// Settings' *Coming in later phases* section, whose only line was the
/// extensions catalogue, and the Extensions panel's *Arrives in Phase 8*.
/// Both are built now, so this test holds them to the opposite: the
/// promise is gone and the thing itself is there.
library;

import 'package:codeforge/features/workbench/panels/extensions_panel.dart';
import 'package:codeforge/features/workbench/panels/run_panel.dart';
import 'package:codeforge/services/shell/shell_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'test_harness.dart';

void main() {
  testWidgets('Settings promises no catalogue, and has Extensions', (
    tester,
  ) async {
    setSurface(tester, 412, 915);
    await tester.pumpWidget(
      TestHarness(shell: const ShellState(lastRoute: '/settings')).app(),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings_extensions')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    // The section that listed later phases had one line left, and it was
    // this screen: extensions arrived, so the section went with it.
    expect(find.text('COMING IN LATER PHASES'), findsNothing);
    expect(find.text('Phase 8 — curated catalog'), findsNothing);
    expect(find.textContaining('Phase 3'), findsNothing);
    expect(find.text('Phase 4 — install and health'), findsNothing);

    expect(find.text('EXTENSIONS'), findsOneWidget);
    expect(find.text('RUNTIME'), findsOneWidget);
    // Nothing installed, and the reason there is nowhere to browse.
    expect(
      find.text('None installed — they come from a file, not a store'),
      findsOneWidget,
    );
  });

  testWidgets('the extensions panel lists extensions, not a promise', (
    tester,
  ) async {
    await tester.pumpWidget(
      TestHarness().wrap(const Scaffold(body: ExtensionsPanel())),
    );
    await tester.pumpAndSettle();

    expect(find.text('Arrives in Phase 8'), findsNothing);
    expect(find.text('EXTENSIONS'), findsOneWidget);
    // What an extension is, and where one comes from, instead.
    expect(find.byKey(const ValueKey('extensions_empty')), findsOneWidget);
  });

  testWidgets('the run panel says: Debugging arrives in Phase 9', (
    tester,
  ) async {
    await tester.pumpWidget(
      TestHarness().wrap(const Scaffold(body: RunPanel())),
    );
    await tester.pumpAndSettle();
    expect(find.text('Debugging arrives in Phase 9'), findsOneWidget);
  });

  // The branch chip became real in Phase 7 W2 (test/widget/git_chip_test.dart),
  // and Source control in W4 (test/widget/git_panel_test.dart): neither is a
  // placeholder any more.
}
