import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../api/http_api_client.dart';
import '../auth/repository.dart' show ProfileSessionStore;
import 'pack_storage_io.dart'
    if (dart.library.js_interop) 'pack_storage_web.dart'
    as storage;

enum DictionarySource { online, offline }

/// 义项例句（原站 DictMeaning.examples：en + zh）。
class DictExample {
  const DictExample(this.en, [this.zh = '']);
  final String en;
  final String zh;
}

/// 一条义项（原站 DictMeaning：pos 完整英文词性 + zh + en + 例句）。
class DictMeaning {
  const DictMeaning({
    this.pos = '',
    this.zh = '',
    this.en = '',
    this.examples = const [],
  });
  final String pos;
  final String zh;
  final String en;
  final List<DictExample> examples;
}

/// 词形变化（原站 wordForms：form + label，如 abandoned 过去式）。
class DictWordForm {
  const DictWordForm(this.form, [this.label = '']);
  final String form;
  final String label;
}

/// 常用搭配（原站 phrases：phrase + zh）。
class DictPhrase {
  const DictPhrase(this.phrase, [this.zh = '']);
  final String phrase;
  final String zh;
}

class DictionaryEntry {
  const DictionaryEntry(
    this.word,
    this.phonetic,
    this.definition,
    this.example, {
    this.saveMeaning = '',
    this.audioUrl = '',
    this.meanings = const [],
    this.examples = const [],
    this.synonyms = const [],
    this.antonyms = const [],
    this.wordForms = const [],
    this.phrases = const [],
  });
  final String word;
  final String phonetic;

  /// 义项拼成的纯文本（生词本列表/复习卡用；结果卡走 [meanings] 结构化渲染）。
  final String definition;

  /// 第一条例句纯文本（兼容旧展示；结果卡走结构化例句）。
  final String example;

  /// 加入生词本存的释义（原站只存第一条中文、无则第一条英文）。
  final String saveMeaning;

  /// 发音音频地址（原站 audioUrl；后端当前恒为空串，见文件尾登记）。
  final String audioUrl;
  final List<DictMeaning> meanings;

  /// 顶层例句（原站 examples 字符串数组；义项无例句时才展示）。
  final List<String> examples;
  final List<String> synonyms;
  final List<String> antonyms;
  final List<DictWordForm> wordForms;
  final List<DictPhrase> phrases;
}

/// 查词历史一行（原站 getWordHistory：word + createdAt）。
class WordHistoryItem {
  const WordHistoryItem(this.word, this.createdAt);
  final String word;
  final DateTime? createdAt;
}

class VocabularyWord {
  const VocabularyWord(
    this.entry,
    this.due, {
    this.level = 0,
    this.id,
    this.mastered = false,
    this.reviewKnown,
  });
  final DictionaryEntry entry;
  final DateTime due;
  final int level;

  /// 服务端生词 id（复习/跳过/删除按 id 走接口），本地新建为空。
  final String? id;
  final bool mastered;
  final bool? reviewKnown;

  static const _days = [1, 3, 7, 15, 30]; // 与服务端记忆曲线同档

  VocabularyWord rate(bool known, DateTime now) {
    final next = known ? (level + 1).clamp(1, _days.length) : 0;
    final delay = known
        ? Duration(days: _days[next - 1])
        : const Duration(days: 1);
    return VocabularyWord(
      entry,
      now.add(delay),
      level: next,
      reviewKnown: known,
      id: id,
      mastered: mastered,
    );
  }
}

sealed class OfflinePack {
  const OfflinePack();
}

class NotDownloaded extends OfflinePack {
  const NotDownloaded();
}

class Downloading extends OfflinePack {
  const Downloading(this.progress, {this.label})
    : assert(progress >= 0 && progress <= 1);
  final double progress;
  final String? label;
  String get status => label ?? '下载中… ${(progress * 100).round()}%';
}

class Installed extends OfflinePack {
  const Installed(this.version, {this.count});
  final String version;

  /// 包内词数（原站「✓ 离线词典包已下载（{count} 词，断网可用）」）。
  final int? count;
}

class Corrupted extends OfflinePack {
  const Corrupted();
}

