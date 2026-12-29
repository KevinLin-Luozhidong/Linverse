import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../platform/platform_adapter.dart';
import '../theme/tokens.dart';
import 'entry_editor.dart';
import 'repository.dart';
import 'tools_home.dart';

/// 工具工作区（Tools.tsx 工作区 + Mistakes.tsx / Notes.tsx）。
/// 原站四工具常驻挂载、FLIP 飞入 mini-chip；现有路由是整页 push，
/// 这里复刻 mini-chip 切换栏 + panelIn 滑入，FLIP 飞行登记 P1。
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

enum _Sort { subject, time, timeAsc, unmastered }

const _sorts = [
  (_Sort.subject, '按科目'),
  (_Sort.time, '最新录入'),
  (_Sort.timeAsc, '最早录入'),
  (_Sort.unmastered, '未掌握优先'),
];

class _BookPageState extends State<BookPage> {
  bool get isMistakes => widget.book == Book.mistakes;

  List<Entry> entries = [];
  bool loading = true;
  int panelTick = 0;
  String? toast;
  Timer? toastTimer;

  // 错题本状态
  _Sort sort = _Sort.subject;
  bool sortOpen = false;
  Offset? sortMenuPos;
  final sortButtonKey = GlobalKey();
  String delId = '';
  String? masteredBusy;

  // 笔记本状态
  final search = TextEditingController();
  String q = '';
  Timer? searchTimer;
  String tag = '';
  bool showArchived = false;
  bool grid = true;

  // 批量选择（两本共用一套状态字段，行为按各自原站代码）
  bool selectMode = false;
  Set<String> selected = {};
  bool batchConfirm = false;
  bool batchBusy = false;
  bool batchArchiving = false;

  @override
  void initState() {
    super.initState();
    reload(initial: true);
  }

