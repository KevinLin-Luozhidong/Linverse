import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/api_client.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/auth/repository.dart';
import 'package:linverse_app/dictionary/dictionary_page.dart';
import 'package:linverse_app/dictionary/pronunciation.dart';
import 'package:linverse_app/dictionary/repository.dart';

// 词典 P0 定向测试：结果卡全字段/发音出现条件与真播放调用/历史错误重试
// 与清除调后端/打卡真接口与已打卡禁用/仓储全字段解析。假仓储只验
// Flutter 内部闭环，不冒充正式后端联调。

const fullEntry = DictionaryEntry(
  'abandon',
  'əˈbændən',
  '放弃',
  '',
  saveMeaning: '放弃',
  audioUrl: 'https://example.test/abandon.mp3',
  meanings: [
    DictMeaning(
      pos: 'verb',
      zh: '放弃',
      en: 'to leave behind',
      examples: [DictExample('Do not abandon hope.', '不要放弃希望。')],
    ),
    DictMeaning(pos: 'noun', en: 'complete lack of inhibition'),
  ],
  examples: ['Top level example.'],
  synonyms: ['forsake', 'desert'],
  antonyms: ['keep'],
  wordForms: [
    DictWordForm('abandoned', '过去式'),
    DictWordForm('abandoning', '现在分词'),
  ],
  phrases: [DictPhrase('abandon oneself to', '沉溺于')],
);

class FakeRepo implements DictionaryRepository, DictionaryExtras {
  DictionaryEntry? entry = fullEntry;
  List<WordHistoryItem> history = [];
  bool historyFailure = false;
  int clearCalls = 0;
  bool clearFailure = false;
  bool checkedIn = false;
  int checkins = 0;
  bool checkinFailure = false;

  @override
  Future<DictionaryEntry?> lookup(String q, DictionarySource s) async => entry;
  @override
  Future<List<VocabularyWord>> vocabulary() async => const [];
  @override
  Future<void> save(VocabularyWord word) async {}
  @override
  Stream<OfflinePack> watchPack() => Stream.value(const NotDownloaded());
  @override
  Future<void> downloadPack() async {}
  @override
  Future<void> recoverPack() async {}
  @override
  Future<List<WordHistoryItem>> wordHistory() async {
    if (historyFailure) throw StateError('history');
    return history;
  }

  @override
  Future<void> clearWordHistory() async {
    clearCalls++;
    if (clearFailure) throw StateError('clear');
    history = [];
  }

  @override
  Future<void> checkin() async {
    checkins++;
    if (checkinFailure) throw StateError('checkin');
    checkedIn = true;
  }

  @override
  Future<bool> checkedInToday() async => checkedIn;
}

class FakePlayer implements PronunciationPlayer {
  FakePlayer({required this.speechAvailable});
  @override
  final bool speechAvailable;
  final plays = <({String word, String audioUrl})>[];
  @override
  Future<void> play({required String word, String audioUrl = ''}) async {
    plays.add((word: word, audioUrl: audioUrl));
  }
}

extension on WidgetTester {
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 100));
    await pump(const Duration(milliseconds: 350));
  }

  Future<void> open(FakeRepo repo, FakePlayer player) async {
    await binding.setSurfaceSize(const Size(390, 1600));
    addTearDown(() => binding.setSurfaceSize(null));
    await pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: DictionaryPage(repository: repo, player: player),
      ),
    );
    await settle();
  }

  Future<void> search(String word) async {
    await enterText(find.byType(TextField), word);
    await tap(find.text('查词').last);
    await settle();
  }

  Future<void> tapText(String label) async {
    final target = find.text(label).last;
    await ensureVisible(target);
    await settle();
    await tap(target);
    await settle();
  }
}

