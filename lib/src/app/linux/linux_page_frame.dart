// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'package:flutter/material.dart';

import '../../platform/app_platform.dart';
import '../busybooks_design.dart';
import '../localization.dart';
import 'linux_header_style.dart';
import 'linux_window_host.dart';

/// The canonical Linux page composition.
///
/// The sidebar header and body are a single full-height child of one clipped
/// allocation, so their visible edge is physically identical at every frame.
class LinuxPageFrame extends StatefulWidget {
  const LinuxPageFrame({
    super.key,
    required this.header,
    required this.body,
    this.sidebarHeader,
    this.sidebarBody,
    this.sidebarAvailable = false,
    this.sidebarExpanded = false,
    this.sidebarOverlay = false,
    this.sidebarTransitionGeneration = 0,
    this.onSidebarDismiss,
  });

  final Widget header;
  final Widget body;
  final Widget? sidebarHeader;
  final Widget? sidebarBody;
  final bool sidebarAvailable;
  final bool sidebarExpanded;
  final bool sidebarOverlay;
  final int sidebarTransitionGeneration;
  final VoidCallback? onSidebarDismiss;

  static bool sidebarReadyOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SidebarReady>()?.ready ??
      true;

  @override
  State<LinuxPageFrame> createState() => _LinuxPageFrameState();
}

