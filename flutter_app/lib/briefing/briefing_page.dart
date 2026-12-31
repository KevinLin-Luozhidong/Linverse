import 'package:flutter/material.dart';

import '../platform/platform_adapter.dart';
import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import 'repository.dart';
import 'shantou_view.dart';

// 每日早报 + 汕头看板覆盖层：对照原站 Assistant.tsx 的 brief-overlay /
// brief-nav / brief-strip 与 pages/Briefing.tsx、styles.css 的 brief- 类。
// 两页同时挂载（IndexedStack），切走早报清展开状态，与原站 active 行为一致。

class BriefingRequests {
  BriefingRequests(this._repository);

  final BriefingRepository _repository;
  late final news = _load(_repository.latestBriefing);
  late final board = _load(_repository.latestShantouBoard);

  Future<T> _load<T>(Future<T> Function() fetch) async {
    try {
      return await fetch();
    } catch (_) {
      return fetch();
    }
  }

  // 原站覆盖层关掉不卸载（briefVisited），板块筛选保留；展开状态不保留。
  // 横幅入口复用同一 requests，筛选记在这里即可跨开合保留。
  String sec = 'all';
}

typedef BriefingEntry = ({BriefingRequests requests, bool boardFirst});

class BriefingPage extends StatefulWidget {
  const BriefingPage({
    super.key,
    this.repository = const UnavailableBriefingRepository(),
    this.initial,
    this.platform = const PlatformAdapter(),
  }) : strip = false;

  const BriefingPage.strip({super.key, required this.repository})
    : initial = null,
      strip = true,
      platform = const PlatformAdapter();

  final BriefingRepository repository;
  final BriefingEntry? initial;
  final PlatformAdapter platform;
  final bool strip;

  @override
  State<BriefingPage> createState() => _BriefingPageState();
}

class _BriefingPageState extends State<BriefingPage> {
  BriefingRequests _fresh() => BriefingRequests(widget.repository)
    ..sec = widget.initial?.requests.sec ?? 'all';
  late BriefingRequests requests = _fresh();
  late bool? showBoard = widget.initial?.boardFirst;
  String? toastMsg;
  int toastKey = 0;

  @override
  void initState() {
    super.initState();
    _watchErrors();
  }

