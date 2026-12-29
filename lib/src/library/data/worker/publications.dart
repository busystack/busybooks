part of '../library_store.dart';

final class OpenPath extends StoreRequest<Workspace> {
  const OpenPath(
    this.path, {
    this.expectedId,
    this.document,
    this.acceptChanged = false,
    this.recordRecent = true,
  }) : super('openPath', affectsSearch: true);
  final String path;
  final DocumentGrant? document;
  final String? expectedId;
  final bool acceptChanged, recordRecent;
  @override
  Future<Workspace> _run(_StoreSession store) => store.publications.openPath(
    path,
    expected: expectedId,
    document: document,
    acceptChanged: acceptChanged,
    recordRecent: recordRecent,
  );
}

final class OpenMember extends StoreRequest<Book> {
  const OpenMember(
    this.id,
    this.path, {
    this.resolveLocation = false,
    this.recordRecent = false,
  }) : super('openMember', affectsSearch: true);
  final String id, path;
  final bool resolveLocation, recordRecent;
  @override
  Future<Book> _run(_StoreSession store) async {
    final selected = resolveLocation
        ? (await store.publications.availability([id]))[id]!.path
        : path;
    final result = await store.publications.openBook(selected, expected: id);
    if (recordRecent) store.db.recent(WorkspaceKind.book, id);
    return result;
  }
}

final class LoadBook extends StoreRequest<Book> {
  const LoadBook(this.id) : super('book');
  final String id;
  @override
  Future<Book> _run(_StoreSession store) =>
      store.publications.accessibleBook(id);
}

final class ReadBookRecord extends StoreRequest<Book> {
  const ReadBookRecord(this.id) : super('bookRecord');
  final String id;
  @override
  Book _run(_StoreSession store) =>
      Book(store.db.book(id) ?? (throw const FormatException('Unknown book')));
}

final class CheckAvailability extends StoreRequest<Map<String, BookSource>> {
  CheckAvailability(Iterable<String> ids)
    : ids = List.unmodifiable(ids.take(64)),
      super('availability');
  final List<String> ids;
  @override
  Future<Map<String, BookSource>> _run(_StoreSession store) =>
      store.publications.availability(ids);
}

final class PreparePublication extends StoreRequest<PreparedPublication> {
  const PreparePublication(
    this.id,
    this.path, {
    this.validationToken,
    this.force = false,
  }) : super('prepare');
  final String id, path;
  final String? validationToken;
  final bool force;
  @override
  Future<PreparedPublication> _run(_StoreSession store) =>
      store.publications.prepare(this);
}

final class RegionPreview extends StoreRequest<Uint8List?> {
  RegionPreview(this.bookId, Map<String, dynamic> anchor)
    : anchor = immutableJson(anchor),
      super('regionPreview');
  final String bookId;
  final Map<String, dynamic> anchor;
  @override
  Future<Uint8List?> _run(_StoreSession store) async {
    final owner = store.db.book(bookId);
    if (owner == null || !isComicFormat(owner['format'] as String?)) {
      return null;
    }
    return cachedRegionPreview(
      store.db.root,
      bookId,
      owner['format'] as String,
      anchor,
    );
  }
}

final class CoverFromFile extends StoreRequest<String?> {
  const CoverFromFile(this.path) : super('cover');
  final String path;
  @override
  Future<String?> _run(_StoreSession store) async {
    final file = File(path);
    if (await file.length() > 4 * 1024 * 1024) {
      throw const FormatException('Cover exceeds 4 MiB');
    }
    return libraryCover(
      await file.readAsBytes(),
      p.extension(file.path).toLowerCase() == '.svg'
          ? 'image/svg+xml'
          : 'image/png',
    );
  }
}

final class CoverFromData extends StoreRequest<String?> {
  const CoverFromData(this.data) : super('coverData');
  final String data;
  @override
  FutureOr<String?> _run(_StoreSession store) {
    if (data.length > 6 * 1024 * 1024 || !data.startsWith('data:image/')) {
      throw const FormatException('Cover exceeds resource limit');
    }
    return libraryCover(
      base64Decode(data.split(',').last),
      data.split(';').first.replaceFirst('data:', ''),
    );
  }
}

