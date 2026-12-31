import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

import '../platform/image_attachment.dart';

/// 头像裁剪：逐项对照原站 frontend/src/Cropper.tsx + styles.css .crop-*。
/// 在图上拖一下框出要保留的部分，框可拖动移位置，空白处重画；
/// 框太小（<30）算误触清除；确认后按原图分辨率切出选框。
/// 输出与原站一致：确认裁剪与「直接使用原图」都转 JPEG 质量 0.92
/// （Cropper.tsx:85,123 canvas.toBlob('image/jpeg', 0.92)）；
/// Flutter SDK 无 JPEG 编码器，用 image 包 encodeJpg(quality: 92)
/// （该包原本就是 pdfrx_engine 的传递依赖）。
/// 透明像素先垫黑再编码，与浏览器 canvas 转 JPEG 的呈现一致。

class AvatarCropResult {
  const AvatarCropResult(this.bytes, this.mimeType);

  final Uint8List bytes;
  final String mimeType;
}

/// RGBA 原始像素 → JPEG 字节（质量 92 = 原站 0.92）。
/// 顶层函数供 compute 在后台 isolate 编码，大图不卡界面。
Uint8List encodeAvatarJpeg((int, int, Uint8List) args) {
  final (width, height, rgba) = args;
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return img.encodeJpg(image, quality: 92);
}

class AvatarCropPage extends StatefulWidget {
  const AvatarCropPage({super.key, required this.image});

  final ImageAttachment image;

  @override
  State<AvatarCropPage> createState() => _AvatarCropPageState();
}

class _AvatarCropPageState extends State<AvatarCropPage> {
  ui.Image? _decoded;
  Size? _natural;
  Rect? _sel;
  bool _ready = false;
  bool _exporting = false;

  // 拖动状态：draw 画新框 / move 拖动已有框（原站 drag ref）
  String? _mode;
  Offset _start = Offset.zero;
  Offset _offsetInSel = Offset.zero;
  Rect? _baseSel;

  @override
  void initState() {
    super.initState();
    _decode();
  }

