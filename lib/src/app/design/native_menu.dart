// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../platform/native_menu_service.dart';
import '../busybooks_glyphs.dart';
import '../busybooks_toast.dart';
import '../localization.dart';
import 'material.dart';
import 'tokens.dart';

/// Owns one host-toolkit menu presentation.
final class BusyBooksMenuSession {
  BusyBooksMenuSession() : _nativeSession = NativeMenuSession();

  final NativeMenuSession _nativeSession;
  NativeMenuService _nativeMenuService = const NativeMenuService();
  var _started = false;
  var _dismissed = false;

  bool get dismissed => _dismissed;

  Future<void> dismiss() async {
    if (_dismissed) {
      return;
    }
    _dismissed = true;
    await _nativeMenuService.dismiss(_nativeSession);
  }

  void _beginPresentation(NativeMenuService nativeMenuService) {
    if (_started) {
      throw StateError('A BusyBooksMenuSession can present only one menu.');
    }
    _started = true;
    _nativeMenuService = nativeMenuService;
  }
}

/// Chooses the available menu host for an owned Flutter view.
class BusyBooksMenuHostScope extends InheritedWidget {
  const BusyBooksMenuHostScope({
    super.key,
    required this.service,
    required super.child,
  });
  final NativeMenuService service;
  @override
  bool updateShouldNotify(BusyBooksMenuHostScope oldWidget) =>
      service != oldWidget.service;
}

/// Presents menus, including nested submenus, through the desktop toolkit.
/// Presentation failure is reported through the application notification host.
Future<T?> showBusyBooksMenu<T>({
  required BuildContext context,
  required List<PopupMenuEntry<T>> items,
  BuildContext? anchorContext,
  Offset? anchorPoint,
  Rect? anchorRect,
  NativeMenuService nativeMenuService = const NativeMenuService(),
  BusyBooksMenuSession? session,
  bool focusFirst = false,
  bool preferAbove = false,
}) async {
  assert(
    anchorRect == null || (anchorContext == null && anchorPoint == null),
    'anchorRect cannot be combined with anchorContext or anchorPoint.',
  );
  if (items.isEmpty) {
    return null;
  }
  final itemSnapshot = List<PopupMenuEntry<T>>.unmodifiable(items);
  final presentation = session ?? BusyBooksMenuSession();
  if (presentation.dismissed) {
    return null;
  }
  final menuHost =
      context
          .dependOnInheritedWidgetOfExactType<BusyBooksMenuHostScope>()
          ?.service ??
      nativeMenuService;
  presentation._beginPresentation(menuHost);
  final anchor =
      anchorRect ??
      _busyBooksMenuAnchorRect(anchorContext ?? context, anchorPoint);
  final iconSize =
      (BusyBooksSizes.iconSm * MediaQuery.devicePixelRatioOf(context))
          .round()
          .clamp(16, 64);
  List<NativeMenuEntry>? nativeEntries;
  try {
    nativeEntries = await _busyBooksNativeMenuEntries(
      itemSnapshot,
      iconSize: iconSize,
    );
  } catch (error, stack) {
    debugPrint('Native menu conversion failed: $error\n$stack');
  }
  if (!context.mounted || presentation.dismissed) return null;
  if (nativeEntries != null) {
    final nativeResult = await menuHost.show(
      session: presentation._nativeSession,
      anchor: anchor,
      entries: nativeEntries,
      focusFirst: focusFirst,
      preferAbove: preferAbove,
      textDirection: Directionality.of(context),
    );
    if (presentation.dismissed) {
      return null;
    }
    if (nativeResult.available) {
      return _busyBooksMenuValueAt(itemSnapshot, nativeResult.selectedIndex);
    }
  }
  if (!context.mounted) {
    return null;
  }
  BusyBooksToastOverlay.show(context, message: context.l10n.menuUnavailable);
  return null;
}

Rect _busyBooksMenuAnchorRect(BuildContext anchorContext, Offset? anchorPoint) {
  if (anchorPoint != null) {
    return Rect.fromLTWH(anchorPoint.dx, anchorPoint.dy, 0, 0);
  }
  final renderObject = anchorContext.findRenderObject();
  if (renderObject is! RenderBox || !renderObject.hasSize) {
    return Rect.zero;
  }
  return renderObject.localToGlobal(Offset.zero) & renderObject.size;
}

Future<List<NativeMenuEntry>?> _busyBooksNativeMenuEntries<T>(
  List<PopupMenuEntry<T>> items, {
  required int iconSize,
}) async {
  final entries = <NativeMenuEntry>[];
  for (final item in items) {
    if (item is BusyBooksPopupMenuItem<T>) {
      final useMask =
          defaultTargetPlatform == TargetPlatform.windows &&
          item.icon == BusyBooksGlyphs.previewView;
      final mask = useMask
          ? await _busyBooksMenuIconMask(item.icon!, iconSize)
          : null;
      entries.add(
        NativeMenuEntry.command(
          label: item.label,
          iconName: BusyBooksGlyphs.nativeMenuIconName(item.icon),
          iconMask: mask,
          iconSize: mask == null ? null : iconSize,
          iconColorArgb: item.iconColor?.toARGB32(),
          shortcut: item.shortcut,
          gtkAccelerator: item.gtkAccelerator,
          enabled: item.enabled,
          checkable: item.trailingCheck,
          selected: item.trailingCheck && item.checked,
          mutuallyExclusive: item.mutuallyExclusive,
        ),
      );
    } else if (item is BusyBooksSubmenuItem<T>) {
      final children = await _busyBooksNativeMenuEntries(
        item.items,
        iconSize: iconSize,
      );
      if (children == null) return null;
      entries.add(
        NativeMenuEntry.submenu(
          label: item.label,
          enabled: item.enabled,
          children: children,
        ),
      );
    } else if (item is PopupMenuDivider) {
      entries.add(const NativeMenuEntry.separator());
    } else {
      return null;
    }
  }
  return entries;
}

