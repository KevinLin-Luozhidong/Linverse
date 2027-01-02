import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import '../api/api_client.dart' show ApiError;
import '../platform/local_storage.dart';
import '../platform/native_text_field.dart';
import 'pack_row.dart';
import 'pronunciation.dart';
import 'repository.dart';

// 原站对照：frontend/src/pages/Dictionary.tsx（查词/生词本两子板块）
// + styles.css .dict-sec/.work-head/.toolbar-row/.search-box/.dict-card/
// .hist-item/.review-card/.sec-title，桌面 ≥1024 两栏 7fr/5fr。
// 结果卡全字段（义项/词形/同反义词/搭配/顶层例句/发音）、查词历史
// （错误+重试/清除调后端）、每日打卡（真接口+已打卡禁用）已接真实仓储；
// 后端当前不下发 antonyms/phrases、audioUrl 恒空、synonyms 恒空，
// 字段缺失如实不渲染，不编造。删生词走 DELETE /vocabulary/{id}。

class DictionaryPage extends StatefulWidget {
  const DictionaryPage({super.key, required this.repository, this.player});
  final DictionaryRepository repository;

  /// 发音播放器（缺省平台实现：Web audioUrl/speechSynthesis）。
  final PronunciationPlayer? player;

  @override
  State<DictionaryPage> createState() => _DictionaryPageState();
}

class _DictionaryPageState extends State<DictionaryPage> {
  final _query = TextEditingController();
  bool _queryFocused = false;

  int _sub = 0; // 0 查词 / 1 生词本
  final _storage = createLocalStorage();
  static const _sourceKey = 'linverse.dictSource';
  late DictionarySource _source = _storage.read(_sourceKey) == 'offline'
      ? DictionarySource.offline
      : DictionarySource.online;
  bool _awaitingInstall = false;
  DictionaryEntry? _result;
  bool _searching = false;
  String _dictError = '';
  bool _offlineHit = false; // 结果来自离线缓存
  bool _offlinePkgHit = false; // 结果来自离线词典包
  Timer? _searchTimer;
  String _lastSearched = '';
  int _searchSeq = 0;

  OfflinePack? _pack;
  bool _downloading = false;
  String _dlError = '';

  List<VocabularyWord> _words = const [];
  String _vocabError = '';
  final _revealed = <String>{};
  String? _reviewBusyWord;
  String? _delWord;
  String? _delBusyWord;
  bool _checkinBusy = false;
  bool _checkinDone = false;
  bool _joining = false;
  final _optimisticJoined = <String>{};

  // 查词历史走服务端（原站 getWordHistory）；缓存为本次会话查过的词
  // （原站 localStorage 离线缓存，Flutter 会话内保留，登记 P1）
  List<WordHistoryItem> _history = const [];
  String _historyError = '';
  int _listEpoch = 0; // 写操作后旧 GET 作废（原站 listEpoch）
  final _cache = <String, DictionaryEntry>{};
  bool _clearBusy = false;

  PronunciationPlayer get _player => widget.player ?? _platformPlayer;
  late final PronunciationPlayer _platformPlayer = createPronunciationPlayer();
  DictionaryExtras? get _extras => widget.repository is DictionaryExtras
      ? widget.repository as DictionaryExtras
      : null;
  DictionaryVocabDelete? get _vocabDelete =>
      widget.repository is DictionaryVocabDelete
      ? widget.repository as DictionaryVocabDelete
      : null;

  String _errText(Object e, String fallback) {
    if (e is ApiError) {
      final message = e.message?.trim();
      if (message != null && message.isNotEmpty) return message;
    }
    return fallback;
  }

  final _packKey = GlobalKey();
  String _toast = '';
  int _toastTick = 0;
  void _showToast(String message) => setState(() {
    _toast = message;
    _toastTick++;
  });

  bool get _packInstalled => _pack is Installed;
  List<VocabularyWord> get _due {
    final now = DateTime.now();
    return [
      for (final word in _words)
        if (!word.mastered && !word.due.isAfter(now)) word,
    ]..sort((left, right) => left.due.compareTo(right.due));
  }

  @override
  void initState() {
    super.initState();
    _loadVocab();
    _loadHistory();
    _loadCheckin();
  }

  Future<void> _loadHistory() async {
    final extras = _extras;
    if (extras == null) {
      if (mounted) setState(() => _historyError = '历史加载失败');
      return;
    }
    final epoch = _listEpoch;
    setState(() => _historyError = '');
    try {
      final history = await extras.wordHistory();
      if (mounted && epoch == _listEpoch) {
        setState(() => _history = history);
      }
    } catch (_) {
      if (mounted && epoch == _listEpoch) {
        setState(() => _historyError = '历史加载失败');
      }
    }
  }

