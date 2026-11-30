/// The grant dialog (Phase 8 W4; docs/EXTENSION_API.md §9,
/// docs/SECURITY.md §1 and §5).
///
/// Shown twice in an extension's life, with the same words both times:
/// before a package is installed, so the user sees what it is and what it
/// asks for before anything is written, and before it is switched on, if
/// it is still waiting for a permission.
///
/// Every permission is named in plain words with what it actually lets an
/// extension do, and the dialog says what the app cannot promise: an
/// extension runs with CodeForge's own access to the user's files. That
/// sentence is SECURITY §1's, in the user's words, and it is why no screen
/// in this app says an extension is "sandboxed".
library;

import 'package:material_ui/material_ui.dart';

import '../../application/extensions_controller.dart';
import '../../core/extensions/extension_manifest.dart';
import '../../design_system/components/dialogs.dart';
import '../../design_system/tokens/colors.dart';
import '../../design_system/tokens/geometry.dart';
import '../../design_system/tokens/icons.dart';

/// What the app cannot promise, wherever a permission is asked for.
const String extensionAccessNote =
    'CodeForge cannot wall an extension off from your files: it runs with '
    "the app's own access to them. These permissions are CodeForge's own "
    'rule about what it will do for an extension, not a wall the phone '
    'puts up.';

/// The icon beside a permission: what it touches, at a glance.
IconData extensionPermissionIcon(String permission) => switch (permission) {
  'workspace.read' => CfIcons.visibility,
  'workspace.write' => CfIcons.driveFileRenameOutline,
  'editor.write' => CfIcons.code,
  _ => CfIcons.info,
};

/// Asks for [permissions] on behalf of [manifest]. True when the user
/// agreed. [confirmLabel] is the verb of the moment — "Install",
/// "Allow and turn on" — and [reviewing] adds what the package is and
/// what it contributes, which the install dialog shows and the enable
/// dialog does not need to repeat.
Future<bool> showExtensionGrantDialog(
  BuildContext context, {
  required ExtensionManifest manifest,
  required Set<String> permissions,
  required String confirmLabel,
  bool reviewing = false,
}) async {
  final asked = permissions.toList()..sort();
  final agreed = await showDialog<bool>(
    context: context,
    builder: (context) => _GrantDialog(
      manifest: manifest,
      permissions: asked,
      confirmLabel: confirmLabel,
      reviewing: reviewing,
    ),
  );
  return agreed ?? false;
}

class _GrantDialog extends StatelessWidget {
  const _GrantDialog({
    required this.manifest,
    required this.permissions,
    required this.confirmLabel,
    required this.reviewing,
  });

  final ExtensionManifest manifest;
  final List<String> permissions;
  final String confirmLabel;
  final bool reviewing;

  @override
  Widget build(BuildContext context) {
    final colors = CfColors.of(context);
    final text = Theme.of(context).textTheme;
    return CfAlertDialog(
      key: const ValueKey('extension_grant_dialog'),
      title: Text(
        reviewing ? 'Install ${manifest.displayName}?' : 'Turn it on?',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (reviewing) ...[
            Text(
              '${manifest.displayName} ${manifest.version}, '
              'by ${manifest.publisher}',
              style: text.bodyMedium,
            ),
            const SizedBox(height: CfSpacing.xs),
            Text(manifest.description, style: text.bodySmall),
            const SizedBox(height: CfSpacing.sm),
            Text(
              'It adds: ${extensionContributionsLine(manifest)}',
              key: const ValueKey('extension_grant_contributes'),
              style: text.bodySmall?.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: CfSpacing.md),
          ],
          Text(
            permissions.isEmpty
                ? 'It asks for nothing.'
                : 'It asks to:',
            style: text.bodyMedium,
          ),
          for (final permission in permissions) ...[
            const SizedBox(height: CfSpacing.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    extensionPermissionIcon(permission),
                    size: 16,
                    color: colors.accentEmber,
                  ),
                ),
                const SizedBox(width: CfSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        extensionPermissionTitle(permission),
                        key: ValueKey('extension_grant_$permission'),
                        style: text.bodyMedium,
                      ),
                      Text(
                        extensionPermissionDetail(permission),
                        style: text.bodySmall?.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: CfSpacing.md),
          Container(
            padding: const EdgeInsets.all(CfSpacing.sm),
            decoration: BoxDecoration(
              color: colors.surfaceRaised,
              borderRadius: BorderRadius.circular(CfRadius.sm),
              border: Border.all(color: colors.borderSubtle),
            ),
            child: Text(
              extensionAccessNote,
              key: const ValueKey('extension_grant_honesty'),
              style: text.bodySmall?.copyWith(color: colors.textSecondary),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const ValueKey('extension_grant_cancel'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Not now'),
        ),
        FilledButton(
          key: const ValueKey('extension_grant_ok'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    );
  }
}
