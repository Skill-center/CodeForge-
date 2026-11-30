/// The extensions list (Phase 8 W4; docs/EXTENSION_API.md §8, §9), shown
/// by Settings → Extensions and by the workbench's Extensions panel,
/// which it replaced.
///
/// What is installed, what each one contributes, what it was granted, and
/// the three verbs an extension has here: on, off, gone. The ones that
/// failed are listed first with the reason, because a user who opens this
/// screen is usually looking for the one that did not work.
///
/// Two things this screen shows that nothing else can:
///
///  * **A key two extensions both claim** goes to neither of them, and is
///    said here rather than quietly lost (Phase 8 W3,
///    core/extensions/extension_keymap.dart).
///  * **A file inside a package the app could not read** names itself,
///    the extension that carries it and what is wrong with it; the rest
///    of that extension still works.
///
/// Installing needs the installer's host, which `flutter test` and a
/// build without it do not have. The screen says so instead of offering a
/// button that cannot work.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../application/extension_contributions_controller.dart';
import '../../application/extensions_controller.dart';
import '../../application/providers.dart';
import '../../core/errors/failure.dart';
import '../../core/extensions/extension_keymap.dart';
import '../../core/extensions/extension_manifest.dart';
import '../../core/extensions/extension_state.dart';
import '../../design_system/components/buttons.dart';
import '../../design_system/components/dialogs.dart';
import '../../design_system/components/feedback.dart';
import '../../design_system/components/settings_tiles.dart';
import '../../design_system/tokens/colors.dart';
import '../../design_system/tokens/geometry.dart';
import '../../design_system/tokens/icons.dart';
import '../../services/extensions/contribution_loader.dart';
import 'extension_grant_dialog.dart';

/// Why there is nothing to install from, when there is nothing.
const String extensionsNoInstallerText =
    'This build has no installer for extensions, so nothing can be added '
    'here. What is already installed still works.';

/// The empty list, in the user's words.
const String extensionsEmptyText =
    'An extension is a file you already have — a theme, file icons, '
    'snippets, keys or a language — that you install from your phone. '
    'Nothing is downloaded, and nothing runs until you turn it on.';

class ExtensionsList extends ConsumerStatefulWidget {
  const ExtensionsList({super.key});

  @override
  ConsumerState<ExtensionsList> createState() => _ExtensionsListState();
}

