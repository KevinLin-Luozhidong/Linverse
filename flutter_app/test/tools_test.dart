import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/platform/image_attachment.dart';
import 'package:linverse_app/platform/platform_adapter.dart';
import 'package:linverse_app/tools/entry_editor.dart';
import 'package:linverse_app/tools/repository.dart';

class InvalidPicker extends PlaceholderAdapter {
  @override
  Future<PickedFile?> pickFile() async => (name: '题.png', bytes: Uint8List(24));
}

class FakeTools implements ToolsRepository {
  Completer<void>? pending;
  int writes = 0;
  final data = <String, Entry>{};
  int clock = 0;
  bool offline = false;

  void check() {
    if (offline) throw StateError('offline');
  }

  @override
  Future<List<Mistake>> mistakes() async {
    check();
    return data.values.whereType<Mistake>().toList();
  }

  @override
  Future<List<Note>> notes() async {
    check();
    return data.values.whereType<Note>().toList();
  }

  @override
  Future<void> save(Entry entry) async {
    writes++;
    if (pending != null) await pending!.future;
    check();
    final time = DateTime.utc(2026, 1, ++clock);
    final id = entry.id ?? '$clock';
    data[id] = switch (entry) {
      Mistake() => Mistake(
        id: id,
        updatedAt: time,
        subject: entry.subject,
        question: entry.question,
        answer: entry.answer,
        reason: entry.reason,
        mastered: entry.mastered,
        image: entry.image,
      ),
      Note() => Note(
        id: id,
        updatedAt: time,
        title: entry.title,
        body: entry.body,
        tags: entry.tags,
        pinned: entry.pinned,
        archived: entry.archived,
      ),
    };
  }

  @override
  Future<void> delete(Book book, String id) async {
    writes++;
    if (pending != null) await pending!.future;
    check();
    expect(data[id] is Mistake, book == Book.mistakes);
    data.remove(id);
  }
}

extension ToolsSteps on WidgetTester {
  Future<void> tryBackWhileWriting() async {
    await pump();
    await pageBack();
    await pump();
    await binding.handlePopRoute();
    await pump(const Duration(milliseconds: 400));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
  }

  Future<void> openTools(
    ToolsRepository repository, {
    bool desktop = false,
  }) async {
    await binding.setSurfaceSize(Size(desktop ? 1280 : 390, 820));
    addTearDown(() => binding.setSurfaceSize(null));
    if (desktop) {
      platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(platformDispatcher.clearPlatformBrightnessTestValue);
    }
    await pumpWidget(
      LinverseApp(toolsRepository: repository, platform: InvalidPicker()),
    );
    await tapLabel('学习工具');
  }

  Future<void> tapLabel(String text) async {
    await tap(find.text(text));
    await pumpAndSettle();
  }

  Future<void> action(String label) async {
    await tap(find.byTooltip(label));
    await pumpAndSettle();
  }

  Future<void> fill(List<String> values) async {
    for (final pair in values.indexed) {
      await enterText(find.byType(TextFormField).at(pair.$1), pair.$2);
    }
    await tapLabel('保存');
  }
}

