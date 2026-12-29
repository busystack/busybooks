import '../../l10n/generated/app_localizations.dart';
import '../core/operation_failure.dart';
import '../platform/app_platform.dart';

/// Do not put worker diagnostics, SQL, or raw platform exceptions in dialogs.
String failureMessage(AppLocalizations l, Object error) {
  return switch (FailureKind.classify(error)) {
    FailureKind.unsupported when isIPad => l.iPadBookHelp,
    FailureKind.missing || FailureKind.denied
        when isIPad && error is! OperationFailure =>
      l.iPadLocateHelp,
    FailureKind.changed => l.fileChangedHelp,
    FailureKind.missing when error is OperationFailure => l.storageFailed,
    FailureKind.missing => l.locateBookHelp,
    FailureKind.denied => l.accessDenied,
    FailureKind.unsupported => l.unsupported,
    FailureKind.protected => l.protectedBookHelp,
    FailureKind.limit => l.bookResourceLimitHelp,
    FailureKind.damaged => l.damagedBookHelp,
    FailureKind.diskFull => l.diskFull,
    FailureKind.unsavedDraft => l.noteSaveFailed,
    FailureKind.restorePreferencesPending => l.restorePreferencesPending,
    FailureKind.readerStartupTimeout => l.readerStartupTimedOut,
    FailureKind.speechUnavailable => l.speechUnavailable,
    FailureKind.storage || FailureKind.database => l.storageFailed,
    FailureKind.invalidData => l.invalidData,
    FailureKind.searchUnavailable || FailureKind.searchStale => l.searchFailed,
    FailureKind.cancelled ||
    FailureKind.searchCancelled => l.operationCancelled,
    FailureKind.unexpected => l.actionFailed,
  };
}

String recoveryMessage(AppLocalizations l, String action, FailureKind kind) =>
    switch (kind) {
      FailureKind.denied ||
      FailureKind.diskFull => '$action ${failureMessage(l, kind)}',
      _ => action,
    };