// Rasterize existing font artwork only; no new icon files or renderer access.
Future<Uint8List> _busyBooksMenuIconMask(IconData glyph, int size) async {
  final recorder = ui.PictureRecorder();
  final painter = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(glyph.codePoint),
      style: TextStyle(
        fontFamily: glyph.fontFamily,
        package: glyph.fontPackage,
        fontSize: size.toDouble(),
        height: 1,
        color: Colors.white,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  painter.paint(
    Canvas(recorder),
    Offset((size - painter.width) / 2, (size - painter.height) / 2),
  );
  painter.dispose();
  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(size, size);
    final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (pixels == null) {
      throw StateError('The menu icon could not be prepared.');
    }
    return Uint8List.fromList([
      for (var i = 3; i < pixels.lengthInBytes; i += 4) pixels.getUint8(i),
    ]);
  } finally {
    image?.dispose();
    picture.dispose();
  }
}

T? _busyBooksMenuValueAt<T>(List<PopupMenuEntry<T>> items, int? index) {
  if (index == null || index < 0) return null;
  // GTK and Dart use the same preorder, including headings and separators.
  // Only enabled leaves (with enabled ancestors) can return an action.
  var position = 0;
  T? visit(List<PopupMenuEntry<T>> entries, bool ancestorsEnabled) {
    for (final item in entries) {
      final current = position++;
      if (item is BusyBooksSubmenuItem<T>) {
        final value = visit(item.items, ancestorsEnabled && item.enabled);
        if (value != null) return value;
      } else if (current == index &&
          ancestorsEnabled &&
          item is BusyBooksPopupMenuItem<T> &&
          item.enabled) {
        return item.menuValue;
      }
    }
    return null;
  }

  return visit(items, true);
}

/// Shows a BusyBooks context menu at a global pointer position.
///
/// The native host positions the menu at the pointer's reading-direction edge
/// within the monitor work area. Entries carry desktop command metadata.
Future<T?> showBusyBooksContextMenu<T>(
  BuildContext context,
  Offset globalPosition, {
  required List<PopupMenuEntry<T>> items,
}) {
  if (items.isEmpty) {
    return Future<T?>.value();
  }
  return showBusyBooksMenu<T>(
    context: context,
    anchorPoint: globalPosition,
    items: items,
  );
}

/// A real nested menu; its label is never a selectable command.
class BusyBooksSubmenuItem<T> extends PopupMenuEntry<T> {
  const BusyBooksSubmenuItem({
    super.key,
    required this.label,
    required this.items,
    this.enabled = true,
  });
  final String label;
  final List<PopupMenuEntry<T>> items;
  final bool enabled;
  @override
  double get height => kMinInteractiveDimension;
  @override
  bool represents(T? value) => false;
  @override
  State<BusyBooksSubmenuItem<T>> createState() =>
      _BusyBooksSubmenuItemState<T>();
}

class _BusyBooksSubmenuItemState<T> extends State<BusyBooksSubmenuItem<T>> {
  @override
  Widget build(BuildContext context) => Text(widget.label);
}

/// Typed command metadata consumed only by the desktop menu serializer.
/// No Flutter Material menu row is built from this entry.
class BusyBooksPopupMenuItem<T> extends PopupMenuEntry<T> {
  const BusyBooksPopupMenuItem({
    super.key,
    required T value,
    required String label,
    IconData? icon,
    Color? iconColor,
    String? shortcut,
    this.gtkAccelerator,
    this.enabled = true,
    bool checked = false,
    bool trailingCheck = false,
    bool mutuallyExclusive = true,
  }) : label = label,
       menuValue = value,
       icon = icon,
       iconColor = iconColor,
       shortcut = shortcut,
       checked = checked,
       trailingCheck = trailingCheck,
       mutuallyExclusive = mutuallyExclusive;

  final String label;
  final T menuValue;
  final IconData? icon;
  final Color? iconColor;
  final String? shortcut;
  final String? gtkAccelerator;
  final bool enabled;
  final bool checked;
  final bool trailingCheck;
  final bool mutuallyExclusive;
  @override
  double get height => 0;
  @override
  bool represents(T? value) => value == menuValue;
  @override
  State<BusyBooksPopupMenuItem<T>> createState() =>
      _BusyBooksMenuMetadataState<T>();
}

class _BusyBooksMenuMetadataState<T> extends State<BusyBooksPopupMenuItem<T>> {
  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Whether [event] is the standard desktop request for an item context menu.
///
/// Linux applications conventionally support both the Menu key and Shift+F10.
bool isBusyBooksContextMenuKeyEvent(KeyEvent event) {
  if (event is! KeyDownEvent) {
    return false;
  }
  return event.logicalKey == LogicalKeyboardKey.contextMenu ||
      (event.logicalKey == LogicalKeyboardKey.f10 &&
          HardwareKeyboard.instance.isShiftPressed);
}
