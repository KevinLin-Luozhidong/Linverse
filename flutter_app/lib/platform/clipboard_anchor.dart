import 'package:flutter/foundation.dart';

import 'clipboard_anchor_native.dart'
    if (dart.library.js_interop) 'clipboard_anchor_web.dart'
    as platform;

import 'clipboard_overlay.dart';

export 'clipboard_overlay.dart';

typedef ClipboardOverlayFactory = ClipboardOverlay Function(
  VoidCallback onPaste,
  VoidCallback onDismiss,
);

@visibleForTesting
ClipboardOverlayFactory? debugClipboardOverlay;

bool get hasClipboardOverlayOverride => debugClipboardOverlay != null;

@visibleForTesting
Future<String?> Function()? debugOverlayClipboardReader;

bool get supportsClipboardOverlay =>
    defaultTargetPlatform == TargetPlatform.iOS &&
    (kIsWeb || debugClipboardOverlay != null);

bool get clipboardOverlayCanAttach =>
    debugClipboardOverlay != null || platform.clipboardOverlayCanAttach;

ClipboardOverlay createClipboardOverlay(
  VoidCallback onPaste,
  VoidCallback onDismiss,
) => (debugClipboardOverlay ?? platform.createClipboardOverlay)(
  onPaste,
  onDismiss,
);

Future<String?> readOverlayClipboardText() =>
    (debugOverlayClipboardReader ?? platform.readClipboardText)();
