import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import 'pack_row.dart';
import 'repository.dart';

// 原站对照：frontend/src/pages/Dictionary.tsx（查词/生词本两子板块）
// + styles.css .dict-sec/.work-head/.toolbar-row/.search-box/.dict-card/
// .hist-item/.review-card/.sec-title，桌面 ≥1024 两栏 7fr/5fr 且两个
// .seg 都隐藏（styles.css .dict-sec .seg{display:none}，P-24 桌面图证实）。
// 仓库接口缺：多义项/词形/同反义词/搭配/发音、查词历史、打卡、删生词——
// 历史用本次会话真实查词记录；打卡/删除无接口时走原站失败 toast，不假成功。

class DictionaryPage extends StatefulWidget {
  const DictionaryPage({super.key, required this.repository});
  final DictionaryRepository repository;

  @override
  State<DictionaryPage> createState() => _DictionaryPageState();
}

class _DictionaryPageState extends State<DictionaryPage> {
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  bool _queryFocused = false;

  int _sub = 0; // 0 查词 / 1 生词本
  DictionarySource _source = DictionarySource.online;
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
  bool _joining = false;
  final _optimisticJoined = <String>{};

  // 本次会话查词历史/缓存（原站走服务端+localStorage，接口未给，见文件头）
  final _history = <({String word, DateTime at})>[];
  final _cache = <String, DictionaryEntry>{};
  bool _clearBusy = false;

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
    ];
  }

  @override
  void initState() {
    super.initState();
    _queryFocus.addListener(
      () => setState(() => _queryFocused = _queryFocus.hasFocus),
    );
    _loadVocab();
  }

  @override
  void dispose() {
    _searchTimer?.cancel();
    _query.dispose();
    _queryFocus.dispose();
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
    _history.insert(0, (word: word, at: DateTime.now()));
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
          fail('请求失败');
          return;
        }
        succeed(online, record: true);
        _showToast('离线包里没有这个词，已用在线词典');
      } catch (_) {
        fail('请求失败');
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
    } catch (_) {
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
        fail('请求失败');
      }
    }
  }

  void _pickSource(DictionarySource source) {
    _searchTimer?.cancel();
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
      if (!mounted) return;
      // 包状态以 watchPack 事件为准；事件已到 Installed 才报完成
      if (_packInstalled) {
        _showToast('离线词典下载完成');
        if (_query.text.trim().isNotEmpty) {
          _search(_query.text.trim(), DictionarySource.offline);
        }
      }
    } catch (_) {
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
    if (result.definition.trim().isEmpty) {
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
    // 点一次进确认态，再点一次删除；仓库无删除接口，走原站失败 toast
    if (_delWord != word.entry.word) {
      setState(() => _delWord = word.entry.word);
      return;
    }
    if (_delBusyWord != null) return;
    setState(() => _delBusyWord = word.entry.word);
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    setState(() => _delBusyWord = null);
    _showToast('删除失败');
  }

  Future<void> _checkin() async {
    if (_checkinBusy) return;
    setState(() => _checkinBusy = true);
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    setState(() => _checkinBusy = false);
    // 仓库无打卡接口：原站失败文案，不假装已打卡
    _showToast('打卡失败');
  }

  // ---------- 查词栏 ----------
  Widget _mainColumn(bool desktop) {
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
        if (!desktop) ...[
          const SizedBox(height: 10),
          DictSeg(
            labels: const ['在线词典', '离线词典'],
            selected: _source == DictionarySource.online ? 0 : 1,
            onChanged: (index) => _pickSource(
              index == 0 ? DictionarySource.online : DictionarySource.offline,
            ),
          ),
          if (_source == DictionarySource.offline) _offlineArea(colors),
        ],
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
              onTap: _clearBusy
                  ? null
                  : () async {
                      setState(() => _clearBusy = true);
                      await Future<void>.delayed(Duration.zero);
                      if (!mounted) return;
                      setState(() {
                        _history.clear();
                        _clearBusy = false;
                      });
                      _showToast('历史已清除');
                    },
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
                    '${item.at.month}/${item.at.day}/${item.at.year}',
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
              TextField(
                controller: _query,
                focusNode: _queryFocus,
                style: TextStyle(fontSize: 16, color: colors.ink),
                decoration: InputDecoration(
                  hintText: '输入英文单词',
                  hintStyle: TextStyle(fontSize: 16, color: colors.ink3),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: const EdgeInsets.fromLTRB(36, 11, 13, 11),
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
              '✓ 离线词典包已下载（断网可用）',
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
                Downloading(:final progress) =>
                  '下载中… ${(progress * 100).round()}%',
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

  Widget _resultCard(DictionaryEntry result, GlassPalette colors) {
    final phonetic = result.phonetic.trim();
    final phoneticText = phonetic.isEmpty
        ? ''
        : phonetic.startsWith('/')
        ? phonetic
        : '/$phonetic/';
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
                      style: TextStyle(fontSize: 14, color: colors.ink2),
                    ),
                    const SizedBox(width: 8),
                    // 原站 ▶ 播放发音（audio/TTS）；接口无音频，按钮保留待接入
                    Semantics(
                      label: '播放发音',
                      button: true,
                      child: DictMiniBtn(
                        label: '▶',
                        fontSize: 13,
                        onTap: () {},
                      ),
                    ),
                  ],
                ),
              ),
            if (result.definition.isNotEmpty)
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
            if (result.example.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.only(top: 14, bottom: 6),
                child: Text(
                  '例句',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: colors.ink2,
                  ),
                ),
              ),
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
            label: _checkinBusy ? '打卡中…' : '每日打卡',
            expand: true,
            onTap: _checkinBusy ? null : _checkin,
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
                  style: TextStyle(fontSize: 14, color: colors.ink2),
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
                                Expanded(flex: 7, child: _mainColumn(true)),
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
                                  if (index == 1) _loadVocab();
                                },
                              ),
                            ),
                            // 原站两栏常驻挂载、CSS 隐藏一栏：状态与包订阅不丢
                            Visibility(
                              visible: _sub == 0,
                              maintainState: true,
                              child: _mainColumn(false),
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
