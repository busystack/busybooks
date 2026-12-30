import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/linux/linux_header_style.dart';
import '../../app/localization.dart';
import '../../platform/app_platform.dart';
import '../../reading/application/reader_controller.dart';
import '../../reading/domain/publication_outline.dart';
import '../../reading/presentation/publication_location.dart';

class ReadingLocationControl extends StatelessWidget {
  const ReadingLocationControl._({
    required this.title,
    required this.reference,
  });

  static const double _maxWidth = 132;
  final String title, reference;

  factory ReadingLocationControl.forReader(
    BuildContext context,
    ReaderState state,
    ReaderController reader,
  ) {
    final l = context.l10n;
    final page = (state.location['anchor'] as Map?)?['page'] as int?;
    final pdf = reader.book?.pageBased == true;
    final pageReference = pdf && page != null
        ? PublicationPageReference.pdf(page, state.pages, state.labels)
        : null;
    final progress =
        '${((state.location['progress'] as num? ?? reader.book?.progress ?? 0) * 100).round()}%';
    final anchor = state.location['anchor'] as Map?;
    final available =
        state.ready &&
        state.error == null &&
        (pdf
            ? page != null && page >= 0 && page < state.pages
            : anchor?['cfi'] is String || anchor?['index'] is int);
    final title = !available
        ? l.loadingBook
        : pageReference != null
        ? pageReference.display
        : state.location['printPage'] != null
        ? '${state.location['printPage']}'
        : progress;
    final reference = pageReference != null
        ? describePublicationPage(l, pageReference)
        : [
            state.location['chapter']?.toString() ?? '',
            progress,
          ].where((v) => v.isNotEmpty).join(' · ');
    if (isIPad) {
      final value = [
        if (pdf && page != null)
          '${l.page} ${page + 1}'
        else if (state.location['printPage'] != null)
          '${l.printPage} $title'
        else if (state.location['chapter'] case final String chapter
            when chapter.isNotEmpty)
          chapter,
        progress,
      ].join(' · ');
      return ReadingLocationControl._(title: value, reference: value);
    }
    return ReadingLocationControl._(title: title, reference: reference);
  }

  TextStyle? _style(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: busyBooksLinuxHeaderForeground(context));

  double widthFor(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(text: title, style: _style(context)),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.localeOf(context),
      maxLines: 1,
    )..layout(maxWidth: _maxWidth);
    final width = math.min(_maxWidth, painter.width.ceilToDouble());
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) => Semantics(
    container: isIPad,
    label: reference,
    excludeSemantics: true,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: isIPad ? 480 : _maxWidth),
      child: Text(
        title,
        key: const ValueKey('reader-location'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: isIPad
            ? Theme.of(context).textTheme.bodyMedium
            : _style(context),
      ),
    ),
  );
}