  Future<void> _loadCheckin() async {
    final extras = _extras;
    if (extras == null || _checkinDone) return;
    try {
      final done = await extras.checkedInToday();
      if (mounted && done) setState(() => _checkinDone = true);
    } catch (_) {
      // 查不到已打卡状态不弹错：按钮保持可打卡，服务端打卡幂等
    }
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _query.dispose();
    super.dispose();
  }

  Future<void> _loadVocab() async {
    setState(() => _vocabError = '');
    try {
      final words = await widget.repository.vocabulary();
      if (mounted) {
        setState(() {
          _words = List.of(words);
          _revealed.clear();
        });
      }
    } catch (_) {
      if (mounted) setState(() => _vocabError = '生词加载失败');
    }
  }

  void _recordHistory(String word, DictionaryEntry entry) {
    _cache.remove(word);
    _cache[word] = entry;
    while (_cache.length > 200) {
      _cache.remove(_cache.keys.first);
    }
    // 原站查词成功后 loadHistory() 拉服务端历史
    _loadHistory();
  }

  Future<void> _search([String? word, DictionarySource? source]) async {
    final target = (word ?? _query.text).trim().toLowerCase();
    if (target.isEmpty) return;
    _lastSearched = target;
    final src = source ?? _source;
    final seq = ++_searchSeq;
    bool latest() => seq == _searchSeq && mounted;
    setState(() {
      _searching = true;
      _dictError = '';
      _result = null;
    });

    void succeed(
      DictionaryEntry entry, {
      bool cacheHit = false,
      bool pkgHit = false,
      bool record = false,
    }) {
      if (!latest()) return;
      if (record) _recordHistory(target, entry);
      setState(() {
        _result = entry;
        _offlineHit = cacheHit;
        _offlinePkgHit = pkgHit;
        _searching = false;
      });
    }

    void fail(String message) {
      if (!latest()) return;
      setState(() {
        _dictError = message;
        _searching = false;
      });
      _showToast(message);
    }

    if (src == DictionarySource.offline) {
      if (!_packInstalled) {
        fail('先下载离线词典包才能用');
        return;
      }
      try {
        final hit = await widget.repository.lookup(
          target,
          DictionarySource.offline,
        );
        if (!latest()) return;
        if (hit != null) {
          succeed(hit, pkgHit: true);
          return;
        }
        // 离线包里没有，回落到在线词典
        final online = await widget.repository.lookup(
          target,
          DictionarySource.online,
        );
        if (!latest()) return;
        if (online == null) {
          fail('查词失败');
          return;
        }
        succeed(online, record: true);
        _showToast('离线包里没有这个词，已用在线词典');
      } catch (e) {
        fail(_errText(e, '查词失败'));
      }
      return;
    }

    try {
      final entry = await widget.repository.lookup(
        target,
        DictionarySource.online,
      );
      if (!latest()) return;
      if (entry == null) throw StateError('not found');
      succeed(entry, record: true);
    } catch (e) {
      if (!latest()) return;
      // 在线失败回落：已下载离线词库 → 本地缓存 → 报错
      if (_packInstalled) {
        try {
          final pkgHit = await widget.repository.lookup(
            target,
            DictionarySource.offline,
          );
          if (!latest()) return;
          if (pkgHit != null) {
            succeed(pkgHit, pkgHit: true);
            _showToast('在线词典不可用，已用离线词库');
            return;
          }
        } catch (_) {
          if (!latest()) return;
        }
      }
      final cached = _cache[target];
      if (cached != null) {
        succeed(cached, cacheHit: true);
      } else {
        fail(_errText(e, '查词失败'));
      }
    }
  }

  void _pickSource(DictionarySource source) {
    _searchTimer?.cancel();
    _storage.write(
      _sourceKey,
      source == DictionarySource.offline ? 'offline' : 'dict',
    );
    setState(() => _source = source);
    if (source == DictionarySource.offline && !_packInstalled) {
      _showToast('请先下载离线词典包');
      return;
    }
    if (_result != null && _query.text.trim().isNotEmpty) {
      _search(_query.text.trim(), source);
    }
  }

