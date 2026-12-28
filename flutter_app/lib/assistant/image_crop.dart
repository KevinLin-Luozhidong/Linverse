import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../platform/image_attachment.dart';

Rect normalizedCrop(Size size, Rect crop) => Rect.fromLTRB(
  crop.left / size.width,
  crop.top / size.height,
  crop.right / size.width,
  crop.bottom / size.height,
);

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

Rect initialCrop(Size size, double? ratio) {
  final width = ratio == null
      ? size.width
      : math.min(size.width, size.height * ratio);
  return Rect.fromCenter(
    center: size.center(Offset.zero),
    width: width * .85,
    height: (ratio == null ? size.height : width / ratio) * .85,
  );
}

Rect dragCrop(
  Size size,
  Rect rect,
  Offset delta,
  Alignment handle,
  double? ratio,
) {
  if (handle == Alignment.center) {
    return rect.shift(
      Offset(
        delta.dx.clamp(-rect.left, math.max(0, size.width - rect.right)),
        delta.dy.clamp(-rect.top, math.max(0, size.height - rect.bottom)),
      ),
    );
  }
  final anchor = (-handle).withinRect(rect);
  final maxWidth = handle.x < 0 ? anchor.dx : size.width - anchor.dx;
  final maxHeight = handle.y < 0 ? anchor.dy : size.height - anchor.dy;
  final minimum = size.shortestSide * .12;
  var width = rect.width + delta.dx * handle.x;
  var height = rect.height + delta.dy * handle.y;
  if (ratio == null) {
    width = width.clamp(math.min(minimum, maxWidth), maxWidth);
    height = height.clamp(math.min(minimum, maxHeight), maxHeight);
  } else {
    final limit = math.min(maxWidth, maxHeight * ratio);
    width = ((width * ratio * ratio + height * ratio) / (ratio * ratio + 1))
        .clamp(math.min(minimum * ratio, limit), limit);
    height = width / ratio;
  }
  return Rect.fromPoints(
    anchor,
    anchor + Offset(handle.x * width, handle.y * height),
  ).intersect(Offset.zero & size);
}

class ImageCropPage extends StatefulWidget {
  const ImageCropPage({super.key, required this.image});
  final ImageAttachment image;

  @override
  State<ImageCropPage> createState() => _ImageCropPageState();
}

class _ImageCropPageState extends State<ImageCropPage> {
  ui.Image? preview;
  late ImageAttachment prepared;
  String? failure;
  double? ratio;
  late Size size;
  late Rect crop;

  @override
  void initState() {
    super.initState();
    decode();
  }

  Future<void> decode() async {
    ui.Codec? codec;
    try {
      final buffer = await ui.ImmutableBuffer.fromUint8List(widget.image.bytes);
      codec = await ui.instantiateImageCodecWithSize(
        buffer,
        getTargetSize: (width, height) {
          ImageAttachment.checkDimensions(width, height);
          size = Size(width.toDouble(), height.toDouble());
          final scale = math.min(1.0, 1600 / size.longestSide);
          return ui.TargetImageSize(
            width: math.max(1, (width * scale).round()),
            height: math.max(1, (height * scale).round()),
          );
        },
      );
      final frame = await codec.getNextFrame();
      try {
        if (!mounted) return;
        prepared = widget.image.withPreview(await _thumbnail(frame.image));
        if (!mounted) return;
        setState(() {
          preview = frame.image;
          crop = initialCrop(size, ratio);
        });
      } finally {
        if (preview == null) frame.image.dispose();
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => failure = error is ImageProblem
              ? error.message
              : '这张图打不开，请取消后换一张。',
        );
      }
    } finally {
      codec?.dispose();
    }
  }

  @override
  void dispose() {
    preview?.dispose();
    super.dispose();
  }

  Widget canvas(BuildContext context, BoxConstraints constraints) {
    final scale = math.min(
      constraints.maxWidth / size.width,
      constraints.maxHeight / size.height,
    );
    final shown = Rect.fromPoints(
      crop.topLeft * scale,
      crop.bottomRight * scale,
    );
    void drag(Alignment handle, DragUpdateDetails details) {
      setState(
        () => crop = dragCrop(size, crop, details.delta / scale, handle, ratio),
      );
    }

    return Center(
      child: SizedBox.fromSize(
        size: size * scale,
        child: Stack(
          clipBehavior: Clip.none,
          fit: StackFit.expand,
          children: [
            RawImage(image: preview, fit: BoxFit.fill),
            Positioned.fromRect(
              rect: shown,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanUpdate: (details) => drag(Alignment.center, details),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white, width: 2),
                    color: Colors.black12,
                  ),
                ),
              ),
            ),
            for (final corner in const [
              Alignment.topLeft,
              Alignment.topRight,
              Alignment.bottomLeft,
              Alignment.bottomRight,
            ])
              Positioned.fromRect(
                rect: Rect.fromCenter(
                  center: corner.withinRect(shown),
                  width: 40,
                  height: 40,
                ),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onPanUpdate: (details) => drag(corner, details),
                  child: const Icon(
                    Icons.circle,
                    size: 18,
                    color: Colors.white,
                    shadows: [Shadow(blurRadius: 4)],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void confirm() {
    Navigator.pop(context, prepared.withCrop(normalizedCrop(size, crop)));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      automaticallyImplyLeading: false,
      leading: TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      leadingWidth: 72,
      title: const Text('裁剪图片'),
      actions: [
        TextButton(
          onPressed: preview == null
              ? null
              : () => Navigator.pop(context, prepared),
          child: const Text('用原图'),
        ),
      ],
    ),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            child: ColoredBox(
              color: Colors.black87,
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: failure != null
                    ? Center(
                        child: Text(
                          failure!,
                          style: const TextStyle(color: Colors.white),
                        ),
                      )
                    : preview == null
                    ? const Center(child: CircularProgressIndicator())
                    : LayoutBuilder(builder: canvas),
              ),
            ),
          ),
          if (preview != null) ...[
            const Text('拖动四角或移动选框 · 仍会发送完整原图'),
            Wrap(
              spacing: 6,
              children: [
                for (final option in const {
                  '自由': null,
                  '1:1': 1.0,
                  '4:3': 4 / 3,
                }.entries)
                  ChoiceChip(
                    label: Text(option.key),
                    selected: ratio == option.value,
                    onSelected: (_) => setState(() {
                      ratio = option.value;
                      crop = initialCrop(size, ratio);
                    }),
                  ),
                FilledButton(onPressed: confirm, child: const Text('确认选区')),
              ],
            ),
          ],
        ],
      ),
    ),
  );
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