abstract interface class DictionaryRepository {
  Future<DictionaryEntry?> lookup(String query, DictionarySource source);
  Future<List<VocabularyWord>> vocabulary();
  Future<void> save(VocabularyWord word);
  Stream<OfflinePack> watchPack();
  Future<void> downloadPack();
  Future<void> recoverPack();
}

/// 历史/打卡扩展接口（原站 getWordHistory/clearWordHistory/checkin/
/// isCheckedInToday）。单独成接口：不实现它的仓储页面走原站失败态，
/// 不假成功；真实仓储 HttpDictionaryRepository 实现。
abstract interface class DictionaryExtras {
  Future<List<WordHistoryItem>> wordHistory();
  Future<void> clearWordHistory();
  Future<void> checkin();

  /// 今天是否已打卡（服务端 /stats recentCheckins 为准，
  /// 跨设备一致；原站只读 localStorage 本机标记）。
  Future<bool> checkedInToday();
}

/// 删除生词（原站 deleteVocab：DELETE /vocabulary/{id}?profileId=）。
/// 单独成接口同上：不实现它的仓储页面走原站失败 toast，不假成功。
abstract interface class DictionaryVocabDelete {
  Future<void> deleteVocabulary(VocabularyWord word);
}

class DictionaryUnavailable implements Exception {
  const DictionaryUnavailable();
}

class UnavailableDictionaryRepository
    implements DictionaryRepository, DictionaryExtras {
  const UnavailableDictionaryRepository();

  @override
  Future<DictionaryEntry?> lookup(
    String query,
    DictionarySource source,
  ) async => throw const DictionaryUnavailable();
  @override
  Future<List<VocabularyWord>> vocabulary() async =>
      throw const DictionaryUnavailable();
  @override
  Future<void> save(VocabularyWord word) async =>
      throw const DictionaryUnavailable();
  @override
  Stream<OfflinePack> watchPack() =>
      Stream.error(const DictionaryUnavailable());
  @override
  Future<void> downloadPack() async => throw const DictionaryUnavailable();
  @override
  Future<void> recoverPack() async => throw const DictionaryUnavailable();
  @override
  Future<List<WordHistoryItem>> wordHistory() async =>
      throw const DictionaryUnavailable();
  @override
  Future<void> clearWordHistory() async => throw const DictionaryUnavailable();
  @override
  Future<void> checkin() async => throw const DictionaryUnavailable();
  @override
  Future<bool> checkedInToday() async => throw const DictionaryUnavailable();
}

