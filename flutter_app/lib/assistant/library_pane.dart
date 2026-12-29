import 'package:flutter/material.dart';

import 'controller.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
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
  int favCount = 0;
  String? openFavId;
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
    chat.repository.favorites().then((favs) {
      if (mounted) setState(() => favCount = favs.length);
    }, onError: (_) {});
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

  // 以下 UI 逐项对原站 Assistant.tsx 1298-1375 行与 styles.css
  // .drawer-head/.seg/.mini-btn/.conv-item/.fav-card 数值。
  Widget entry(LibraryItem item) {
    final colors = Tokens.palette(context);
    final current = favorites ? chat.favoriteId : chat.conversationId;
    final active = managing
        ? selected.contains(item.id)
        : current == item.id;
    if (favorites && item is AssistantFavorite) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: GlassSurface(
          tier: GlassTier.g2Pseudo,
          border: Border.all(color: colors.line),
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                onTap: () => setState(
                  () => openFavId = openFavId == item.id ? null : item.id,
                ),
                child: Text(
                  item.title,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    height: 1.6,
                    color: colors.ink,
                  ),
                ),
              ),
              if (openFavId == item.id) ...[
                const SizedBox(height: 6),
                Text(
                  item.message.answer,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  height: 1.65,
                    color: colors.ink2,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              _miniBtn(
                '取消收藏',
                color: Tokens.red,
                onTap: busy ? null : () => delete({item.id}),
              ),
            ],
          ),
        ),
      );
    }
    return Material(
      color: active ? colors.blueSoft : Colors.transparent,
      borderRadius: BorderRadius.circular(Tokens.radiusSm),
      child: InkWell(
        onTap: busy
            ? null
            : managing
            ? () => toggle(item.id)
            : () => run(() => chat.open(item), opening: true),
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            spacing: 8,
            children: [
              if (managing)
                SizedBox(
                  width: 18,
                  height: 18,
                  child: Checkbox(
                    value: selected.contains(item.id),
                    activeColor: colors.blue,
                    onChanged: busy ? null : (_) => toggle(item.id),
                  ),
                ),
              Expanded(
                child: Text(
                  item.title.isEmpty ? '新会话' : item.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: colors.ink),
                ),
              ),
              if (item is ConversationSummary)
                Tooltip(
                  message: item.starred ? '取消星标' : '星标',
                  child: InkWell(
                  onTap: busy
                      ? null
                      : () => run(
                          () => chat.repository.setStarred(
                            item.id,
                            !item.starred,
                          ),
                        ),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Text(
                      item.starred ? '★' : '☆',
                      style: TextStyle(
                        fontSize: 18,
                        height: 1,
                        color: item.starred ? colors.blue : colors.ink3,
                      ),
                    ),
                  ),
                  ),
                ),
              if (!managing)
                Tooltip(
                  message: '删除会话',
                  child: InkWell(
                  onTap: busy ? null : () => delete({item.id}),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.delete_outline,
                      size: 18,
                      color: colors.ink3,
                    ),
                  ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _miniBtn(String text, {Color? color, VoidCallback? onTap}) {
    final colors = Tokens.palette(context);
    return Material(
      color: colors.card,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.edge),
          ),
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: color ?? colors.blueDeep,
            ),
          ),
        ),
      ),
    );
  }

  Widget list(BuildContext context, AsyncSnapshot<List<LibraryItem>> snapshot) {
    final colors = Tokens.palette(context);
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
      return Center(
        child: Text(
          favorites ? '还没有收藏，在 AI 回答卡片上点收藏试试' : '还没有会话，开始第一次提问吧',
          style: TextStyle(fontSize: 14, color: colors.ink2),
          textAlign: TextAlign.center,
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(8),
      itemCount: data.length,
      itemBuilder: (context, index) => entry(data[index]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    Widget segBtn(String text, bool value) {
      final on = favorites == value;
      return Expanded(
        child: Material(
          color: on ? colors.segOn : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
          elevation: on ? 1 : 0,
          shadowColor: const Color.fromRGBO(0, 0, 0, .08),
          child: InkWell(
            onTap: busy || on
                ? null
                : () => setState(() {
                    favorites = value;
                    load();
                  }),
            borderRadius: BorderRadius.circular(11),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: on ? colors.blueDeep : colors.ink2,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return GlassSurface(
      tier: GlassTier.g3,
      borderRadius: BorderRadius.zero,
      border: Border(right: BorderSide(color: colors.g3Edge)),
      child: Material(
        color: Colors.transparent,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: colors.line)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Material(
                    color: colors.blueSoft,
                    borderRadius: BorderRadius.circular(Tokens.radiusSm),
                    child: InkWell(
                      onTap: busy
                          ? null
                          : () => run(() => chat.open(null), opening: true),
                      borderRadius: BorderRadius.circular(Tokens.radiusSm),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 11,
                        ),
                        child: Text(
                          '＋ 新会话',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: colors.blueDeep,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: colors.blueSoft,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Row(
                      spacing: 2,
                      children: [segBtn('会话', false), segBtn(favCount > 0 ? '我的收藏 · $favCount' : '我的收藏', true)],
                    ),
                  ),
                  if (!favorites)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          _miniBtn(
                            managing ? '完成' : '管理',
                            onTap: busy
                                ? null
                                : () => setState(() {
                                    selected.clear();
                                    managing = !managing;
                                  }),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (managing && !favorites)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: colors.blueSoft,
                    borderRadius: BorderRadius.circular(Tokens.radiusSm),
                  ),
                  child: Row(
                    spacing: 10,
                    children: [
                      _miniBtn(
                        '删除所选（${selected.length}）',
                        color: Tokens.red,
                        onTap: busy || selected.isEmpty
                            ? null
                            : () => delete(Set.of(selected)),
                      ),
                      Text(
                        '已选 ${selected.length} 个',
                        style: TextStyle(fontSize: 13, color: colors.ink3),
                      ),
                    ],
                  ),
                ),
              ),
            if (busy) const LinearProgressIndicator(),
            if (error != null)
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(error!, style: const TextStyle(color: Tokens.red)),
              ),
            Expanded(child: FutureBuilder(future: items, builder: list)),
          ],
        ),
      ),
    );
  }
}
