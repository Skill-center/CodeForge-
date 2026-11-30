/// Settings → Extensions (Phase 8 W4, gate G4): installed from a file,
/// granted, listed, turned off, turned on, removed — and a grant taken
/// back switching off what needed it, in words the screen says out loud.
///
/// The screen is pumped over a scripted installer
/// (test/support/scripted_extension_service.dart) holding the sample
/// device (test/support/extension_samples.dart), so every assertion here
/// is about what a user would see and what the installer was actually
/// asked to do, in order.
library;

import 'package:codeforge/application/providers.dart';
import 'package:codeforge/core/errors/failure.dart';
import 'package:codeforge/core/extensions/extension_state.dart';
import 'package:codeforge/features/settings/extension_grant_dialog.dart';
import 'package:codeforge/features/settings/extensions_list.dart';
import 'package:codeforge/features/settings/extensions_screen.dart';
import 'package:codeforge/services/shell/shell_state.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/extension_samples.dart';
import '../support/scripted_extension_service.dart';
import 'test_harness.dart';

/// A tall surface: every row is built, so an order can be read off and a
/// control tapped without scrolling to it first.
void _tall(WidgetTester tester) => setSurface(tester, 420, 2400);

Future<void> _pumpList(
  WidgetTester tester, {
  required ScriptedExtensionService service,
  ExtensionFilePicker? picker,
}) async {
  final harness = TestHarness(
    extensions: service.current,
    extensionService: service,
    extensionFilePicker: picker,
  );
  await tester.pumpWidget(harness.wrap(const ExtensionsList()));
  await tester.pumpAndSettle();
}

/// What the screen is saying about its last action.
String _notice(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(const ValueKey('extensions_notice'))).data!;

double _top(WidgetTester tester, String id) =>
    tester.getTopLeft(find.byKey(ValueKey('extension_$id'))).dy;

String _text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(ValueKey(key))).data!;

