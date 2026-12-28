import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/assistant/controller.dart';
import 'package:linverse_app/assistant/image_crop.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/platform/file_selection.dart';
import 'package:linverse_app/platform/image_attachment.dart';

import 'fake_assistant.dart';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class PhotoPicker extends FakePlatform {
  @override
  Future<PickedFile?> pickFile() async => (name: '题目.png', bytes: png);
}

class SilentPicker extends FakePlatform {
  int calls = 0;

  @override
  Future<PickedFile?> pickFile() {
    calls++;
    final selection = FileSelection<PickedFile>(() => null)..focusReturned();
    return selection.result;
  }
}

ImageAttachment parse(List<int> data) =>
    ImageAttachment.fromFile((name: '题目.png', bytes: Uint8List.fromList(data)));

List<int> jpeg(int width) => [
  255,
  216,
  255,
  224,
  0,
  4,
  0,
  0,
  255,
  194,
  0,
  11,
  8,
  0,
  1,
  width >> 8,
  width & 255,
  1,
  1,
  17,
  0,
];

List<int> webp(String chunk, List<int> payload) => [
  ...'RIFF'.codeUnits,
  12 + payload.length,
  0,
  0,
  0,
  ...'WEBP$chunk'.codeUnits,
  payload.length,
  0,
  0,
  0,
  ...payload,
];

