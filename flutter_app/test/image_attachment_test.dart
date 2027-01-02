import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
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
  Future<PickedFile?> pickFile() async {
    final image = img.Image(width: 600, height: 400);
    img.fill(image, color: img.ColorRgb8(0, 0, 255));
    img.fillRect(
      image,
      x1: 0,
      y1: 0,
      x2: 299,
      y2: 399,
      color: img.ColorRgb8(255, 0, 0),
    );
    return (name: '题目.png', bytes: img.encodePng(image));
  }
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
  test('图片入口接受 HEIC/HEIF 的 MIME 与空 MIME 扩展名', () {
    expect(
      ImageAttachment.acceptsSelection('photo.heic', mimeType: 'image/heic'),
      isTrue,
    );
    expect(
      ImageAttachment.acceptsSelection('photo.heif', mimeType: 'image/heif'),
      isTrue,
    );
    expect(ImageAttachment.acceptsSelection('photo.heic'), isTrue);
    expect(ImageAttachment.acceptsSelection('photo.heif'), isTrue);
    expect(
      ImageAttachment.acceptsSelection('photo.tiff', mimeType: 'image/tiff'),
      isFalse,
    );
  });

  test('HEIC 提示可以进入裁剪链路，未知格式仍明确拒绝', () {
    final heic = ImageAttachment.fromFile((
      name: 'photo.heic',
      bytes: Uint8List.fromList([1, 2, 3]),
    ), mimeType: 'image/heic');
    expect(heic.mimeType, 'image/heic');
    expect(
      () => ImageAttachment.fromFile((
        name: 'photo.tiff',
        bytes: Uint8List.fromList([1, 2, 3]),
      )),
      throwsA(
        isA<ImageProblem>().having(
          (problem) => problem.message,
          'message',
          contains('HEIC'),
        ),
      ),
    );
  });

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
      attempt < 100 && find.byType(RawImage).evaluate().isEmpty;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(find.text('确认裁剪'), findsOneWidget);
  }

  Future<void> confirm(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    for (
      var attempt = 0;
      attempt < 200 && find.byType(ImageThumbnail).evaluate().isEmpty;
      attempt++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(ImageThumbnail), findsOneWidget);
    await tester.pumpAndSettle();
  }

  test('停止保留重试，失败恢复附件，成功只保留独立预览', () {
    ImageAttachment? restored;
    final chat = AssistantController(
      repository,
      onRestore: (_, image) => restored = image,
    );
    addTearDown(chat.dispose);
    final image = parse(png).withPreview(Uint8List.fromList(png));
    chat.send('问题', attachment: image);
    chat.stop();
    expect(chat.turns.single.request!.attachment, same(image));
    chat.retry(chat.turns.single);
    repository.streams.last.add(
      const AssistantError(AssistantFailure.unavailable),
    );
    expect(chat.turns, isEmpty);
    expect(restored, same(image));
    chat.send('问题', attachment: restored);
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
    await confirm(tester, '直接使用原图');
    expect(find.byType(ImageThumbnail), findsOneWidget);
    await pick(tester);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    // 原站预览只有缩略图+×，不显示文件名。
    expect(find.text('题目.png'), findsNothing);
    expect(find.byType(ImageThumbnail), findsOneWidget);
    await tester.tap(find.byTooltip('移除图片'));
    await tester.pumpAndSettle();
    expect(find.byType(ImageThumbnail), findsNothing);
    await tester.enterText(find.byType(TextField), '问题');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    expect(repository.requests.single.attachment, isNull);
  });

  testWidgets('只发裁剪 JPEG，上传防重，失败恢复图片可重新发送', (tester) async {
    await tester.pumpWidget(
      LinverseApp(assistantRepository: repository, platform: PhotoPicker()),
    );
    await tester.pumpAndSettle();
    await pick(tester);
    final box = tester.getRect(find.byType(RawImage));
    await tester.dragFrom(
      box.topLeft + const Offset(1, 1),
      Offset(box.width / 2 - 1, box.height - 1),
    );
    await tester.pump();
    await confirm(tester, '确认裁剪');
    await tester.enterText(find.byType(TextField), '图中是什么？');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    final request = repository.requests.single;
    expect(request.question, '图中是什么？');
    expect(request.attachment!.mimeType, 'image/jpeg');
    final cropped = img.decodeJpg(request.attachment!.bytes)!;
    expect(cropped.width, closeTo(300, 2));
    expect(cropped.height, closeTo(400, 2));
    expect(cropped.getPixel(280, 100).r, greaterThan(240));
    expect(find.text('图片上传中…'), findsOneWidget);
    // 原站流式中发送键常驻禁用（无停止键）。
    expect(find.byTooltip('发送'), findsOneWidget);
    repository.streams.single.add(
      const AssistantError(AssistantFailure.unavailable),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('图片发送失败'), findsNothing);
    expect(find.text('图中是什么？'), findsNothing);
    expect(find.byType(ImageThumbnail), findsOneWidget);
    // 原站失败无重试按钮（文案说点重试但没按钮，照抄不自创）。
    expect(find.text('重试'), findsNothing);
    expect(repository.requests, [request]);
    await tester.tap(find.byTooltip('发送'));
    expect(repository.requests.last.attachment, same(request.attachment));
  });
}
