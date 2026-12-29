import 'dart:async';
import 'dart:convert';

import '../api/http_api_client.dart';
import '../auth/repository.dart' show ProfileSessionStore;

enum DictionarySource { online, offline }

class DictionaryEntry {
  const DictionaryEntry(
    this.word,
    this.phonetic,
    this.definition,
    this.example, {
    this.saveMeaning = '',
  });
  final String word;
  final String phonetic;
  final String definition;
  final String example;

  /// 加入生词本存的释义（原站只存第一条中文、无则第一条英文）。
  final String saveMeaning;
}

class VocabularyWord {
  const VocabularyWord(
    this.entry,
    this.due, {
    this.level = 0,
    this.id,
    this.mastered = false,
  });
  final DictionaryEntry entry;
  final DateTime due;
  final int level;

  /// 服务端生词 id（复习/跳过/删除按 id 走接口），本地新建为空。
  final String? id;
  final bool mastered;

  static const _days = [1, 3, 7, 15, 30]; // 与服务端记忆曲线同档

  VocabularyWord rate(bool known, DateTime now) {
    final next = known ? (level + 1).clamp(1, _days.length) : 0;
    final delay = known
        ? Duration(days: _days[next - 1])
        : const Duration(minutes: 10);
    return VocabularyWord(entry, now.add(delay), level: next, id: id, mastered: mastered);
  }
}

sealed class OfflinePack {
  const OfflinePack();
}

class NotDownloaded extends OfflinePack {
  const NotDownloaded();
}

class Downloading extends OfflinePack {
  const Downloading(this.progress) : assert(progress >= 0 && progress <= 1);
  final double progress;
}

class Installed extends OfflinePack {
  const Installed(this.version);
  final String version;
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

class DictionaryUnavailable implements Exception {
  const DictionaryUnavailable();
}

class UnavailableDictionaryRepository implements DictionaryRepository {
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
}


/// 真实词典仓储：在线查词 GET /api/dictionary（原站 lookupWord，
/// source=dict 带 profileId）、生词本 /api/vocabulary 全套
/// （list/add/review/skip，间隔 1/3/7/15/30 天服务端推进）。
/// 离线包：下载站点根 ecdict.v2.json（原站同文件，5.9 万词 v2）
/// 解析进内存真查；原站存 IndexedDB 跨会话保留，本实现会话内保留，
/// 持久化登记 P1，不假装已存。
class HttpDictionaryRepository implements DictionaryRepository {
  HttpDictionaryRepository(this.client, {required this.sessionStore});

  final HttpApiClient client;
  final ProfileSessionStore sessionStore;

  final _packController = StreamController<OfflinePack>.broadcast();
  OfflinePack _pack = const NotDownloaded();
  Map<String, DictionaryEntry>? _offlineWords;
  // 生词 id/状态缓存：save() 区分加入/复习/跳过靠与缓存比对
  // （页面接口只有一个 save，语义由 due/level 变化表达）。
  final _vocabCache = <String, VocabularyWord>{}; // 键 profileId:word

  Future<String?> _profileId() async =>
      (await sessionStore.read())?.profileId;

  Future<String> _id() async =>
      await _profileId() ?? (throw const DictionaryUnavailable());

  static String _s(Object? v) => v is String ? v : '';

  DictionaryEntry _entry(Map<dynamic, dynamic> data) {
    final lines = <String>[];
    String example = '';
    final meanings = data['meanings'];
    if (meanings is List) {
      for (final m in meanings) {
        if (m is! Map) continue;
        final parts = [
          _s(m['pos']),
          _s(m['zh']),
          _s(m['en']),
        ].where((part) => part.isNotEmpty).join(' ');
        if (parts.isNotEmpty) lines.add(parts);
        final examples = m['examples'];
        if (example.isEmpty && examples is List && examples.isNotEmpty) {
          final first = examples.first;
          if (first is Map) {
            example = [_s(first['en']), _s(first['zh'])]
                .where((part) => part.isNotEmpty)
                .join(' ');
          }
        }
      }
    }
    if (example.isEmpty && data['examples'] is List) {
      final examples = (data['examples'] as List).whereType<String>();
      if (examples.isNotEmpty) example = examples.first;
    }
    var saveMeaning = '';
    if (meanings is List) {
      for (final m in meanings) {
        if (m is Map && _s(m['zh']).isNotEmpty) {
          saveMeaning = _s(m['zh']);
          break;
        }
      }
      if (saveMeaning.isEmpty) {
        for (final m in meanings) {
          if (m is Map && _s(m['en']).isNotEmpty) {
            saveMeaning = _s(m['en']);
            break;
          }
        }
      }
    }
    return DictionaryEntry(
      _s(data['word']),
      _s(data['phonetic']),
      lines.join('\n'),
      example,
      saveMeaning: saveMeaning,
    );
  }

  @override
  Future<DictionaryEntry?> lookup(
    String query,
    DictionarySource source,
  ) async {
    if (source == DictionarySource.offline) {
      return _offlineWords?[query.trim().toLowerCase()];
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
    final ahead = word.due.difference(DateTime.now());
    if (word.level == (cached?.level ?? word.level) &&
        ahead > const Duration(hours: 12) &&
        ahead < const Duration(hours: 36)) {
      // 跳过：level 不变、due 恰推到明天（原站 skipVocab）
      data = await client.post('/vocabulary/$id/skip$query', body: {});
    } else {
      // 复习：答对 due 推进 ≥1 天、答错 due 只推 10 分钟（原站 reviewVocab）
      data = await client.post(
        '/vocabulary/$id/review$query',
        body: {'known': ahead > const Duration(hours: 12)},
      );
    }
    if (data is Map) _vocabCache[key] = _word(data);
  }

  @override
  Stream<OfflinePack> watchPack() {
    late StreamController<OfflinePack> controller;
    StreamSubscription<OfflinePack>? subscription;
    controller = StreamController<OfflinePack>(
      onListen: () {
        // 先订阅再发当前态，中间事件不丢
        subscription = _packController.stream.listen(controller.add);
        controller.add(_pack);
      },
      onCancel: () async {
        await subscription?.cancel();
        await controller.close();
      },
    );
    return controller.stream;
  }

  void _setPack(OfflinePack pack) {
    _pack = pack;
    _packController.add(pack);
  }

  @override
  Future<void> downloadPack() async {
    _setPack(const Downloading(0));
    try {
      final bytes = await client.getSiteBytes('ecdict.v2.json');
      _setPack(const Downloading(0.9));
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! List) throw const DictionaryUnavailable();
      final words = <String, DictionaryEntry>{};
      for (final row in decoded) {
        if (row is! Map) continue;
        final word = _s(row['w']).toLowerCase();
        if (word.isEmpty) continue;
        final zh = _s(row['t'])
            .split('\n')
            .where((line) => line.trim().isNotEmpty)
            .take(5)
            .join('\n');
        final en = row['e'] is List
            ? (row['e'] as List)
                  .whereType<String>()
                  .take(5)
                  .join('\n')
            : '';
        words[word] = DictionaryEntry(
          word,
          _s(row['p']),
          [zh, en].where((part) => part.isNotEmpty).join('\n'),
          '',
          saveMeaning: zh.split('\n').first,
        );
      }
      if (words.isEmpty) throw const DictionaryUnavailable();
      _offlineWords = words;
      _setPack(Installed('${words.length} 词'));
    } catch (_) {
      _setPack(const NotDownloaded());
      rethrow;
    }
  }

  @override
  Future<void> recoverPack() => downloadPack();
}
