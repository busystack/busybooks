import 'package:flutter/widgets.dart';

import '../../app/busybooks_design.dart';
import '../../app/busybooks_glyphs.dart';
import '../../app/design/material.dart';
import '../../library/domain/book.dart';
import 'annotation_presentation.dart';

/// The same single-choice palette marks new selections and saved annotations.
class AnnotationSwatch extends StatelessWidget {
  const AnnotationSwatch({
    super.key,
    required this.color,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final AnnotationColor color;
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => BusyBooksHeaderTooltip(
    message: label,
    child: Semantics(
      label: label,
      button: true,
      selected: selected,
      enabled: onTap != null,
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: onTap,
        child: SizedBox.square(
          dimension: 44,
          child: Center(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: annotationHighlightColor(color),
                shape: BoxShape.circle,
                border: Border.all(
                  color: Theme.of(context).colorScheme.onSurface
                      .withValues(alpha: .4),
                ),
              ),
              child: SizedBox.square(
                dimension: 28,
                child: selected
                    ? const Icon(
                        BusyBooksGlyphs.check,
                        size: 18,
                        color: Colors.black87,
                      )
                    : null,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
