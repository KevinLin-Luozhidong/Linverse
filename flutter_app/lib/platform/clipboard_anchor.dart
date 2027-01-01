import 'dart:ui';

import 'package:flutter/foundation.dart';

import 'clipboard_anchor_native.dart'
    if (dart.library.js_interop) 'clipboard_anchor_web.dart'
    as platform;

typedef ClipboardAnchor = VoidCallback Function(Rect caret, Size viewSize);

@visibleForTesting
ClipboardAnchor? debugClipboardAnchor;

VoidCallback alignClipboardAnchor(Rect caret, Size viewSize) =>
    (debugClipboardAnchor ?? platform.alignClipboardAnchor)(caret, viewSize);
