import 'package:flutter/material.dart';

import '../formula/formula.dart';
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
    this.onToast,
  });

  final AssistantController chat;
  final VoidCallback onOpened;

  /// 原站抽屉失败/批量删除成功走页面 toast（Assistant.tsx
  /// openConv/newConv/delConv/batchDel/toggleFavConv）。
  final ValueChanged<String>? onToast;
  final VoidCallback? onClose;

  @override
  State<LibraryPane> createState() => _LibraryPaneState();
}

class _LibraryPaneState extends State<LibraryPane> {
  bool favorites = false;
  bool managing = false;
  bool busy = false;
  // 原站 favs 只在打开收藏 tab 时加载（Assistant.tsx useEffect
  // drawerOpen && drawerTab==='fav'）：没进过收藏 tab 不显示计数。
  bool favVisited = false;
  bool batchConfirm = false;
  bool batchBusy = false;
  String? deletingId;
  final selected = <String>{};
  String? openFavId;
  // 原站 convs/favs 初始为空数组，加载失败静默保留旧列表
  // （reloadConvs .catch(() => {})）：抽屉无转圈/错误/重新读取，
  // 没数据时就是原站空态。
  List<LibraryItem> convs = const [];
  List<LibraryItem> favs = const [];
  late int revision;
  int _loadSeq = 0;

  AssistantController get chat => widget.chat;

  @override
  void initState() {
    super.initState();
    revision = chat.libraryRevision;
    refresh();
  }