typedef _Inspection = ({
  String id,
  String path,
  String token,
  FileStat stat,
  String instance,
});

/// The verified source and staged resources have a single owner and lifetime.
final class _Publications {
  _Publications(this.session);
  _StoreDatabase get db => session.db;
  final _StoreSession session;
  _Inspection? _inspection;
  Future<void> clearInspection() async {
    _inspection = null;
    _inspectedFb2 = null;
    await _clearInspectedComic();
  }

  Future<Book> accessibleBook(String id) async {
    final value = db.book(id);
    if (value == null) throw const FormatException('Unknown book');
    return Book(value).withSource((await availability([id]))[id]!);
  }

  Future<Map<String, BookSource>> availability(List<String> ids) async {
    if (ids.isEmpty) return const {};
    final paths = <String, List<Row>>{};
    for (final row in db.database.select("""
      SELECT b.id,l.path,l.status FROM records b
      LEFT JOIN locations l ON l.book_id=b.id
      WHERE b.kind='book' AND b.id IN (${_placeholders(ids.length)})
      ORDER BY b.id,l.preferred DESC,l.verified DESC,l.path
    """, ids)) {
      (paths[row['id'] as String] ??= []).add(row);
    }
    return Map.unmodifiable({
      for (final id in ids) id: await _accessibleSource(paths[id]),
    });
  }

  Future<BookSource> _accessibleSource(List<Row>? locations) async {
    if (locations == null) throw const FormatException('Unknown book');
    // A provider can be offline. Browsing must not download documents or
    // probe an external path outside file coordination.
    if (session.documents != null) {
      return BookSource(locations.first['path'] as String? ?? '');
    }
    var status = BookAvailability.missing;
    for (final row in locations) {
      final path = row['path'] as String? ?? '';
      if (!isNativeAbsoluteReference(path)) continue;
      if (row['status'] == 'changed') {
        status = BookAvailability.changed;
        continue;
      }
      try {
        final handle = await File(path).open();
        await handle.close();
        // Browsing checks accessibility only; identity is verified on opening.
        return BookSource(path, status: BookAvailability.available);
      } on FileSystemException catch (e) {
        if ([13, 5].contains(e.osError?.errorCode)) {
          status = BookAvailability.denied;
        }
      }
    }
    return BookSource(locations.first['path'] as String? ?? '', status: status);
  }

  Future<Book> openBook(
    String input, {
    String? expected,
    bool acceptChanged = false,
    DocumentGrant? document,
  }) async {
    if (session.documents case final locations?) {
      return locations.withSource(input, expected, document, (
        read,
        path,
        resolvedFrom,
      ) async {
        try {
          return await _inspect(
            path,
            expected: expected,
            acceptChanged: acceptChanged,
            read: read,
            resolvedFrom: document == null ? resolvedFrom : null,
          );
        } finally {
          await clearInspection();
        }
      });
    }
    if (document != null) throw StateError('Files access is not enabled');
    return _inspect(input, expected: expected, acceptChanged: acceptChanged);
  }