  Future<void> _decode() async {
    ui.Codec? codec;
    try {
      codec = await ui.instantiateImageCodec(widget.image.bytes);
      final frame = await codec.getNextFrame();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() {
        _decoded = frame.image;
        _natural = Size(
          frame.image.width.toDouble(),
          frame.image.height.toDouble(),
        );
        _ready = true;
      });
    } catch (_) {
      // 原站图片加载失败时 ready 一直为 false：不能画框，
      // 「直接使用原图」点了也无事发生（canvas 转不出图）。
      if (mounted) setState(() => _ready = false);
    } finally {
      codec?.dispose();
    }
  }

  @override
  void dispose() {
    _decoded?.dispose();
    super.dispose();
  }

  void _down(Offset pos) {
    if (!_ready) return;
    final sel = _sel;
    if (sel != null && sel.contains(pos)) {
      _mode = 'move';
      _start = pos;
      _offsetInSel = pos - sel.topLeft;
      _baseSel = sel;
    } else {
      _mode = 'draw';
      _start = pos;
      _baseSel = null;
      setState(() => _sel = Rect.fromLTWH(pos.dx, pos.dy, 0, 0));
    }
  }

  void _move(Offset pos, Size box) {
    final mode = _mode;
    if (mode == null) return;
    if (mode == 'draw') {
      final x = math.max(0.0, math.min(_start.dx, pos.dx));
      final y = math.max(0.0, math.min(_start.dy, pos.dy));
      final w = math.min((_start.dx - pos.dx).abs(), box.width - x);
      final h = math.min((_start.dy - pos.dy).abs(), box.height - y);
      setState(() => _sel = Rect.fromLTWH(x, y, w, h));
    } else if (_baseSel != null) {
      final base = _baseSel!;
      final x = (pos.dx - _offsetInSel.dx).clamp(0.0, box.width - base.width);
      final y = (pos.dy - _offsetInSel.dy).clamp(0.0, box.height - base.height);
      setState(() => _sel = Rect.fromLTWH(x, y, base.width, base.height));
    }
  }

  void _up() {
    // 框太小算误触，直接清除（原站 up）
    if (_mode == 'draw' &&
        _sel != null &&
        (_sel!.width < 30 || _sel!.height < 30)) {
      setState(() => _sel = null);
    }
    _mode = null;
    _baseSel = null;
  }

  /// 把原图某区域按目标尺寸画到黑底上并编码 JPEG 0.92 交回
  /// （原站 canvas drawImage + toBlob('image/jpeg', 0.92)）。
  Future<void> _exportJpeg(Rect src, int width, int height) async {
    final image = _decoded;
    if (image == null || _exporting) return;
    _exporting = true;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    // 透明像素垫黑，与浏览器 canvas 转 JPEG 一致
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = Colors.black,
    );
    canvas.drawImageRect(
      image,
      src,
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..filterQuality = FilterQuality.high,
    );
    final picture = recorder.endRecording();
    try {
      final rendered = await picture.toImage(width, height);
      try {
        final data = await rendered.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        if (data == null) return;
        final jpeg = await compute(encodeAvatarJpeg, (
          width,
          height,
          Uint8List.sublistView(data),
        ));
        if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
        Navigator.pop(context, AvatarCropResult(jpeg, 'image/jpeg'));
      } finally {
        rendered.dispose();
      }
    } finally {
      picture.dispose();
      _exporting = false;
    }
  }

  Future<void> _confirm(Size box) async {
    final natural = _natural;
    final sel = _sel;
    if (_decoded == null || natural == null || sel == null) return;
    if (sel.width < 30 || sel.height < 30) return;
    // 显示尺寸 → 原图尺寸的换算比（原站 kx/ky）
    final kx = natural.width / box.width;
    final ky = natural.height / box.height;
    await _exportJpeg(
      Rect.fromLTWH(
        sel.left * kx,
        sel.top * ky,
        sel.width * kx,
        sel.height * ky,
      ),
      math.max(1, (sel.width * kx).round()),
      math.max(1, (sel.height * ky).round()),
    );
  }

  /// 直接使用原图：整图按原图分辨率转 JPEG 交回（Cropper.tsx:119-123）；
  /// 图片没解码出来时无事发生（原站 canvas 转不出图、onDone 不触发）。
  Future<void> _useOriginal() async {
    final natural = _natural;
    if (_decoded == null || natural == null) return;
    await _exportJpeg(
      Rect.fromLTWH(0, 0, natural.width, natural.height),
      natural.width.round(),
      natural.height.round(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return Scaffold(
      // .crop-wrap rgba(8,14,26,0.96) 全屏覆盖
      backgroundColor: const Color.fromRGBO(8, 14, 26, 0.96),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // .crop-head padding 14+safe-area / 18 / 10
          Padding(
            padding: EdgeInsets.fromLTRB(18, 14 + media.padding.top, 18, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '裁剪图片',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _sel != null ? '拖动框可移动，在空白处重画' : '在图上拖一下，框出要保留的部分',
                  style: const TextStyle(
                    color: Color.fromRGBO(255, 255, 255, 0.6),
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
          // .crop-stage flex 居中，padding 8/18
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final natural = _natural;
                  if (natural == null) {
                    // 未就绪：原站图片未加载完时舞台为空
                    return const SizedBox.expand();
                  }
                  // .crop-img max-width 100%、max-height 62vh
                  final maxH = math.min(
                    constraints.maxHeight,
                    media.size.height * 0.62,
                  );
                  final scale = math.min(
                    constraints.maxWidth / natural.width,
                    maxH / natural.height,
                  );
                  final box = Size(
                    natural.width * scale,
                    natural.height * scale,
                  );
                  final sel = _sel;
                  return Center(
                    child: SizedBox.fromSize(
                      size: box,
                      child: Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: (e) => _down(e.localPosition),
                        onPointerMove: (e) => _move(e.localPosition, box),
                        onPointerUp: (_) => _up(),
                        onPointerCancel: (_) => _up(),
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Positioned.fill(
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: RawImage(
                                  image: _decoded,
                                  fit: BoxFit.fill,
                                ),
                              ),
                            ),
                            if (sel != null && sel.width > 0) ...[
                              // 选框外压暗（.crop-mask rgba(0,0,0,0.55)）
                              _mask(0, 0, box.width, sel.top),
                              _mask(
                                0,
                                sel.bottom,
                                box.width,
                                box.height - sel.bottom,
                              ),
                              _mask(0, sel.top, sel.left, sel.height),
                              _mask(
                                sel.right,
                                sel.top,
                                box.width - sel.right,
                                sel.height,
                              ),
                              // .crop-sel 白边 2px、圆角 4、蓝描边光晕
                              Positioned.fromRect(
                                rect: sel,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    border: Border.all(
                                      color: const Color.fromRGBO(
                                        59,
                                        130,
                                        246,
                                        0.8,
                                      ),
                                      strokeAlign:
                                          BorderSide.strokeAlignOutside,
                                    ),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: DecoratedBox(
                                    decoration: BoxDecoration(
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 2,
                                      ),
                                      borderRadius: BorderRadius.circular(4),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            // 底部按钮要拿到 box 尺寸确认裁剪，存一份给 foot 用
                            _BoxSize(box),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          // .crop-foot padding 14/18/18+safe-area，gap 10 居中
          Padding(
            padding: EdgeInsets.fromLTRB(18, 14, 18, 18 + media.padding.bottom),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _miniBtn('取消', () => Navigator.pop(context)),
                const SizedBox(width: 10),
                _btn('直接使用原图', _useOriginal),
                const SizedBox(width: 10),
                _btn(
                  '确认裁剪',
                  (_sel == null || _sel!.width < 30 || _boxSize == null)
                      ? null
                      : () => _confirm(_boxSize!),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Size? _boxSize;

  Widget _mask(double left, double top, double width, double height) =>
      Positioned(
        left: left,
        top: top,
        width: math.max(0, width),
        height: math.max(0, height),
        child: const ColoredBox(color: Color.fromRGBO(0, 0, 0, 0.55)),
      );

  // .crop-foot .mini-btn：白字、半透明白边/底
  Widget _miniBtn(String label, VoidCallback onTap) => OutlinedButton(
    onPressed: onTap,
    style: OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      backgroundColor: const Color.fromRGBO(255, 255, 255, 0.12),
      side: const BorderSide(color: Color.fromRGBO(255, 255, 255, 0.25)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      textStyle: const TextStyle(
        fontFamily: 'NotoSansSC',
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
    ),
    child: Text(label),
  );

  // .btn 原站主按钮
  Widget _btn(String label, VoidCallback? onTap) => FilledButton(
    onPressed: onTap,
    style: FilledButton.styleFrom(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      textStyle: const TextStyle(
        fontFamily: 'NotoSansSC',
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
    ),
    child: Text(label),
  );
}

/// 把舞台盒尺寸回传给状态（确认裁剪换算用），不渲染任何东西。
class _BoxSize extends StatelessWidget {
  const _BoxSize(this.box);

  final Size box;

  @override
  Widget build(BuildContext context) {
    final state = context.findAncestorStateOfType<_AvatarCropPageState>();
    state?._boxSize = box;
    return const SizedBox.shrink();
  }
}
