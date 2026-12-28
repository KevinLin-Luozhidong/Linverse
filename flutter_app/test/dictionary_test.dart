import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/app.dart';
import 'package:linverse_app/dictionary/repository.dart';

const river = DictionaryEntry('river', '/ˈrɪvə/', '河流', 'The river flows.');

class FakeDictionary implements DictionaryRepository {
  final words = <String, VocabularyWord>{};
  final calls = <DictionarySource>[];
  final packs = StreamController<OfflinePack>();
  Future<void> dispose() => packs.close();
  Completer<void>? pending;
  bool onlineFailure = false;
  bool offlineFailure = false;
  bool saveFailure = false;
  int downloads = 0;
  int recoveries = 0;

  @override
  Future<DictionaryEntry?> lookup(String query, DictionarySource source) async {
    calls.add(source);
    await pending?.future;
    if (source == DictionarySource.online ? onlineFailure : offlineFailure) {
      throw StateError('lookup');
    }
    return query == river.word ? river : null;
  }

  @override
  Future<List<VocabularyWord>> vocabulary() async => words.values.toList();

  @override
  Future<void> save(VocabularyWord word) async {
    if (saveFailure) throw StateError('save');
    words[word.entry.word] = word;
  }

  @override
  Stream<OfflinePack> watchPack() => packs.stream;

  @override
  Future<void> downloadPack() async {
    downloads++;
  }

  @override
  Future<void> recoverPack() async {
    recoveries++;
  }
}

extension on WidgetTester {
  Future<void> tapLabel(String label) async {
    await ensureVisible(find.text(label));
    await tap(find.text(label));
    await pumpAndSettle();
  }

  Future<void> open(FakeDictionary fake, {bool desktop = false}) async {
    await binding.setSurfaceSize(Size(desktop ? 1200 : 360, 840));
    addTearDown(() => binding.setSurfaceSize(null));
    addTearDown(fake.dispose);
    if (desktop) {
      platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(platformDispatcher.clearPlatformBrightnessTestValue);
    }
    fake.packs.add(const NotDownloaded());
    await pumpWidget(LinverseApp(dictionaryRepository: fake));
    await tapLabel('学习工具');
    await tapLabel('词典');
    await enterText(find.byType(TextField), ' river ');
  }
}

void main() {
  testWidgets('窄屏查词中、在线异常回落、离线失败和入口返回', (tester) async {
    final fake = FakeDictionary()
      ..onlineFailure = true
      ..pending = Completer<void>();
    await tester.open(fake);
    await tester.tapLabel('查词');
    expect(find.text('查词中…'), findsOneWidget);
    fake.pending!.complete();
    await tester.pumpAndSettle();
    expect(fake.calls, [DictionarySource.online, DictionarySource.offline]);
    expect(find.textContaining('已回落'), findsOneWidget);
    for (final label in [
      'river',
      river.phonetic,
      river.definition,
      '例句：${river.example}',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    await tester.tapLabel('离线');
    fake.offlineFailure = true;
    await tester.tapLabel('查词');
    expect(fake.calls.skip(2), [DictionarySource.offline]);
    expect(find.text('查词失败，请重试'), findsOneWidget);
    expect(find.textContaining('已回落'), findsNothing);
    expect(find.text('加入生词'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('我的学习工具'), findsOneWidget);
  });

  testWidgets('深色桌面两栏：加入、保存失败保留原题、两种评分推进到空态', (tester) async {
    final fake = FakeDictionary();
    fake.words['lake'] = VocabularyWord(
      const DictionaryEntry('lake', '/leɪk/', '湖', 'A lake.'),
      DateTime.utc(2020),
      level: 2,
    );
    await tester.open(fake, desktop: true);
    expect(
      tester.getTopLeft(find.text('生词本')).dx,
      greaterThan(tester.getTopRight(find.text('查词')).dx),
    );
    await tester.tapLabel('查词');
    await tester.tapLabel('加入生词');
    expect(find.text('已加入生词本'), findsOneWidget);
    expect(fake.words.length, 2);
    await tester.tapLabel('记忆曲线复习');
    expect(find.text('待复习 2 个'), findsOneWidget);
    fake.saveFailure = true;
    await tester.tapLabel('认识');
    expect(find.text('保存失败，请重试'), findsOneWidget);
    expect(find.text('待复习 2 个'), findsOneWidget);
    fake.saveFailure = false;
    await tester.tapLabel('不认识');
    expect(fake.words['lake']!.level, 0);
    expect(
      fake.words['lake']!.due.difference(DateTime.now()).inMinutes,
      inInclusiveRange(9, 10),
    );
    expect(find.text('待复习 1 个'), findsOneWidget);
    await tester.tapLabel('认识');
    expect(fake.words['river']!.level, 1);
    expect(
      fake.words['river']!.due.difference(DateTime.now()).inHours,
      inInclusiveRange(23, 24),
    );
    expect(find.textContaining('太棒了，没有需要复习'), findsOneWidget);
    await tester.tapLabel('返回列表');
    expect(find.text('lake'), findsOneWidget);
  });

  testWidgets('离线包仅随仓库事件更新进度、版本和损坏恢复状态', (tester) async {
    final fake = FakeDictionary();
    await tester.open(fake);
    await tester.tapLabel('下载');
    expect(fake.downloads, 1);
    expect(find.text('未下载'), findsOneWidget);
    fake.packs.add(const Downloading(.42));
    await tester.pumpAndSettle();
    expect(find.text('下载中 42%'), findsOneWidget);
    fake.packs.add(const Installed('v3'));
    await tester.pumpAndSettle();
    expect(find.text('已下载 · v3'), findsOneWidget);
    fake.packs.add(const Corrupted());
    await tester.pumpAndSettle();
    await tester.tapLabel('恢复');
    expect(fake.recoveries, 1);
    expect(find.text('已损坏'), findsOneWidget);
  });

  test('连续认识间隔延长并封顶，不认识重置', () {
    final now = DateTime.utc(2026);
    var word = VocabularyWord(river, now);
    for (final days in [1, 2, 4, 7, 15, 30, 30]) {
      word = word.rate(true, now);
      expect(word.due, now.add(Duration(days: days)));
    }
    expect(word.rate(false, now).level, 0);
  });
}
