/// The one place a file name becomes a picture (Phase 8 W3).
///
/// CodeForge's own glyphs ([CfFileGlyphs]) are the answer unless an
/// extension's icon set has something to say about this name, so every
/// surface that draws a file — the explorer, Go to File — draws the same
/// thing, and an icon set takes effect everywhere at once or nowhere.
///
/// The design system may not read a provider (tool/lint_imports.dart), so
/// the resolver is handed down the tree by [CfFileIconScope] and the app
/// installs one at the root. Without a scope this falls back to the app's
/// own glyphs, which is what the gallery, a widget test and the desktop
/// all get for free.
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../tokens/file_glyphs.dart';

/// What to draw for one file: one of the app's glyphs, or a PNG an
/// extension carries.
@immutable
final class CfFileIcon {
  const CfFileIcon.glyph(IconData this.icon) : asset = null;

  /// [path] is absolute, inside the extension's own folder.
  const CfFileIcon.asset(String this.asset) : icon = null;

  final IconData? icon;
  final String? asset;

  bool get isAsset => asset != null;

  @override
  bool operator ==(Object other) =>
      other is CfFileIcon && other.icon == icon && other.asset == asset;

  @override
  int get hashCode => Object.hash(icon, asset);
}

/// Answers with the icon for a file called [name] (a name, not a path), or
/// null to leave it to CodeForge's own glyphs.
typedef CfFileIconResolver = CfFileIcon? Function(String name);

/// Carries the contributed icon set down the tree.
class CfFileIconScope extends InheritedWidget {
  const CfFileIconScope({
    super.key,
    required this.resolve,
    required super.child,
  });

  final CfFileIconResolver resolve;

  /// The resolver in scope, or null when nothing contributes icons.
  static CfFileIconResolver? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<CfFileIconScope>()
      ?.resolve;

  @override
  bool updateShouldNotify(CfFileIconScope oldWidget) =>
      oldWidget.resolve != resolve;
}

/// The icon for one file, at [size], in [color].
///
/// A contributed PNG is drawn at the same size as a glyph and is *not*
/// tinted — it is the extension's own artwork. A PNG that has gone missing
/// since it was installed falls back to the glyph rather than drawing
/// Flutter's broken-image box in the explorer.
class CfFileIconView extends StatelessWidget {
  const CfFileIconView({
    super.key,
    required this.name,
    this.size = 16,
    this.color,
  });

  /// The file's name, not its path.
  final String name;

  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final resolved = CfFileIconScope.of(context)?.call(name);
    final fallback = CfFileGlyphs.forName(name);
    if (resolved != null && resolved.isAsset) {
      return Image.file(
        File(resolved.asset!),
        width: size,
        height: size,
        excludeFromSemantics: true,
        errorBuilder: (context, error, stack) =>
            Icon(fallback, size: size, color: color),
      );
    }
    return Icon(resolved?.icon ?? fallback, size: size, color: color);
  }
}
