import '../library/domain/book_format.dart';
import 'typography.dart';

const _commonReadingAppearance = <String, dynamic>{
  'publisher': true,
  'font': 'serif',
  'size': 20.0,
  'weight': 400,
  'line': 1.5,
  'paragraph': .6,
  'margin': 32.0,
  'width': 720.0,
  'align': 'start',
  'hyphenate': true,
  'color': 'system',
  'spread': false,
  'rotation': 0,
};
const defaultReadingAppearance = <String, dynamic>{
  ..._commonReadingAppearance,
  'flow': 'paginated',
  'zoom': 'fit-page',
};
const defaultPdfAppearance = <String, dynamic>{
  ..._commonReadingAppearance,
  'flow': 'scrolled',
  'zoom': 'fit-width',
};
const defaultComicAppearance = <String, dynamic>{
  ...defaultReadingAppearance,
  'direction': 'auto',
};

/// Persisted keys stay stable across the settings file and reading-data backups.
/// Fixed-layout EPUB shares the book defaults and uses renderer capabilities
/// to restrict its controls.
enum ReadingProfile {
  reflowable('reading', defaultReadingAppearance),
  pdf('pdfReading', defaultPdfAppearance),
  comic('comicReading', defaultComicAppearance);

  const ReadingProfile(this.key, this.defaults);
  final String key;
  final Map<String, dynamic> defaults;

  static ReadingProfile forFormat(String? format) {
    if (isComicFormat(format)) return comic;
    return format == 'pdf' ? pdf : reflowable;
  }

  Map<String, dynamic> normalize(Object? value) =>
      normalizeReadingAppearance(value, profile: this);
}

/// Presets include both limits. Intermediate values are valid, including
/// fractional values restored from a different version of the reader.
enum AppearanceMetric {
  size([12, 14, 16, 18, 20, 22, 24, 28, 32, 36, 40]),
  weight([300, 400, 500, 600, 700]),
  line([1, 1.2, 1.4, 1.5, 1.6, 1.8, 2, 2.2]),
  paragraph([0, .3, .6, .9, 1.2, 1.5, 2]),
  margin([0, 12, 20, 32, 48, 64, 80]),
  width([400, 520, 640, 720, 840, 960, 1200]);

  const AppearanceMetric(this.presets);
  final List<num> presets;
  double get minimum => presets.first.toDouble();
  double get maximum => presets.last.toDouble();

  List<num> choices(num current) =>
      presets.contains(current) ? presets : ([...presets, current]..sort());
}

enum AppearanceOption {
  direction(['auto', 'ltr', 'rtl']),
  align(['start', 'justify', 'center']),
  color(['system', 'light', 'dark', 'sepia']),
  flow(['paginated', 'scrolled']),
  zoom(['fit-page', 'fit-width', '.5', '.75', '1', '1.25', '1.5', '2', '3']);

  const AppearanceOption(this.choices);
  final List<String> choices;
}

const appearanceSwitches = ['publisher', 'hyphenate', 'spread'];
const pageRotations = [0, 90, 180, 270];

final class AppearanceRules {
  const AppearanceRules(this.profile, this.typography);
  AppearanceRules.defaults(ReadingProfile profile)
    : this(
        profile,
        profile == ReadingProfile.reflowable
            ? TypographyCapabilities.reflowable
            : TypographyCapabilities.none,
      );

  final ReadingProfile profile;
  final TypographyCapabilities typography;
  bool get pageColor => profile != ReadingProfile.comic;
  bool get direction => profile == ReadingProfile.comic;
  bool get rotation => profile == ReadingProfile.pdf;
  bool get flow => typography.textMetrics || profile == ReadingProfile.pdf;
  bool get zoom => !typography.textMetrics;
  bool get publisher => typography.fontFamily || typography.textMetrics;

  static final metricFields = Set<String>.unmodifiable({
    for (final metric in AppearanceMetric.values) metric.name,
    'align',
    'hyphenate',
  });

  bool permits(Iterable<String> keys) => keys.every(
    (key) => switch (key) {
      'color' => pageColor,
      'direction' => direction,
      'rotation' => rotation,
      'flow' => flow,
      'zoom' => zoom,
      'spread' => true,
      'font' => typography.fontFamily,
      'publisher' => publisher,
      _ => metricFields.contains(key) && typography.textMetrics,
    },
  );
}

/// Changing text styling opts out of publisher styles. Geometry and page
/// presentation are independent, so changing width preserves that choice.
Map<String, dynamic> appearanceChange(String key, Object value) => {
  key: value,
  if (const {
    'font',
    'size',
    'line',
    'weight',
    'paragraph',
    'align',
    'hyphenate',
  }.contains(key))
    'publisher': false,
};

Map<String, dynamic> normalizeReadingAppearance(
  Object? value, {
  ReadingProfile profile = ReadingProfile.reflowable,
}) {
  final result = {...profile.defaults};
  if (value is! Map) return result;
  result['font'] = (FontChoice.parse(value['font']) ?? FontChoice.serif)
      .toJson();
  for (final key in appearanceSwitches) {
    if (value[key] is bool) result[key] = value[key];
  }
  for (final field in AppearanceMetric.values) {
    final n = value[field.name];
    if (n is num && n.isFinite) {
      result[field.name] = n.clamp(field.minimum, field.maximum);
    }
  }
  for (final field in AppearanceOption.values) {
    final choice = value[field.name];
    if (field.choices.contains(choice)) result[field.name] = choice;
  }
  if (pageRotations.contains(value['rotation'])) {
    result['rotation'] = value['rotation'];
  }
  return result;
}
