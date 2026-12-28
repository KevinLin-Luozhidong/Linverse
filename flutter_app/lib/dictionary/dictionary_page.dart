import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'pack_row.dart';
import 'repository.dart';

class DictionaryPage extends StatefulWidget {
  const DictionaryPage({super.key, required this.repository});
  final DictionaryRepository repository;

  @override
  State<DictionaryPage> createState() => _DictionaryPageState();
}

class _DictionaryPageState extends State<DictionaryPage> {
  final _query = TextEditingController();
  DictionarySource _source = DictionarySource.online;
  DictionaryEntry? _result;
  String? _lookupMessage;
  bool _searching = false;
  bool _fallback = false;
  List<VocabularyWord>? _words;
  String? _bookError;
  bool _saving = false;
  bool _reviewing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => _bookError = null);
    try {
      final words = await widget.repository.vocabulary();
      if (mounted) setState(() => _words = List.of(words));
    } catch (error) {
      if (mounted) {
        setState(
          () => _bookError = error is DictionaryUnavailable
              ? '词典服务尚未接入'
              : '生词本加载失败',
        );
      }
    }
  }

  void _clearResult() {
    _result = null;
    _lookupMessage = null;
    _fallback = false;
  }

  Future<void> _lookup() async {
    if (_searching) return;
    final query = _query.text.trim();
    setState(() {
      _clearResult();
      _searching = query.isNotEmpty;
      if (!_searching) _lookupMessage = '请输入单词';
    });
    if (!_searching) return;
    FocusScope.of(context).unfocus();
    final repository = widget.repository;
    try {
      DictionaryEntry? entry;
      try {
        entry = await repository.lookup(query, _source);
      } catch (error) {
        if (!mounted ||
            _source == DictionarySource.offline ||
            error is DictionaryUnavailable) {
          rethrow;
        }
        setState(() => _fallback = true);
        entry = await repository.lookup(query, DictionarySource.offline);
      }
      if (!mounted) return;
      _result = entry;
      if (entry == null) _lookupMessage = '未查到该单词';
    } catch (error) {
      _lookupMessage = error is DictionaryUnavailable
          ? '查词失败：词典服务尚未接入'
          : '查词失败，请重试';
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _save(VocabularyWord word) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.repository.save(word);
      if (!mounted) return;
      _words!.removeWhere((item) => item.entry.word == word.entry.word);
      _words!.add(word);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('保存失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _card(DictionaryEntry entry, Widget actions) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(entry.word, style: theme.textTheme.headlineSmall),
            Text(
              entry.phonetic,
              style: TextStyle(color: theme.colorScheme.primary),
            ),
            const SizedBox(height: 12),
            Text(entry.definition),
            const SizedBox(height: 8),
            Text('例句：${entry.example}', style: theme.textTheme.bodySmall),
            const SizedBox(height: 16),
            actions,
          ],
        ),
      ),
    );
  }

  final _packKey = GlobalKey();

  List<Widget> _searchPanel() {
    final result = _result;
    final added =
        _words?.any((item) => item.entry.word == result?.word) ?? false;
    return [
      SegmentedButton<DictionarySource>(
        segments: const [
          ButtonSegment(value: DictionarySource.online, label: Text('在线')),
          ButtonSegment(value: DictionarySource.offline, label: Text('离线')),
        ],
        selected: {_source},
        onSelectionChanged: _searching
            ? null
            : (selection) => setState(() {
                _source = selection.single;
                _clearResult();
              }),
      ),
      const SizedBox(height: 16),
      Row(
        children: [
          Expanded(
            child: TextField(
              controller: _query,
              enabled: !_searching,
              decoration: const InputDecoration(hintText: '请输入单词'),
              textInputAction: TextInputAction.search,
              onChanged: (_) => setState(_clearResult),
              onSubmitted: (_) => _lookup(),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _searching ? null : _lookup,
            child: const Text('查词'),
          ),
        ],
      ),
      const SizedBox(height: 12),
      if (_searching) const Text('查词中…'),
      if (_fallback) const Text('在线查词失败，已回落到离线词典'),
      if (_lookupMessage case final message?)
        Text(
          message,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      if (result != null)
        _card(
          result,
          FilledButton.tonalIcon(
            onPressed: added || _saving || _words == null
                ? null
                : () => _save(VocabularyWord(result, DateTime.now())),
            icon: Icon(added ? Icons.check : Icons.add),
            label: Text(added ? '已加入生词本' : '加入生词'),
          ),
        ),
      const SizedBox(height: 12),
      PackRow(key: _packKey, repository: widget.repository),
    ];
  }

  List<Widget> _bookPanel() {
    final words = _words;
    final now = DateTime.now();
    final due = words?.where((word) => !word.due.isAfter(now)).toList()
      ?..sort((left, right) => left.due.compareTo(right.due));
    return [
      Row(
        children: [
          Expanded(
            child: Text('生词本', style: Theme.of(context).textTheme.titleLarge),
          ),
          if (words != null)
            TextButton(
              onPressed: _saving
                  ? null
                  : () => setState(() => _reviewing = !_reviewing),
              child: Text(_reviewing ? '返回列表' : '记忆曲线复习'),
            ),
        ],
      ),
      if (_bookError case final error?) ...[
        Text(error),
        TextButton(onPressed: _load, child: const Text('重试')),
      ] else if (words == null || due == null)
        const LinearProgressIndicator()
      else if (_reviewing) ...[
        if (due.isEmpty)
          const Text('太棒了，没有需要复习的单词')
        else ...[
          Text('待复习 ${due.length} 个'),
          _card(
            due.first.entry,
            Wrap(
              spacing: 8,
              children: [
                for (final known in [false, true])
                  FilledButton.tonal(
                    onPressed: _saving
                        ? null
                        : () => _save(due.first.rate(known, DateTime.now())),
                    child: Text(known ? '认识' : '不认识'),
                  ),
              ],
            ),
          ),
        ],
      ] else if (words.isEmpty)
        const Text('暂无生词')
      else
        for (final word in words)
          ListTile(
            title: Text(word.entry.word),
            subtitle: Text(word.entry.definition),
            trailing: Text(word.due.isAfter(now) ? '第 ${word.level} 级' : '待复习'),
          ),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('词典')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: Tokens.desktopMax),
          child: LayoutBuilder(
            builder: (context, bounds) {
              Widget panel(List<Widget> children) => SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              );
              if (bounds.maxWidth < Tokens.desktop) {
                return panel([
                  ..._searchPanel(),
                  const Divider(height: 32),
                  ..._bookPanel(),
                ]);
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: panel(_searchPanel())),
                  const VerticalDivider(),
                  Expanded(child: panel(_bookPanel())),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}
