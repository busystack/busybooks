import '../../../l10n/generated/app_localizations.dart';
import '../../core/appearance_rules.dart';

extension AppearanceOptionLabels on AppearanceOption {
  String title(AppLocalizations l) => switch (this) {
    AppearanceOption.color => l.pageColor,
    AppearanceOption.flow => l.readingMode,
    AppearanceOption.direction => l.readingDirection,
    AppearanceOption.align => l.alignment,
    AppearanceOption.zoom => l.zoom,
  };

  String label(AppLocalizations l, String value) => switch (value) {
    'system' => l.system,
    'light' => l.light,
    'dark' => l.dark,
    'sepia' => l.sepia,
    'paginated' => l.paginated,
    'scrolled' => l.continuous,
    'auto' => l.directionAuto,
    'ltr' => l.directionLtr,
    'rtl' => l.directionRtl,
    'start' => l.start,
    'justify' => l.justify,
    'center' => l.center,
    'fit-page' => l.fitPage,
    'fit-width' => l.fitWidth,
    _ when this == AppearanceOption.zoom =>
      '${(double.parse(value) * 100).round()}%',
    _ => value,
  };
}

extension AppearanceMetricLabels on AppearanceMetric {
  String title(AppLocalizations l) => switch (this) {
    AppearanceMetric.size => l.fontSize,
    AppearanceMetric.line => l.lineSpacing,
    AppearanceMetric.width => l.readingWidth,
    AppearanceMetric.margin => l.margins,
    AppearanceMetric.weight => l.fontWeight,
    AppearanceMetric.paragraph => l.paragraphSpacing,
  };

  String label(AppLocalizations l, num value) {
    final number = value == value.roundToDouble()
        ? value.toInt().toString()
        : value.toString();
    return switch (this) {
      AppearanceMetric.weight => switch (value) {
        300 => l.lightWeight,
        400 => l.regular,
        500 => l.mediumWeight,
        600 => l.semibold,
        700 => l.boldWeight,
        _ => number,
      },
      AppearanceMetric.line => '$number×',
      AppearanceMetric.paragraph => '$number em',
      _ => '$number px',
    };
  }
}
