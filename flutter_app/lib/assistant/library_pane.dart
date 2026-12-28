import 'package:flutter/material.dart';

import 'controller.dart';
import 'models.dart';

class LibraryPane extends StatefulWidget {
  const LibraryPane({
    super.key,
    required this.chat,
    required this.onOpened,
    this.onClose,
  });

  final AssistantController chat;
  final VoidCallback onOpened;
  final VoidCallback? onClose;

  @override
  State<LibraryPane> createState() => _LibraryPaneState();
}

class _LibraryPaneState extends State<LibraryPane> {
  bool favorites = false;
  bool managing = false;
  bool busy = false;
  String? error;
  final selected = <String>{};
  late Future<List<LibraryItem>> items;
  late int revision;

  String get label => favorites ? '收藏' : '会话';
  AssistantController get chat => widget.chat;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didUpdateWidget(LibraryPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chat != chat) {
      load();
    } else if (revision != chat.libraryRevision) {
      refreshItems();
    }
  }

  void refreshItems() {
    revision = chat.libraryRevision;
    items = Future.sync(
      favorites ? chat.repository.favorites : chat.repository.conversations,
    );
  }

  void load() {
    refreshItems();
    error = null;
    managing = false;
    selected.clear();
  }

  Future<void> run(
    Future<void> Function() action, {
    bool opening = false,
  }) async {
    if (busy || chat.switching) {
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
      if (mounted) {
        if (opening) {
          widget.onOpened();
          widget.onClose?.call();
        } else {
          setState(load);
        }
      }
    } catch (exception) {
      if (mounted) {
        setState(() => error = AssistantFailure.describe(exception));
      }
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  Future<void> delete(Set<String> ids) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('删除 ${ids.length} 条$label？'),
        content: Text(favorites ? '只移除收藏，不删除原会话。' : '删除后无法恢复这些会话。'),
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
    if (mounted && confirm == true) {
      await run(() => chat.delete(ids, favorites: favorites));
    }
  }

  void toggle(String id) => setState(() {
    if (!selected.remove(id)) {
      selected.add(id);
    }
  });

  Widget entry(LibraryItem item) {
    final current = favorites ? chat.favoriteId : chat.conversationId;
    return ListTile(
      key: ValueKey(item.id),
      enabled: !busy,
      selected: managing ? selected.contains(item.id) : current == item.id,
      selectedTileColor: Theme.of(context).colorScheme.primary
          .withValues(alpha: 0.09),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      horizontalTitleGap: 6,
      leading: managing
          ? Checkbox(
              value: selected.contains(item.id),
              onChanged: busy ? null : (_) => toggle(item.id),
            )
          : Icon(
              favorites ? Icons.bookmark_outline : Icons.chat_bubble_outline,
              size: 20,
            ),
      title: Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      onTap: managing
          ? () => toggle(item.id)
          : () => run(() => chat.open(item), opening: true),
      trailing: managing
          ? null
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (item is ConversationSummary)
                  IconButton(
                    tooltip: item.starred ? '取消星标' : '星标',
                    icon: Icon(
                      item.starred
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                    ),
                    onPressed: busy
                        ? null
                        : () => run(
                            () => chat.repository.setStarred(
                              item.id,
                              !item.starred,
                            ),
                          ),
                  ),
                IconButton(
                  tooltip: '删除$label',
                  icon: const Icon(Icons.delete_outline, size: 20),
                  onPressed: busy ? null : () => delete({item.id}),
                ),
              ],
            ),
    );
  }

  Widget list(BuildContext context, AsyncSnapshot<List<LibraryItem>> snapshot) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const Center(child: CircularProgressIndicator());
    }
    if (snapshot.hasError) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            children: [
              Text(AssistantFailure.describe(snapshot.error!)),
              TextButton(
                onPressed: () => setState(refreshItems),
                child: const Text('重新读取'),
              ),
            ],
          ),
        ),
      );
    }
    final data = snapshot.requireData;
    if (data.isEmpty) {
      return Center(child: Text('还没有$label'));
    }
    return ListView.builder(
      padding: EdgeInsets.zero,
      itemCount: data.length,
      itemBuilder: (context, index) => entry(data[index]),
    );
  }

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).colorScheme.surfaceContainerLow,
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '学习记录',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (widget.onClose != null)
                IconButton(
                  tooltip: '关闭会话栏',
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
          SegmentedButton<bool>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: false, label: Text('会话')),
              ButtonSegment(value: true, label: Text('收藏')),
            ],
            selected: {favorites},
            onSelectionChanged: busy
                ? null
                : (values) => setState(() {
                    favorites = values.single;
                    load();
                  }),
          ),
          Row(
            children: [
              Expanded(
                child: managing
                    ? FilledButton(
                        onPressed: busy || selected.isEmpty
                            ? null
                            : () => delete(Set.of(selected)),
                        child: Text('删除已选（${selected.length}）'),
                      )
                    : FilledButton.tonalIcon(
                        onPressed: busy
                            ? null
                            : () => run(() => chat.open(null), opening: true),
                        icon: const Icon(Icons.add),
                        label: const Text('新建会话'),
                      ),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        selected.clear();
                        managing = !managing;
                      }),
                child: Text(managing ? '取消管理' : '管理'),
              ),
            ],
          ),
          if (busy) const LinearProgressIndicator(),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          Expanded(
            child: FutureBuilder(future: items, builder: list),
          ),
        ],
      ),
    ),
  );
}
