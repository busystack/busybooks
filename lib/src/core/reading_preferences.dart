import '../book_workspace/domain/book_sidebar_panel.dart';
import '../library/domain/annotation_limits.dart';
import 'appearance_rules.dart';

export 'appearance_rules.dart';

const _appDefaults = <String, dynamic>{
  'schema': 1,
  'theme': 'system',
  'locale': null,
  'grid': true,
  'sort': 'added',
  'sidebar': true,
  'readerSidebar': false,
  'highlightColor': 'yellow',
  'shortcuts': <String, dynamic>{},
  'voice': '',
  'speed': 1.0,
};
Map<String, dynamic> normalizeAppPreferences(Map<String, dynamic> value) {
  final result = {..._appDefaults};
  if (['system', 'light', 'dark'].contains(value['theme'])) {
    result['theme'] = value['theme'];
  }
  if (['en', 'de'].contains(value['locale'])) {
    result['locale'] = value['locale'];
  }
  for (final key in ['grid', 'sidebar', 'readerSidebar']) {
    if (value[key] is bool) result[key] = value[key];
  }
  if (['title', 'author', 'series', 'read', 'added'].contains(value['sort'])) {
    result['sort'] = value['sort'];
  }
  for (final profile in ReadingProfile.values) {
    result[profile.key] = profile.normalize(value[profile.key]);
  }
  result['readerPanel'] = BookSidebarPanel.fromPreference(value['readerPanel'])
      .name;
  if (AnnotationColor.supports(value['highlightColor'])) {
    result['highlightColor'] = value['highlightColor'];
  }
  if (value['shortcuts'] is Map) {
    result['shortcuts'] = (value['shortcuts'] as Map).cast<String, dynamic>();
  }
  if (value['voice'] is String && (value['voice'] as String).length <= 256) {
    result['voice'] = value['voice'];
  }
  final speed = value['speed'];
  if (speed is num && speed.isFinite) result['speed'] = speed.clamp(.5, 2.0);
  return result;
}