void main() {
  testWidgets('the list: worst first, what each adds, and why it failed', (
    tester,
  ) async {
    _tall(tester);
    await _pumpList(
      tester,
      service: ScriptedExtensionService(installed: sampleExtensions),
    );

    // Failed, then not-for-this-version, then waiting for an answer, then
    // the ones that work: the order someone opening this screen needs.
    expect(_top(tester, 'odd.language'), lessThan(_top(tester, 'tidy.icons')));
    expect(
      _top(tester, 'future.tooling'),
      lessThan(_top(tester, 'tidy.icons')),
    );
    expect(_top(tester, 'tidy.icons'), lessThan(_top(tester, 'acme.midnight')));

    expect(find.text('Failed'), findsOneWidget);
    expect(find.text('Not for this version'), findsOneWidget);
    expect(find.text('Needs your permission'), findsOneWidget);

    expect(
      _text(tester, 'extension_adds_tools.dartpack'),
      'Snippets and a keymap',
    );
    // The reason is on the row, not behind another screen.
    expect(
      _text(tester, 'extension_error_odd.language'),
      contains('"tokens" is not a list'),
    );
    // One built for another API cannot be switched on at all.
    final stuck = tester.widget<Switch>(
      find.byKey(const ValueKey('extension_toggle_future.tooling')),
    );
    expect(stuck.onChanged, isNull);
  });

  testWidgets('a build with no installer says so instead of offering one', (
    tester,
  ) async {
    _tall(tester);
    await _pumpList(
      tester,
      service: ScriptedExtensionService(available: false),
    );

    expect(find.byKey(const ValueKey('extensions_install')), findsNothing);
    expect(
      find.byKey(const ValueKey('extensions_no_installer')),
      findsOneWidget,
    );
    // And the empty list still says what an extension is.
    expect(find.byKey(const ValueKey('extensions_empty')), findsOneWidget);
  });

  testWidgets('installing from a file: reviewed, written, left switched off', (
    tester,
  ) async {
    _tall(tester);
    final service = ScriptedExtensionService(
      packages: {pickedPath: pickedManifest},
    );
    await _pumpList(
      tester,
      service: service,
      picker: () async => const Ok<String?>(pickedPath),
    );

    await tester.tap(find.byKey(const ValueKey('extensions_install')));
    await tester.pumpAndSettle();

    // Nothing is written before the user has read what it is.
    expect(service.calls, ['installed', 'inspect $pickedPath']);
    expect(
      find.byKey(const ValueKey('extension_grant_dialog')),
      findsOneWidget,
    );
    expect(find.text('Install Toolbelt?'), findsOneWidget);
    expect(_text(tester, 'extension_grant_contributes'), 'It adds: Snippets');
    expect(
      _text(tester, 'extension_grant_workspace.read'),
      'Read the files in your project',
    );
    // The app never claims an extension is walled off from the files.
    expect(_text(tester, 'extension_grant_honesty'), extensionAccessNote);

    await tester.tap(find.byKey(const ValueKey('extension_grant_ok')));
    await tester.pumpAndSettle();

    expect(service.calls, [
      'installed',
      'inspect $pickedPath',
      'install $pickedPath',
      'installed',
      'grant acme.toolbelt workspace.read',
      'installed',
    ]);
    expect(
      find.byKey(const ValueKey('extension_acme.toolbelt')),
      findsOneWidget,
    );
    expect(_notice(tester), contains('switched off until you turn it on'));
    expect(service.find('acme.toolbelt')!.state, ExtensionState.disabled);
  });

  testWidgets('saying no to the review writes nothing', (tester) async {
    _tall(tester);
    final service = ScriptedExtensionService(
      packages: {pickedPath: pickedManifest},
    );
    await _pumpList(
      tester,
      service: service,
      picker: () async => const Ok<String?>(pickedPath),
    );

    await tester.tap(find.byKey(const ValueKey('extensions_install')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('extension_grant_cancel')));
    await tester.pumpAndSettle();

    expect(service.calls, ['installed', 'inspect $pickedPath']);
    expect(service.current, isEmpty);
    expect(find.byKey(const ValueKey('extension_acme.toolbelt')), findsNothing);
  });

  testWidgets('a package the app refuses says why, and nothing is kept', (
    tester,
  ) async {
    _tall(tester);
    final service = ScriptedExtensionService();
    await _pumpList(
      tester,
      service: service,
      picker: () async => const Ok<String?>(pickedPath),
    );
    service.fails = const ExtensionFailure(
      'That file is not a CodeForge extension.',
      problem: ExtensionProblem.malformed,
    );

    await tester.tap(find.byKey(const ValueKey('extensions_install')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('extension_grant_dialog')), findsNothing);
    expect(
      find.text('That file is not a CodeForge extension.'),
      findsOneWidget,
    );
    expect(service.current, isEmpty);
  });

  testWidgets('turning one on asks first, then grants, then starts it', (
    tester,
  ) async {
    _tall(tester);
    final service = ScriptedExtensionService(installed: sampleExtensions);
    await _pumpList(tester, service: service);
    service.calls.clear();

    await tester.tap(find.byKey(const ValueKey('extension_toggle_tidy.icons')));
    await tester.pumpAndSettle();

    expect(find.text('Turn it on?'), findsOneWidget);
    // Both permissions, in the words the install dialog used.
    expect(
      _text(tester, 'extension_grant_workspace.read'),
      'Read the files in your project',
    );
    expect(
      _text(tester, 'extension_grant_workspace.write'),
      'Change the files in your project',
    );
    await tester.tap(find.byKey(const ValueKey('extension_grant_ok')));
    await tester.pumpAndSettle();

    // Granted before it is started: the order the service demands.
    expect(service.calls, [
      'grant tidy.icons workspace.read+workspace.write',
      'installed',
      'enable tidy.icons',
      'installed',
    ]);
    expect(service.find('tidy.icons')!.state, ExtensionState.enabled);
    expect(_notice(tester), 'Tidy Icons is on.');
  });

  testWidgets('saying no leaves it off and ungranted', (tester) async {
    _tall(tester);
    final service = ScriptedExtensionService(installed: sampleExtensions);
    await _pumpList(tester, service: service);
    service.calls.clear();

    await tester.tap(find.byKey(const ValueKey('extension_toggle_tidy.icons')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('extension_grant_cancel')));
    await tester.pumpAndSettle();

    expect(service.calls, isEmpty);
    expect(service.find('tidy.icons')!.state, ExtensionState.disabled);
    expect(service.find('tidy.icons')!.entry.grants, isEmpty);
    expect(find.text('Needs your permission'), findsOneWidget);
  });

  testWidgets('turning one off needs no permission at all', (tester) async {
    _tall(tester);
    final service = ScriptedExtensionService(installed: sampleExtensions);
    await _pumpList(tester, service: service);
    service.calls.clear();

    await tester.tap(
      find.byKey(const ValueKey('extension_toggle_acme.midnight')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('extension_grant_dialog')), findsNothing);
    expect(service.calls, ['disable acme.midnight', 'installed']);
    expect(_notice(tester), 'Midnight is off.');
  });

  testWidgets('taking a grant back switches off what needed it, and says so', (
    tester,
  ) async {
    _tall(tester);
    final service = ScriptedExtensionService(installed: sampleExtensions);
    await _pumpList(tester, service: service);
    service.calls.clear();

    expect(
      find.byKey(
        const ValueKey('extension_granted_tools.dartpack_workspace.read'),
      ),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(
        const ValueKey('extension_revoke_tools.dartpack_workspace.read'),
      ),
    );
    await tester.pumpAndSettle();

    expect(service.calls, [
      'grant tools.dartpack editor.write',
      'installed',
      'disable tools.dartpack',
      'installed',
    ]);
    final after = service.find('tools.dartpack')!;
    expect(after.state, ExtensionState.disabled);
    expect(after.entry.grants, {'editor.write'});
    expect(
      _notice(tester),
      'Dart Pack is switched off: it needs "Read the files in your '
      'project" to work.',
    );
    // And the row says it is waiting for that answer again.
    expect(find.text('Needs your permission'), findsNWidgets(2));
  });

  testWidgets('removing asks, then takes the files and the grants', (
    tester,
  ) async {
    _tall(tester);
    final service = ScriptedExtensionService(installed: sampleExtensions);
    await _pumpList(tester, service: service);
    service.calls.clear();

    await tester.tap(
      find.byKey(const ValueKey('extension_remove_tools.dartpack')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Remove Dart Pack?'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('extension_remove_cancel')));
    await tester.pumpAndSettle();
    expect(service.calls, isEmpty);
    expect(service.find('tools.dartpack'), isNotNull);

    await tester.tap(
      find.byKey(const ValueKey('extension_remove_tools.dartpack')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('extension_remove_ok')));
    await tester.pumpAndSettle();

    expect(service.calls, ['remove tools.dartpack', 'installed']);
    expect(service.find('tools.dartpack'), isNull);
    expect(
      find.byKey(const ValueKey('extension_tools.dartpack')),
      findsNothing,
    );
    expect(_notice(tester), 'Dart Pack is removed.');
  });

  testWidgets('a refused action leaves the words the service used', (
    tester,
  ) async {
    _tall(tester);
    final service = ScriptedExtensionService(installed: sampleExtensions);
    await _pumpList(tester, service: service);
    service.fails = const ExtensionFailure(
      'The app could not write to its own folder.',
      problem: ExtensionProblem.storage,
    );

    await tester.tap(
      find.byKey(const ValueKey('extension_toggle_acme.midnight')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('extensions_failure')), findsOneWidget);
    expect(
      find.text('The app could not write to its own folder.'),
      findsOneWidget,
    );
    expect(service.find('acme.midnight')!.state, ExtensionState.enabled);
  });

  testWidgets('details tell the whole truth about one extension', (
    tester,
  ) async {
    _tall(tester);
    await _pumpList(
      tester,
      service: ScriptedExtensionService(installed: sampleExtensions),
    );

    await tester.tap(
      find.byKey(const ValueKey('extension_details_tools.dartpack')),
    );
    await tester.pumpAndSettle();

    final sheet = find.byKey(const ValueKey('extension_details_sheet'));
    expect(sheet, findsOneWidget);
    final body = tester
        .widget<SelectableText>(
          find.descendant(of: sheet, matching: find.byType(SelectableText)),
        )
        .data!;
    expect(body, contains('id: tools.dartpack'));
    expect(body, contains('granted: '));
    expect(body, contains('editor.write'));
    expect(body, contains('folder: /ext/tools.dartpack'));
  });

  testWidgets('Settings opens it, and counts what is installed', (
    tester,
  ) async {
    setSurface(tester, 412, 915);
    final service = ScriptedExtensionService(installed: sampleExtensions);
    await tester.pumpWidget(
      TestHarness(
        shell: const ShellState(lastRoute: '/settings'),
        extensions: sampleExtensions,
        extensionService: service,
      ).app(),
    );
    await tester.pumpAndSettle();

    final tile = find.byKey(const ValueKey('settings_extensions'));
    await tester.scrollUntilVisible(
      tile,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('5 installed, 2 on'), findsOneWidget);

    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byType(ExtensionsScreen), findsOneWidget);
    expect(find.byType(ExtensionsList), findsOneWidget);
    expect(
      find.byKey(const ValueKey('extension_odd.language')),
      findsOneWidget,
    );
  });
}
