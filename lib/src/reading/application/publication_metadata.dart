import 'package:collection/collection.dart';

import '../../core/typography.dart';
import '../../library/domain/book.dart';
import '../../library/domain/book_edit.dart';
import '../../library/domain/immutable_json.dart';
import '../domain/publication_outline.dart';
import 'reader_state.dart';

/// Collects one renderer outline at a time. Partial transfers and stale
/// resolutions are never published to storage or the sidebar.
final class PublicationMetadataHandler {
  PublicationMetadataHandler({
    required this.coverFromData,
    required this.persist,
  });
  final Future<String?> Function(String) coverFromData;
  final Future<void> Function(String, PublicationMetadata) persist;
  int? _outlineRevision;
  final _outlineIncoming = <Map<String, dynamic>>[];
  final _destinations = <int, Map<String, dynamic>>{};
  bool _publishedDestinations = false;
  bool _outlineFailed = false;
  static const _equal = DeepCollectionEquality();

  void reset() {
    _outlineRevision = null;
    _outlineIncoming.clear();
    _destinations.clear();
    _publishedDestinations = false;
    _outlineFailed = false;
  }

  Map<String, dynamic>? _assemble(Map<String, dynamic> event) {
    if (event['tocOffset'] is int) {
      final offset = event['tocOffset'] as int,
          revision = event['outlineRevision'];
      final chunk = event['toc'] as List? ?? const [];
      if (offset == 0) {
        if (revision is int &&
            _outlineRevision != null &&
            revision < _outlineRevision!) {
          return null;
        }
        reset();
        _outlineRevision = revision as int?;
      }
      if (revision != _outlineRevision ||
          offset != _outlineIncoming.length ||
          offset + chunk.length > 100000) {
        return null;
      }
      _outlineIncoming.addAll(immutableRecords(chunk));
      if (event['tocComplete'] != true) return null;
      event = {
        ...event,
        'toc': List<Map<String, dynamic>>.of(_outlineIncoming),
      };
      _outlineIncoming.clear();
    }

    return event;
  }

  bool _resolve(Map<String, dynamic> event, ReaderState state) {
    if (_outlineFailed ||
        event['outlineRevision'] != _outlineRevision ||
        _outlineIncoming.isNotEmpty) {
      return false;
    }
    for (final patch in event['tocUpdates'] as List) {
      if (patch is! Map) continue;
      final index = state.outline.indices[patch['id']];
      if (index == null) continue;
      final previous = _destinations[index] ?? state.toc[index];
      final changed = <String, dynamic>{
        for (final key in ['anchor', 'href', 'pageLabel'])
          if (patch.containsKey(key) &&
              !_equal.equals(patch[key], previous[key]))
            key: patch[key],
      };
      if (changed.isNotEmpty) {
        _destinations[index] = immutableJson({...previous, ...changed});
      }
    }
    // Reveal the first usable destinations immediately. Limit further
    // snapshots to about eight per outline regardless of renderer chunk size.
    return event['tocResolved'] == true ||
        (_destinations.isNotEmpty &&
            (!_publishedDestinations ||
                _destinations.length * 8 >= state.toc.length));
  }

  Future<bool> _persist(
    Map<String, dynamic> event,
    Book? current,
    List<Map<String, dynamic>> records,
    bool Function() isCurrent,
  ) async {
    final pdf = current?.format == 'pdf';
    // A completed PDF transfer contains the tree, not its destinations.
    // Empty trees and single-message outlines do not need a resolution pass.
    final pendingDestinations =
        pdf && records.isNotEmpty && event['outlineRevision'] != null;
    final saveOutline =
        event.containsKey('toc') &&
        !_outlineFailed &&
        (!pdf || event['tocIncomplete'] != true) &&
        (event['tocResolved'] == true ||
            (!pendingDestinations && event['tocUpdates'] == null));
    if (current != null &&
        (pdf ||
            saveOutline ||
            event.containsKey('pages') ||
            event.containsKey('labels'))) {
      String? field(String key) {
        final value = event[key];
        if (!pdf || current.details.metadataEdited || value is! String) {
          return null;
        }
        final text = value.trim();
        final previous = switch (key) {
          'title' => current.title,
          'author' => current.author,
          _ => current.language,
        };
        return text.isEmpty || text == previous ? null : text;
      }

      final cover =
          pdf &&
              current.cover == null &&
              !current.details.coverEdited &&
              event['cover'] is String
          ? await coverFromData(event['cover'] as String)
          : null;
      if (!isCurrent()) return false;
      final details = current.details;
      final pages = event['pages'] as int?;
      final labels = event['labelsPending'] == true
          ? null
          : (event['labels'] as List?)?.cast<String>();
      final edit = PublicationMetadata(
        pdfValidated: pdf && !details.engineValidated,
        title: field('title'),
        author: field('author'),
        language: field('language'),
        cover: cover,
        pages: pages == details.pages ? null : pages,
        labels: _equal.equals(labels, details.pageLabels) ? null : labels,
        outline: saveOutline && !_equal.equals(records, details.outline)
            ? records
            : null,
      );
      if (edit.pdfValidated ||
          edit.title != null ||
          edit.author != null ||
          edit.language != null ||
          edit.cover != null ||
          edit.pages != null ||
          edit.pageLabels != null ||
          edit.outline != null) {
        await persist(current.id, edit);
      }
    }

    return isCurrent();
  }

  Future<Map<String, dynamic>?> receive(
    Map<String, dynamic> message, {
    required Book? book,
    required ReaderState Function() read,
    required bool Function() isCurrent,
    required void Function(ReaderState) publish,
  }) async {
    if (!isCurrent()) return null;
    var event = _assemble(message);
    if (event == null) return null;
    final previous = read();
    final pdf = book?.format == 'pdf';
    var records = previous.toc;
    var outline = previous.outline;
    if (event['outlineFailed'] == true) {
      if (event['outlineRevision'] != null &&
          event['outlineRevision'] != _outlineRevision) {
        return null;
      }
      _outlineFailed = true;
      _destinations.clear();
      _outlineIncoming.clear();
    } else if (event['tocUpdates'] is List) {
      if (!_resolve(event, previous)) return null;
      if (_destinations.isNotEmpty) {
        final updated = List.of(records);
        _destinations.forEach((i, value) => updated[i] = value);
        records = UnmodifiableListView(updated);
        outline = outline.resolve(_destinations, pdf: pdf);
        _destinations.clear();
        _publishedDestinations = true;
      }
      event = {...event, 'toc': records};
    } else if (event['toc'] is List) {
      _outlineFailed = false;
      _destinations.clear();
      _publishedDestinations = false;
      _outlineRevision = event['outlineRevision'] as int?;
      records = immutableRecords(event['toc'] as List);
      outline = PublicationOutline.fromRecords(records, pdf: pdf);
    }
    if (!await _persist(event, book, records, isCurrent) || !isCurrent()) {
      return null;
    }
    final state = read();
    publish(
      state.copy(
        toc: records,
        outline: outline,
        outlineStatus: event['outlineFailed'] == true
            ? 'error'
            : event.containsKey('toc')
            ? 'ready'
            : state.outlineStatus,
        fixed: event['fixed'] as bool? ?? state.fixed,
        typography: event.containsKey('typography')
            ? TypographyCapabilities.fromJson(event['typography'])
            : state.typography,
        pages: event['pages'] as int? ?? state.pages,
        labels: (event['labels'] as List?)?.cast<String>() ?? state.labels,
      ),
    );
    return event;
  }
}
