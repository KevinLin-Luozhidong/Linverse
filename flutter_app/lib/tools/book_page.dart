import 'package:flutter/material.dart';

import '../platform/platform_adapter.dart';
import '../theme/tokens.dart';
import 'entry_editor.dart';
import 'repository.dart';

class BookPage extends StatefulWidget {
  const BookPage({
    super.key,
    required this.book,
    required this.repository,
    required this.platform,
  });
  final Book book;
  final ToolsRepository repository;
  final PlatformAdapter platform;

  @override
  State<BookPage> createState() => _BookPageState();
}

class _BookPageState extends State<BookPage> {
  bool get mistakes => widget.book == Book.mistakes;
  bool archived = false, newest = true, busy = false;
  bool get canAct => !busy && ModalRoute.isCurrentOf(context) == true;
  String? filter;
  late Future<List<Entry>> entries = load();

  Future<List<Entry>> load() async => mistakes
      ? await widget.repository.mistakes()
      : await widget.repository.notes();

  void reload() {
    final request = load();
    setState(() {
      entries = request;
    });
  }

  Future<void> edit([Entry? entry]) async {
    if (!canAct) return;
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => EntryEditor(
          book: widget.book,
          repository: widget.repository,
          platform: widget.platform,
          entry: entry,
        ),
      ),
    );
    if (mounted && saved == true) {
      filter = null;
      if (entry == null) archived = false;
      reload();
    }
  }

  Future<void> change(Future<void> Function() action) async {
    if (!canAct) return;
    setState(() => busy = true);
    try {
      await action();
      if (mounted) reload();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is ToolsUnavailable ? '学习工具服务尚未接入' : '操作失败，请重试',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> remove(Entry entry) async {
    if (!canAct) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('删除这条${widget.book.item}？'),
        content: const Text('删除后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('确认删除'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      await change(() => widget.repository.delete(widget.book, entry.id!));
    }
  }

  @override
  Widget build(BuildContext context) =>
      PopScope(canPop: !busy, child: scaffold());

  Widget scaffold() => Scaffold(
    appBar: AppBar(
      title: Text(widget.book.title),
      actions: [
        TextButton.icon(
          onPressed: busy ? null : () => edit(),
          icon: const Icon(Icons.add),
          label: Text('新建${widget.book.item}'),
        ),
      ],
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: Tokens.desktopMax),
          child: FutureBuilder<List<Entry>>(
            future: entries,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: CircularProgressIndicator());
              }
              if (snapshot.hasError) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      snapshot.error is ToolsUnavailable
                          ? '学习工具服务尚未接入'
                          : '加载失败，请稍后重试',
                    ),
                    TextButton(onPressed: reload, child: const Text('重试')),
                  ],
                );
              }
              return collection(snapshot.requireData);
            },
          ),
        ),
      ),
    ),
  );

  Widget collection(List<Entry> all) {
    final options = <String>{
      for (final entry in all)
        ...switch (entry) {
          Mistake() => [entry.subject],
          Note() => entry.tags,
        },
    };
    final selected = options.contains(filter) ? filter : null;
    final visible =
        all
            .where(
              (entry) => switch (entry) {
                Mistake() => selected == null || entry.subject == selected,
                Note() =>
                  entry.archived == archived &&
                      (selected == null || entry.tags.contains(selected)),
              },
            )
            .toList()
          ..sort((left, right) {
            if (left is Note && right is Note && left.pinned != right.pinned) {
              return left.pinned ? -1 : 1;
            }
            final order = (left.updatedAt?.microsecondsSinceEpoch ?? 0)
                .compareTo(right.updatedAt?.microsecondsSinceEpoch ?? 0);
            return newest ? -order : order;
          });
    return LayoutBuilder(
      builder: (context, bounds) {
        final columns = bounds.maxWidth >= Tokens.tablet ? 2 : 1;
        return ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: visible.isEmpty
              ? 2
              : 1 + (visible.length / columns).ceil(),
          itemBuilder: (context, index) {
            if (index == 0) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (busy) const LinearProgressIndicator(),
                    if (!mistakes)
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: false, label: Text('未归档')),
                          ButtonSegment(value: true, label: Text('已归档')),
                        ],
                        selected: {archived},
                        onSelectionChanged: (values) =>
                            setState(() => archived = values.single),
                      ),
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ChoiceChip(
                          label: Text(mistakes ? '全部科目' : '全部标签'),
                          selected: selected == null,
                          onSelected: (_) => setState(() => filter = null),
                        ),
                        for (final option in options)
                          ChoiceChip(
                            label: Text(option),
                            selected: selected == option,
                            onSelected: (value) =>
                                setState(() => filter = value ? option : null),
                          ),
                        if (mistakes)
                          TextButton.icon(
                            icon: const Icon(Icons.swap_vert),
                            label: Text(newest ? '最新优先' : '最早优先'),
                            onPressed: () => setState(() => newest = !newest),
                          ),
                      ],
                    ),
                  ],
                ),
              );
            }
            if (visible.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 64),
                child: Text(
                  selected != null
                      ? '没有符合条件的${widget.book.item}'
                      : archived
                      ? '暂无归档笔记'
                      : '暂无${widget.book.item}',
                  textAlign: TextAlign.center,
                ),
              );
            }
            final offset = (index - 1) * columns;
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var column = 0; column < columns; column++)
                  Expanded(
                    child: offset + column < visible.length
                        ? card(visible[offset + column])
                        : const SizedBox.shrink(),
                  ),
              ],
            );
          },
        );
      },
    );
  }

  Widget card(Entry entry) {
    final theme = Theme.of(context);
    Widget toggle(String label, Entry updated) => TextButton(
      onPressed: busy
          ? null
          : () => change(() => widget.repository.save(updated)),
      child: Text(label),
    );
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (entry is Mistake) ...[
              Text(
                '${entry.subject} · ${entry.mastered ? '已掌握' : '待掌握'}',
                style: TextStyle(color: theme.colorScheme.primary),
              ),
              Text(entry.question, style: theme.textTheme.titleMedium),
              if (entry.image case final image?)
                Image.memory(image.preview ?? image.bytes, height: 84),
              Text('答案：${entry.answer}'),
              Text('原因：${entry.reason}'),
            ],
            if (entry is Note) ...[
              Text(entry.title, style: theme.textTheme.titleMedium),
              Text(entry.body),
              Text(
                entry.tags.map((tag) => '#$tag').join('  '),
                style: TextStyle(color: theme.colorScheme.primary),
              ),
            ],
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (entry is Mistake)
                  toggle(
                    entry.mastered ? '取消掌握' : '标记掌握',
                    entry.toggleMastery(),
                  ),
                if (entry is Note) ...[
                  toggle(
                    entry.pinned ? '取消置顶' : '置顶',
                    entry.flags(pinned: !entry.pinned),
                  ),
                  toggle(
                    entry.archived ? '取消归档' : '归档',
                    entry.flags(archived: !entry.archived),
                  ),
                ],
                IconButton(
                  tooltip: '编辑',
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: busy ? null : () => edit(entry),
                ),
                IconButton(
                  tooltip: '删除',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: busy ? null : () => remove(entry),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
