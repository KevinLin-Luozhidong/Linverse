import 'dart:ui';

Rect clipboardOverlayBounds(Rect caret) =>
    Rect.fromCenter(center: caret.center, width: 44, height: 44);

abstract interface class ClipboardOverlay {
  void update(Rect caret, Size viewSize);
  void dispose();
}
