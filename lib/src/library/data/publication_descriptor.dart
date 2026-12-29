import 'document_access.dart';

/// A worker-verified original and the rendering copy prepared from it.
final class PreparedPublication {
  const PreparedPublication({
    required this.path,
    required this.publicationPath,
    required this.cacheDirectory,
    required this.sourceInstance,
    required this.sourceSize,
    required this.sourceModified,
    required this.sourceChanged,
    this.document,
  });

  // Private to original-file observation. Never included in toJson.
  final DocumentGrant? document;
  final String path, publicationPath, cacheDirectory, sourceInstance;
  final int sourceSize, sourceModified, sourceChanged;

  Map<String, dynamic> toJson() => {
    if (document == null) 'path': path,
    'publicationPath': publicationPath,
    'cacheDirectory': cacheDirectory,
    'sourceInstance': sourceInstance,
    'sourceSize': sourceSize,
    'sourceModified': sourceModified,
    'sourceChanged': sourceChanged,
  };
}