  Future<Book> _inspect(
    String input, {
    String? expected,
    required bool acceptChanged,
    DocumentRead? read,
    String? resolvedFrom,
  }) async {
    if (isAbsoluteReference(input) && !isNativeAbsoluteReference(input)) {
      throw WorkspaceException(
        FailureKind.missing,
        input,
        'This book path belongs to another operating system',
        bookId: expected,
      );
    }
    final BookPathIdentity identity;
    try {
      identity = BookPathIdentity.resolve(input);
    } on FileSystemException catch (error) {
      throw WorkspaceException(
        FailureKind.classify(error),
        input,
        'The saved book location is unavailable. Reading data has been preserved.',
        bookId: expected,
      );
    }
    final canonical = identity.path;
    final original = read?.grant.path ?? canonical;
    final previousRows = read == null
        ? locationsFor(identity)
        : db.database.select(
            'SELECT book_id FROM locations WHERE path=? ORDER BY verified DESC',
            [original],
          );
    final previous = previousRows.isEmpty
        ? null
        : db.book(previousRows.first['book_id'] as String);
    expected ??= acceptChanged ? null : previous?['id'] as String?;
    if (await FileSystemEntity.type(canonical) != FileSystemEntityType.file) {
      throw WorkspaceException(
        FailureKind.missing,
        canonical,
        'Book not found at its saved location. It may have been moved, deleted, or be on an unavailable drive.',
        bookId: expected,
      );
    }
    await clearInspection();
    late Map<String, dynamic> metadata;
    FileStat? inspectedStat;
    String? inspectedInstance;
    try {
      metadata = await inspectBook(
        canonical,
        () => session.cancelled,
        identified: (id) {
          if (read != null && read.digest != id) {
            throw WorkspaceException(
              FailureKind.changed,
              original,
              'Staged bytes differ from the coordinated read',
              bookId: expected,
            );
          }
          if (expected != null && expected != id) {
            db.database.execute(
              'UPDATE locations SET status=? WHERE book_id=? AND path=?',
              ['changed', expected, original],
            );
            throw WorkspaceException(
              FailureKind.changed,
              canonical,
              'Book contents differ from the saved identity. Reading data has been preserved.',
              bookId: expected,
            );
          }
        },
        comicStagingRoot: p.join(db.root, 'cache', 'comic-v2'),
        validatedStat: (stat) => inspectedStat = stat,
        validatedInstance: (instance) => inspectedInstance = instance,
        retainComic: (prepared) => _inspectedComic = prepared,
        retainFb2: (prepared) => _inspectedFb2 = prepared,
      );
    } catch (error) {
      if (error is WorkspaceException) rethrow;
      final kind = FailureKind.classify(error);
      throw WorkspaceException(
        switch (kind) {
          FailureKind.invalidData ||
          FailureKind.unexpected => FailureKind.damaged,
          _ => kind,
        },
        canonical,
        error.toString(),
        bookId: expected,
      );
    }
    final id = metadata['id'] as String;
    if (expected != null && expected != id) {
      await _clearInspectedComic();
      db.database.execute(
        'UPDATE locations SET status=? WHERE book_id=? AND path=?',
        ['changed', expected, original],
      );
      throw WorkspaceException(
        FailureKind.changed,
        canonical,
        'Book contents differ from the saved identity. Reading data has been preserved.',
        bookId: expected,
      );
    }
    final existing = db.book(id);
    final paths = [
      ...(existing?['paths'] as List? ?? <String>[]).cast<String>(),
    ];
    if (read == null
        ? !paths.any((x) => _matchesLocation(identity, x))
        : !paths.contains(original)) {
      paths.add(original);
    }
    if (session.cancelled) {
      throw WorkspaceException(
        FailureKind.cancelled,
        original,
        'Opening cancelled',
        bookId: expected,
      );
    }
    final value = {...metadata, ...?existing, 'paths': paths};
    db.transaction(() {
      db.putBook(value);
      db.database.execute('UPDATE locations SET preferred=0 WHERE book_id=?', [
        id,
      ]);
      db.database.execute(
        'UPDATE locations SET status=? WHERE path=? AND book_id!=?',
        ['changed', original, id],
      );
      db.database.execute(
        'INSERT INTO locations(book_id,path,status,verified,preferred) VALUES(?,?,?,?,1) ON CONFLICT(book_id,path) DO UPDATE SET status=excluded.status,verified=excluded.verified,preferred=1',
        [id, original, 'available', DateTime.now().millisecondsSinceEpoch],
      );
      if (read != null) session.documents!.save(id, read.grant, resolvedFrom);
    });
    // Descriptor token prevents a second full inspection in the same validated
    // open. It is session-local, single-use, and tied to source stat metadata.
    final token = 'verified:${++_validationSerial}';
    _inspection = (
      token: token,
      id: id,
      path: canonical,
      stat: inspectedStat!,
      instance: inspectedInstance!,
    );
    return Book(value).withSource(
      BookSource(
        original,
        status: BookAvailability.available,
        validationToken: token,
      ),
    );
  }

  Map<String, dynamic>? _inspectedComic;
  Future<void> _clearInspectedComic() async {
    final directory = _inspectedComic?['directory'] as String?;
    _inspectedComic = null;
    if (directory != null && await Directory(directory).exists()) {
      await Directory(directory).delete(recursive: true);
    }
  }