void main() {
  testWidgets('结果卡全字段：词形/多义项 pos 缩写+中英+例句/同反义词/搭配，顶层例句被义项例句压住', (tester) async {
    final repo = FakeRepo();
    final player = FakePlayer(speechAvailable: false);
    await tester.open(repo, player);
    await tester.search('abandon');
    expect(find.text('abandon'), findsWidgets); // 结果卡单词 + 输入框
    expect(find.text('/əˈbændən/'), findsOneWidget);
    // 词形变化 tag（form + label）
    expect(find.textContaining('abandoned'), findsOneWidget);
    expect(find.textContaining('过去式'), findsOneWidget);
    expect(find.textContaining('现在分词'), findsOneWidget);
    // 多义项：pos 缩写、zh · en、只有英文的义项只显英文
    expect(find.text('v.'), findsOneWidget);
    expect(find.text('n.'), findsOneWidget);
    expect(find.textContaining('放弃 · to leave behind'), findsOneWidget);
    expect(find.text('complete lack of inhibition'), findsOneWidget);
    // 义项例句 en+zh；顶层例句不重复出现
    expect(find.text('Do not abandon hope.'), findsOneWidget);
    expect(find.text('不要放弃希望。'), findsOneWidget);
    expect(find.text('Top level example.'), findsNothing);
    // 同义词/反义词/常用搭配
    expect(find.text('同义词'), findsOneWidget);
    expect(find.text('forsake'), findsOneWidget);
    expect(find.text('desert'), findsOneWidget);
    expect(find.text('反义词'), findsOneWidget);
    expect(find.text('keep'), findsOneWidget);
    expect(find.text('常用搭配'), findsOneWidget);
    expect(find.textContaining('abandon oneself to'), findsOneWidget);
    expect(find.textContaining('沉溺于'), findsOneWidget);
    // 有 audioUrl（speech 不可用也出现 ▶），点下去真调播放
    expect(find.text('▶'), findsOneWidget);
    await tester.tapText('▶');
    expect(player.plays, [
      (word: 'abandon', audioUrl: 'https://example.test/abandon.mp3'),
    ]);
  });

  testWidgets('无 audioUrl 靠 speechSynthesis 出现 ▶ 并朗读；两者都无不出现死按钮', (
    tester,
  ) async {
    const noAudio = DictionaryEntry(
      'river',
      'ˈrɪvə',
      '河流',
      '',
      saveMeaning: '河流',
      meanings: [DictMeaning(pos: 'noun', zh: '河流')],
      examples: ['The river flows.'],
    );
    final repo = FakeRepo()..entry = noAudio;
    final player = FakePlayer(speechAvailable: true);
    await tester.open(repo, player);
    await tester.search('river');
    // 义项无例句时顶层例句区出现
    expect(find.text('例句'), findsOneWidget);
    expect(find.text('The river flows.'), findsOneWidget);
    expect(find.text('▶'), findsOneWidget);
    await tester.tapText('▶');
    expect(player.plays, [(word: 'river', audioUrl: '')]);

    final silent = FakePlayer(speechAvailable: false);
    await tester.open(repo, silent);
    await tester.search('river');
    expect(find.text('▶'), findsNothing);
  });

  testWidgets('历史错误+重试、中文日期、清除调后端（失败保留/成功清空）', (tester) async {
    final repo = FakeRepo()
      ..historyFailure = true
      ..history = [
        WordHistoryItem('abandon', DateTime(2026, 12, 29, 10)),
        WordHistoryItem('river', DateTime(2026, 1, 2, 10)),
      ];
    await tester.open(repo, FakePlayer(speechAvailable: false));
    expect(find.textContaining('历史加载失败'), findsOneWidget);
    repo.historyFailure = false;
    await tester.tapText('重试');
    expect(find.text('查词历史'), findsOneWidget);
    expect(find.text('2026/12/29'), findsOneWidget);
    expect(find.text('2026/1/2'), findsOneWidget);
    // 清除失败：调了后端、历史保留、失败 toast
    repo.clearFailure = true;
    await tester.tapText('清除历史');
    expect(repo.clearCalls, 1);
    expect(find.text('清除失败'), findsOneWidget);
    expect(find.text('查词历史'), findsOneWidget);
    // 清除成功：后端清空后界面清空 + 成功 toast
    repo.clearFailure = false;
    await tester.tapText('清除历史');
    expect(repo.clearCalls, 2);
    expect(find.text('历史已清除'), findsOneWidget);
    expect(find.text('查词历史'), findsNothing);
  });

  testWidgets('每日打卡真接口：成功变已打卡禁用、失败回滚、进页已打卡直接禁用', (tester) async {
    final repo = FakeRepo();
    await tester.open(repo, FakePlayer(speechAvailable: false));
    await tester.tapText('生词本');
    await tester.tapText('每日打卡');
    expect(repo.checkins, 1);
    expect(find.text('打卡成功'), findsOneWidget);
    expect(find.text('✓ 今日已打卡'), findsOneWidget);
    // 已打卡禁用：再点不重复调接口
    await tester.tap(find.text('✓ 今日已打卡'));
    await tester.settle();
    expect(repo.checkins, 1);

    final failing = FakeRepo()..checkinFailure = true;
    await tester.open(failing, FakePlayer(speechAvailable: false));
    await tester.tapText('生词本');
    await tester.tapText('每日打卡');
    expect(find.text('打卡失败'), findsOneWidget);
    expect(find.text('每日打卡'), findsOneWidget);
    expect(find.text('✓ 今日已打卡'), findsNothing);

    final done = FakeRepo()..checkedIn = true;
    await tester.open(done, FakePlayer(speechAvailable: false));
    await tester.tapText('生词本');
    expect(find.text('✓ 今日已打卡'), findsOneWidget);
    expect(done.checkins, 0);
  });

  test('仓储解析在线全字段 + 历史/清除/打卡/已打卡接口路径', () async {
    final fake = _FakeTransport();
    final store = InMemoryProfileSessionStore();
    await store.write('7', 'tok');
    final repo = HttpDictionaryRepository(
      HttpApiClient(
        config: const ApiConfig(baseUrl: 'https://example.test'),
        transport: fake,
      ),
      sessionStore: store,
    );
    fake.reply({
      'word': 'abandon',
      'phonetic': 'əˈbændən',
      'audioUrl': 'https://example.test/a.mp3',
      'meanings': [
        {
          'pos': 'verb',
          'zh': '放弃',
          'en': 'to leave',
          'examples': [
            {'en': 'Do not abandon hope.', 'zh': '不要放弃希望。'},
          ],
        },
      ],
      'examples': ['Top.'],
      'synonyms': ['forsake'],
      'antonyms': ['keep'],
      'wordForms': [
        {'form': 'abandoned', 'label': '过去式'},
      ],
      'phrases': [
        {'phrase': 'abandon oneself to', 'zh': '沉溺于'},
      ],
    });
    final entry = await repo.lookup('abandon', DictionarySource.online);
    expect(entry!.audioUrl, 'https://example.test/a.mp3');
    expect(entry.meanings.single.pos, 'verb');
    expect(entry.meanings.single.examples.single.zh, '不要放弃希望。');
    expect(entry.examples, ['Top.']);
    expect(entry.synonyms, ['forsake']);
    expect(entry.antonyms, ['keep']);
    expect(entry.wordForms.single.label, '过去式');
    expect(entry.phrases.single.zh, '沉溺于');
    expect(entry.saveMeaning, '放弃');

    fake.reply([
      {'word': 'abandon', 'createdAt': '2026-12-29T02:00:00.000Z'},
    ]);
    final history = await repo.wordHistory();
    expect(fake.calls.last.uri, contains('/api/word-history?profileId=7'));
    expect(history.single.word, 'abandon');
    expect(history.single.createdAt, isNotNull);

    fake.reply({'ok': true});
    await repo.clearWordHistory();
    expect(fake.calls.last.method, 'DELETE');
    expect(fake.calls.last.uri, contains('/api/word-history?profileId=7'));

    fake.reply({'ok': true, 'streakDays': 3});
    await repo.checkin();
    expect(fake.calls.last.method, 'POST');
    expect(fake.calls.last.uri, endsWith('/api/checkin'));
    expect(jsonDecode(fake.calls.last.body!)['profileId'], '7');

    final now = DateTime.now();
    final today =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    fake.reply({
      'recentCheckins': [today],
    });
    expect(await repo.checkedInToday(), isTrue);
    expect(fake.calls.last.uri, contains('/api/stats?profileId=7'));
    fake.reply({
      'recentCheckins': ['2020-01-01'],
    });
    expect(await repo.checkedInToday(), isFalse);
  });

  test('离线包解析：中英义项分开、x 词形变化、Installed 带词数', () async {
    final fake = _FakeTransport();
    final store = InMemoryProfileSessionStore();
    await store.write('7', 'tok');
    final repo = HttpDictionaryRepository(
      HttpApiClient(
        config: const ApiConfig(baseUrl: 'https://example.test'),
        transport: fake,
      ),
      sessionStore: store,
    );
    fake.reply([
      {
        'w': 'Abandon',
        'p': 'əˈbændən',
        't': 'vt. 放弃\nn. 放任',
        'e': ['to leave behind'],
        'x': 'd:abandoned/p:abandoned/i:abandoning/3:abandons',
      },
      {'w': 'river', 'p': '', 't': 'n. 河流', 'e': <String>[]},
    ]);
    await repo.downloadPack();
    final pack = await repo.watchPack().first;
    expect(pack, isA<Installed>());
    expect((pack as Installed).count, 2);
    final entry = await repo.lookup('abandon', DictionarySource.offline);
    expect(entry!.meanings.map((m) => m.zh), ['vt. 放弃', 'n. 放任', '']);
    expect(entry.meanings.last.en, 'to leave behind');
    expect(entry.wordForms.map((f) => f.label), [
      '过去分词',
      '过去式',
      '现在分词',
      '第三人称单数',
    ]);
    expect(entry.saveMeaning, 'vt. 放弃');
  });
}

class _FakeTransport implements HttpTransport {
  final calls = <({String method, String uri, String? body})>[];
  final replies = <Object>[];
  void reply(Object data) => replies.add(data);

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    calls.add((method: method, uri: uri.toString(), body: body));
    final data = replies.removeAt(0);
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(data)));
    return (
      statusCode: 200,
      body: utf8.decode(bytes),
      bytes: bytes,
      headers: const <String, String>{},
    );
  }
}
