// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.

import 'package:flutter/widgets.dart';
import 'package:yaru/yaru.dart';

import '../../platform/app_platform.dart';
import 'colors.dart';
import 'material.dart';
import 'surfaces.dart';
import 'tokens.dart';

Color busyBooksDialogSurfaceColor(BuildContext context) {
  return DialogTheme.of(context).backgroundColor ??
      BusyBooksSurfaceColors.of(context).dialog;
}

class BusyBooksDialogTitleBar extends StatelessWidget {
  const BusyBooksDialogTitleBar({
    super.key,
    this.title,
    this.centerTitle = true,
    this.closeSemanticLabel,
    this.closable = true,
    this.showDividerInHighContrast = true,
  });

  final Widget? title;
  final bool centerTitle;
  final String? closeSemanticLabel;
  final bool closable;
  final bool showDividerInHighContrast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = BusyBooksSurfaceColors.of(context);
    final dialogSurface = busyBooksDialogSurfaceColor(context);
    if (isIPad) {
      return title == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.all(BusyBooksSpacing.md),
              child: DefaultTextStyle(
                style: theme.textTheme.titleMedium!,
                textAlign: TextAlign.center,
                child: title!,
              ),
            );
    }
    return Theme(
      data: theme.copyWith(
        appBarTheme: theme.appBarTheme.copyWith(
          backgroundColor: dialogSurface,
          surfaceTintColor: dialogSurface,
          shadowColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
        ),
      ),
      child: YaruDialogTitleBar(
        title: title,
        centerTitle: centerTitle,
        isClosable: closable,
        isActive: true,
        backgroundColor: dialogSurface,
        border: showDividerInHighContrast && theme.colorScheme.isHighContrast
            ? BorderSide(color: colors.divider)
            : BorderSide.none,
        closeSemanticLabel: closeSemanticLabel,
        heroTag: null,
      ),
    );
  }
}

/// BusyMarkDialogIdentity's centered visual and title for informational dialogs.
class BusyBooksDialogIdentity extends StatelessWidget {
  const BusyBooksDialogIdentity({
    super.key,
    required this.visual,
    required this.title,
  });

  static const visualExtent = 128.0;
  static const titleWeight = FontWeight.bold;

  final Widget visual;
  final String title;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Align(
        alignment: Alignment.center,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: BusyBooksSpacing.md),
          child: SizedBox.square(dimension: visualExtent, child: visual),
        ),
      ),
      const SizedBox(height: BusyBooksSpacing.md),
      Text(
        title,
        textAlign: TextAlign.center,
        style:
            Theme.of(context).textTheme.headlineSmall
                ?.copyWith(fontWeight: titleWeight) ??
            const TextStyle(fontWeight: titleWeight),
      ),
    ],
  );
}

class BusyBooksDialogShell extends StatelessWidget {
  const BusyBooksDialogShell({
    super.key,
    required this.title,
    required this.children,
    this.maxWidth = BusyBooksSizes.dialog,
    this.header,
    this.actions = const [],
    this.closable = true,
  });

  final String title;
  final List<Widget> children;
  final double maxWidth;
  final Widget? header;
  final List<Widget> actions;
  final bool closable;

  @override
  Widget build(BuildContext context) {
    final dialogSurface = busyBooksDialogSurfaceColor(context);
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        header ??
            BusyBooksDialogTitleBar(title: Text(title), closable: closable),
        if (isIPad)
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: BusyBooksSpacing.lg,
            ),
            child: body,
          )
        else
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(BusyBooksSpacing.lg),
              child: body,
            ),
          ),
        if (actions.isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(BusyBooksSpacing.lg),
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: BusyBooksSpacing.sm,
              overflowSpacing: BusyBooksSpacing.sm,
              children: actions,
            ),
          ),
      ],
    );
    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: title,
      child: BusyBooksSurfaceScope(
        role: BusyBooksSurfaceRole.dialog,
        child: Dialog(
          insetPadding: isIPad
              ? const EdgeInsets.all(BusyBooksSpacing.sm)
              : null,
          backgroundColor: dialogSurface,
          surfaceTintColor: dialogSurface,
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            // On iPad the keyboard can leave less room than the header
            // and buttons alone. Let the entire form scroll into reach.
            child: isIPad ? SingleChildScrollView(child: content) : content,
          ),
        ),
      ),
    );
  }
}