void main() {
  testWidgets('保存同帧双击只写入一次，写入完成后只返回列表', (tester) async {
    final fake = FakeTools()..pending = Completer<void>();
    await tester.openTools(fake);
    await tester.tapLabel('笔记本');
    await tester.tapLabel('新建笔记');
    await tester.enterText(find.byType(TextFormField).first, '新标题');
    await tester.enterText(find.byType(TextFormField).at(1), '正文');
    await tester.tap(find.text('保存'));
    await tester.tap(find.text('保存'));
    await tester.tryBackWhileWriting();
    expect(fake.writes, 1);
    expect(find.byType(EntryEditor), findsOneWidget);
    fake.pending!.complete();
    await tester.pumpAndSettle();
    expect(fake.data.length, 1);
    expect(find.text('新标题'), findsOneWidget);
    expect(find.text('笔记本'), findsOneWidget);
  });

  testWidgets('保存期间被其他路由覆盖，只关闭原编辑页并刷新列表', (tester) async {
    final fake = FakeTools()..pending = Completer<void>();
    await tester.openTools(fake);
    await tester.tapLabel('笔记本');
    await tester.tapLabel('新建笔记');
    await tester.enterText(find.byType(TextFormField).first, '已保存');
    await tester.enterText(find.byType(TextFormField).at(1), '正文');
    await tester.tap(find.text('保存'));
    final navigator = Navigator.of(tester.element(find.byType(EntryEditor)));
    navigator.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('其他页面'))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    fake.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.text('其他页面'), findsOneWidget);
    navigator.pop();
    await tester.pumpAndSettle();
    expect(find.text('已保存'), findsOneWidget);
    expect(find.byType(EntryEditor), findsNothing);
  });

  testWidgets('列表写入阻止返回和同帧编辑，删除失败后解除锁定', (tester) async {
    final fake = FakeTools();
    await fake.save(const Note(title: '记录', body: '正文'));
    await tester.openTools(fake);
    await tester.tapLabel('笔记本');
    fake.pending = Completer<void>();
    await tester.tap(find.text('置顶'));
    await tester.tap(find.byTooltip('编辑'));
    await tester.tryBackWhileWriting();
    expect(find.byType(EntryEditor), findsNothing);
    fake.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.text('取消置顶'), findsOneWidget);

    fake.pending = Completer<void>();
    await tester.action('删除');
    await tester.tap(find.text('确认删除'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tryBackWhileWriting();
    fake.pending!.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(find.text('操作失败，请重试'), findsOneWidget);
    expect(find.text('记录'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('我的学习工具'), findsOneWidget);
  });

  testWidgets('窄屏两倍字号能更换和移除错题图片', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final image = ImageAttachment.fromFile((
      name: '题.png',
      bytes: base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      ),
    ));
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          book: Book.mistakes,
          entry: Mistake(
            subject: '数学',
            question: '题',
            answer: '答案',
            reason: '粗心',
            image: image,
          ),
          repository: FakeTools(),
          platform: InvalidPicker(),
        ),
      ),
    );
    await tester.ensureVisible(find.byTooltip('移除图片'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('更换图片').hitTestable(), findsOneWidget);
    await tester.action('移除图片');
    expect(find.text('添加图片'), findsOneWidget);
  });

  testWidgets('五卡与下一批入口返回，默认仓库不伪造空态或保存', (tester) async {
    await tester.openTools(const UnavailableToolsRepository());
    expect(find.byType(Card), findsNWidgets(5));
    for (final title in ['词典', '知识库', '查漏补缺', '错题本', '笔记本']) {
      await tester.tapLabel(title);
      expect(
        find.text(
          title == '词典' || title == '知识库'
              ? '$title服务尚未接入'
              : title.endsWith('本')
              ? '学习工具服务尚未接入'
              : '下一批开放',
        ),
        findsOneWidget,
      );
      if (title == '笔记本') {
        await tester.tapLabel('新建笔记');
        await tester.fill(['标题一', '正文']);
        expect(find.text('学习工具服务尚未接入'), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('我的学习工具'), findsOneWidget);
    }
  });

  testWidgets('错题失败重试、空态、表单校验、附件、保存重试、掌握与删除', (tester) async {
    final fake = FakeTools()..offline = true;
    await tester.openTools(fake);
    await tester.tapLabel('错题本');
    expect(find.textContaining('加载失败'), findsOneWidget);
    fake.offline = false;
    await tester.tapLabel('重试');
    expect(find.text('暂无错题'), findsOneWidget);
    await tester.tapLabel('新建错题');
    await tester.tapLabel('添加图片');
    expect(find.textContaining('JPEG'), findsOneWidget);
    await tester.tapLabel('保存');
    expect(find.text('请填写题目'), findsOneWidget);
    fake.offline = true;
    await tester.fill(['数学', '原题', '答案一', '粗心']);
    expect(find.text('保存失败，请重试'), findsOneWidget);
    fake.offline = false;
    await tester.tapLabel('保存');
    await tester.tapLabel('标记掌握');
    expect(find.text('数学 · 已掌握'), findsOneWidget);
    await tester.action('编辑');
    await tester.fill(['物理', '改题']);
    expect(find.text('物理 · 已掌握'), findsOneWidget);
    expect(find.text('原因：粗心'), findsOneWidget);
    await tester.action('删除');
    await tester.tapLabel('取消');
    expect(find.text('改题'), findsOneWidget);
    await tester.action('删除');
    await tester.tapLabel('确认删除');
    expect(find.text('暂无错题'), findsOneWidget);
  });

  testWidgets('桌面暗色两栏按更新时间排序与科目筛选', (tester) async {
    final fake = FakeTools();
    for (final subject in ['物理', '数学']) {
      await fake.save(
        Mistake(
          subject: subject,
          question: '$subject题',
          answer: 'A',
          reason: '漏读',
        ),
      );
    }
    await tester.openTools(fake, desktop: true);
    await tester.tapLabel('错题本');
    double left(String title) => tester.getTopLeft(find.text(title)).dx;
    expect(left('数学题'), lessThan(left('物理题')));
    await tester.tapLabel('最新优先');
    expect(left('物理题'), lessThan(left('数学题')));
    await tester.tapLabel('数学');
    expect(find.text('物理题'), findsNothing);
    expect(find.text('数学题'), findsOneWidget);
  });

  testWidgets('笔记空态、标签、编辑、置顶排序、归档恢复与删除', (tester) async {
    final fake = FakeTools();
    await tester.openTools(fake);
    await tester.tapLabel('笔记本');
    expect(find.text('暂无笔记'), findsOneWidget);
    await tester.tapLabel('新建笔记');
    await tester.fill(['第一条', '内容一', '重点，复习,重点']);
    await tester.tapLabel('置顶');
    await tester.tapLabel('新建笔记');
    await tester.fill(['第二条', '内容二', '其他']);
    expect(
      tester.getTopLeft(find.text('第一条')).dy,
      lessThan(tester.getTopLeft(find.text('第二条')).dy),
    );
    await tester.tapLabel('复习');
    expect(find.text('第二条'), findsNothing);
    await tester.action('编辑');
    await tester.fill(['已修改']);
    await tester.tapLabel('重点');
    expect(find.text('已修改'), findsOneWidget);
    await tester.tapLabel('取消置顶');
    await tester.tapLabel('归档');
    expect(find.text('没有符合条件的笔记'), findsOneWidget);
    await tester.tapLabel('已归档');
    await tester.tapLabel('取消归档');
    await tester.tapLabel('未归档');
    await tester.action('删除');
    await tester.tapLabel('确认删除');
    expect(fake.data.length, 1);
    expect(find.text('第二条'), findsOneWidget);
  });
}