class _ExtensionsListState extends ConsumerState<ExtensionsList> {
  @override
  void initState() {
    super.initState();
    // The register is the service's, so the screen reads it on open
    // rather than trusting what an earlier screen left behind.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(ref.read(extensionsControllerProvider.notifier).refresh());
    });
  }

  ExtensionsController get _controller =>
      ref.read(extensionsControllerProvider.notifier);

  /// Installs a package the user picks. The manifest is read first and
  /// shown whole: what it is, what it adds and what it asks for, before
  /// anything is written.
  Future<void> _install() async {
    final picker = ref.read(extensionFilePickerProvider);
    if (picker == null) {
      return;
    }
    final picked = await picker();
    if (!mounted) {
      return;
    }
    switch (picked) {
      case Err<String?>(:final failure):
        _tell(failure.message);
        return;
      case Ok<String?>(:final value):
        if (value == null) {
          return;
        }
        await _reviewAndInstall(value);
    }
  }

  Future<void> _reviewAndInstall(String path) async {
    final read = await _controller.inspect(path);
    if (!mounted) {
      return;
    }
    switch (read) {
      case Err<ExtensionManifest>(:final failure):
        _tell(failure.message);
      case Ok<ExtensionManifest>(:final value):
        final agreed = await showExtensionGrantDialog(
          context,
          manifest: value,
          permissions: value.permissions.toSet(),
          confirmLabel: 'Install',
          reviewing: true,
        );
        if (!agreed || !mounted) {
          return;
        }
        // What they just agreed to is written with the install; it still
        // arrives off, and the row is where it is turned on.
        await _controller.install(path, grants: value.permissions.toSet());
    }
  }

  /// Turns one on or off. One that still waits for a permission asks for
  /// it first, and is left alone if the answer is no.
  Future<void> _toggle(InstalledExtension extension, bool on) async {
    if (!on) {
      await _controller.setEnabled(extension.id, false);
      return;
    }
    final waiting = extension.ungranted;
    if (waiting.isNotEmpty) {
      final agreed = await showExtensionGrantDialog(
        context,
        manifest: extension.manifest,
        permissions: waiting,
        confirmLabel: 'Allow and turn on',
      );
      if (!agreed || !mounted) {
        return;
      }
      final granted = await _controller.grant(
        extension.id,
        extension.manifest.permissions.toSet(),
      );
      if (!granted || !mounted) {
        return;
      }
    }
    await _controller.setEnabled(extension.id, true);
  }

  Future<void> _remove(InstalledExtension extension) async {
    final name = extension.manifest.displayName;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => CfAlertDialog(
        key: const ValueKey('extension_remove_dialog'),
        title: Text('Remove $name?'),
        content: Text(
          'This deletes its files, what it was granted and what the app '
          'remembers about it. Your own files are not touched, and you can '
          'install it again from the same package.',
        ),
        actions: [
          TextButton(
            key: const ValueKey('extension_remove_cancel'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('extension_remove_ok'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _controller.remove(extension.id);
  }

  /// Everything the app knows about one extension, including the log of
  /// what went wrong — what a user would otherwise have to ask for.
  void _details(InstalledExtension extension, List<ContributionProblem> bad) {
    final manifest = extension.manifest;
    final entry = extension.entry;
    final lines = <String>[
      '${manifest.displayName} ${manifest.version}',
      'id: ${manifest.id}',
      'publisher: ${manifest.publisher}',
      'api: ${manifest.api} · engines: ${manifest.engines}',
      'adds: ${extensionContributionsLine(manifest)}',
      'state: ${entry.state.code}',
      if (manifest.permissions.isEmpty)
        'permissions: none'
      else
        'permissions: ${manifest.permissions.join(', ')}',
      'granted: ${entry.grants.isEmpty ? 'nothing' : entry.grants.join(', ')}',
      if (extension.root.isNotEmpty) 'folder: ${extension.root}',
      if (extension.files > 0)
        'unpacked: ${extension.files} files, ${extension.bytes} bytes',
      if (entry.lastError != null) 'last error: ${entry.lastError}',
      for (final problem in bad) '${problem.path}: ${problem.message}',
    ];
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (context) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              CfSpacing.lg,
              0,
              CfSpacing.lg,
              CfSpacing.lg,
            ),
            child: Column(
              key: const ValueKey('extension_details_sheet'),
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Details',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: CfSpacing.sm),
                Flexible(
                  child: SingleChildScrollView(
                    child: SelectableText(
                      lines.join('\n'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _tell(String message) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ui = ref.watch(extensionsControllerProvider);
    final installed = ref.watch(installedExtensionsProvider);
    final contributions = ref.watch(extensionContributionsProvider);
    final keymap = ref.watch(resolvedKeymapProvider);
    final picker = ref.watch(extensionFilePickerProvider);
    // A key an extension took from CodeForge is said here too: it is the
    // only place a user can find out why a chord they knew now does
    // something else (W3's KeymapNoteKind.replaced).
    final replaced = [
      for (final note in keymap.notes)
        if (note.kind == KeymapNoteKind.replaced) note,
    ];
    final available = ref.watch(extensionServiceProvider).available;
    final colors = CfColors.of(context);

    // The ones that failed first: that is what the screen is opened for.
    final sorted = [...installed]
      ..sort((a, b) {
        final rank = _rank(a).compareTo(_rank(b));
        if (rank != 0) {
          return rank;
        }
        return a.manifest.displayName.toLowerCase().compareTo(
          b.manifest.displayName.toLowerCase(),
        );
      });

    return ListView(
      padding: const EdgeInsets.only(bottom: CfSpacing.xl),
      children: [
        if (!available || picker == null)
          Padding(
            padding: const EdgeInsets.all(CfSpacing.lg),
            child: CfBanner(
              key: const ValueKey('extensions_no_installer'),
              message: extensionsNoInstallerText,
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.all(CfSpacing.lg),
            child: CfButton(
              key: const ValueKey('extensions_install'),
              label: 'Install from a file',
              icon: CfIcons.add,
              onPressed: () => unawaited(_install()),
            ),
          ),
        if (ui.failure case final failure?)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              CfSpacing.lg,
              0,
              CfSpacing.lg,
              CfSpacing.lg,
            ),
            child: CfBanner(
              key: const ValueKey('extensions_failure'),
              kind: CfBannerKind.danger,
              message: failure.message,
            ),
          ),
        if (ui.notice.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              CfSpacing.lg,
              0,
              CfSpacing.lg,
              CfSpacing.lg,
            ),
            child: Text(
              ui.notice,
              key: const ValueKey('extensions_notice'),
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: colors.textSecondary),
            ),
          ),
        if (sorted.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: CfSpacing.lg,
              vertical: CfSpacing.xl,
            ),
            child: Text(
              extensionsEmptyText,
              key: const ValueKey('extensions_empty'),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
          )
        else ...[
          const CfSectionHeader('Installed'),
          for (final extension in sorted)
            _ExtensionRow(
              extension: extension,
              busy: ui.busyFor(extension.id),
              problems: [
                for (final problem in contributions.problems)
                  if (problem.extensionId == extension.id) problem,
              ],
              onToggle: (on) => unawaited(_toggle(extension, on)),
              onRemove: () => unawaited(_remove(extension)),
              onDetails: (problems) => _details(extension, problems),
              onRevoke: (permission) => unawaited(
                _controller.revoke(extension.id, permission),
              ),
            ),
        ],
        if (replaced.isNotEmpty) ...[
          const CfSectionHeader('Keys an extension took over'),
          for (final note in replaced)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                CfSpacing.lg,
                0,
                CfSpacing.lg,
                CfSpacing.sm,
              ),
              child: CfBanner(
                key: ValueKey('extensions_replaced_${note.key}'),
                message: note.message,
              ),
            ),
        ],
        if (keymap.contested.isNotEmpty) ...[
          const CfSectionHeader('Keys nobody got'),
          for (final note in keymap.contested)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                CfSpacing.lg,
                0,
                CfSpacing.lg,
                CfSpacing.sm,
              ),
              child: CfBanner(
                key: ValueKey('extensions_contested_${note.key}'),
                kind: CfBannerKind.warning,
                message: note.message,
              ),
            ),
        ],
        if (contributions.problems.isNotEmpty) ...[
          const CfSectionHeader('Files that could not be read'),
          for (final problem in contributions.problems)
            CfSettingsTile(
              key: ValueKey(
                'extensions_problem_${problem.extensionId}_'
                '${problem.path}',
              ),
              leading: Icon(CfIcons.warning, color: colors.warning),
              title: problem.path,
              subtitle: problem.message,
            ),
        ],
      ],
    );
  }

  /// Failed first, then the ones waiting for an answer, then the rest.
  int _rank(InstalledExtension extension) => switch (extension.state) {
    ExtensionState.failed => 0,
    ExtensionState.incompatible => 1,
    ExtensionState.disabled when extension.ungranted.isNotEmpty => 2,
    ExtensionState.enabled => 3,
    ExtensionState.disabled => 4,
  };
}

/// One extension: what it is, where it stands, and what can be done to it.
class _ExtensionRow extends StatelessWidget {
  const _ExtensionRow({
    required this.extension,
    required this.busy,
    required this.problems,
    required this.onToggle,
    required this.onRemove,
    required this.onDetails,
    required this.onRevoke,
  });

  final InstalledExtension extension;
  final bool busy;
  final List<ContributionProblem> problems;
  final ValueChanged<bool> onToggle;
  final VoidCallback onRemove;
  final ValueChanged<List<ContributionProblem>> onDetails;
  final ValueChanged<String> onRevoke;

  @override
  Widget build(BuildContext context) {
    final colors = CfColors.of(context);
    final text = Theme.of(context).textTheme;
    final manifest = extension.manifest;
    final state = extension.state;
    final granted = extension.entry.grants.toList()..sort();
    final on = state == ExtensionState.enabled;
    final usable = state != ExtensionState.incompatible;
    final (stateColor, stateIcon) = switch (state) {
      ExtensionState.enabled => (colors.success, CfIcons.check),
      ExtensionState.failed => (colors.danger, CfIcons.error),
      ExtensionState.incompatible => (colors.warning, CfIcons.warning),
      ExtensionState.disabled => (colors.textSecondary, CfIcons.circle),
    };
    return Container(
      key: ValueKey('extension_${manifest.id}'),
      margin: const EdgeInsets.fromLTRB(
        CfSpacing.lg,
        0,
        CfSpacing.lg,
        CfSpacing.sm,
      ),
      padding: const EdgeInsets.all(CfSpacing.md),
      decoration: BoxDecoration(
        color: colors.surfacePanel,
        borderRadius: BorderRadius.circular(CfRadius.md),
        border: Border.all(color: colors.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(manifest.displayName, style: text.titleSmall),
                    Text(
                      '${manifest.version} · ${manifest.publisher}',
                      style: text.bodySmall?.copyWith(
                        color: colors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: CfSpacing.sm),
              CfStatusChip(
                label: extensionStateLine(extension),
                color: stateColor,
                icon: stateIcon,
              ),
            ],
          ),
          const SizedBox(height: CfSpacing.sm),
          Text(
            extensionContributionsLine(manifest),
            key: ValueKey('extension_adds_${manifest.id}'),
            style: text.bodySmall,
          ),
          if (extension.entry.lastError case final error?) ...[
            const SizedBox(height: CfSpacing.sm),
            Text(
              error,
              key: ValueKey('extension_error_${manifest.id}'),
              style: text.bodySmall?.copyWith(color: colors.danger),
            ),
          ],
          if (state == ExtensionState.incompatible) ...[
            const SizedBox(height: CfSpacing.sm),
            Text(
              'It was installed by another version of CodeForge and asks '
              'for API ${manifest.api}. It is kept, not deleted, in case a '
              'later version can use it.',
              style: text.bodySmall?.copyWith(color: colors.textSecondary),
            ),
          ],
          if (granted.isNotEmpty) ...[
            const SizedBox(height: CfSpacing.sm),
            for (final permission in granted)
              Padding(
                padding: const EdgeInsets.only(bottom: CfSpacing.xs),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        extensionPermissionTitle(permission),
                        key: ValueKey(
                          'extension_granted_${manifest.id}_$permission',
                        ),
                        style: text.bodySmall,
                      ),
                    ),
                    CfButton(
                      key: ValueKey(
                        'extension_revoke_${manifest.id}_$permission',
                      ),
                      label: 'Revoke',
                      variant: CfButtonVariant.ghost,
                      onPressed: busy ? null : () => onRevoke(permission),
                    ),
                  ],
                ),
              ),
          ],
          const SizedBox(height: CfSpacing.sm),
          Wrap(
            spacing: CfSpacing.sm,
            runSpacing: CfSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // The switch and its word are one thing to a screen reader,
              // named after the extension: a bare Switch would be focused
              // on its own with nothing to say (G7, as CfSettingsTile).
              MergeSemantics(
                child: Semantics(
                  label: '${manifest.displayName}, ${on ? 'on' : 'off'}',
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Switch(
                        key: ValueKey('extension_toggle_${manifest.id}'),
                        value: on,
                        onChanged: busy || !usable ? null : onToggle,
                      ),
                      const SizedBox(width: CfSpacing.xs),
                      ExcludeSemantics(
                        child: Text(on ? 'On' : 'Off', style: text.bodySmall),
                      ),
                    ],
                  ),
                ),
              ),
              CfButton(
                key: ValueKey('extension_details_${manifest.id}'),
                label: 'Details',
                variant: CfButtonVariant.ghost,
                onPressed: () => onDetails(problems),
              ),
              CfButton(
                key: ValueKey('extension_remove_${manifest.id}'),
                label: 'Remove',
                variant: CfButtonVariant.ghost,
                onPressed: busy ? null : onRemove,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