  @override
  void didUpdateWidget(BookPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.book != widget.book) {
      entries = [];
      selectMode = false;
      selected = {};
      batchConfirm = false;
      delId = '';
      sortOpen = false;
      tag = '';
      showArchived = false;
      reload(initial: true);
    }
  }

  @override
  void dispose() {
    toastTimer?.cancel();
    searchTimer?.cancel();
    search.dispose();
    super.dispose();
  }

  void showToast(String message) {
    toastTimer?.cancel();
    setState(() => toast = message);
    toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => toast = null);
    });
  }

  Future<void> reload({bool initial = false}) async {
    // 原站：错题 reload 每次 setLoading(true)；笔记只有首次 loading
    if (isMistakes || initial) setState(() => loading = true);
    try {
      final data = isMistakes
          ? await widget.repository.mistakes()
          : await widget.repository.notes();
      if (mounted) setState(() => entries = data);
    } catch (_) {
      // 原站失败：Toast「加载失败」，列表保持原样（空则走空态）
      if (mounted) showToast('加载失败');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void openEditor([Entry? entry]) {
    showEntryEditor(
      context,
      book: widget.book,
      entry: entry,
      repository: widget.repository,
      platform: widget.platform,
      onChanged: (message) {
        reload();
        showToast(message);
      },
    );
  }

  // ---- 错题操作 ----

  Future<void> toggleMastered(Mistake m) async {
    if (masteredBusy != null) return;
    final next = !m.mastered;
    setState(() {
      masteredBusy = m.id;
      entries = [
        for (final e in entries)
          if (e is Mistake && e.id == m.id) e.toggleMastery() else e,
      ];
    });
    try {
      await widget.repository.save(m.toggleMastery());
    } catch (_) {
      if (mounted) {
        setState(() {
          entries = [
            for (final e in entries)
              if (e is Mistake && e.id == m.id) e.toggleMastery() else e,
          ];
        });
        showToast('更新失败');
      }
    } finally {
      if (mounted) setState(() => masteredBusy = null);
    }
    // next 仅用于乐观更新语义，toggleMastery 已翻转
    assert(next != m.mastered);
  }

  Future<void> removeMistake(String id) async {
    if (delId != id) {
      setState(() => delId = id);
      return;
    }
    try {
      await widget.repository.delete(Book.mistakes, id);
      if (!mounted) return;
      setState(() => delId = '');
      reload();
      showToast('已删除');
    } catch (_) {
      if (mounted) showToast('删除失败');
    }
  }

  // ---- 批量操作 ----

  void toggleSelect(String id) {
    setState(() {
      if (isMistakes) batchConfirm = false;
      selected = {...selected};
      if (!selected.remove(id)) selected.add(id);
    });
  }

  Future<void> batchRemove() async {
    if (selected.isEmpty || batchBusy) return;
    if (!batchConfirm) {
      setState(() => batchConfirm = true);
      showToast('再点一次确认删除 ${selected.length} 条');
      return;
    }
    setState(() {
      batchConfirm = false;
      batchBusy = true;
    });
    final ids = [...selected];
    final failed = <String>[];
    for (final id in ids) {
      try {
        await widget.repository.delete(widget.book, id);
      } catch (_) {
        failed.add(id);
      }
    }
    if (!mounted) return;
    final okCount = ids.length - failed.length;
    setState(() {
      selected = failed.toSet();
      batchBusy = false;
      if (failed.isEmpty) selectMode = false;
    });
    reload();
    showToast(
      failed.isEmpty
          ? '已删除 $okCount 条'
          : '删除 $okCount 条，${failed.length} 条失败可重试',
    );
  }

  Future<void> batchArchive(List<Note> shown) async {
    if (selected.isEmpty || batchArchiving) return;
    setState(() => batchArchiving = true);
    try {
      for (final id in selected) {
        final n = shown.where((x) => x.id == id).firstOrNull;
        if (n != null) await widget.repository.save(n.flags(archived: true));
      }
      if (!mounted) return;
      showToast('已归档 ${selected.length} 条');
      setState(() {
        selected = {};
        selectMode = false;
      });
      reload();
    } catch (_) {
      if (mounted) showToast('操作失败');
    } finally {
      if (mounted) setState(() => batchArchiving = false);
    }
  }

  // ---- 排序/筛选（原站逻辑） ----

  List<T> stableSorted<T>(List<T> list, int Function(T, T) compare) {
    final indexed = list.indexed.toList()
      ..sort((a, b) {
        final c = compare(a.$2, b.$2);
        return c != 0 ? c : a.$1.compareTo(b.$1);
      });
    return [for (final e in indexed) e.$2];
  }

  List<Mistake> get sortedMistakes {
    final list = entries.whereType<Mistake>().toList();
    int timeOf(Mistake m) => m.updatedAt?.millisecondsSinceEpoch ?? 0;
    int idOf(Mistake m) => int.tryParse(m.id ?? '') ?? 0;
    return stableSorted(
      list,
      (a, b) => switch (sort) {
        _Sort.time =>
          timeOf(b).compareTo(timeOf(a)) != 0
              ? timeOf(b).compareTo(timeOf(a))
              : idOf(b).compareTo(idOf(a)),
        _Sort.timeAsc =>
          timeOf(a).compareTo(timeOf(b)) != 0
              ? timeOf(a).compareTo(timeOf(b))
              : idOf(a).compareTo(idOf(b)),
        _Sort.unmastered => (a.mastered ? 1 : 0).compareTo(b.mastered ? 1 : 0),
        _Sort.subject => a.subject.compareTo(b.subject),
      },
    );
  }

  List<Note> get filteredNotes {
    final query = q.trim().toLowerCase();
    return entries.whereType<Note>().where((n) {
      if (n.archived != showArchived) return false;
      if (tag.isNotEmpty && !n.tags.contains(tag)) return false;
      if (query.isEmpty) return true;
      return n.title.toLowerCase().contains(query) ||
          n.body.toLowerCase().contains(query) ||
          n.tags.any((t) => t.toLowerCase().contains(query));
    }).toList();
  }

  // ---- 小部件 ----

  Widget workHead(String title, String desc) {
    final colors = Tokens.palette(context);
    return Padding(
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
            title,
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
              desc,
              style: TextStyle(fontSize: 14, color: colors.ink2),
            ),
          ),
        ],
      ),
    );
  }

  Widget miniButton(
    String label,
    VoidCallback? onTap, {
    Color? color,
    Color? borderColor,
  }) {
    final colors = Tokens.palette(context);
    return Pressable(
      scale: .94,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: colors.card,
          border: Border.all(color: borderColor ?? colors.edge),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: color ?? colors.blueDeep,
            height: 1.2,
          ),
        ),
      ),
    );
  }

  Widget selectCheck(bool on, {double top = 10, double right = 10}) {
    final colors = Tokens.palette(context);
    return Positioned(
      top: top,
      right: right,
      child: Container(
        width: 24,
        height: 24,
        decoration: BoxDecoration(
          color: on ? colors.blue : Colors.transparent,
          shape: BoxShape.circle,
          border: Border.all(color: colors.blue, width: 2),
        ),
        child: Center(
          child: Text(
            on ? '✓' : '',
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              height: 1,
            ),
          ),
        ),
      ),
    );
  }

  BoxDecoration cardDecoration({required bool selected, Color? bg}) {
    final colors = Tokens.palette(context);
    return BoxDecoration(
      color: bg ?? colors.card,
      border: Border.all(color: selected ? colors.blue : colors.edge),
      borderRadius: BorderRadius.circular(16),
      boxShadow: [
        Tokens.glassShadow(colors),
        if (selected)
          const BoxShadow(
            color: Color.fromRGBO(59, 130, 246, .25),
            spreadRadius: 2,
          ),
      ],
    );
  }

  // ---- 错题本 ----

  Widget mistakeCard(Mistake m) {
    final colors = Tokens.palette(context);
    final isSelected = selected.contains(m.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: MsgIn(
        child: Pressable(
          scale: .99,
          onTap: () => selectMode ? toggleSelect(m.id!) : openEditor(m),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                Tokens.glassShadow(colors),
                if (isSelected)
                  const BoxShadow(
                    color: Color.fromRGBO(59, 130, 246, .25),
                    spreadRadius: 2,
                  ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: BackdropFilter(
                filter: ui.ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colors.card,
                    border: Border.all(
                      color: isSelected ? colors.blue : colors.edge,
                    ),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Stack(
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (m.image != null || m.imageUrl != null) ...[
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(10),
                                  child: m.image != null
                                      ? Image.memory(
                                          m.image!.preview ?? m.image!.bytes,
                                          width: 64,
                                          height: 64,
                                          fit: BoxFit.cover,
                                        )
                                      : Image.network(
                                          m.imageUrl!,
                                          width: 64,
                                          height: 64,
                                          fit: BoxFit.cover,
                                          errorBuilder: (_, _, _) =>
                                              const SizedBox(
                                                width: 64,
                                                height: 64,
                                              ),
                                        ),
                                ),
                                const SizedBox(width: 10),
                              ],
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.fromLTRB(
                                            10,
                                            3,
                                            10,
                                            3,
                                          ),
                                          margin: const EdgeInsets.only(
                                            bottom: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color: colors.blueSoft,
                                            borderRadius: BorderRadius.circular(
                                              10,
                                            ),
                                          ),
                                          child: Text(
                                            m.subject,
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: colors.blueDeep,
                                              height: 1.2,
                                            ),
                                          ),
                                        ),
                                        if (m.mastered)
                                          const Padding(
                                            padding: EdgeInsets.only(
                                              left: 8,
                                              bottom: 8,
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                LineIcon(
                                                  LineIconName.check,
                                                  size: 14,
                                                  color: Tokens.green,
                                                  strokeWidth: 2.5,
                                                ),
                                                SizedBox(width: 4),
                                                Text(
                                                  '已掌握',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w700,
                                                    color: Tokens.green,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                      ],
                                    ),
                                    if (m.question.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          top: 6,
                                          bottom: 6,
                                        ),
                                        child: Text(
                                          m.question,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 16,
                                            height: 1.65,
                                            color: colors.ink,
                                          ),
                                        ),
                                      ),
                                    if (m.answer.isNotEmpty)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 6),
                                        child: Text.rich(
                                          TextSpan(
                                            children: [
                                              TextSpan(
                                                text: '答案：',
                                                style: TextStyle(
                                                  color: colors.ink3,
                                                ),
                                              ),
                                              TextSpan(text: m.answer),
                                            ],
                                          ),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 14,
                                            height: 1.65,
                                            color: colors.ink2,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          if (!selectMode)
                            Padding(
                              padding: const EdgeInsets.only(top: 10),
                              child: Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  miniButton(
                                    masteredBusy == m.id
                                        ? '提交中…'
                                        : m.mastered
                                        ? '标为未掌握'
                                        : '标为已掌握',
                                    masteredBusy == m.id
                                        ? null
                                        : () => toggleMastered(m),
                                  ),
                                  miniButton('编辑', () => openEditor(m)),
                                  if (delId == m.id)
                                    miniButton(
                                      '确认删除',
                                      () => removeMistake(m.id!),
                                      color: Tokens.red,
                                    )
                                  else
                                    miniButton(
                                      '删除',
                                      () => removeMistake(m.id!),
                                      color: colors.ink3,
                                    ),
                                ],
                              ),
                            ),
                        ],
                      ),
                      if (selectMode) selectCheck(isSelected),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget mistakesBody() {
    final colors = Tokens.palette(context);
    final sorted = sortedMistakes;
    final groups = <(String, List<Mistake>)>[];
    if (sort == _Sort.subject) {
      for (final m in sorted) {
        final i = groups.indexWhere((g) => g.$1 == m.subject);
        if (i >= 0) {
          groups[i].$2.add(m);
        } else {
          groups.add((m.subject, [m]));
        }
      }
    } else {
      groups.add(('', sorted));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        workHead('错题本', '每次弄清一个错误，就离真正掌握更近一步'),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(
            children: [
              Pressable(
                key: sortButtonKey,
                scale: .96,
                semanticLabel: '排序方式',
                onTap: () {
                  final box =
                      sortButtonKey.currentContext?.findRenderObject()
                          as RenderBox?;
                  final pageBox = context.findRenderObject() as RenderBox?;
                  if (box != null && pageBox != null) {
                    final pos = box.localToGlobal(
                      Offset(0, box.size.height + 8),
                      ancestor: pageBox,
                    );
                    setState(() {
                      sortOpen = !sortOpen;
                      sortMenuPos = pos;
                    });
                  } else {
                    setState(() => sortOpen = !sortOpen);
                  }
                },
                child: Container(
                  padding: const EdgeInsets.fromLTRB(18, 11, 16, 11),
                  decoration: BoxDecoration(
                    color: colors.blueSoft,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _sorts.firstWhere((s) => s.$1 == sort).$2,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: colors.blueDeep,
                          height: 1.4,
                        ),
                      ),
                      const SizedBox(width: 4),
                      LineIcon(
                        LineIconName.chev,
                        size: 14,
                        color: colors.blueDeep,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              MiniChip(
                label: selectMode ? '取消选择' : '批量选择',
                active: selectMode,
                onTap: () => setState(() {
                  selectMode = !selectMode;
                  selected = {};
                  batchConfirm = false;
                }),
              ),
            ],
          ),
        ),
        if (loading)
          const Padding(
            padding: EdgeInsets.only(top: 24),
            child: Center(child: ToolsSpin()),
          )
        else if (sorted.isEmpty)
          const ToolsEmpty(text: '还没有错题，点右下角开始收录')
        else
          for (final (title, items) in groups) ...[
            if (title.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(2, 16, 2, 8),
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: colors.ink2,
                  ),
                ),
              ),
            for (final m in items) mistakeCard(m),
          ],
      ],
    );
  }

  // ---- 笔记本 ----

  Widget noteCard(Note n) {
    final colors = Tokens.palette(context);
    final isSelected = selected.contains(n.id);
    final bg = (n.color == null || n.color!.isEmpty)
        ? null
        : parseHexColor(n.color!);
    return MsgIn(
      child: Pressable(
        scale: .97,
        onTap: () => selectMode ? toggleSelect(n.id!) : openEditor(n),
        child: Container(
          constraints: BoxConstraints(minHeight: grid ? 110 : 0),
          padding: const EdgeInsets.all(13),
          decoration: cardDecoration(selected: isSelected, bg: bg),
          child: Stack(
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      children: [
                        if (n.pinned) ...[
                          const LineIcon(
                            LineIconName.pin,
                            size: 14,
                            color: Tokens.orange,
                            strokeWidth: 2.5,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Text(
                            n.title.isEmpty ? '无标题' : n.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: colors.ink,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    n.body,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.55,
                      color: colors.ink2,
                    ),
                  ),
                  if (n.tags.isNotEmpty)
                    Wrap(
                      children: [
                        for (final t in n.tags)
                          Container(
                            margin: const EdgeInsets.fromLTRB(0, 6, 6, 0),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: colors.blueSoft,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              t,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: colors.blueDeep,
                                height: 1.2,
                              ),
                            ),
                          ),
                      ],
                    ),
                ],
              ),
              if (selectMode) selectCheck(isSelected, top: 8, right: 8),
            ],
          ),
        ),
      ),
    );
  }

  Widget notesBody() {
    final colors = Tokens.palette(context);
    final filtered = filteredNotes;
    final allTags = <String>{for (final n in filtered) ...n.tags}.toList();
    final shown = stableSorted(
      filtered,
      (a, b) => (b.pinned ? 1 : 0).compareTo(a.pinned ? 1 : 0),
    );
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: 1.5),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        workHead('笔记本', '把课堂重点留下来，复习时一目了然'),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(
            children: [
              Expanded(
                child: Stack(
                  alignment: Alignment.centerLeft,
                  children: [
                    TextField(
                      controller: search,
                      style: TextStyle(fontSize: 16, color: colors.ink),
                      decoration: InputDecoration(
                        hintText: '搜索笔记',
                        hintStyle: TextStyle(fontSize: 16, color: colors.ink3),
                        filled: true,
                        fillColor: colors.input,
                        isDense: true,
                        contentPadding: const EdgeInsets.fromLTRB(
                          36,
                          11,
                          13,
                          11,
                        ),
                        border: border(colors.line),
                        enabledBorder: border(colors.line),
                        focusedBorder: border(colors.blue),
                      ),
                      onChanged: (v) {
                        searchTimer?.cancel();
                        searchTimer = Timer(
                          const Duration(milliseconds: 400),
                          () {
                            if (mounted) setState(() => q = v);
                          },
                        );
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 11),
                      child: LineIcon(
                        LineIconName.search,
                        size: 18,
                        color: colors.ink3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              ToolsIconButton(
                icon: grid ? LineIconName.card : LineIconName.grid,
                label: '切换视图',
                onTap: () => setState(() => grid = !grid),
              ),
              const SizedBox(width: 8),
              MiniChip(
                label: '归档',
                icon: LineIconName.archive,
                iconSize: 15,
                active: showArchived,
                onTap: () => setState(() => showArchived = !showArchived),
              ),
              const SizedBox(width: 8),
              MiniChip(
                label: selectMode ? '取消选择' : '批量选择',
                active: selectMode,
                onTap: () => setState(() {
                  selectMode = !selectMode;
                  selected = {};
                  batchConfirm = false;
                }),
              ),
            ],
          ),
        ),
        if (allTags.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                MiniChip(
                  label: '全部',
                  active: tag.isEmpty,
                  onTap: () => setState(() => tag = ''),
                ),
                for (final t in allTags)
                  MiniChip(
                    label: t,
                    active: tag == t,
                    onTap: () => setState(() => tag = tag == t ? '' : t),
                  ),
              ],
            ),
          ),
        if (loading)
          const Padding(
            padding: EdgeInsets.only(top: 24),
            child: Center(child: ToolsSpin()),
          )
        else if (shown.isEmpty)
          ToolsEmpty(text: showArchived ? '归档箱是空的' : '还没有笔记，点右下角写一条')
        else
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: grid
                ? LayoutBuilder(
                    builder: (context, inner) {
                      final cardW = (inner.maxWidth - 10) / 2;
                      return Wrap(
                        spacing: 10,
                        runSpacing: 10,
                        children: [
                          for (final n in shown)
                            SizedBox(width: cardW, child: noteCard(n)),
                        ],
                      );
                    },
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final n in shown) ...[
                        noteCard(n),
                        const SizedBox(height: 10),
                      ],
                    ],
                  ),
          ),
      ],
    );
  }

  // ---- 工作区外框 ----

  Widget toolsBar() {
    final colors = Tokens.palette(context);
    const chips = [
      ('mistakes', '错题本', LineIconName.notebook),
      ('notes', '笔记本', LineIconName.edit),
      ('dict', '词典', LineIconName.dict),
      ('kb', '知识库', LineIconName.book),
    ];
    return ClipRect(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
        child: Container(
          decoration: BoxDecoration(
            color: colors.bar,
            boxShadow: [Tokens.glassShadow(colors, bar: true)],
          ),
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                ToolsIconButton(
                  icon: LineIconName.back,
                  size: 20,
                  label: '返回选择工具',
                  onTap: () => Navigator.of(context).maybePop(),
                ),
                for (final (id, name, icon) in chips) ...[
                  const SizedBox(width: 6),
                  MiniChip(
                    label: name,
                    icon: icon,
                    active: id == widget.book.name,
                    onTap: () {
                      if (id == widget.book.name) {
                        // 原站切回当前工具重播 panelIn
                        setState(() => panelTick++);
                      } else {
                        Navigator.of(context)
                            .pushReplacementNamed('/?tab=tools&tool=$id');
                      }
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget batchBar(List<Entry> shownAll) {
    final colors = Tokens.palette(context);
    final shownIds = [for (final e in shownAll) e.id!];
    final allSelected =
        selected.length == shownIds.length &&
        (isMistakes ? shownIds.isNotEmpty : true);
    return Positioned(
      left: 16,
      right: 16,
      bottom: 76 + MediaQuery.paddingOf(context).bottom,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: colors.card,
          border: Border.all(color: colors.line),
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(
              color: Color.fromRGBO(0, 0, 0, .12),
              offset: Offset(0, 4),
              blurRadius: 20,
            ),
          ],
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '已选 ${selected.length} 条',
                style: TextStyle(fontSize: 13, color: colors.ink2),
              ),
            ),
            MiniChip(
              label: allSelected ? '全不选' : '全选',
              onTap: () => setState(
                () => selected = allSelected ? {} : shownIds.toSet(),
              ),
            ),
            const SizedBox(width: 8),
            if (!isMistakes) ...[
              MiniChip(
                label: batchArchiving ? '归档中…' : '归档',
                onTap: selected.isEmpty || batchArchiving || batchBusy
                    ? () {}
                    : () => batchArchive(shownAll.whereType<Note>().toList()),
              ),
              const SizedBox(width: 8),
            ],
            miniButton(
              batchBusy
                  ? '删除中…'
                  : batchConfirm
                  ? '确认删除(${selected.length})'
                  : '删除(${selected.length})',
              selected.isEmpty || batchBusy || batchArchiving
                  ? null
                  : batchRemove,
              color: Tokens.red,
              borderColor: Tokens.red,
            ),
          ],
        ),
      ),
    );
  }

  Widget sortMenu() {
    final colors = Tokens.palette(context);
    final pos = sortMenuPos ?? const Offset(14, 200);
    return Positioned(
      left: pos.dx,
      top: pos.dy,
      child: MsgIn(
        duration: const Duration(milliseconds: 180),
        child: IntrinsicWidth(
          child: Container(
            constraints: const BoxConstraints(minWidth: 168),
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: colors.bg,
              border: Border.all(color: colors.line),
              borderRadius: BorderRadius.circular(16),
              boxShadow: const [
                BoxShadow(
                  color: Color.fromRGBO(0, 0, 0, .16),
                  offset: Offset(0, 12),
                  blurRadius: 32,
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final (value, label) in _sorts)
                  Pressable(
                    scale: .98,
                    onTap: () => setState(() {
                      sort = value;
                      sortOpen = false;
                    }),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: [
                          if (sort == value)
                            LineIcon(
                              LineIconName.check,
                              size: 16,
                              color: colors.blueDeep,
                            )
                          else
                            const SizedBox(width: 16),
                          const SizedBox(width: 10),
                          Text(
                            label,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                              color: sort == value
                                  ? colors.blueDeep
                                  : colors.ink,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final shownAll = isMistakes
        ? sortedMistakes.cast<Entry>()
        : filteredNotes.cast<Entry>();
    return Scaffold(
      body: ToolsBackdrop(
        child: Stack(
          children: [
            SafeArea(
              bottom: false,
              child: Column(
                children: [
                  toolsBar(),
                  Expanded(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: toolsContentMax(
                            MediaQuery.sizeOf(context).width,
                          ),
                        ),
                        child: TweenAnimationBuilder<double>(
                          key: ValueKey(panelTick),
                          tween: Tween(begin: 0, end: 1),
                          duration: const Duration(milliseconds: 280),
                          curve: toolsEase,
                          builder: (context, t, child) => Opacity(
                            opacity: t,
                            child: Transform.translate(
                              offset: Offset(28 * (1 - t), 0),
                              child: child,
                            ),
                          ),
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(14, 6, 14, 90),
                            child: isMistakes ? mistakesBody() : notesBody(),
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    // 手机底栏固定覆盖（shell TabOverlay），每日一句抬到栏上
                    padding: EdgeInsets.only(
                      bottom: MediaQuery.sizeOf(context).width < 1024 ? 64 : 0,
                    ),
                    child: const ToolsQuoteBar(),
                  ),
                ],
              ),
            ),
            if (!selectMode)
              Positioned(
                right: 18,
                // .fab bottom: calc(var(--tab-h) + 22px)
                bottom: 86,
                child: _Fab(
                  label: isMistakes ? '新建错题' : '新建笔记',
                  onTap: () => openEditor(),
                ),
              ),
            if (selectMode) batchBar(shownAll),
            if (sortOpen) ...[
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => sortOpen = false),
                  child: const ColoredBox(color: Colors.transparent),
                ),
              ),
              sortMenu(),
            ],
            ToolsToast(message: toast),
          ],
        ),
      ),
    );
  }
}

/// .fab：56 圆、蓝底、plus 26、按下 scale(.9) rotate(90deg) .18s
class _Fab extends StatefulWidget {
  const _Fab({required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  State<_Fab> createState() => _FabState();
}

class _FabState extends State<_Fab> {
  bool down = false;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Semantics(
      button: true,
      label: widget.label,
      child: GestureDetector(
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => down = true),
        onTapUp: (_) => setState(() => down = false),
        onTapCancel: () => setState(() => down = false),
        child: AnimatedScale(
          scale: down ? .9 : 1,
          duration: const Duration(milliseconds: 180),
          curve: toolsEase,
          child: AnimatedRotation(
            turns: down ? .25 : 0,
            duration: const Duration(milliseconds: 180),
            curve: toolsEase,
            child: Container(
              width: 56,
              height: 56,
              decoration: BoxDecoration(
                color: colors.blue,
                shape: BoxShape.circle,
                boxShadow: const [
                  BoxShadow(
                    color: Color.fromRGBO(59, 130, 246, .4),
                    offset: Offset(0, 6),
                    blurRadius: 20,
                  ),
                ],
              ),
              child: const Center(
                child: LineIcon(
                  LineIconName.plus,
                  size: 26,
                  color: Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
