import 'dart:js_interop';
import 'dart:ui';

import 'package:web/web.dart' as web;

VoidCallback alignClipboardAnchor(Rect caret, Size viewSize) {
  final element = web.document.activeElement;
  if (element == null ||
      !(element.isA<web.HTMLInputElement>() ||
          element.isA<web.HTMLTextAreaElement>()) ||
      !element.classList.contains('flt-text-editing') ||
      !caret.isFinite ||
      viewSize.isEmpty) {
    return () {};
  }
  final editor = element as web.HTMLElement;
  final view = editor.closest('flutter-view');
  if (view == null) return () {};
  final bounds = view.getBoundingClientRect();
  final current = editor.getBoundingClientRect();
  final scaleX = bounds.width / viewSize.width;
  final scaleY = bounds.height / viewSize.height;
  if (scaleX <= 0 || scaleY <= 0) return () {};
  final deltaX = bounds.left + caret.left * scaleX - current.left;
  final deltaY = bounds.top + caret.top * scaleY - current.top;
  final style = editor.style;
  final original = style.getPropertyValue('transform');
  final priority = style.getPropertyPriority('transform');
  final base = web.window.getComputedStyle(editor).transform;
  final shifted =
      'translate(${deltaX}px, ${deltaY}px) '
      '${base == 'none' ? '' : base}';
  style.setProperty('transform', shifted, 'important');
  final applied = style.getPropertyValue('transform');
  var restored = false;
  late final JSFunction cleanup;
  void restore() {
    if (restored) return;
    restored = true;
    editor.removeEventListener('blur', cleanup);
    web.window.removeEventListener('resize', cleanup);
    web.window.visualViewport?.removeEventListener('resize', cleanup);
    web.window.visualViewport?.removeEventListener('scroll', cleanup);
    web.document.removeEventListener('visibilitychange', cleanup);
    if (style.getPropertyValue('transform') == applied &&
        style.getPropertyPriority('transform') == 'important') {
      if (original.isEmpty) {
        style.removeProperty('transform');
      } else {
        style.setProperty('transform', original, priority);
      }
    }
  }

  cleanup = ((web.Event _) => restore()).toJS;
  editor.addEventListener('blur', cleanup);
  web.window.addEventListener('resize', cleanup);
  web.window.visualViewport?.addEventListener('resize', cleanup);
  web.window.visualViewport?.addEventListener('scroll', cleanup);
  web.document.addEventListener('visibilitychange', cleanup);
  return restore;
}
