// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.

import 'package:flutter/widgets.dart';
import 'package:yaru/yaru.dart';

import 'buttons.dart';
import 'colors.dart';
import 'material.dart';
import 'tokens.dart';

/// A native contextual information bar embedded in the surrounding layout.
///
/// This mirrors Libadwaita's banner pattern: the host decides when the banner
/// is revealed, while the banner owns semantic surface, typography, and
/// native action-control presentation without floating over content.
class BusyBooksBanner extends StatelessWidget {
  const BusyBooksBanner({
    super.key,
    required this.title,
    this.actionLabel,
    this.onAction,
    this.suggestedAction = false,
    this.revealed = true,
  }) : assert(actionLabel != null || onAction == null);

  final String title;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool suggestedAction;
  final bool revealed;

  @override
  Widget build(BuildContext context) {
    final colors = BusyBooksSurfaceColors.of(context);
    final actionLabel = this.actionLabel;
    final action = actionLabel == null
        ? null
        : suggestedAction
        ? BusyBooksPushButton.suggested(
            onPressed: onAction,
            child: Text(actionLabel),
          )
        : BusyBooksPushButton.standard(
            onPressed: onAction,
            style: FilledButton.styleFrom(
              padding: const EdgeInsets.symmetric(
                horizontal: BusyBooksSpacing.sm,
              ),
              visualDensity: VisualDensity.compact,
            ),
            child: Text(actionLabel),
          );
    final banner = Semantics(
      container: true,
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.panel,
          border: Border(bottom: BorderSide(color: colors.divider)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: BusyBooksSpacing.md,
            vertical: BusyBooksSpacing.xs,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 2,
                  softWrap: true,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: colors.foreground),
                  textAlign: TextAlign.start,
                ),
              ),
              if (action != null) ...[
                const SizedBox(width: BusyBooksSpacing.md),
                action,
              ],
            ],
          ),
        ),
      ),
    );
    final revealDuration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : BusyBooksMotion.bannerReveal;
    if (revealDuration == Duration.zero) {
      return ClipRect(child: revealed ? banner : const SizedBox.shrink());
    }
    return ClipRect(
      child: AnimatedSize(
        alignment: Alignment.topCenter,
        clipBehavior: Clip.hardEdge,
        duration: revealDuration,
        reverseDuration: revealDuration,
        curve: BusyBooksMotion.bannerRevealCurve,
        child: revealed ? banner : const SizedBox.shrink(),
      ),
    );
  }
}

enum BusyBooksStatusKind { information, success, warning, error }

class BusyBooksStatusBox extends StatelessWidget {
  const BusyBooksStatusBox({
    super.key,
    required this.message,
    this.kind = BusyBooksStatusKind.information,
  });

  final String message;
  final BusyBooksStatusKind kind;

  @override
  Widget build(BuildContext context) {
    return YaruInfoBox(
      yaruInfoType: switch (kind) {
        BusyBooksStatusKind.information => YaruInfoType.information,
        BusyBooksStatusKind.success => YaruInfoType.success,
        BusyBooksStatusKind.warning => YaruInfoType.warning,
        BusyBooksStatusKind.error => YaruInfoType.danger,
      },
      subtitle: Text(message),
    );
  }
}