class _LinuxPageFrameState extends State<LinuxPageFrame>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    animationBehavior: AnimationBehavior.preserve,
    value: _targetVisible ? 1 : 0,
  );
  final _bodyKey = GlobalKey();
  final _headerKey = GlobalKey();
  final _sidebarBodyKey = GlobalKey();
  late int _generation;
  bool _disableAnimations = false;

  bool get _hasSidebar =>
      widget.sidebarHeader != null && widget.sidebarBody != null;
  bool get _targetVisible =>
      _hasSidebar && widget.sidebarAvailable && widget.sidebarExpanded;

  @override
  void initState() {
    super.initState();
    _generation = widget.sidebarTransitionGeneration;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disabled = MediaQuery.disableAnimationsOf(context);
    if (disabled != _disableAnimations) {
      _disableAnimations = disabled;
      if (disabled && _controller.isAnimating) {
        _controller.value = _targetVisible ? 1 : 0;
      }
    }
  }

  @override
  void didUpdateWidget(covariant LinuxPageFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    final target = _targetVisible ? 1.0 : 0.0;
    if (widget.sidebarTransitionGeneration == _generation) {
      final oldTarget =
          oldWidget.sidebarHeader != null &&
          oldWidget.sidebarBody != null &&
          oldWidget.sidebarAvailable &&
          oldWidget.sidebarExpanded;
      if (oldTarget != _targetVisible) {
        _controller
          ..stop()
          ..value = target;
      }
      return;
    }
    _generation = widget.sidebarTransitionGeneration;
    if (_disableAnimations ||
        oldWidget.sidebarOverlay != widget.sidebarOverlay) {
      _controller.value = target;
      return;
    }
    final distance = (target - _controller.value).abs();
    if (distance == 0) {
      _controller
        ..stop()
        ..value = target;
      return;
    }
    _controller.animateTo(
      target,
      duration: BusyBooksMotion.sidebar * distance,
      curve: BusyBooksMotion.presentationCurve,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // On iPad the system text size can make a single title taller than the
  // desktop titlebar. Both panes and the temporary panel use this same edge.
  double _headerHeight(BuildContext context) {
    const minimum = BusyBooksLinuxWindowMetrics.headerHeight;
    if (!isIPad) return minimum;
    final style = busyBooksLinuxHeaderBrandStyle(context);
    final scaler = MediaQuery.textScalerOf(context);
    final line = scaler.scale(style.fontSize!) * (style.height ?? 1.2);
    return (line.ceilToDouble() + 2 * BusyBooksSpacing.sm)
        .clamp(minimum, double.infinity)
        .toDouble();
  }

  @override
  Widget build(BuildContext context) {
    final colors = BusyBooksSurfaceColors.of(context);
    final headerHeight = _headerHeight(context);
    final metrics = LinuxWindowMetricsScope.of(context);
    final textDirection = Directionality.of(context);
    final sidebarAtLeft = textDirection == TextDirection.ltr;
    final sidebarControlInset = sidebarAtLeft
        ? metrics.leftControlInset
        : metrics.rightControlInset;
    final oppositeControlInset = sidebarAtLeft
        ? metrics.rightControlInset
        : metrics.leftControlInset;
    final retainedSidebar = KeyedSubtree(
      key: _sidebarBodyKey,
      child: widget.sidebarBody ?? const SizedBox.shrink(),
    );
    final sidebar = _hasSidebar
        ? SizedBox(
            width: BusyBooksSizes.sidebarWidth,
            child: ColoredBox(
              color: colors.sidebar,
              child: Column(
                children: [
                  SizedBox(
                    height: headerHeight,
                    child: Padding(
                      padding: sidebarAtLeft
                          ? EdgeInsets.only(left: sidebarControlInset)
                          : EdgeInsets.only(right: sidebarControlInset),
                      child: widget.sidebarHeader!,
                    ),
                  ),
                  Expanded(child: retainedSidebar),
                ],
              ),
            ),
          )
        : null;
    final main = _LinuxFrameMain(
      header: KeyedSubtree(
        key: _headerKey,
        child: ColoredBox(color: colors.headerbarFlat, child: widget.header),
      ),
      body: KeyedSubtree(key: _bodyKey, child: widget.body),
    );
    Widget frame({bool forceOverlay = false}) => AnimatedBuilder(
      animation: _controller,
      child: main,
      builder: (context, mainChild) {
        final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
        final rawWidth = BusyBooksSizes.sidebarWidth * _controller.value;
        final presentedWidth =
            (rawWidth * devicePixelRatio).round() / devicePixelRatio;
        final widthFactor = presentedWidth / BusyBooksSizes.sidebarWidth;
        final sidebarSideOverlap = (sidebarControlInset - presentedWidth)
            .clamp(0.0, double.infinity)
            .toDouble();
        final leftObstruction = sidebarAtLeft
            ? sidebarSideOverlap
            : oppositeControlInset;
        final rightObstruction = sidebarAtLeft
            ? oppositeControlInset
            : sidebarSideOverlap;
        final sidebarInteractive = _targetVisible && _controller.value == 1;
        Widget sidebarViewport(Widget pane) => DecoratedBox(
          key: const ValueKey('linux-sidebar-viewport'),
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            border: BorderDirectional(
              end: BorderSide(
                color: colors.sidebarBorder.withValues(
                  alpha: presentedWidth == 0 ? 0 : colors.sidebarBorder.a,
                ),
              ),
            ),
          ),
          child: IgnorePointer(
            ignoring: !sidebarInteractive,
            child: ExcludeFocus(
              excluding: !sidebarInteractive,
              child: ExcludeSemantics(
                excluding: !sidebarInteractive,
                child: TickerMode(
                  enabled: sidebarInteractive || _controller.value > 0,
                  child: ClipRect(
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      widthFactor: widthFactor,
                      child: Offstage(
                        offstage: presentedWidth == 0,
                        child: _SidebarReady(
                          ready: sidebarInteractive,
                          child: pane,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        if (widget.sidebarOverlay || forceOverlay) {
          return Stack(
            children: [
              Positioned.fill(
                child: Column(
                  children: [
                    SizedBox(
                      height: headerHeight,
                      child: LinuxPageHeaderInsetsScope(
                        leftObstruction: metrics.leftControlInset,
                        rightObstruction: metrics.rightControlInset,
                        child: (mainChild! as _LinuxFrameMain).header,
                      ),
                    ),
                    Expanded(
                      child: ExcludeFocus(
                        excluding: _targetVisible,
                        child: ExcludeSemantics(
                          excluding: _targetVisible,
                          child: (mainChild as _LinuxFrameMain).body,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if ((_targetVisible || presentedWidth > 0) &&
                  widget.onSidebarDismiss != null)
                PositionedDirectional(
                  start: presentedWidth,
                  end: 0,
                  top: headerHeight,
                  bottom: 0,
                  child: IgnorePointer(
                    ignoring: !_targetVisible,
                    child: ExcludeSemantics(
                      excluding: !_targetVisible,
                      child: Semantics(
                        button: true,
                        label: MaterialLocalizations.of(context)
                            .modalBarrierDismissLabel,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: widget.onSidebarDismiss,
                          child: ColoredBox(
                            color: colors.foreground.withValues(
                              alpha: .08 * _controller.value,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              if (sidebar != null)
                PositionedDirectional(
                  start: 0,
                  top: headerHeight,
                  bottom: 0,
                  child: sidebarViewport(
                    SizedBox(
                      width: BusyBooksSizes.sidebarWidth,
                      child: ColoredBox(
                        color: colors.sidebar,
                        child: retainedSidebar,
                      ),
                    ),
                  ),
                ),
            ],
          );
        }
        return Row(
          children: [
            if (sidebar != null) sidebarViewport(sidebar),
            Expanded(
              child: Column(
                children: [
                  SizedBox(
                    height: headerHeight,
                    child: LinuxPageHeaderInsetsScope(
                      leftObstruction: leftObstruction,
                      rightObstruction: rightObstruction,
                      child: (mainChild! as _LinuxFrameMain).header,
                    ),
                  ),
                  Expanded(child: (mainChild as _LinuxFrameMain).body),
                ],
              ),
            ),
          ],
        );
      },
    );
    if (!isIPad) return frame();
    // A route can be laid out at its previous constraints for one frame
    // during window resizing. Never allocate a 300-point sidebar beside
    // a header that no longer has room for its controls.
    return LayoutBuilder(
      builder: (_, bounds) => frame(
        forceOverlay:
            bounds.maxWidth < BusyBooksSizes.workspaceSidebarBreakpoint,
      ),
    );
  }
}

class _LinuxFrameMain extends StatelessWidget {
  const _LinuxFrameMain({required this.header, required this.body});

  final Widget header;
  final Widget body;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

class BusyBooksLinuxBrandHeader extends StatelessWidget {
  const BusyBooksLinuxBrandHeader({super.key});

  @override
  Widget build(BuildContext context) {
    return LinuxTitlebarGestureRegion(
      child: Center(
        child: Text(
          context.l10n.appTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: busyBooksLinuxHeaderBrandStyle(context),
        ),
      ),
    );
  }
}

class _SidebarReady extends InheritedWidget {
  const _SidebarReady({required this.ready, required super.child});

  final bool ready;

  @override
  bool updateShouldNotify(_SidebarReady oldWidget) => ready != oldWidget.ready;
}
