import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../platform/image_attachment.dart';
import '../profile/avatar_crop.dart';

Future<ImageAttachment?> cropAttachment(
  BuildContext context,
  ImageAttachment original,
) async {
  final result = await Navigator.push<AvatarCropResult>(
    context,
    MaterialPageRoute(builder: (_) => AvatarCropPage(image: original)),
  );
  if (result == null) return null;
  final attachment = ImageAttachment.fromFile((
    name: 'crop.jpg',
    bytes: result.bytes,
  ));
  final codec = await ui.instantiateImageCodec(attachment.bytes);
  try {
    final frame = await codec.getNextFrame();
    try {
      return attachment.withPreview(await _thumbnail(frame.image));
    } finally {
      frame.image.dispose();
    }
  } finally {
    codec.dispose();
  }
}

Future<Uint8List> _thumbnail(ui.Image source) async {
  final scale = math.min(1.0, 112 / math.max(source.width, source.height));
  final width = math.max(1, (source.width * scale).round());
  final height = math.max(1, (source.height * scale).round());
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawImageRect(
    source,
    Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..filterQuality = FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return Uint8List.sublistView(data!);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

class ImageThumbnail extends StatelessWidget {
  const ImageThumbnail({super.key, required this.image});
  final Uint8List image;

  @override
  Widget build(BuildContext context) => Image.memory(
    image,
    width: 56,
    height: 56,
    fit: BoxFit.contain,
    semanticLabel: '原图预览',
    errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
  );
}