  @override
  void didUpdateWidget(BriefingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.repository != oldWidget.repository ||
        widget.initial != oldWidget.initial) {
      requests = _fresh();
      showBoard = widget.initial?.boardFirst;
      _watchErrors();
    }
  }

  // 原站：早报失败弹错误信息（无信息时「加载失败」），看板失败弹
  // 「看板加载失败，请稍后再试」；横幅入口拉取失败静默。
  void _watchErrors() {
    if (widget.strip) return;
    final current = requests;
    current.news.then(
      (_) {},
      onError: (Object e) {
        if (mounted && identical(requests, current)) {
          _toast(e is String && e.isNotEmpty ? e : '加载失败');
        }
      },
    );
    current.board.then(
      (_) {},
      onError: (Object _) {
        if (mounted && identical(requests, current)) {
          _toast('看板加载失败，请稍后再试');
        }
      },
    );
  }

  void _toast(String msg) {
    setState(() {
      toastMsg = msg;
      toastKey++;
    });
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    key: ObjectKey(requests),
    future: requests.news,
    builder: (context, news) => FutureBuilder(
      future: requests.board,
      builder: (context, board) {
        final issue = news.data;
        final city = board.data;
        if (widget.strip) {
          if (issue == null && city == null) return const SizedBox.shrink();
          return _banner(issue, city);
        }
        // 原站分段只显示有数据的那段（peek 为 null 不显示）；加载中或两边都
        // 无数据时两段都在，空态才进得去
        final newsDone = news.connectionState == ConnectionState.done;
        final boardDone = board.connectionState == ConnectionState.done;
        final bothMissing =
            newsDone && boardDone && issue == null && city == null;
        final showNewsSeg = issue != null || !newsDone || bothMissing;
        final showBoardSeg = city != null || !boardDone || bothMissing;
        final selected = !showNewsSeg
            ? true
            : !showBoardSeg
            ? false
            : showBoard ?? (city != null && issue == null);
        final colors = Tokens.palette(context);
        return Scaffold(
          backgroundColor: colors.bg,
          body: BriefGlowBackground(
            child: SafeArea(
              child: Stack(
                children: [
                  Column(
                    children: [
                      _navBar(context, selected, showNewsSeg, showBoardSeg),
                      Expanded(
                        child: IndexedStack(
                          index: selected ? 1 : 0,
                          children: [
                            _NewsView(
                              issue: issue,
                              loading:
                                  news.connectionState != ConnectionState.done,
                              active: !selected,
                              platform: widget.platform,
                              onToast: _toast,
                              sec: requests.sec,
                              onSecChanged: (value) {
                                requests.sec = value;
                                widget.initial?.requests.sec = value;
                              },
                            ),
                            ShantouView(
                              city,
                              loading:
                                  board.connectionState != ConnectionState.done,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (toastMsg != null) _toastBar(context),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  // .brief-nav：padding 10px 12px 2px，返回 icon-btn 40 + .seg 分段 + 40 占位
  Widget _navBar(
    BuildContext context,
    bool selected,
    bool showNewsSeg,
    bool showBoardSeg,
  ) {
    final colors = Tokens.palette(context);
    return GlassBar(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
        child: Row(
          spacing: 8,
          children: [
            PressScale(
              scale: .88,
              child: IconButton(
                tooltip: 'Back',
                icon: Icon(Icons.chevron_left, size: 20, color: colors.ink),
                style: IconButton.styleFrom(
                  fixedSize: const Size(40, 40),
                  shape: const CircleBorder(),
                  highlightColor: briefBlueSoft(context),
                ),
                onPressed: () {
                  if (Navigator.canPop(context)) Navigator.pop(context);
                },
              ),
            ),
            Expanded(
              child: Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: briefBlueSoft(context),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  spacing: 2,
                  children: [
                    if (showNewsSeg)
                      _segButton(context, '早报', !selected, false),
                    if (showBoardSeg)
                      _segButton(context, '汕头看板', selected, true),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 40),
          ],
        ),
      ),
    );
  }

  // .seg button：flex 1、padding 8px 4px、圆角 11、13px 600；
  // .on 底 --g-seg-on、字 --blue-deep、影 0 1px 4px rgba(0,0,0,.08)
  Widget _segButton(BuildContext context, String label, bool on, bool board) {
    final colors = Tokens.palette(context);
    return Expanded(
      child: Container(
        decoration: BoxDecoration(
          color: on ? colors.segOn : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
          boxShadow: on
              ? const [
                  BoxShadow(
                    offset: Offset(0, 1),
                    blurRadius: 4,
                    color: Color.fromRGBO(0, 0, 0, .08),
                  ),
                ]
              : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(11),
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            onTap: () => setState(() => showBoard = board),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
              child: Text(
                label,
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
      ),
    );
  }

  // .toast：底部药丸 rgba(15,27,45,.92) 白字、padding 10px 18px、圆角 20、
  // 14px、blur 14、toastIn .25s，2 秒消失
  Widget _toastBar(BuildContext context) {
    final key = toastKey;
    return Positioned(
      left: 0,
      right: 0,
      bottom: Tokens.tabHeight + 28,
      child: Center(
        child: _BriefToast(
          key: ValueKey(key),
          msg: toastMsg!,
          onDone: () {
            if (mounted && toastKey == key) {
              setState(() => toastMsg = null);
            }
          },
        ),
      ),
    );
  }

  // .brief-strip：margin 8px 16px 0、padding 10px 14px、圆角 14、伪玻璃，
  // 按下 scale .98 + 底 --blue-soft；图标红 16，标题 13.5 700，预览 13 ink2
  Widget _banner(DailyBriefing? issue, ShantouBoard? city) {
    final date = issue?.date ?? city!.date;
    final parts = date.split('-');
    final day = parts.length == 3
        ? '${int.tryParse(parts[1]) ?? parts[1]}月${int.tryParse(parts[2]) ?? parts[2]}日'
        : date;
    final hero = city?.hero;
    final preview = issue != null
        ? issue.sections
                  .expand((section) => section.items)
                  .firstOrNull
                  ?.title ??
              ''
        : hero == null
        ? ''
        : '${hero.condition} ${hero.tempC}°C';
    final colors = Tokens.palette(context);
    final radius = BorderRadius.circular(14);
    return PressScale(
      scale: .98,
      child: GlassSurface(
        tier: GlassTier.g2Pseudo,
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        borderRadius: radius,
        padding: const EdgeInsets.all(1),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            highlightColor: briefBlueSoft(context),
            splashColor: Colors.transparent,
            onTap: () => Navigator.pushNamed(
              context,
              '/briefing',
              arguments: (requests: requests, boardFirst: issue == null),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                spacing: 8,
                children: [
                  Icon(
                    issue != null
                        ? Icons.local_fire_department_outlined
                        : Icons.bar_chart,
                    size: 16,
                    color: Tokens.red,
                  ),
                  Text(
                    '${issue != null ? '每日早报' : '汕头看板'} · $day',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: colors.ink,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      preview,
                      style: TextStyle(fontSize: 13, color: colors.ink2),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Icon(Icons.chevron_right, size: 16, color: colors.ink3),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 早报页本体：对照 Briefing.tsx（标题行 / 板块胶囊 / 扁平卡片 / 底部提示）。
class _NewsView extends StatefulWidget {
  const _NewsView({
    required this.issue,
    required this.loading,
    required this.active,
    required this.platform,
    required this.onToast,
    required this.sec,
    required this.onSecChanged,
  });
  final DailyBriefing? issue;
  final bool loading;
  final bool active;
  final PlatformAdapter platform;
  final void Function(String) onToast;
  final String sec;
  final void Function(String) onSecChanged;

  @override
  State<_NewsView> createState() => _NewsViewState();
}

class _NewsViewState extends State<_NewsView> {
  late String sec = widget.sec;
  final expanded = <String>{};

  void _setSec(String value) {
    setState(() => sec = value);
    widget.onSecChanged(value);
  }

  @override
  void didUpdateWidget(_NewsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 原站：面板隐藏时清掉展开状态，切回来不留上次展开的条目
    if (!widget.active && expanded.isNotEmpty) expanded.clear();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.loading) {
      return Align(
        alignment: Alignment.topCenter,
        child: widget.active ? const BriefSpin() : const SizedBox.shrink(),
      );
    }
    final issue = widget.issue;
    if (issue == null) {
      return const SingleChildScrollView(
        child: BriefEmpty('还没有早报，每天早上 8 点左右生成新一期'),
      );
    }
    final colors = Tokens.palette(context);
    final total = issue.sections.fold(
      0,
      (count, section) => count + section.items.length,
    );
    final visible = sec == 'all'
        ? issue.sections
        : issue.sections.where((s) => s.name == sec).toList();
    final flat = [
      for (final section in visible)
        for (final (index, item) in section.items.indexed)
          (
            item: item,
            sectionName: section.name,
            key: '${section.name}-$index',
          ),
    ];
    // .brief-page padding 12px 16px 32px；手机/平板底栏浮在覆盖层上，
    // 列表底部再让出底栏高，末尾提示能滚到底栏上方（原站滚动区止于底栏）
    final tabInset = MediaQuery.sizeOf(context).width < Tokens.desktop
        ? Tokens.tabHeight
        : 0.0;
    return ListView(
      key: const PageStorageKey('briefing'),
      padding: EdgeInsets.fromLTRB(16, 12, 16, 32 + tabInset),
      children: [
        // .brief-top margin 2px 2px 14px
        Padding(
          padding: const EdgeInsets.fromLTRB(2, 2, 2, 14),
          child: Row(
            spacing: 10,
            children: [
              Expanded(
                child: Text(
                  issue.title,
                  style: TextStyle(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    color: colors.ink,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  border: Border.all(color: colors.line),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '共 $total 条',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: colors.ink3,
                  ),
                ),
              ),
            ],
          ),
        ),
        // .brief-chips 横滑，padding 2px 2px 8px，gap 8
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(2, 2, 2, 8),
          child: Row(
            spacing: 8,
            children: [
              _chip(context, '全部', sec == 'all', () => _setSec('all')),
              for (final section in issue.sections)
                _chip(
                  context,
                  section.name,
                  sec == section.name,
                  () => _setSec(section.name),
                ),
            ],
          ),
        ),
        // .brief-list gap 14
        for (final (index, entry) in flat.indexed) ...[
          if (index > 0) const SizedBox(height: 14),
          _card(
            context,
            entry.item,
            entry.sectionName,
            entry.key,
            featured: sec == 'all' && index == 0,
            index: index,
          ),
        ],
        _footerTip(context),
      ],
    );
  }

  // .brief-chip：padding 7px 15px、圆角 999、1 边、13px 600，
  // 选中实心蓝白字，按下 scale .94
  Widget _chip(
    BuildContext context,
    String label,
    bool on,
    VoidCallback onTap,
  ) {
    final colors = Tokens.palette(context);
    return PressScale(
      scale: .94,
      child: ChoiceChip(
        label: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: on ? Colors.white : colors.ink2,
          ),
        ),
        selected: on,
        onSelected: (_) => onTap(),
        showCheckmark: false,
        backgroundColor: colors.card,
        selectedColor: colors.blue,
        side: BorderSide(color: on ? colors.blue : colors.edge),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
        labelPadding: const EdgeInsets.symmetric(horizontal: 8),
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
      ),
    );
  }

  // .brief-card：伪玻璃、圆角 18、padding 18、brief-in .3s 逐张延迟 40ms，
  // 按下底 --blue-soft；头条卡琥珀描边 rgba(245,158,11,.55)
  Widget _card(
    BuildContext context,
    BriefingItem item,
    String sectionName,
    String key, {
    required bool featured,
    required int index,
  }) {
    final colors = Tokens.palette(context);
    final open = expanded.contains(key);
    final uri = Uri.tryParse(item.sourceUrl ?? '');
    final validUrl =
        uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
    final radius = BorderRadius.circular(18);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 300 + index * 40),
      curve: Interval(index * 40 / (300 + index * 40), 1, curve: briefEase),
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 6 * (1 - t)),
          child: child,
        ),
      ),
      child: GlassSurface(
        tier: GlassTier.g2Pseudo,
        padding: const EdgeInsets.all(1),
        borderRadius: radius,
        border: Border.all(
          color: featured
              ? const Color.fromRGBO(245, 158, 11, .55)
              : colors.edge,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: radius,
            highlightColor: briefBlueSoft(context),
            splashColor: Colors.transparent,
            onTap: () => setState(() {
              if (!expanded.remove(key)) expanded.add(key);
            }),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      featured ? '今日头条 · $sectionName' : sectionName,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: .3,
                        color: featured ? Tokens.orange : colors.blueDeep,
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      item.title,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        height: 1.45,
                        color: colors.ink,
                      ),
                    ),
                  ),
                  Text(
                    item.body,
                    maxLines: open ? null : 3,
                    overflow: open
                        ? TextOverflow.visible
                        : TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      color: colors.ink2,
                      height: 1.65,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      spacing: 8,
                      children: [
                        Flexible(
                          child: Text(
                            '来源：${item.sourceName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 12, color: colors.ink3),
                          ),
                        ),
                        if (validUrl)
                          GestureDetector(
                            onTap: () async {
                              try {
                                await widget.platform.openExternal(uri);
                              } catch (_) {
                                widget.onToast('无法打开原文');
                              }
                            },
                            child: Padding(
                              padding: const EdgeInsets.only(left: 5),
                              child: Text(
                                '原文 ↗',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: colors.blueDeep,
                                ),
                              ),
                            ),
                          ),
                        const Spacer(),
                        Text(
                          open ? '收起' : '点开看全文',
                          style: TextStyle(fontSize: 12, color: colors.ink3),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // .kb-footer-tip：margin 14px 16px 0、padding 11px 14px、圆角 12、底 --blue-soft
  Widget _footerTip(BuildContext context) {
    final colors = Tokens.palette(context);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: briefBlueSoft(context),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 7,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(Icons.info_outline, size: 14, color: colors.blue),
          ),
          Expanded(
            child: Text(
              '早报每天早上自动生成，内容来自公开新闻来源，点来源可看原文',
              style: TextStyle(fontSize: 12, color: colors.ink2, height: 1.6),
            ),
          ),
        ],
      ),
    );
  }
}

class _BriefToast extends StatefulWidget {
  const _BriefToast({super.key, required this.msg, required this.onDone});
  final String msg;
  final VoidCallback onDone;

  @override
  State<_BriefToast> createState() => _BriefToastState();
}

class _BriefToastState extends State<_BriefToast>
    with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 2),
  )..forward().whenComplete(widget.onDone);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, child) {
        final t = briefEase.transform((controller.value / .125).clamp(0, 1));
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, 10 * (1 - t)),
            child: child,
          ),
        );
      },
      child: GlassSurface(
        tier: GlassTier.g3,
        borderRadius: BorderRadius.circular(20),
        color: const Color.fromRGBO(15, 27, 45, .92),
        border: const Border(),
        shadow: false,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * .9,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Text(
            widget.msg,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 14, color: Colors.white),
          ),
        ),
      ),
    );
  }
}