  PreparedFb2? _inspectedFb2;
  int _validationSerial = 0;
  Future<Workspace> openPath(
    String path, {
    String? expected,
    bool acceptChanged = false,
    required bool recordRecent,
    DocumentGrant? document,
  }) async {
    if (session.documents == null && await FileSystemEntity.isDirectory(path)) {
      throw WorkspaceException(
        FailureKind.unsupported,
        path,
        'Folders are not BusyBooks resources. Open a supported book file or a saved collection.',
      );
    }
    if (bookFormatForPath(path) == null) {
      throw WorkspaceException(
        FailureKind.unsupported,
        path,
        'Only EPUB 2/3, PDF, FB2, CBZ, CBR and saved database collections are supported.',
      );
    }
    final value = await openBook(
      path,
      expected: expected,
      document: document,
      acceptChanged: acceptChanged,
    );
    if (recordRecent) db.recent(WorkspaceKind.book, value.id);
    return Workspace.forBook(value);
  }

  Future<PreparedPublication> prepare(PreparePublication request) async {
    final id = request.id;
    if (session.documents case final locations?) {
      return locations.withSource(request.path, id, null, (
        read,
        path,
        resolvedFrom,
      ) async {
        try {
          await _inspect(
            path,
            expected: id,
            acceptChanged: false,
            read: read,
            resolvedFrom: resolvedFrom,
          );
          return await _prepareVerified(
            _inspection!,
            request.force,
            read.grant,
          );
        } finally {
          await clearInspection();
        }
      });
    }
    var verified = _inspection;
    if (verified == null ||
        verified.token != request.validationToken ||
        verified.id != id ||
        verified.path != request.path ||
        !await _current(verified)) {
      await openBook(request.path, expected: id);
      verified = _inspection!;
    }
    return _prepareVerified(verified, request.force, null);
  }

  Future<PreparedPublication> _prepareVerified(
    _Inspection verified,
    bool force,
    DocumentGrant? document,
  ) async {
    _inspection = null;
    final id = verified.id;
    final format = db.book(id)!['format'] as String;
    try {
      final cache = await preparePublicationCache(
        db.root,
        id,
        format,
        sourcePath: verified.path,
        verifiedFb2: _inspectedFb2,
        verifiedComic: _inspectedComic,
        force: force,
        cancelled: () => session.cancelled,
      );
      if (!await _current(verified)) {
        throw WorkspaceException(
          FailureKind.changed,
          verified.path,
          'Original changed during preparation',
          bookId: id,
        );
      }
      return PreparedPublication(
        document: document,
        path: document?.path ?? verified.path,
        publicationPath: format == 'pdf'
            ? p.join(cache, 'publication.pdf')
            : document == null
            ? verified.path
            : cache,
        cacheDirectory: cache,
        sourceInstance: verified.instance,
        sourceSize: verified.stat.size,
        sourceModified: verified.stat.modified.microsecondsSinceEpoch,
        sourceChanged: verified.stat.changed.microsecondsSinceEpoch,
      );
    } finally {
      await clearInspection();
    }
  }

  Future<bool> _current(_Inspection source) async {
    final before = source.stat, after = await File(source.path).stat();
    return after.type == FileSystemEntityType.file &&
        before.size == after.size &&
        before.modified == after.modified &&
        before.changed == after.changed &&
        source.instance == fileInstance(source.path);
  }

  List<Row> locationsFor(BookPathIdentity identity, {String? bookId}) {
    final rows = db.database.select(
      'SELECT book_id,path FROM locations '
      '${bookId == null ? '' : 'WHERE book_id=? '}'
      'ORDER BY verified DESC',
      [if (bookId != null) bookId],
    );
    return rows
        .where(
          (row) =>
              row['path'] == identity.path ||
              _matchesLocation(identity, row['path'] as String),
        )
        .toList();
  }

  Future<String> verifiedPath(
    Map<String, dynamic> value,
    String? preferred,
  ) async {
    for (final path in [
      if (preferred != null) preferred,
      ...(value['paths'] as List).cast<String>(),
    ]) {
      try {
        return (await openBook(path, expected: value['id'] as String)).path;
      } catch (_) {
        /* Try another explicitly known location of this identity. */
      }
    }
    throw WorkspaceException(
      FailureKind.missing,
      preferred ?? '',
      'Locate the original book before exporting it',
      bookId: value['id'] as String,
    );
  }
}
