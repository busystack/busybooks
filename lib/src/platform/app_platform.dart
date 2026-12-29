import 'dart:io';

import 'package:flutter/foundation.dart';

/// The iOS runner targets iPad only. Widget tests can select this layout
/// with Flutter's platform variant without changing filesystem behavior.
bool get isIPad =>
    Platform.isIOS || defaultTargetPlatform == TargetPlatform.iOS;

/// Keep the desktop workspace available to the desktop Flutter test hosts.
/// Native window setup additionally requires a supported runner.
bool get hasDesktopHost =>
    !isIPad && (Platform.isLinux || Platform.isWindows || Platform.isMacOS);

/// Reading is independent of the desktop window, speech and menu services.
bool get canOpenPublications => hasDesktopHost || isIPad;
