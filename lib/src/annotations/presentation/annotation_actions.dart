import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/localization.dart';
import '../../app/product_actions.dart';
import '../../library/domain/book.dart';
import '../application/annotation_drafts.dart';

Future<bool> confirmAnnotationRemoval(BuildContext context) => confirm(
  context,
  context.l10n.delete,
  context.l10n.removeAnnotationHelp,
  destructive: true,
);

Future<void> deleteAnnotation(
  BuildContext context,
  WidgetRef ref,
  ReadingAnnotation annotation,
) => ref
    .read(annotationDraftsProvider.notifier)
    .deleteAnnotation(
      annotation.id,
      confirm: () => confirmAnnotationRemoval(context),
    );