/// 真实词典仓储：在线查词 GET /api/dictionary（原站 lookupWord，
/// source=dict 带 profileId）、生词本 /api/vocabulary 全套
/// （list/add/review/skip，间隔 1/3/7/15/30 天服务端推进）。
/// 离线包：下载站点根 ecdict.v2.json（原站同文件，5.9 万词 v2）
class HttpDictionaryRepository
    implements DictionaryRepository, DictionaryExtras, DictionaryVocabDelete {
  HttpDictionaryRepository(this.client, {required this.sessionStore});

  final HttpApiClient client;
  final ProfileSessionStore sessionStore;

  final _packController = StreamController<OfflinePack>.broadcast();
  OfflinePack _pack = const NotDownloaded();
  Map<String, Map<String, dynamic>>? _offlineWords;
  late final Future<void> _ready = _restorePack();
  final _vocabCache = <String, VocabularyWord>{}; // 键 profileId:word

  Future<String?> _profileId() async => (await sessionStore.read())?.profileId;

  Future<String> _id() async =>
      await _profileId() ?? (throw const DictionaryUnavailable());

  static String _s(Object? v) => v is String ? v : '';

  static List<String> _strings(Object? v) => v is List
      ? [
          for (final e in v)
            if (e is String && e.isNotEmpty) e,
        ]
      : const [];

  /// 在线接口 DictResult 全字段解析（api.ts 契约）：
  /// word/phonetic/audioUrl/meanings(pos,zh,en,examples[{en,zh}])/
  /// examples[]/synonyms[]/wordForms[{form,label}]/antonyms[]/
  /// phrases[{phrase,zh}]。后端当前不下发 antonyms/phrases、
  /// audioUrl 恒空、synonyms 恒空数组、义项无 examples（例句在顶层），
  /// 缺字段如实为空，不编造（登记见报告）。
  DictionaryEntry _entry(Map<dynamic, dynamic> data) {
    final meanings = <DictMeaning>[];
    final rawMeanings = data['meanings'];
    if (rawMeanings is List) {
      for (final m in rawMeanings) {
        if (m is! Map) continue;
        final examples = <DictExample>[];
        final rawExamples = m['examples'];
        if (rawExamples is List) {
          for (final e in rawExamples) {
            if (e is Map && _s(e['en']).isNotEmpty) {
              examples.add(DictExample(_s(e['en']), _s(e['zh'])));
            } else if (e is String && e.isNotEmpty) {
              examples.add(DictExample(e));
            }
          }
        }
        meanings.add(
          DictMeaning(
            pos: _s(m['pos']),
            zh: _s(m['zh']),
            en: _s(m['en']),
            examples: examples,
          ),
        );
      }
    }
    final topExamples = _strings(data['examples']);
    final lines = [
      for (final m in meanings)
        [m.pos, m.zh, m.en].where((part) => part.isNotEmpty).join(' '),
    ].where((line) => line.isNotEmpty).toList();
    var example = '';
    for (final m in meanings) {
      if (m.examples.isNotEmpty) {
        final first = m.examples.first;
        example = [
          first.en,
          first.zh,
        ].where((part) => part.isNotEmpty).join(' ');
        break;
      }
    }
    if (example.isEmpty && topExamples.isNotEmpty) example = topExamples.first;
    var saveMeaning = '';
    for (final m in meanings) {
      if (m.zh.isNotEmpty) {
        saveMeaning = m.zh;
        break;
      }
    }
    if (saveMeaning.isEmpty) {
      for (final m in meanings) {
        if (m.en.isNotEmpty) {
          saveMeaning = m.en;
          break;
        }
      }
    }
    return DictionaryEntry(
      _s(data['word']),
      _s(data['phonetic']),
      lines.join('\n'),
      example,
      saveMeaning: saveMeaning,
      audioUrl: _s(data['audioUrl']),
      meanings: meanings,
      examples: topExamples,
      synonyms: _strings(data['synonyms']),
      antonyms: _strings(data['antonyms']),
      wordForms: [
        if (data['wordForms'] is List)
          for (final w in data['wordForms'] as List)
            if (w is Map && _s(w['form']).isNotEmpty)
              DictWordForm(_s(w['form']), _s(w['label'])),
      ],
      phrases: [
        if (data['phrases'] is List)
          for (final ph in data['phrases'] as List)
            if (ph is Map && _s(ph['phrase']).isNotEmpty)
              DictPhrase(_s(ph['phrase']), _s(ph['zh'])),
      ],
    );
  }

  @override
  Future<DictionaryEntry?> lookup(String query, DictionarySource source) async {
    if (source == DictionarySource.offline) {
      await _ready;
      final word = query.trim().toLowerCase();
      final row = _offlineWords?[word];
      return row == null ? null : _offlineEntry(word, row);
    }
    final params = {
      'word': query.trim(),
      'source': 'dict',
      if (await _profileId() case final id?) 'profileId': id,
    };
    final data = await client.get(
      '/dictionary?${Uri(queryParameters: params).query}',
    );
    if (data is! Map || _s(data['word']).isEmpty) return null;
    return _entry(data);
  }

  VocabularyWord _word(Map<dynamic, dynamic> row) {
    final nextReview = _s(row['nextReview']);
    final due = DateTime.tryParse(nextReview) ?? DateTime.now();
    final interval = row['intervalDays'] is num
        ? (row['intervalDays'] as num).toInt()
        : 1;
    const intervals = [1, 3, 7, 15, 30];
    final level = intervals.indexOf(interval);
    return VocabularyWord(
      DictionaryEntry(
        _s(row['word']),
        _s(row['phonetic']),
        _s(row['meaning']),
        '',
      ),
      due,
      level: level < 0 ? 0 : level,
      id: row['id']?.toString(),
      mastered: row['mastered'] == true || row['mastered'] == 1,
    );
  }

  @override
  Future<List<VocabularyWord>> vocabulary() async {
    final data = await client.get(
      '/vocabulary?profileId=${Uri.encodeQueryComponent(await _id())}',
    );
    if (data is! List) throw const DictionaryUnavailable();
    final words = [
      for (final row in data)
        if (row is Map) _word(row),
    ];
    final profileId = await _id();
    _vocabCache
      ..removeWhere((key, _) => key.startsWith('$profileId:'))
      ..addEntries(
        words.map(
          (w) => MapEntry('$profileId:${w.entry.word.toLowerCase()}', w),
        ),
      );
    return words;
  }

  @override
  Future<void> save(VocabularyWord word) async {
    final profileId = await _id();
    final key = '$profileId:${word.entry.word.toLowerCase()}';
    final cached = _vocabCache[key];
    final knownId = word.id ?? cached?.id;
    if (knownId == null) {
      // 加入生词本（原站 addVocab；重复加入后端幂等返回已有行）
      final data = await client.post(
        '/vocabulary',
        body: {
          'profileId': profileId,
          'word': word.entry.word,
          'phonetic': word.entry.phonetic,
          'meaning': word.entry.saveMeaning.isNotEmpty
              ? word.entry.saveMeaning
              : word.entry.definition.split('\n').first,
        },
      );
      if (data is Map) _vocabCache[key] = _word(data);
      return;
    }
    final id = Uri.encodeComponent(knownId);
    final query = '?profileId=${Uri.encodeQueryComponent(profileId)}';
    final Object? data;
    if (word.reviewKnown == null) {
      // 跳过：level 不变、due 恰推到明天（原站 skipVocab）
      data = await client.post('/vocabulary/$id/skip$query', body: {});
    } else {
      data = await client.post(
        '/vocabulary/$id/review$query',
        body: {'known': word.reviewKnown},
      );
    }
    if (data is Map) _vocabCache[key] = _word(data);
  }

  @override
  Stream<OfflinePack> watchPack() => Stream.multi((controller) {
    final subscription = _packController.stream.listen(controller.add);
    controller.onCancel = subscription.cancel;
    _ready.then((_) {
      if (!controller.isClosed) controller.add(_pack);
    });
  });

  Future<void> _restorePack() async {
    try {
      final bytes = await storage.readPack();
      if (bytes != null) _install(_index(bytes));
    } catch (_) {
      _pack = const Corrupted();
    }
  }

  Map<String, Map<String, dynamic>> _index(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! List || decoded.isEmpty) {
      throw const DictionaryUnavailable();
    }
    final words = <String, Map<String, dynamic>>{};
    for (final row in decoded) {
      if (row is! Map<String, dynamic>) throw const DictionaryUnavailable();
      final word = _s(row['w']).trim().toLowerCase();
      if (word.isEmpty) throw const DictionaryUnavailable();
      words[word] = row;
    }
    return words;
  }

  void _install(Map<String, Map<String, dynamic>> words) {
    _offlineWords = words;
    _pack = Installed('${words.length} 词', count: words.length);
  }

  void _setPack(OfflinePack pack) {
    _pack = pack;
    _packController.add(pack);
  }

  @override
  Future<void> downloadPack() async {
    await _ready;
    if (_pack is Downloading || _pack is Installed) return;
    final previous = _pack;
    var receiving = true;
    _setPack(const Downloading(0, label: '下载中…'));
    try {
      String mb(int bytes) => '${(bytes / 1048576).toStringAsFixed(1)}MB';
      final bytes = await client.getSiteBytes(
        'ecdict.v2.json',
        onProgress: (received, total) {
          if (!receiving) return;
          final known = total != null && total >= received && total > 0;
          _setPack(
            Downloading(
              known ? received / total : 0,
              label: '下载中… ${mb(received)}${known ? ' / ${mb(total)}' : ''}',
            ),
          );
        },
      );
      receiving = false;
      _setPack(const Downloading(1, label: '解析中…'));
      await Future<void>.delayed(Duration.zero);
      final words = _index(bytes);
      _setPack(Downloading(1, label: '存入中… (0/${words.length})'));
      await storage.writePack(bytes);
      _install(words);
      _packController.add(_pack);
    } catch (_) {
      _setPack(previous);
      rethrow;
    } finally {
      receiving = false;
    }
  }

  DictionaryEntry _offlineEntry(String word, Map<String, dynamic> row) {
    // 与原站 queryOfflineDict 同口径：t 中文行在前、e 英文义项在后
    // 各自成义项（不按下标硬配）；x 串解析词形变化（d/p/i/3/r/t/s）。
    final zhLines = _s(row['t'])
        .split('\n')
        .where((line) => line.trim().isNotEmpty)
        .take(5)
        .map((line) => line.trim())
        .toList();
    final enLines = row['e'] is List
        ? (row['e'] as List)
              .whereType<String>()
              .take(5)
              .map((line) => line.trim())
              .where((line) => line.isNotEmpty)
              .toList()
        : <String>[];
    final meanings = [
      for (final zh in zhLines) DictMeaning(zh: zh),
      for (final en in enLines) DictMeaning(en: en),
    ];
    const labelMap = {
      'p': '过去式',
      'd': '过去分词',
      'i': '现在分词',
      '3': '第三人称单数',
      'r': '比较级',
      't': '最高级',
      's': '复数',
    };
    final wordForms = <DictWordForm>[];
    for (final part in _s(row['x']).split('/')) {
      final kv = part.split(':');
      if (kv.length >= 2 && labelMap.containsKey(kv[0]) && kv[1].isNotEmpty) {
        wordForms.add(DictWordForm(kv[1], labelMap[kv[0]]!));
      }
    }
    return DictionaryEntry(
      word,
      _s(row['p']),
      [...zhLines, ...enLines].join('\n'),
      '',
      saveMeaning: zhLines.isNotEmpty
          ? zhLines.first
          : (enLines.isNotEmpty ? enLines.first : ''),
      meanings: meanings.isEmpty ? const [DictMeaning(zh: '(暂无释义)')] : meanings,
      wordForms: wordForms.take(8).toList(),
    );
  }

  @override
  Future<void> recoverPack() => downloadPack();

  // ---- 历史 / 打卡（原站 getWordHistory/clearWordHistory/checkin） ----

  @override
  Future<List<WordHistoryItem>> wordHistory() async {
    final data = await client.get(
      '/word-history?profileId=${Uri.encodeQueryComponent(await _id())}',
    );
    if (data is! List) throw const DictionaryUnavailable();
    return [
      for (final row in data)
        if (row is Map && _s(row['word']).isNotEmpty)
          WordHistoryItem(
            _s(row['word']),
            DateTime.tryParse(_s(row['createdAt'])),
          ),
    ];
  }

  @override
  Future<void> clearWordHistory() async {
    await client.delete(
      '/word-history?profileId=${Uri.encodeQueryComponent(await _id())}',
    );
  }

  @override
  Future<void> checkin() async {
    await client.post('/checkin', body: {'profileId': await _id()});
  }

  @override
  Future<void> deleteVocabulary(VocabularyWord word) async {
    final profileId = await _id();
    final id =
        word.id ??
        _vocabCache['$profileId:${word.entry.word.toLowerCase()}']?.id;
    if (id == null) throw const DictionaryUnavailable();
    await client.delete(
      '/vocabulary/${Uri.encodeComponent(id)}'
      '?profileId=${Uri.encodeQueryComponent(profileId)}',
    );
    _vocabCache.remove('$profileId:${word.entry.word.toLowerCase()}');
  }

  @override
  Future<bool> checkedInToday() async {
    final data = await client.get(
      '/stats?profileId=${Uri.encodeQueryComponent(await _id())}',
    );
    if (data is! Map) throw const DictionaryUnavailable();
    final recent = data['recentCheckins'];
    if (recent is! List) return false;
    // 服务端 today() 是服务器本地日期；客户端按本地日期对（与个人中心
    // 同口径），日期串可能带时间部分，取前 10 位比。
    final now = DateTime.now();
    final today =
        '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    return recent.any(
      (d) => d is String && d.length >= 10 && d.substring(0, 10) == today,
    );
  }
}