  @override
  void didUpdateWidget(LibraryPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chat != chat) {
      favorites = false;
      managing = false;
      favVisited = false;
      batchConfirm = false;
      batchBusy = false;
      deletingId = null;
      selected.clear();
      openFavId = null;
      convs = const [];
      favs = const [];
      revision = chat.libraryRevision;
      refresh();
    } else if (revision != chat.libraryRevision) {
      revision = chat.libraryRevision;
      refresh();
    }
  }

  // 只刷新当前 tab（原站收藏 tab 时 convs 变化不刷 favs、反之亦然，
  // 切 tab 时再拉）；失败静默保留旧列表，不清管理/勾选状态。
  void refresh() {
    final seq = ++_loadSeq;
    final fav = favorites;
    final Future<List<LibraryItem>> future = Future.sync(
      fav ? chat.repository.favorites : chat.repository.conversations,
    );
    future.then((data) {
      if (!mounted || seq != _loadSeq) {
        return;
      }
      setState(() {
        if (fav) {
          favs = data;
        } else {
          convs = data;
        }
      });
    }, onError: (_) {});
  }

  // 忙态不展示自创进度条；失败静默（原站抽屉内无错误提示，
  // 提示走抽屉外 toast），返回是否成功供调用方决定状态去留。
  Future<bool> run(
    Future<void> Function() action, {
    bool opening = false,
    String? errorToast,
  }) async {
    if (busy || chat.switching) {
      return false;
    }
    setState(() => busy = true);
    try {
      await action();
      if (mounted) {
        if (opening) {
          widget.onOpened();
          widget.onClose?.call();
        } else {
          refresh();
        }
      }
      return true;
    } catch (_) {
      if (errorToast != null) widget.onToast?.call(errorToast);
      return false;
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
  }

  // 批量删除两步确认（原站 batchDel）：删除所选 → 确认删除 n 个 →
  // 删除中…；成功退出管理模式，失败保留勾选与确认态可重试。
  Future<void> batchDelete() async {
    if (selected.isEmpty || batchBusy) {
      return;
    }
    if (!batchConfirm) {
      setState(() => batchConfirm = true);
      return;
    }
    setState(() => batchBusy = true);
    final ids = Set.of(selected);
    final ok = await run(
      () => chat.delete(ids, favorites: false),
      errorToast: '批量删除失败',
    );
    if (ok) widget.onToast?.call('已删除 ${ids.length} 个会话');
    if (!mounted) {
      return;
    }
    setState(() {
      batchBusy = false;
      if (ok) {
        convs = convs.where((c) => !ids.contains(c.id)).toList();
        selected.clear();
        batchConfirm = false;
        managing = false;
      }
    });
  }

  // 单行删除两步确认（原站 delConv）：垃圾桶原地变红色「确认删除」，
  // 再点才真删；失败保留确认按钮。
  Future<void> deleteOne(String id) async {
    if (deletingId != id) {
      setState(() => deletingId = id);
      return;
    }
    final ok = await run(
      () => chat.delete({id}, favorites: false),
      errorToast: '删除失败',
    );
    if (mounted && ok) {
      setState(() {
        deletingId = null;
        convs = convs.where((c) => c.id != id).toList();
      });
    }
  }

  // 取消收藏原站 unFav 一点即删、无确认。
  Future<void> unFav(String id) async {
    final ok = await run(() => chat.delete({id}, favorites: true));
    if (mounted && ok) {
      setState(() => favs = favs.where((f) => f.id != id).toList());
    }
  }

  // 原站 toggleFavConv：乐观更新、失败回滚+toast 收藏失败，
  // 成功刷新让星标置顶顺序立刻生效（Assistant.tsx:820-833）。
  Future<void> toggleStar(ConversationSummary item) async {
    final next = !item.starred;
    setState(() {
      convs = [
        for (final c in convs)
          if (c is ConversationSummary && c.id == item.id)
            ConversationSummary(c.id, c.title, starred: next)
          else
            c,
      ];
    });
    final ok = await run(
      () => chat.repository.setStarred(item.id, next),
      errorToast: '收藏失败',
    );
    if (!ok && mounted) {
      setState(() {
        convs = [
          for (final c in convs)
            if (c is ConversationSummary && c.id == item.id)
              ConversationSummary(c.id, c.title, starred: item.starred)
            else
              c,
        ];
      });
    }
  }

  void toggle(String id) => setState(() {
    batchConfirm = false;
    if (!selected.remove(id)) {
      selected.add(id);
    }
  });

  // 以下 UI 逐项对原站 Assistant.tsx 1298-1375 行与 styles.css
  // .drawer-head/.seg/.mini-btn/.conv-item/.fav-card 数值。
  Widget entry(LibraryItem item) {
    final colors = Tokens.palette(context);
    final current = favorites ? chat.favoriteId : chat.conversationId;
    final active = managing ? selected.contains(item.id) : current == item.id;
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
                // 原站 fav-a 展开 renderRich 全文、不截断
                // （Assistant.tsx:1368）。
                AnswerBody(
                  item.message.answer,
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
                onTap: busy ? null : () => unFav(item.id),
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
        onTap: managing
            ? () => toggle(item.id)
            : busy
            ? null
            : () =>
                  run(() => chat.open(item), opening: true, errorToast: '加载失败'),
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
                    onChanged: (_) => toggle(item.id),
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
                  message: item.starred ? '取消收藏会话' : '收藏会话',
                  child: InkWell(
                    onTap: busy ? null : () => toggleStar(item),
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
                if (deletingId == item.id)
                  _miniBtn(
                    '确认删除',
                    color: Tokens.red,
                    onTap: busy ? null : () => deleteOne(item.id),
                  )
                else
                  Tooltip(
                    message: '删除会话',
                    child: InkWell(
                      onTap: busy ? null : () => deleteOne(item.id),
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
              fontWeight: FontWeight.w700,
              color: color ?? colors.blueDeep,
            ),
          ),
        ),
      ),
    );
  }

  // 加载中/失败都照原站：列表为空就是原站空态，无转圈/重新读取。
  Widget list(BuildContext context) {
    final colors = Tokens.palette(context);
    final data = favorites ? favs : convs;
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
      // .drawer-list padding 8；管理栏在列表上方时与首行间隔
      // .drawer-manage-bar margin-bottom 6。
      padding: EdgeInsets.fromLTRB(8, managing && !favorites ? 6 : 8, 8, 8),
      itemCount: data.length,
      itemBuilder: (context, index) => entry(data[index]),
    );
  }

  // .drawer-manage-bar：全选/取消全选 + 已选 n 个 + 删除所选两步确认。
  Widget manageBar(BuildContext context) {
    final colors = Tokens.palette(context);
    final allSelected = selected.length == convs.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: colors.blueSoft,
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
        ),
        child: Row(
          spacing: 10,
          children: [
            _miniBtn(
              allSelected ? '取消全选' : '全选',
              onTap: () => setState(() {
                batchConfirm = false;
                if (allSelected) {
                  selected.clear();
                } else {
                  selected
                    ..clear()
                    ..addAll(convs.map((c) => c.id));
                }
              }),
            ),
            Flexible(
              child: Text(
                '已选 ${selected.length} 个',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: colors.ink3),
              ),
            ),
            _miniBtn(
              batchBusy
                  ? '删除中…'
                  : batchConfirm
                  ? '确认删除 ${selected.length} 个'
                  : '删除所选',
              color: Tokens.red,
              onTap: selected.isEmpty || batchBusy ? null : batchDelete,
            ),
          ],
        ),
      ),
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
            onTap: on
                ? null
                : () {
                    setState(() {
                      favorites = value;
                      if (value) {
                        favVisited = true;
                      }
                    });
                    refresh();
                  },
            borderRadius: BorderRadius.circular(11),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              child: Text(
                text,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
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
                          : () {
                              // 原站 newConv 已在空白会话上只关抽屉、
                              // 不重复建空行（Assistant.tsx:782）。
                              if (chat.turns.isEmpty) {
                                widget.onOpened();
                                widget.onClose?.call();
                                return;
                              }
                              run(
                                () => chat.open(null),
                                opening: true,
                                errorToast: '新会话创建失败，请重试',
                              );
                            },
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
                            fontWeight: FontWeight.w700,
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
                      children: [
                        segBtn('会话', false),
                        // 原站 favs.length > 0 才带计数，且 favs 进过
                        // 收藏 tab 后才有值。
                        segBtn(
                          favVisited && favs.isNotEmpty
                              ? '我的收藏 · ${favs.length}'
                              : '我的收藏',
                          true,
                        ),
                      ],
                    ),
                  ),
                  // 原站 drawerTab==='conv' && convs.length > 0 才显示。
                  if (!favorites && convs.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          _miniBtn(
                            managing ? '完成' : '管理',
                            onTap: () => setState(() {
                              managing = !managing;
                              selected.clear();
                              batchConfirm = false;
                            }),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (managing && !favorites) manageBar(context),
            Expanded(child: list(context)),
          ],
        ),
      ),
    );
  }
}