  Future<void> _downloadPack() async {
    if (_downloading) return;
    _awaitingInstall = true;
    setState(() {
      _downloading = true;
      _dlError = '';
    });
    try {
      if (_pack is Corrupted) {
        await widget.repository.recoverPack();
      } else {
        await widget.repository.downloadPack();
      }
    } catch (_) {
      _awaitingInstall = false;
      if (mounted) {
        setState(() => _dlError = '下载失败');
        _showToast('下载失败');
      }
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  bool get _inVocab {
    final result = _result;
    if (result == null) return false;
    final key = result.word.toLowerCase();
    return _optimisticJoined.contains(key) ||
        _words.any((word) => word.entry.word.toLowerCase() == key);
  }

  Future<void> _joinVocab() async {
    final result = _result;
    if (result == null || _joining) return;
    if (_words.any(
      (word) => word.entry.word.toLowerCase() == result.word.toLowerCase(),
    )) {
      _showToast('已经在生词本里了');
      return;
    }
    if (result.saveMeaning.trim().isEmpty && result.definition.trim().isEmpty) {
      _showToast('暂无可保存释义');
      return;
    }
    final key = result.word.toLowerCase();
    setState(() {
      _optimisticJoined.add(key);
      _joining = true;
    });
    try {
      final saved = VocabularyWord(result, DateTime.now());
      await widget.repository.save(saved);
      if (!mounted) return;
      setState(() {
        _words = [
          saved,
          ..._words.where((word) => word.entry.word.toLowerCase() != key),
        ];
        _optimisticJoined.remove(key);
      });
      _showToast('已加入生词本');
    } catch (_) {
      if (mounted) {
        setState(() => _optimisticJoined.remove(key));
        _showToast('加入失败');
      }
    } finally {
      if (mounted) setState(() => _joining = false);
    }
  }

  Future<void> _review(VocabularyWord word, bool known) async {
    if (_reviewBusyWord != null) return;
    setState(() => _reviewBusyWord = word.entry.word);
    try {
      final rated = word.rate(known, DateTime.now());
      await widget.repository.save(rated);
      if (!mounted) return;
      setState(() {
        _words = [
          for (final item in _words)
            if (item.entry.word == word.entry.word) rated else item,
        ];
        _revealed.remove(word.entry.word);
      });
      if (_due.isEmpty) _showToast('今日复习完成！太棒了🎉');
    } catch (_) {
      if (mounted) _showToast('提交失败');
    } finally {
      if (mounted) setState(() => _reviewBusyWord = null);
    }
  }

  Future<void> _skip(VocabularyWord word) async {
    if (_reviewBusyWord != null) return;
    setState(() => _reviewBusyWord = word.entry.word);
    try {
      // 跳过：下次复习推到明天，不动间隔/掌握（原站 skipVocab 语义）
      final skipped = VocabularyWord(
        word.entry,
        DateTime.now().add(const Duration(days: 1)),
        level: word.level,
        id: word.id,
        mastered: word.mastered,
      );
      await widget.repository.save(skipped);
      if (!mounted) return;
      setState(() {
        _words = [
          for (final item in _words)
            if (item.entry.word == word.entry.word) skipped else item,
        ];
        _revealed.remove(word.entry.word);
      });
      _showToast('已跳过，明天再复习');
    } catch (_) {
      if (mounted) _showToast('提交失败');
    } finally {
      if (mounted) setState(() => _reviewBusyWord = null);
    }
  }

  Future<void> _deleteVocab(VocabularyWord word) async {
    // 删除生词：点一次进确认态，再点一次真正删除（原站 delVocab）
    if (_delWord != word.entry.word) {
      setState(() => _delWord = word.entry.word);
      return;
    }
    if (_delBusyWord != null) return;
    final deleter = _vocabDelete;
    if (deleter == null) {
      _showToast('删除失败');
      return;
    }
    setState(() => _delBusyWord = word.entry.word);
    try {
      await deleter.deleteVocabulary(word);
      // 写操作后旧的列表 GET 作废（晚回来会把刚删的词恢复出来）
      _listEpoch++;
      if (!mounted) return;
      setState(() {
        _words = [
          for (final w in _words)
            if (w.entry.word != word.entry.word) w,
        ];
        _delWord = null;
      });
      _showToast('已删除');
    } catch (e) {
      if (mounted) _showToast(_errText(e, '删除失败'));
    } finally {
      if (mounted) setState(() => _delBusyWord = null);
    }
  }

  Future<void> _checkin() async {
    if (_checkinBusy || _checkinDone) return;
    final extras = _extras;
    if (extras == null) {
      _showToast('打卡失败');
      return;
    }
    // 原站乐观更新：点了立刻变已打卡，失败回滚
    setState(() {
      _checkinBusy = true;
      _checkinDone = true;
    });
    try {
      await extras.checkin();
      if (mounted) _showToast('打卡成功');
    } catch (e) {
      if (mounted) {
        setState(() => _checkinDone = false);
        _showToast(_errText(e, '打卡失败'));
      }
    } finally {
      if (mounted) setState(() => _checkinBusy = false);
    }
  }

  Future<void> _clearHistory() async {
    if (_clearBusy) return;
    final extras = _extras;
    if (extras == null) {
      _showToast('清除失败');
      return;
    }
    setState(() => _clearBusy = true);
    try {
      await extras.clearWordHistory();
      _listEpoch++;
      if (!mounted) return;
      setState(() => _history = const []);
      _showToast('历史已清除');
    } catch (e) {
      if (mounted) _showToast(_errText(e, '清除失败'));
    } finally {
      if (mounted) setState(() => _clearBusy = false);
    }
  }

  /// 原站 new Date(createdAt).toLocaleDateString()：用户浏览器 zh-CN
  /// 即 2026/12/29。Flutter App 未设 locale（恒 en），跟随 locale 会
  /// 变成 12/29/2026 与原站不一致，故按 zh-CN 格式输出；App 以后
  /// 接 locale 时这里应改跟随（登记 P1）。
  String _historyDate(DateTime? at) {
    if (at == null) return '';
    final local = at.toLocal();
    return '${local.year}/${local.month}/${local.day}';
  }

  // ---------- 查词栏 ----------
  Widget _mainColumn() {
    final colors = Tokens.palette(context);
    final result = _result;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // .toolbar-row padding 12px 0 0、gap8
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Row(
            children: [
              Expanded(child: _searchBox(colors)),
              const SizedBox(width: 8),
              DictBtn(
                label: '查词',
                onTap: _searching
                    ? null
                    : () {
                        _searchTimer?.cancel();
                        _search();
                      },
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        DictSeg(
          labels: const ['在线词典', '离线词典'],
          selected: _source == DictionarySource.online ? 0 : 1,
          onChanged: (index) => _pickSource(
            index == 0 ? DictionarySource.online : DictionarySource.offline,
          ),
        ),
        if (_source == DictionarySource.offline) _offlineArea(colors),
        if (_searching) const DictSpin(),
        if (!_searching && _dictError.isNotEmpty)
          DictSafeNote(
            color: Tokens.red,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('查词失败：$_dictError'),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: DictMiniBtn(label: '重试', onTap: () => _search()),
                ),
              ],
            ),
          ),
        if (result != null && !_searching) _resultCard(result, colors),
        if (_historyError.isNotEmpty)
          DictSafeNote(
            color: Tokens.red,
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('$_historyError，'),
                DictMiniBtn(label: '重试', onTap: _loadHistory),
              ],
            ),
          ),
        if (_history.isNotEmpty) ...[
          _secTitle(
            colors,
            Row(
              children: [
                Icon(Icons.schedule, size: 14, color: colors.ink2),
                const SizedBox(width: 6),
                const Text('查词历史'),
              ],
            ),
            trailing: DictMiniBtn(
              label: _clearBusy ? '清除中…' : '清除历史',
              color: Tokens.red,
              fontSize: 12,
              onTap: _clearBusy ? null : _clearHistory,
            ),
          ),
          for (final item in _history.take(20))
            _histItem(
              colors,
              onTap: () {
                _searchTimer?.cancel();
                _query.text = item.word;
                _search(item.word);
              },
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      item.word,
                      style: TextStyle(fontSize: 15, color: colors.ink),
                    ),
                  ),
                  Text(
                    _historyDate(item.createdAt),
                    style: TextStyle(fontSize: 12, color: colors.ink3),
                  ),
                ],
              ),
            ),
        ],
        PackRow(
          key: _packKey,
          repository: widget.repository,
          cachedCount: _cache.length,
          onPackChanged: (pack) {
            if (mounted && !identical(_pack, pack)) {
              setState(() => _pack = pack);
              if (_awaitingInstall && pack is Installed) {
                _awaitingInstall = false;
                _showToast(
                  pack.count == null
                      ? '离线词典下载完成'
                      : '离线词典下载完成，共 ${pack.count} 词',
                );
                if (_source == DictionarySource.offline &&
                    _query.text.trim().isNotEmpty) {
                  _search(_query.text.trim(), DictionarySource.offline);
                }
              }
            }
          },
        ),
      ],
    );
  }

  Widget _searchBox(GlassPalette colors) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: dictEase,
      decoration: glassInputDecoration(
        context,
        focused: _queryFocused,
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
      ),
      padding: EdgeInsets.all(_queryFocused ? 0 : .5),
      child: Stack(
        children: [
          Stack(
            alignment: Alignment.centerLeft,
            children: [
              Positioned(
                left: 11,
                child: Icon(Icons.search, size: 18, color: colors.ink3),
              ),
              NativeTextInput(
                group: 'dictionary',
                fieldKey: 'query',
                label: '输入英文单词',
                hint: '输入英文单词',
                nativeType: 'search',
                autocomplete: 'off',
                enterKeyHint: 'search',
                lang: 'en',
                autocapitalize: 'none',
                controller: _query,
                onFocusChange: (focused) =>
                    setState(() => _queryFocused = focused),
                style: TextStyle(fontSize: 16, color: colors.ink),
                contentPadding: const EdgeInsets.fromLTRB(36, 11, 13, 11),
                decoration: InputDecoration(
                  hintText: '输入英文单词',
                  hintStyle: TextStyle(fontSize: 16, color: colors.ink3),
                  border: InputBorder.none,
                  isDense: true,
                ),
                textInputAction: TextInputAction.search,
                onChanged: (value) {
                  _searchTimer?.cancel();
                  final target = value.trim().toLowerCase();
                  if (target.isEmpty || target == _lastSearched) return;
                  if (_source == DictionarySource.offline && !_packInstalled) {
                    return;
                  }
                  _searchTimer = Timer(
                    const Duration(milliseconds: 500),
                    () => _search(value),
                  );
                },
                onSubmitted: (_) {
                  _searchTimer?.cancel();
                  _search();
                },
              ),
            ],
          ),
          const Positioned(top: 0, left: 0, right: 0, child: GlassInputInset()),
        ],
      ),
    );
  }

  Widget _offlineArea(GlassPalette colors) {
    final pack = _pack;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (pack is Installed) ...[
            Text(
              pack.count != null
                  ? '✓ 离线词典包已下载（${pack.count} 词，断网可用）'
                  : '✓ 离线词典包已下载（断网可用）',
              style: TextStyle(fontSize: 13, color: colors.ink2),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '词库数据来源：ECDICT（MIT 开源词库）',
                style: TextStyle(fontSize: 11, color: colors.ink3),
              ),
            ),
          ] else
            DictBtn(
              label: switch (pack) {
                Downloading(:final status) => status,
                _ when _downloading => '下载中…',
                _ => '下载离线词典包（约 10.6MB，一次下载断网可用）',
              },
              kind: DictBtnKind.ghost,
              expand: true,
              onTap: _downloading || pack is Downloading ? null : _downloadPack,
            ),
          if (_dlError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  Text(
                    '$_dlError，',
                    style: const TextStyle(fontSize: 12, color: Tokens.red),
                  ),
                  DictMiniBtn(label: '重试', onTap: _downloadPack),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // 词性简写（原站 POS_SHORT：完整英文词 → 标准缩写）
  static const _posShort = {
    'noun': 'n.',
    'verb': 'v.',
    'adjective': 'adj.',
    'adverb': 'adv.',
    'pronoun': 'pron.',
    'preposition': 'prep.',
    'conjunction': 'conj.',
    'interjection': 'interj.',
    'article': 'art.',
    'exclamation': 'excl.',
    'numeral': 'num.',
    'determiner': 'det.',
  };

  String _shortPos(String pos) {
    final trimmed = pos.trim();
    if (trimmed.isEmpty) return '';
    return _posShort[trimmed.toLowerCase()] ?? trimmed;
  }

  /// .dict-sec-h：13px/700 ink2、margin 14px 0 6px
  Widget _dictSecH(GlassPalette colors, String text) => Padding(
    padding: const EdgeInsets.only(top: 14, bottom: 6),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: colors.ink2,
      ),
    ),
  );

  /// .tag 行（同义词/反义词）：tag margin 6px 6px 0 0
  Widget _tagRow(List<String> tags) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [for (final tag in tags) DictTag(tag)],
    ),
  );

  Widget _resultCard(DictionaryEntry result, GlassPalette colors) {
    final phonetic = result.phonetic.trim();
    final phoneticText = phonetic.isEmpty
        ? ''
        : phonetic.startsWith('/')
        ? phonetic
        : '/$phonetic/';
    // 原站 ▶ 出现条件：音标行内且（audioUrl 或 speechSynthesis 可用）
    final showPlay =
        phoneticText.isNotEmpty &&
        (result.audioUrl.isNotEmpty || _player.speechAvailable);
    final hasMeaningExamples = result.meanings.any(
      (m) => m.examples.isNotEmpty,
    );
    return DictMsgIn(
      child: GlassSurface(
        tier: GlassTier.g2Pseudo,
        borderRadius: BorderRadius.circular(Tokens.radius),
        margin: const EdgeInsets.only(top: 12),
        padding: const EdgeInsets.all(18) + const EdgeInsets.all(1),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    result.word,
                    style: TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: colors.ink,
                    ),
                  ),
                ),
                if (_offlineHit) ...[
                  const SizedBox(width: 10),
                  const DictTag('离线缓存'),
                ],
                if (_offlinePkgHit) ...[
                  const SizedBox(width: 10),
                  const DictTag('离线词库'),
                ],
              ],
            ),
            if (phoneticText.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 12),
                child: Row(
                  children: [
                    Text(
                      phoneticText,
                      // 音标 IPA 字符主字体 NotoSansSC 没有，必须走 NotoSansIPA 子集
                      style: TextStyle(
                        fontSize: 14,
                        color: colors.ink2,
                        fontFamily: 'NotoSansIPA',
                        fontFamilyFallback: const [
                          'NotoSansSC',
                          'LinverseSymbols',
                        ],
                      ),
                    ),
                    if (showPlay) ...[
                      const SizedBox(width: 8),
                      Semantics(
                        label: '播放发音',
                        button: true,
                        child: DictMiniBtn(
                          label: '▶',
                          fontSize: 13,
                          onTap: () async {
                            try {
                              await _player.play(
                                word: result.word,
                                audioUrl: result.audioUrl,
                              );
                            } catch (_) {
                              // 原站播放失败无提示，静默
                            }
                          },
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            // 词形变化：tag 行，margin 8px 0、tag 间距 6
            if (result.wordForms.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final form in result.wordForms) _FormTag(form, colors),
                  ],
                ),
              ),
            if (result.meanings.isNotEmpty)
              for (final meaning in result.meanings)
                _meaningRow(meaning, colors)
            else if (result.definition.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  result.definition,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.65,
                    color: colors.ink,
                  ),
                ),
              ),
            // 顶层例句：义项里没例句时才显示（原站旧格式兼容）
            if (result.examples.isNotEmpty && !hasMeaningExamples) ...[
              _dictSecH(colors, '例句'),
              for (final example in result.examples)
                Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Text(
                    example,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.65,
                      color: colors.ink2,
                    ),
                  ),
                ),
            ] else if (result.meanings.isEmpty &&
                result.example.isNotEmpty) ...[
              _dictSecH(colors, '例句'),
              Padding(
                padding: const EdgeInsets.only(bottom: 5),
                child: Text(
                  result.example,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.65,
                    color: colors.ink2,
                  ),
                ),
              ),
            ],
            if (result.synonyms.isNotEmpty) ...[
              _dictSecH(colors, '同义词'),
              _tagRow(result.synonyms),
            ],
            if (result.antonyms.isNotEmpty) ...[
              _dictSecH(colors, '反义词'),
              _tagRow(result.antonyms),
            ],
            if (result.phrases.isNotEmpty) ...[
              _dictSecH(colors, '常用搭配'),
              for (final phrase in result.phrases)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: phrase.phrase,
                          style: TextStyle(
                            fontSize: 15,
                            height: 1.65,
                            fontWeight: FontWeight.w700,
                            color: colors.ink,
                          ),
                        ),
                        if (phrase.zh.isNotEmpty)
                          TextSpan(
                            text: '  ${phrase.zh}',
                            style: TextStyle(
                              fontSize: 15,
                              height: 1.65,
                              color: colors.ink2,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
            Padding(
              padding: const EdgeInsets.only(top: 14),
              child: DictBtn(
                label: _inVocab
                    ? '已加入 ✓'
                    : _joining
                    ? '加入中…'
                    : '加入生词本',
                kind: DictBtnKind.ghost,
                expand: true,
                onTap: _joining || _inVocab ? null : _joinVocab,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// .dict-meaning：flex gap8、margin-bottom8、15px/1.65；
  /// .dict-pos 芯片 + 中英释义（zh 在前，en 以 · 接 ink3 13px）+
  /// 义项例句 .dict-ex（en 行 + zh 行 ink2 13px）。
  Widget _meaningRow(DictMeaning meaning, GlassPalette colors) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            margin: const EdgeInsets.only(top: 2),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: colors.blue.withValues(alpha: dark ? .14 : .12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              _shortPos(meaning.pos),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: colors.blueDeep,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text.rich(
                  TextSpan(
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.65,
                      color: colors.ink,
                    ),
                    children: [
                      if (meaning.zh.isNotEmpty) ...[
                        TextSpan(text: meaning.zh),
                        if (meaning.en.isNotEmpty)
                          TextSpan(
                            text: ' · ${meaning.en}',
                            style: TextStyle(fontSize: 13, color: colors.ink3),
                          ),
                      ] else
                        TextSpan(text: meaning.en),
                    ],
                  ),
                ),
                for (final example in meaning.examples)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 5),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          example.en,
                          style: TextStyle(
                            fontSize: 14,
                            height: 1.65,
                            color: colors.ink2,
                          ),
                        ),
                        if (example.zh.isNotEmpty)
                          Text(
                            example.zh,
                            style: TextStyle(
                              fontSize: 13,
                              height: 1.65,
                              color: colors.ink2,
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------- 生词本栏 ----------
  Widget _vocabColumn() {
    final colors = Tokens.palette(context);
    final due = _due;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: DictBtn(
            label: _checkinDone
                ? '✓ 今日已打卡'
                : _checkinBusy
                ? '打卡中…'
                : '每日打卡',
            expand: true,
            onTap: _checkinDone || _checkinBusy ? null : _checkin,
          ),
        ),
        _secTitle(colors, Text('到期复习（${due.length}）')),
        if (_vocabError.isNotEmpty)
          DictSafeNote(
            color: Tokens.red,
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('$_vocabError，不是没有单词，是没加载出来——'),
                DictMiniBtn(label: '重试', onTap: _loadVocab),
              ],
            ),
          )
        else if (due.isEmpty)
          const DictEmpty('太棒了，没有需要复习的单词')
        else
          for (final word in due) _reviewCard(word, colors),
        if (_words.isNotEmpty) ...[
          _secTitle(colors, Text('全部生词（${_words.length}）')),
          for (final word in _words)
            _histItem(
              colors,
              onTap: () {
                _searchTimer?.cancel();
                setState(() => _sub = 0);
                _query.text = word.entry.word;
                _search(word.entry.word);
              },
              child: Row(
                children: [
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: word.entry.word,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: colors.ink,
                            ),
                          ),
                          TextSpan(
                            text: ' ${word.entry.definition}',
                            style: TextStyle(fontSize: 13, color: colors.ink2),
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  DictMiniBtn(
                    label: _delBusyWord == word.entry.word
                        ? '删除中…'
                        : _delWord == word.entry.word
                        ? '确认删除'
                        : '删除',
                    color: Tokens.red,
                    onTap: _delBusyWord == word.entry.word
                        ? null
                        : () => _deleteVocab(word),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '查词 →',
                    style: TextStyle(fontSize: 12, color: colors.ink3),
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  Widget _reviewCard(VocabularyWord word, GlassPalette colors) {
    final revealed = _revealed.contains(word.entry.word);
    final busy = _reviewBusyWord == word.entry.word;
    final phonetic = word.entry.phonetic.trim().replaceAll(
      RegExp(r'^/|/$'),
      '',
    );
    final dark = Theme.of(context).brightness == Brightness.dark;
    return DictMsgIn(
      child: GlassSurface(
        tier: GlassTier.g2Pseudo,
        borderRadius: BorderRadius.circular(Tokens.radius),
        margin: const EdgeInsets.only(top: 12),
        padding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 22) +
            const EdgeInsets.all(1),
        child: Column(
          children: [
            Text(
              word.entry.word,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w800,
                color: colors.ink,
              ),
            ),
            if (phonetic.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 12),
                child: Text(
                  '/$phonetic/',
                  textAlign: TextAlign.center,
                  // 音标 IPA 字符主字体 NotoSansSC 没有，必须走 NotoSansIPA 子集
                  style: TextStyle(
                    fontSize: 14,
                    color: colors.ink2,
                    fontFamily: 'NotoSansIPA',
                    fontFamilyFallback: const ['NotoSansSC', 'LinverseSymbols'],
                  ),
                ),
              ),
            if (revealed)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  word.entry.definition,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    height: 1.6,
                    color: colors.ink,
                  ),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: PressScale(
                  scale: .98,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _revealed.add(word.entry.word)),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: colors.blue.withValues(alpha: dark ? .14 : .12),
                        borderRadius: BorderRadius.circular(Tokens.radiusSm),
                      ),
                      child: Text(
                        '释义已遮住，先自己想想，点我查看',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 14, color: colors.ink3),
                      ),
                    ),
                  ),
                ),
              ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                DictBtn(
                  label: '未掌握',
                  kind: DictBtnKind.line,
                  onTap: busy ? null : () => _review(word, false),
                ),
                const SizedBox(width: 10),
                DictBtn(
                  label: '跳过',
                  kind: DictBtnKind.ghost,
                  onTap: busy ? null : () => _skip(word),
                ),
                const SizedBox(width: 10),
                DictBtn(
                  label: '已掌握',
                  onTap: busy ? null : () => _review(word, true),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// .sec-title：13px/700 ink2、margin 16px 2px 8px、flex gap6
  Widget _secTitle(GlassPalette colors, Widget title, {Widget? trailing}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
      child: Row(
        children: [
          Expanded(
            child: DefaultTextStyle(
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: colors.ink2,
              ),
              child: title,
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }

  /// .hist-item：padding 12px 4px、border-bottom line、15px、:active .99
  Widget _histItem(
    GlassPalette colors, {
    required VoidCallback onTap,
    required Widget child,
  }) {
    return PressScale(
      scale: .99,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 12),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: colors.line)),
          ),
          child: child,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Scaffold(
      backgroundColor: colors.bg,
      body: DictGlow(
        child: SafeArea(
          child: Stack(
            children: [
              LayoutBuilder(
                builder: (context, bounds) {
                  final desktop = bounds.maxWidth >= Tokens.desktop;
                  final head = Padding(
                    // .work-head padding 26px 14px 10px（外层 .dict-sec 另有 6/14）
                    padding: const EdgeInsets.fromLTRB(14, 26, 14, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            '学习工具',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: colors.blue,
                            ),
                          ),
                        ),
                        Text(
                          '词典',
                          style: TextStyle(
                            fontSize: 52,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 2,
                            height: 1.15,
                            color: colors.ink,
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            '每天多查一个词，英语更进一步',
                            style: TextStyle(fontSize: 14, color: colors.ink2),
                          ),
                        ),
                      ],
                    ),
                  );
                  final dueCount = _due.length;
                  final content = desktop
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            head,
                            const SizedBox(height: 8),
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 7, child: _mainColumn()),
                                const SizedBox(width: 28),
                                Expanded(flex: 5, child: _vocabColumn()),
                              ],
                            ),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            head,
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: DictSeg(
                                labels: [
                                  '查词',
                                  dueCount > 0 ? '生词本 · $dueCount' : '生词本',
                                ],
                                selected: _sub,
                                onChanged: (index) {
                                  setState(() => _sub = index);
                                  if (index == 1) {
                                    _loadVocab();
                                    _loadCheckin();
                                  }
                                },
                              ),
                            ),
                            // 原站两栏常驻挂载、CSS 隐藏一栏：状态与包订阅不丢
                            Visibility(
                              visible: _sub == 0,
                              maintainState: true,
                              child: _mainColumn(),
                            ),
                            Visibility(
                              visible: _sub == 1,
                              maintainState: true,
                              child: _vocabColumn(),
                            ),
                          ],
                        );
                  return SingleChildScrollView(
                    // .dict-sec padding 6px 14px 90px
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 90),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: Tokens.contentWidth(bounds.maxWidth),
                        ),
                        child: content,
                      ),
                    ),
                  );
                },
              ),
              DictToast(message: _toast, tick: _toastTick),
            ],
          ),
        ),
      ),
    );
  }
}

/// 词形变化 tag（原站 .tag 内 form + opacity .7 的 label）。
class _FormTag extends StatelessWidget {
  const _FormTag(this.form, this.colors);
  final DictWordForm form;
  final GlassPalette colors;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: colors.blue.withValues(alpha: dark ? .14 : .12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text.rich(
        TextSpan(
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: colors.blueDeep,
          ),
          children: [
            TextSpan(text: form.form),
            if (form.label.isNotEmpty)
              TextSpan(
                text: ' ${form.label}',
                style: TextStyle(color: colors.blueDeep.withValues(alpha: .7)),
              ),
          ],
        ),
      ),
    );
  }
}
