/// The Extensions panel (Phase 8 W4), which replaced the last honest
/// placeholder in this folder.
///
/// It is the same list Settings → Extensions shows
/// (features/settings/extensions_list.dart): what is installed, what each
/// one adds, what it was granted, and on, off or gone. One widget, so the
/// sidebar and the settings page can never disagree about what is
/// installed or what it may do.
library;

import 'package:material_ui/material_ui.dart';

import '../../../design_system/tokens/geometry.dart';
import '../../settings/extensions_list.dart';

class ExtensionsPanel extends StatelessWidget {
  const ExtensionsPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            CfSpacing.lg,
            CfSpacing.md,
            CfSpacing.lg,
            CfSpacing.sm,
          ),
          child: Text(
            'EXTENSIONS',
            style: textTheme.labelSmall?.copyWith(
              letterSpacing: 1.2,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const Expanded(child: ExtensionsList()),
      ],
    );
  }
}
