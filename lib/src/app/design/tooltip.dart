// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'material.dart';
import 'tokens.dart';

/// A header hint uses a host tooltip window, never the embedded book's pixels.
/// Flutter's tooltip remains metadata; native windows keep hints above WebKit.
class BusyBooksHeaderTooltip extends StatefulWidget {
  const BusyBooksHeaderTooltip({
    super.key,
    required this.message,
    required this.child,
    this.excludeFromSemantics = true,
    this.positionDelegate,
  });
  final String message;
  final Widget child;
  final bool excludeFromSemantics;
  final TooltipPositionDelegate? positionDelegate;
  @override
  State<BusyBooksHeaderTooltip> createState() => _BusyBooksHeaderTooltipState();
}

class _BusyBooksHeaderTooltipState extends State<BusyBooksHeaderTooltip>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _channel = MethodChannel('io.busystack.busybooks/reader');
  static int _serial = 0;
  Timer? _timer;
  int? _identity;
  int? _shown;
  late final AnimationController _fade;
  static _BusyBooksHeaderTooltipState? _visibleHint;
  TooltipThemeData? _resolvedTheme;
  TextScaler? _resolvedScaler;
  bool get _native =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.windows);
  @override
  void initState() {
    super.initState();
    // RawTooltip, used by BusyMark's themed Tooltip, fades in for 150 ms and
    // out for 75 ms. Keep those same transitions in the primary animation clock.
    _fade =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 150),
          reverseDuration: const Duration(milliseconds: 75),
        )..addListener(() {
          if (_shown case final id?) {
            unawaited(
              _invoke('headerHintOpacity', {'id': id, 'opacity': _fade.value}),
            );
          }
        });
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_key);
  }

  bool _key(KeyEvent event) {
    _hide();
    return false;
  }

  @override
  void didChangeMetrics() => _hide();
  Future<void> _invoke(String method, Object? value) async {
    try {
      await _channel.invokeMethod<void>(method, value);
    } on MissingPluginException {
      /* No desktop host in a widget-only environment. */
    } on PlatformException catch (error) {
      debugPrint('Header hint: $error');
    }
  }

  void _hide() {
    _timer?.cancel();
    final id = _identity;
    _identity = null;
    _shown = null;
    if (identical(_visibleHint, this)) _visibleHint = null;
    _fade.stop();
    if (id != null) unawaited(_invoke('hideHeaderHint', id));
  }

  void _enter() {
    if (widget.message.isEmpty) return;
    final replacing = _visibleHint != null;
    _visibleHint?._hide();
    _hide();
    final id = ++_serial;
    _identity = id;
    final wait = replacing
        ? Duration.zero
        : TooltipTheme.of(context).waitDuration ?? BusyBooksMotion.tooltipWait;
    _timer = Timer(wait, () async {
      if (!mounted || _identity != id) return;
      final box = context.findRenderObject();
      if (box is! RenderBox || !box.hasSize) return;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      final frame = await BusyBooksTooltipStyle.nativeFrame(
        context,
        widget.message,
      );
      if (!mounted || _identity != id) return;
      final reducedMotion = MediaQuery.disableAnimationsOf(context);
      await _invoke('headerHint', {
        'id': id,
        'message': widget.message,
        ...frame,
        'opacity': reducedMotion ? 1.0 : 0.0,
        'anchor': {
          'x': rect.left,
          'y': rect.top,
          'width': rect.width,
          'height': rect.height,
        },
      });
      if (!mounted || _identity != id) return;
      _shown = id;
      _visibleHint = this;
      if (reducedMotion) {
        _fade.value = 1;
      } else {
        unawaited(_fade.forward(from: 0));
      }
    });
  }

  void _exit() {
    _timer?.cancel();
    _timer = Timer(
      TooltipTheme.of(context).exitDuration ??
          const Duration(milliseconds: 100),
      () {
        final id = _identity;
        if (_shown == null || MediaQuery.disableAnimationsOf(context)) {
          _hide();
        } else {
          unawaited(
            _fade.reverse().whenComplete(() {
              if (mounted && _identity == id) _hide();
            }),
          );
        }
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = TooltipTheme.of(context),
        scaler = MediaQuery.textScalerOf(context);
    if (_resolvedTheme != null &&
        (_resolvedTheme != theme || _resolvedScaler != scaler)) {
      _hide();
    }
    _resolvedTheme = theme;
    _resolvedScaler = scaler;
  }

  @override
  void didUpdateWidget(covariant BusyBooksHeaderTooltip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message) _hide();
  }

  @override
  void dispose() {
    _hide();
    _fade.dispose();
    HardwareKeyboard.instance.removeHandler(_key);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: _native ? (_) => _enter() : null,
    onExit: _native ? (_) => _exit() : null,
    child: Listener(
      onPointerDown: (_) => _hide(),
      child: TooltipVisibility(
        visible: !_native,
        child: Tooltip(
          message: widget.message,
          excludeFromSemantics: widget.excludeFromSemantics,
          positionDelegate: positionDelegate,
          child: widget.child,
        ),
      ),
    ),
  );
  TooltipPositionDelegate get positionDelegate =>
      widget.positionDelegate ??
      (info) => BusyBooksTooltipStyle.belowHeader(context, info);
}