void main() {
  test('按文件头识别四类，拒绝空文件、伪装和超限，允许刚好 5 MB', () {
    expect(parse(jpeg(8192)).mimeType, 'image/jpeg');
    expect(parse([...'GIF89a'.codeUnits, 1, 0, 1, 0]).mimeType, 'image/gif');
    expect(parse(webp('VP8L', [47, 0, 0, 0, 0])).mimeType, 'image/webp');
    for (final invalid in [
      <int>[],
      [255, 216, 255],
      [255, 216, 255, 224, 0, 0],
      'GIF89a'.codeUnits,
      'RIFF1234WEBP'.codeUnits,
      webp('VP8X', []),
      png.take(22).toList(),
      'RIFF1234WAVE'.codeUnits,
      'text'.codeUnits,
    ]) {
      expect(() => parse(invalid), throwsA(isA<ImageProblem>()));
    }
    final full = Uint8List(5 * 1024 * 1024)..setAll(0, png);
    expect(parse(full).mimeType, 'image/png');
    expect(
      () => parse(Uint8List(full.length + 1)),
      throwsA(
        isA<ImageProblem>().having(
          (error) => error.message,
          '提示',
          contains('5 MB'),
        ),
      ),
    );
  });

  test('解码前检查四类图片的单边和总像素，包括三种 WebP 头', () {
    final square = Uint8List.fromList(png);
    final header = ByteData.sublistView(square)
      ..setUint32(16, 4000)
      ..setUint32(20, 4000);
    expect(parse(square).mimeType, 'image/png');
    header.setUint32(20, 4001);
    for (final bytes in [
      square,
      jpeg(8193),
      [...'GIF87a'.codeUnits, 1, 0, 1, 32],
      webp('VP8X', [0, 0, 0, 0, 0, 32, 0, 0, 0, 0]),
      webp('VP8L', [47, 0, 32, 0, 0]),
      webp('VP8 ', [0, 0, 0, 157, 1, 42, 1, 32, 1, 0]),
    ]) {
      expect(
        () => parse(bytes),
        throwsA(
          isA<ImageProblem>().having(
            (error) => error.message,
            '提示',
            contains('缩小'),
          ),
        ),
      );
    }
  });

  testWidgets('Web 取消漏发事件可恢复，焦点先回时等待 change，迟到事件无效', (tester) async {
    String? file;
    final cancelled = FileSelection<String>(() => file)..focusReturned();
    await tester.pump(const Duration(milliseconds: 500));
    expect(await cancelled.result, isNull);
    final selected = FileSelection<String>(() => file)..focusReturned();
    await tester.pump(const Duration(milliseconds: 100));
    file = '题目.png';
    selected.changed();
    selected.cancel();
    expect(await selected.result, file);
    final silent = FileSelection<String>(() => file);
    await tester.pump(const Duration(minutes: 3));
    silent.changed();
    expect(await silent.result, isNull);
  });

  test('横图竖图按各自宽高归一化，移动到边缘仍保持原图选区比例', () {
    for (final size in const [Size(3200, 1200), Size(1200, 3200)]) {
      for (final ratio in [null, 1.0, 4 / 3]) {
        final rect = initialCrop(size, ratio);
        final moved = dragCrop(
          size,
          rect,
          const Offset(5000, -5000),
          Alignment.center,
          ratio,
        );
        final region = normalizedCrop(size, moved);
        expect(region.right, closeTo(1, 1e-9));
        expect(region.top, closeTo(0, 1e-9));
        expect(region.width * size.width, closeTo(rect.width, 1e-8));
        expect(region.height * size.height, closeTo(rect.height, 1e-8));
        expect(
          region.size.aspectRatio * size.aspectRatio,
          closeTo(ratio ?? size.aspectRatio, 1e-9),
        );
      }
    }
  });

  test('四角拖动固定对角、等比不越界，移动保持尺寸', () {
    const size = Size(640, 480);
    for (final ratio in [null, 1.0, 4 / 3]) {
      final rect = initialCrop(size, ratio);
      for (final corner in [
        Alignment.topLeft,
        Alignment.topRight,
        Alignment.bottomLeft,
        Alignment.bottomRight,
      ]) {
        for (final distance in [900.0, -900.0]) {
          final changed = dragCrop(
            size,
            rect,
            Offset(corner.x * distance, corner.y * distance),
            corner,
            ratio,
          );
          final fixed = -corner;
          expect(
            (fixed.withinRect(changed) - fixed.withinRect(rect)).distance,
            lessThan(1e-8),
          );
          expect(changed.isEmpty, isFalse);
          expect(changed.intersect(Offset.zero & size), changed);
          if (ratio != null) {
            expect(changed.width / changed.height, closeTo(ratio, .00001));
          }
        }
      }
      final moved = dragCrop(
        size,
        rect,
        const Offset(-900, 900),
        Alignment.center,
        ratio,
      );
      expect(moved.size, rect.size);
      expect(moved.bottomLeft, const Offset(0, 480));
    }
  });

  late FakeAssistant repository;
  setUp(() {
    repository = FakeAssistant();
    addTearDown(repository.dispose);
  });

  Future<void> pick(WidgetTester tester) async {
    await tester.tap(find.byTooltip('拍照或选图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    for (
      var attempt = 0;
      attempt < 50 && find.text('确认选区').evaluate().isEmpty;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(find.text('确认选区'), findsOneWidget);
  }

  test('停止和失败保留原件重试，成功只保留独立预览', () {
    final chat = AssistantController(repository);
    addTearDown(chat.dispose);
    final image = parse(png).withPreview(Uint8List.fromList(png));
    chat.send('问题', attachment: image);
    chat.stop();
    expect(chat.turns.single.request!.attachment, same(image));
    chat.retry(chat.turns.single);
    repository.streams.last.add(
      const AssistantError(AssistantFailure.unavailable),
    );
    expect(chat.turns.single.request!.attachment, same(image));
    chat.retry(chat.turns.single);
    repository.streams.last.add(
      const AssistantDone(
        conversationId: 'one',
        messageId: 'first',
        text: '回答',
      ),
    );
    expect(chat.turns.single.request, isNull);
    expect(chat.turns.single.preview, same(image.preview));
  });

  testWidgets('选图漏报取消后可重新选图并发送原草稿', (tester) async {
    final picker = SilentPicker();
    await tester.pumpWidget(
      LinverseApp(assistantRepository: repository, platform: picker),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '原问题');
    await tester.pump();
    for (var attempt = 1; attempt <= 2; attempt++) {
      await tester.tap(find.byTooltip('拍照或选图'));
      await tester.pump();
      expect(picker.calls, attempt);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('发送'));
    expect(repository.requests.single.question, '原问题');
  });

  testWidgets('用原图可预览，取消替换保留原图，移除不随问题发送', (tester) async {
    await tester.pumpWidget(
      LinverseApp(assistantRepository: repository, platform: PhotoPicker()),
    );
    await tester.pumpAndSettle();
    await pick(tester);
    await tester.tap(find.text('用原图'));
    await tester.pumpAndSettle();
    expect(find.byType(ImageThumbnail), findsOneWidget);
    await pick(tester);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('题目.png'), findsOneWidget);
    await tester.tap(find.byTooltip('移除图片'));
    await tester.pumpAndSettle();
    expect(find.byType(ImageThumbnail), findsNothing);
    await tester.enterText(find.byType(TextField), '问题');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    expect(repository.requests.single.attachment, isNull);
  });

  testWidgets('选区与原图随问题发送，上传防重，失败保留并原样重试', (tester) async {
    await tester.pumpWidget(
      LinverseApp(assistantRepository: repository, platform: PhotoPicker()),
    );
    await tester.pumpAndSettle();
    await pick(tester);
    await tester.tap(find.text('4:3'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认选区'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '图中是什么？');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    final request = repository.requests.single;
    expect(request.question, '图中是什么？');
    expect(request.attachment!.bytes, png);
    expect(request.attachment!.crop!.size.aspectRatio, closeTo(4 / 3, .001));
    expect(find.text('图片上传中…'), findsOneWidget);
    expect(find.byTooltip('发送'), findsNothing);
    repository.streams.single.add(
      const AssistantError(AssistantFailure.unavailable),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('图片发送失败'), findsOneWidget);
    expect(find.byType(ImageThumbnail), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(repository.requests, [request, request]);
    repository.streams.last.add(const AssistantToken('回答'));
    await tester.pumpAndSettle();
    expect(find.text('图片上传中…'), findsNothing);
    repository.streams.last.add(
      const AssistantDone(conversationId: 'one', messageId: 'first'),
    );
    await tester.pumpAndSettle();
    final thumbnail = tester.widget<ImageThumbnail>(
      find.byType(ImageThumbnail),
    );
    expect(thumbnail.image, same(request.attachment!.preview));
    expect(thumbnail.image.buffer, isNot(request.attachment!.bytes.buffer));
  });
}
