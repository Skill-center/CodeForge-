/// Settings → Extensions (Phase 8 W4): the list, with a page around it.
///
/// The list itself is [ExtensionsList], which the workbench's Extensions
/// panel shows too — one screen's worth of behaviour, in two places that
/// can never disagree about what is installed.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../design_system/components/buttons.dart';
import '../../design_system/tokens/icons.dart';
import 'extensions_list.dart';

class ExtensionsScreen extends ConsumerWidget {
  const ExtensionsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      appBar: AppBar(
        leading: CfIconButton(
          icon: CfIcons.arrowBack,
          tooltip: 'Back',
          onPressed: () =>
              context.canPop() ? context.pop() : context.go('/settings'),
        ),
        title: const Text('Extensions'),
      ),
      body: const SafeArea(child: ExtensionsList()),
    );
  }
}
