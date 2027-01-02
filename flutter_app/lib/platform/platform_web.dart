import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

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
      ..accept = ImageAttachment.acceptAttribute;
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
    final bytes = buffer.toDart.asUint8List();
    final mime = file.type.trim().toLowerCase();
    if (mime == 'image/heic' ||
        mime == 'image/heif' ||
        (mime.isEmpty &&
            const {'.heic', '.heif'}.contains(_extension(file.name)))) {
      return (
        name: 'picked.jpg',
        bytes: await _convertToJpeg(file.name, bytes, mime),
      );
    }
    return (name: file.name, bytes: bytes);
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

String? _extension(String name) {
  final dot = name.lastIndexOf('.');
  return dot < 0 ? null : name.substring(dot).toLowerCase();
}

Future<Uint8List> _convertToJpeg(
  String name,
  Uint8List bytes,
  String mime,
) async {
  final blob = web.Blob(
    [bytes.toJS].toJS,
    web.BlobPropertyBag(type: mime.isEmpty ? 'image/heic' : mime),
  );
  final url = web.URL.createObjectURL(blob);
  try {
    final image = web.HTMLImageElement()..src = url;
    await image.decode().toDart;
    final canvas = web.HTMLCanvasElement()
      ..width = image.naturalWidth
      ..height = image.naturalHeight;
    if (image.naturalWidth <= 0 || image.naturalHeight <= 0) {
      throw const ImageProblem('这张 HEIC 图片无法读取，请先转成 JPEG 后再选。');
    }
    final context = canvas.context2D;
    context.drawImage(image, 0, 0);
    final dataUrl = canvas.toDataURL('image/jpeg', 0.92.toJS);
    if (!dataUrl.startsWith('data:image/jpeg;base64,')) {
      throw const ImageProblem('这张 HEIC 图片无法转成 JPEG，请换一张。');
    }
    return Uint8List.fromList(base64Decode(dataUrl.split(',').last));
  } on ImageProblem {
    rethrow;
  } catch (_) {
    throw const ImageProblem('这张 HEIC 图片无法读取，请先转成 JPEG 后再选。');
  } finally {
    web.URL.revokeObjectURL(url);
  }
}
