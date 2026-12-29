import 'dart:typed_data';

/// A location is display metadata. Only the opaque, device-local authorization
/// can grant a read. Never add this value to Book, JSON or renderer commands.
final class DocumentGrant {
  DocumentGrant(this.path, Uint8List bookmark)
    : bookmark = bookmark.asUnmodifiableView() {
    if (!path.startsWith('/') ||
        path.contains('\x00') ||
        path.endsWith('/') ||
        bookmark.isEmpty ||
        bookmark.length > 1 << 20) {
      throw const FormatException('Invalid document authorization');
    }
  }

  final String path;
  final Uint8List bookmark;
}

typedef DocumentRead = ({DocumentGrant grant, String digest});

/// Implemented on the main isolate. The worker owns the destination directory
/// and keeps it alive until the coordinated accessor has finished, even on cancel.
abstract interface class DocumentAccess {
  Future<DocumentRead> stage(DocumentGrant grant, String directory);
  Future<void> cancel(String directory);
}
