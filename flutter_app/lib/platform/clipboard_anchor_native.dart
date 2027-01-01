import 'dart:ui';

import 'clipboard_overlay.dart';

bool get clipboardOverlayCanAttach => false;

Future<String?> readClipboardText() async => null;

ClipboardOverlay createClipboardOverlay(
  VoidCallback onPaste,
  VoidCallback onDismiss,
) => _NoClipboardOverlay();

class _NoClipboardOverlay implements ClipboardOverlay {
  @override
  void configureAutofill(
    String activeKey,
    List<ClipboardAutofillField> fields,
  ) {}

  @override
  void update(Rect caret, Size viewSize) {}

  @override
  void dispose() {}
}
