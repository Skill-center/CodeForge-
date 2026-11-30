/// Hosts the editor page (Phase 2 W2) and keeps its appearance in step with
/// the theme, the editor font size and the user's text scale.
///
/// The surface is always mounted while the pane is visible, so the page
/// starts loading as soon as the workbench opens. Loading and failure are
/// shown as static overlays — no endless animation, which would also keep
/// `pumpAndSettle` from ever settling.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../application/editor/editor_host.dart';
import '../../../application/editor/editor_providers.dart';
import '../../../application/editor/editor_status.dart';
import '../../../application/extension_contributions_controller.dart';
import '../../../application/settings_controller.dart';
import '../../../design_system/components/feedback.dart';
import '../../../design_system/tokens/colors.dart';
import '../../../design_system/tokens/icons.dart';
import 'editor_appearance.dart';

/// Keys the editor page handles itself while it has the focus.
///
/// Android hands a key to Flutter before the focused WebView, and Flutter's
/// app-wide defaults would take these for moving the focus (Tab, the
/// arrows), scrolling (Ctrl+arrows, Page Up and Page Down), activating and
/// dismissing. Mapped to [DoNothingAndStopPropagationIntent], they stop
/// there without being consumed, so the embedding passes them on to the
/// page. Chords such as Ctrl+Tab match none of these and still reach the
/// workbench's shortcuts. They apply while Flutter's focus is on the page,
/// which follows the page's own report of its focus.
const Map<ShortcutActivator, Intent> editorPageKeys = {
  SingleActivator(LogicalKeyboardKey.tab): _toThePage,
  SingleActivator(LogicalKeyboardKey.tab, shift: true): _toThePage,
  SingleActivator(LogicalKeyboardKey.arrowLeft): _toThePage,
  SingleActivator(LogicalKeyboardKey.arrowRight): _toThePage,
  SingleActivator(LogicalKeyboardKey.arrowUp): _toThePage,
  SingleActivator(LogicalKeyboardKey.arrowDown): _toThePage,
  SingleActivator(LogicalKeyboardKey.arrowLeft, control: true): _toThePage,
  SingleActivator(LogicalKeyboardKey.arrowRight, control: true): _toThePage,
  SingleActivator(LogicalKeyboardKey.arrowUp, control: true): _toThePage,
  SingleActivator(LogicalKeyboardKey.arrowDown, control: true): _toThePage,
  SingleActivator(LogicalKeyboardKey.pageUp): _toThePage,
  SingleActivator(LogicalKeyboardKey.pageDown): _toThePage,
  SingleActivator(LogicalKeyboardKey.enter): _toThePage,
  SingleActivator(LogicalKeyboardKey.numpadEnter): _toThePage,
  SingleActivator(LogicalKeyboardKey.space): _toThePage,
  SingleActivator(LogicalKeyboardKey.escape): _toThePage,
};

const _toThePage = DoNothingAndStopPropagationIntent();

class EditorSurfaceView extends ConsumerStatefulWidget {
  const EditorSurfaceView({super.key});

  @override
  ConsumerState<EditorSurfaceView> createState() => _EditorSurfaceViewState();
}

class _EditorSurfaceViewState extends ConsumerState<EditorSurfaceView> {
  String? _sentConfiguration;
  String? _sentContributions;

  /// The contributions behind [_sentContributions], so an unrelated
  /// rebuild does not encode the snippets' bodies again.
  EditorContributions? _contributed;

  /// Holds the page's focus nodes, and the focus itself if the view has
  /// none (see [build]).
  final FocusNode _pageFocus = FocusNode(
    debugLabel: 'editor page',
    skipTraversal: true,
  );

  @override
  void initState() {
    super.initState();
    unawaited(ref.read(editorHostProvider).start());
  }

  @override
  void dispose() {
    _pageFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(editorHostProvider);
    final status = ref.watch(editorHostStatusProvider);
    final settings = ref.watch(settingsControllerProvider);
    final colors = CfColors.of(context);
    // The WebView plugin does not tell Flutter when the WebView takes the
    // focus, so the page's own report moves Flutter's focus to the page,
    // within reach of [editorPageKeys]. It goes to the platform view's own
    // node, which makes the page Flutter's text input target: a field that
    // gives up the focus then leaves the soft keyboard to the page instead
    // of hiding it. A node already in there keeps the focus.
    ref.listen(editorStatusProvider.select((editor) => editor.focused), (
      _,
      focused,
    ) {
      if (!focused || _pageFocus.hasFocus) {
        return;
      }
      final views = _pageFocus.descendants.where(
        (node) => node.canRequestFocus,
      );
      (views.isEmpty ? _pageFocus : views.first).requestFocus();
    });
    _configure(
      host,
      editorConfiguration(
        colors,
        dark: Theme.of(context).brightness == Brightness.dark,
        fontSize: MediaQuery.textScalerOf(
          context,
        ).scale(settings.editorFontSize),
      ),
    );
    // Phase 8 W3: the snippets, keys and languages the enabled extensions
    // add. Switching one on or off rebuilds this and the page is told,
    // which is what "without a restart" means for the editor.
    _contribute(host, ref.watch(editorContributionsProvider));
    return ColoredBox(
      color: colors.surfaceSunken,
      child: Stack(
        fit: StackFit.expand,
        children: [
          KeyedSubtree(
            key: const ValueKey('editor_surface'),
            child: Shortcuts(
              shortcuts: editorPageKeys,
              child: Focus(
                focusNode: _pageFocus,
                includeSemantics: false,
                child: host.buildView(context),
              ),
            ),
          ),
          if (status.phase != EditorHostPhase.ready)
            ColoredBox(
              color: colors.surfaceSunken,
              child: status.phase == EditorHostPhase.failed
                  ? CfEmptyState(
                      icon: CfIcons.error,
                      title: 'The editor could not start',
                      message: status.message ?? 'Unknown error.',
                      actionLabel: 'Try again',
                      onAction: () => unawaited(host.reloadPage()),
                    )
                  : Center(
                      child: Text(
                        'Starting the editor…',
                        key: const ValueKey('editor_starting'),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );
  }

  /// Sends the configuration when it changed. It goes out after the frame:
  /// talking to the page is a side effect a build must not perform.
  void _configure(EditorHost host, Map<String, Object?> configuration) {
    final encoded = jsonEncode(configuration);
    if (encoded == _sentConfiguration) {
      return;
    }
    _sentConfiguration = encoded;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(host.configure(configuration));
      }
    });
  }

  /// Sends what the extensions contribute when it changed, the same way.
  void _contribute(EditorHost host, EditorContributions contributions) {
    if (identical(contributions, _contributed)) {
      return;
    }
    _contributed = contributions;
    final payload = contributions.toPayload();
    final encoded = jsonEncode(payload);
    if (encoded == _sentContributions) {
      return;
    }
    // Nothing contributed and nothing sent before: the page starts empty,
    // so there is nothing to tell it.
    final first = _sentContributions == null;
    _sentContributions = encoded;
    if (first && contributions.isEmpty) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(host.setContributions(payload));
      }
    });
  }
}
