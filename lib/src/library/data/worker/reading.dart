part of '../library_store.dart';

/// These are the only commands that modify progress. Transitions always use
/// the committed status, including after a manual change queued ahead of us.
final class SaveReading extends StoreRequest<ReadingProgress> {
  const SaveReading.status(this.id, ReadingStatus this.status)
    : read = null,
      position = null,
      super('saveReading');
  SaveReading.mark(this.id, {int? at})
    : read = at ?? DateTime.now().millisecondsSinceEpoch,
      position = null,
      status = null,
      super('saveReading');
  SaveReading.position(this.id, ReadingPosition this.position, {int? at})
    : read = at ?? DateTime.now().millisecondsSinceEpoch,
      status = null,
      super('saveReading');

  final String id;
  final ReadingStatus? status;
  final ReadingPosition? position;
  final int? read;
  @override
  ReadingProgress _run(_StoreSession store) {
    final database = store.db.database;
    // Extract as one JSON array so booleans and nulls retain their types
    // for validation. Covers and outlines stay on the SQLite side.
    final row = database
        .select(
          r"""SELECT json_extract(json, '$.id', '$.format', '$.state',
        '$.read', '$.progress', '$.anchor', '$.reference') AS reading
      FROM records WHERE id=? AND kind='book'""",
          [id],
        )
        .firstOrNull;
    if (row == null) {
      throw const FormatException('Unknown reading identity');
    }
    final fields = jsonDecode(row['reading'] as String) as List;
    final value = <String, dynamic>{
      'id': fields[0],
      'format': fields[1],
      'state': fields[2],
      'read': fields[3],
      'progress': fields[4],
      'anchor': fields[5],
      'reference': fields[6],
    };
    if (value['id'] != id) {
      throw const FormatException('Unknown reading identity');
    }
    if (status != null) {
      value['state'] = status!.name;
    } else {
      value['read'] = read!;
      if (value['state'] == 'unread') value['state'] = 'reading';
      if (position case final location?) {
        value['anchor'] = location.anchor;
        value['reference'] = location.reference;
        value['progress'] = location.progress;
        if (location.progress >= .999) value['state'] = 'finished';
      }
    }
    validateReadingProgress(value);
    final assignments = [
      r"'$.state', ?",
      if (status == null) r"'$.read', ?",
      if (position != null)
        r"'$.progress', json(?), '$.anchor', json(?), '$.reference', ?",
    ];
    database.execute(
      "UPDATE records SET json=json_set(json, ${assignments.join(', ')}) WHERE id=? AND kind='book'",
      [
        value['state'],
        if (status == null) value['read'],
        if (position != null) ...[
          jsonEncode(value['progress']),
          jsonEncode(value['anchor']),
          value['reference'],
        ],
        id,
      ],
    );
    return ReadingProgress.fromJson(value);
  }
}

final class UpdateBook extends StoreRequest<Book> {
  const UpdateBook(this.id, this.edit) : super('updateBook');
  final String id;
  final BookEdit edit;

  @override
  Book _run(_StoreSession store) {
    final value = store.db.book(id);
    if (value == null) throw const FormatException('Unknown reading identity');
    final Map<String, dynamic> changes = switch (edit) {
      BookProperties e => {
        'title': e.title,
        'author': e.author,
        'series': e.series,
        'seriesOrder': e.seriesOrder,
        'cover': e.cover,
        'coverEdited': e.coverEdited,
        'metadataEdited': true,
      },
      BookAppearance e => {'appearance': e.value},
      PublicationMetadata e => {
        if (e.pdfValidated) 'engineValidated': true,
        if (e.title != null) 'title': e.title,
        if (e.author != null) 'author': e.author,
        if (e.language != null) 'language': e.language,
        if (e.cover != null) ...{'cover': e.cover, 'coverEdited': false},
        if (e.pages != null) 'pages': e.pages,
        if (e.pageLabels != null) 'pageLabels': e.pageLabels,
        if (e.outline != null) 'outline': e.outline,
      },
    };
    // A PDF inspection may finish after the user has saved Properties.
    // Resolve ownership against the committed record in this worker.
    if (edit is PublicationMetadata) {
      if (value['metadataEdited'] == true) {
        changes.remove('title');
        changes.remove('author');
        changes.remove('language');
      }
      if (value['cover'] != null ||
          (value['coverEdited'] ?? value['metadataEdited']) == true) {
        changes.remove('cover');
        changes.remove('coverEdited');
      }
    }
    final changed = const ['title', 'author', 'series'].any(
      (key) =>
          changes.containsKey(key) &&
          (changes[key] ?? '') != (value[key] ?? ''),
    );
    value.addAll(changes);
    if (value['appearance'] != null) {
      value['appearance'] = ReadingProfile.forFormat(value['format'] as String?)
          .normalize(value['appearance']);
    }
    store.db.putBook(value);
    if (changed) store.search.searchRevision++;
    return Book(value);
  }
}