/// Cross-toolkit tooltip visuals.
///
/// Flutter and the native GTK header bar render their own tooltip widgets.
/// Keeping the palette and shape here lets each toolkit retain its native
/// layout, positioning, focus, and motion while presenting the same surface.
abstract final class BusyBooksTooltipStyle {
  /// Paint the same Container + Center + Text composition used by Tooltip's
  /// themed box. Only these hint pixels go to the native host; the publication
  /// is neither captured nor touched. Native hosts supply stacking and input
  /// behavior, with no separate toolkit palette, font or box geometry.
  static Future<Map<String, Object>> nativeFrame(
    BuildContext context,
    String message,
  ) async {
    final theme = TooltipTheme.of(context);
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final textStyle =
        theme.textStyle ??
        Theme.of(context).textTheme.bodyMedium!.copyWith(
          color: foreground,
          fontSize: BusyBooksTypography.tooltipFontSize,
        );
    final decoration =
        theme.decoration as BoxDecoration? ??
        BoxDecoration(
          color: background,
          border: Border.all(color: border),
          borderRadius: borderRadius,
        );
    final insets =
        (theme.padding ?? padding).resolve(direction) +
        decoration.padding.resolve(direction);
    final margin = (theme.margin ?? EdgeInsets.zero).resolve(direction);
    final maxWidth = math.max(
      1.0,
      MediaQuery.sizeOf(context).width -
          BusyBooksSpacing.sm * 2 -
          margin.horizontal,
    );
    final text = TextPainter(
      text: TextSpan(text: message, style: textStyle),
      textDirection: direction,
      textScaler: scaler,
      textAlign: theme.textAlign ?? TextAlign.start,
    )..layout(maxWidth: math.max(1, maxWidth - insets.horizontal));
    final size = (theme.constraints ?? constraints).constrain(
      Size(text.width + insets.horizontal, text.height + insets.vertical),
    );
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(ratio);
    final painter = decoration.createBoxPainter();
    painter.paint(
      canvas,
      Offset.zero,
      ImageConfiguration(
        size: size,
        textDirection: direction,
        devicePixelRatio: ratio,
      ),
    );
    // Container's decoration border participates in padding. Center places the
    // line inside the remaining constrained box, just as BusyMark's Tooltip.
    text.paint(
      canvas,
      Offset(
        insets.left + (size.width - insets.horizontal - text.width) / 2,
        insets.top + (size.height - insets.vertical - text.height) / 2,
      ),
    );
    painter.dispose();
    text.dispose();
    final picture = recorder.endRecording();
    final width = (size.width * ratio).ceil(),
        height = (size.height * ratio).ceil();
    final image = await picture.toImage(width, height);
    picture.dispose();
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      ))!;
      return {
        'width': width,
        'height': height,
        'scale': ratio,
        'pixels': data.buffer.asUint8List(
          data.offsetInBytes,
          data.lengthInBytes,
        ),
        'style': {
          'background': decoration.color!.toARGB32(),
          'foreground': textStyle.color!.toARGB32(),
          'border': decoration.border!.top.color.toARGB32(),
          'borderWidth': decoration.border!.top.width,
          'radius': decoration.borderRadius!.resolve(direction).topLeft.x,
          'contentInsets': {
            'left': insets.left,
            'top': insets.top,
            'right': insets.right,
            'bottom': insets.bottom,
          },
          'padding': {
            'left': (theme.padding ?? padding).resolve(direction).left,
            'right': (theme.padding ?? padding).resolve(direction).right,
            'top': (theme.padding ?? padding).resolve(direction).top,
            'bottom': (theme.padding ?? padding).resolve(direction).bottom,
          },
          'fontFamily': textStyle.fontFamily ?? '',
          'fontSize': textStyle.fontSize!,
          'textScale': scaler.scale(textStyle.fontSize!) / textStyle.fontSize!,
          'minHeight': (theme.constraints ?? constraints).minHeight,
          'waitMilliseconds':
              (theme.waitDuration ?? BusyBooksMotion.tooltipWait)
                  .inMilliseconds,
          'exitMilliseconds':
              (theme.exitDuration ?? const Duration(milliseconds: 100))
                  .inMilliseconds,
        },
      };
    } finally {
      image.dispose();
    }
  }

  /// Center header hints below their controls, within the window edges.
  static Offset belowHeader(
    BuildContext context,
    TooltipPositionContext info,
  ) => Offset(
    (info.target.dx - info.tooltipSize.width / 2).clamp(
      BusyBooksSpacing.sm,
      math.max(
        BusyBooksSpacing.sm,
        info.overlaySize.width - info.tooltipSize.width - BusyBooksSpacing.sm,
      ),
    ),
    info.target.dy + info.targetSize.height / 2 + BusyBooksSpacing.sm,
  );

  /// Keep sidebar tooltips inside their Flutter surface, above native content.
  static Offset positionWithin(
    BuildContext context,
    TooltipPositionContext info,
  ) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.constraints.hasBoundedWidth) {
      return info.target;
    }
    final left = box.localToGlobal(Offset.zero).dx + BusyBooksSpacing.sm;
    // The tooltip delegate runs during overlay layout; reading an unrelated
    // RenderBox.size there violates Flutter's layout ownership contract.
    final right = left + box.constraints.maxWidth - BusyBooksSpacing.sm * 2;
    return Offset(
      (info.target.dx - info.tooltipSize.width / 2).clamp(
        left,
        math.max(left, right - info.tooltipSize.width),
      ),
      (info.target.dy + info.verticalOffset).clamp(
        0.0,
        math.max(0.0, info.overlaySize.height - info.tooltipSize.height),
      ),
    );
  }

  static final Color background = BusyBooksLinuxPalette.black.withValues(
    alpha: BusyBooksAlpha.tooltipBackground,
  );
  static const Color foreground = BusyBooksLinuxPalette.white;
  static final Color border = BusyBooksLinuxPalette.white.withValues(
    alpha: BusyBooksAlpha.tooltipBorder,
  );
  static const EdgeInsets padding = EdgeInsets.symmetric(
    horizontal: BusyBooksSpacing.tooltipHorizontal,
    vertical: BusyBooksSpacing.tooltipVertical,
  );
  static const BorderRadius borderRadius = BorderRadius.all(
    Radius.circular(BusyBooksRadius.tooltip),
  );
  static const BoxConstraints constraints = BoxConstraints(
    minHeight: BusyBooksSizes.tooltipMinHeight,
  );
}
