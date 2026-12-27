import 'dart:io';

abstract interface class ClassifiedFailure {
  FailureKind get kind;
}

/// Stable wire values. Diagnostic text never determines the recovery action.
enum FailureKind {
  missing,
  denied,
  changed,
  unsupported,
  protected,
  limit,
  damaged,
  cancelled,
  invalidData,
  storage,
  diskFull,
  database,
  unsavedDraft,
  restorePreferencesPending,
  readerStartupTimeout,
  unexpected,
  searchUnavailable,
  searchStale,
  searchCancelled,
  speechUnavailable;

  static FailureKind classify(Object error) => switch (error) {
    FailureKind kind => kind,
    ClassifiedFailure e => e.kind,
    FileSystemException e => switch (e.osError?.errorCode) {
      2 => missing,
      3 when Platform.isWindows => missing,
      5 when Platform.isWindows => denied,
      13 when !Platform.isWindows => denied,
      28 when !Platform.isWindows => diskFull,
      122 when Platform.isLinux => diskFull,
      39 || 112 when Platform.isWindows => diskFull,
      _ => storage,
    },
    FormatException() => invalidData,
    _ => unexpected,
  };
}

/// Format readers know why they rejected a publication at the point of failure.
final class PublicationException extends FormatException
    implements ClassifiedFailure {
  const PublicationException(this.kind, super.message);
  const PublicationException.cancelled()
    : this(FailureKind.cancelled, 'Book preparation cancelled');
  @override
  final FailureKind kind;
}

final class PublicationFileException extends FileSystemException
    implements ClassifiedFailure {
  const PublicationFileException(this.kind, super.message, [super.path]);
  @override
  final FailureKind kind;
}

/// Preserves the store's StateError contract for existing callers. The message
/// is diagnostic only. Presentation uses the operation and kind.
final class OperationFailure extends StateError implements ClassifiedFailure {
  OperationFailure(this.operation, this.kind, super.message, {this.nativeCode});

  final String operation;
  @override
  final FailureKind kind;
  final int? nativeCode;
}
