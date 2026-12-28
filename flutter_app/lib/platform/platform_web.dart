import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'file_selection.dart';
import 'image_attachment.dart';
import 'platform_adapter.dart';

class DefaultAdapter implements PlatformAdapter {
  const DefaultAdapter();

  @override
  Future<void> openExternal(Uri uri) async {
    web.window.open(uri.toString(), '_blank', 'noopener,noreferrer');
  }

  @override
  Future<PickedFile?> pickFile() async {
    final input = web.HTMLInputElement()
      ..type = 'file'
      ..accept = ImageAttachment.signatures.keys.join(',');
    final selection = FileSelection<web.File>(() => input.files?.item(0));
    final change = ((web.Event _) => selection.changed()).toJS;
    final cancel = ((web.Event _) => selection.cancel()).toJS;
    final focus = ((web.Event _) => selection.focusReturned()).toJS;
    input.addEventListener('change', change);
    input.addEventListener('cancel', cancel);
    web.window.addEventListener('focus', focus);
    final web.File? file;
    try {
      input.click();
      file = await selection.result;
    } finally {
      selection.cancel();
      web.window.removeEventListener('focus', focus);
      input.removeEventListener('change', change);
      input.removeEventListener('cancel', cancel);
    }
    if (file == null) return null;
    ImageAttachment.checkSize(file.size);
    final buffer = await file.arrayBuffer().toDart;
    return (name: file.name, bytes: buffer.toDart.asUint8List());
  }

  @override
  Future<void> copyText(String text) async {
    await web.window.navigator.clipboard.writeText(text).toDart;
  }

  @override
  Future<void> shareText(String text) async {
    await web.window.navigator.share(web.ShareData(text: text)).toDart;
  }
}
