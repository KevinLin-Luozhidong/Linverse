import 'dart:js_interop';
import 'dart:ui';

import 'package:web/web.dart' as web;

import 'clipboard_overlay.dart';

bool get clipboardOverlayCanAttach {
  final editor = web.document.activeElement;
  return !web.document.hidden &&
      editor != null &&
      (editor.isA<web.HTMLInputElement>() ||
          editor.isA<web.HTMLTextAreaElement>()) &&
      editor.closest('flutter-view') != null;
}

Future<String?> readClipboardText() => web.window.navigator.clipboard
    .readText()
    .toDart
    .then((text) => text.toDart);

ClipboardOverlay createClipboardOverlay(
  VoidCallback onPaste,
  VoidCallback onDismiss,
) => _WebClipboardOverlay(onPaste, onDismiss);

class _WebClipboardOverlay implements ClipboardOverlay {
  _WebClipboardOverlay(this.onPaste, this.onDismiss) {
    element.setAttribute('aria-hidden', 'true');
    element.setAttribute('data-linverse-caret-paste', '');
    element.style.cssText =
        'position:fixed;display:none;background:transparent;border:0;'
        'padding:0;margin:0;box-shadow:none;z-index:2147483647;'
        'touch-action:none;user-select:none;-webkit-user-select:none;'
        '-webkit-touch-callout:none;';
    down = ((web.Event event) {
      event.preventDefault();
      event.stopImmediatePropagation();
      final pointer = event as web.PointerEvent;
      if (pointer.isPrimary && pointer.button == 0) {
        pointerId = pointer.pointerId;
        origin = Offset(pointer.clientX.toDouble(), pointer.clientY.toDouble());
      } else {
        pointerId = null;
        origin = null;
      }
    }).toJS;
    up = ((web.Event event) {
      event.preventDefault();
      event.stopImmediatePropagation();
      final pointer = event as web.PointerEvent;
      final valid =
          pointerId == pointer.pointerId &&
          origin != null &&
          (Offset(pointer.clientX.toDouble(), pointer.clientY.toDouble()) -
                      origin!)
                  .distance <=
              10;
      pointerId = null;
      origin = null;
      if (event.isTrusted &&
          valid &&
          !disposed &&
          web.document.activeElement == editor) {
        onPaste();
      }
    }).toJS;
    cancel = ((web.Event event) {
      pointerId = null;
      origin = null;
    }).toJS;
    suppress = ((web.Event event) {
      event.preventDefault();
      event.stopImmediatePropagation();
    }).toJS;
    dismiss = ((web.Event event) {
      dispose();
      onDismiss();
    }).toJS;
    scroll = ((web.Event event) {
      final lastCaret = caret;
      final lastSize = viewSize;
      if (lastCaret != null && lastSize != null) update(lastCaret, lastSize);
    }).toJS;
    element.addEventListener('pointerdown', down);
    element.addEventListener('pointerup', up);
    element.addEventListener('pointercancel', cancel);
    for (final type in _suppressedEvents) {
      element.addEventListener(
        type,
        suppress,
        web.AddEventListenerOptions(passive: false),
      );
    }
    editor?.addEventListener('blur', dismiss);
    web.document.addEventListener('visibilitychange', dismiss);
    web.window.addEventListener('pagehide', dismiss);
    web.window.addEventListener('resize', dismiss);
    web.window.visualViewport?.addEventListener('resize', dismiss);
    web.window.addEventListener('scroll', scroll, true.toJS);
    web.window.visualViewport?.addEventListener('scroll', scroll);
    web.document.body?.appendChild(element);
  }

  static const _suppressedEvents = [
    'touchstart',
    'touchmove',
    'touchend',
    'click',
    'contextmenu',
  ];
  final VoidCallback onPaste;
  final VoidCallback onDismiss;
  final element = web.HTMLDivElement();
  final editor = web.document.activeElement;
  late final JSFunction down;
  late final JSFunction up;
  late final JSFunction cancel;
  late final JSFunction suppress;
  late final JSFunction dismiss;
  late final JSFunction scroll;
  Rect? caret;
  Size? viewSize;
  bool disposed = false;
  int? pointerId;
  Offset? origin;

  @override
  void update(Rect caret, Size viewSize) {
    if (disposed) return;
    this.caret = caret;
    this.viewSize = viewSize;
    final view = editor?.closest('flutter-view');
    if (view == null ||
        !caret.isFinite ||
        viewSize.isEmpty ||
        web.document.hidden ||
        web.document.activeElement != editor ||
        !(editor.isA<web.HTMLInputElement>() ||
            editor.isA<web.HTMLTextAreaElement>())) {
      element.style.display = 'none';
      return;
    }
    final bounds = view.getBoundingClientRect();
    final scaleX = bounds.width / viewSize.width;
    final scaleY = bounds.height / viewSize.height;
    final center = Offset(
      bounds.left + caret.center.dx * scaleX,
      bounds.top + caret.center.dy * scaleY,
    );
    final viewport = web.window.visualViewport;
    final visible = Rect.fromLTWH(
      viewport?.offsetLeft ?? 0,
      viewport?.offsetTop ?? 0,
      viewport?.width ?? web.window.innerWidth.toDouble(),
      viewport?.height ?? web.window.innerHeight.toDouble(),
    );
    if (scaleX <= 0 || scaleY <= 0 || !visible.contains(center)) {
      element.style.display = 'none';
      return;
    }
    final target = clipboardOverlayBounds(caret);
    element.style
      ..display = 'block'
      ..left = '${bounds.left + target.left * scaleX}px'
      ..top = '${bounds.top + target.top * scaleY}px'
      ..width = '${target.width * scaleX}px'
      ..height = '${target.height * scaleY}px';
  }

  @override
  void dispose() {
    if (disposed) return;
    disposed = true;
    element.removeEventListener('pointerdown', down);
    element.removeEventListener('pointerup', up);
    element.removeEventListener('pointercancel', cancel);
    for (final type in _suppressedEvents) {
      element.removeEventListener(type, suppress);
    }
    editor?.removeEventListener('blur', dismiss);
    web.document.removeEventListener('visibilitychange', dismiss);
    web.window.removeEventListener('pagehide', dismiss);
    web.window.removeEventListener('resize', dismiss);
    web.window.visualViewport?.removeEventListener('resize', dismiss);
    web.window.removeEventListener('scroll', scroll, true.toJS);
    web.window.visualViewport?.removeEventListener('scroll', scroll);
    element.remove();
  }
}
