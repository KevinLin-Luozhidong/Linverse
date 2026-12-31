import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../assistant/assistant_page.dart';
import '../assistant/models.dart';
import '../assistant/repository.dart';
import '../auth/repository.dart' show AuthRepository;
import '../briefing/repository.dart';
import '../platform/platform_adapter.dart';
import '../profile/preferences.dart';
import '../profile/profile_page.dart';
import '../profile/repository.dart';
import '../theme/glass.dart';
import '../theme/press_scale.dart';
import '../theme/tokens.dart';
import '../tools/repository.dart';
import '../tools/tools_home.dart';

/// 全局外壳：逐项对照原站 frontend/src/App.tsx + styles.css。
/// - 断点：<768 手机 .app max-width 480；768–1023 平板 max-width 720
///   居中 + 底部 tabbar；≥1024 桌面左侧边栏 240 + tabbar 收起
///   （styles.css 1755-1781）。
/// - 切 tab 只显隐不卸载（App.tsx visitedTabs）：访问过的 tab 常驻，
///   草稿/滚动/状态保留；重复点个人中心回主页，离开个人中心时
///   meView 回 profile（App.tsx goTab）。
/// - 桌面边栏：品牌渐变块、tab 选中填充图标、个人中心子项、
///   底部打卡按钮（App.tsx 373-410，styles.css 2141-2188 覆盖层）。

enum AppTab {
  assistant('AI助手', Icons.chat_bubble_outline, Icons.chat_bubble),
  tools('学习工具', Icons.grid_view_outlined, Icons.grid_view),
  me('个人中心', Icons.person_outline, Icons.person);

  const AppTab(this.label, this.icon, this.selectedIcon);
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

/// 个人中心二级视图（原站 MeView：profile/settings/report）。
enum ShellMeView { profile, settings, report }

const _ease = Cubic(0.32, 0.72, 0, 1);

/// 边栏打卡状态（原站 App.tsx sidebarCheckin）：数据与个人中心同一份
/// getStats；未打卡点击直接打卡（乐观更新、失败回滚+toast），
/// 已打卡点击进个人中心；busy 或无账号（无统计仓库）时禁用 opacity .6。
mixin _CheckinMixin<T extends StatefulWidget> on State<T> {
  int? streakDays;
  bool checkedToday = false;
  bool checkinBusy = false;
  String _toastMsg = '';
  int _toastKey = 0;
  Timer? _toastTimer;
  int _loadSeq = 0;

  ProfileStatsRepository? get checkinSource;
  bool get checkinEnabled => checkinSource != null && !checkinBusy;

  /// 与个人中心页同一口径的本地日期键（原站 localStorage 用 UTC 日期，
  /// 与 flutter 个人中心 recentCheckins 本地口径不一致，故跟随个人中心）。
  static String todayKey() {
    final d = DateTime.now();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  /// 原站 useEffect [profileId, tab]：切 tab 时同步边栏打卡状态；
  /// getStats 失败忽略、保留旧状态。streakOnly 用于打卡成功后校准
  /// 连续天数（flutter checkin() 不回 streak，只能重拉统计）。
  Future<void> loadCheckin({bool streakOnly = false}) async {
    final source = checkinSource;
    if (source == null) return;
    final seq = ++_loadSeq;
    try {
      final stats = await source.loadStats();
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        streakDays = stats.streakDays;
        if (!streakOnly && !checkinBusy) {
          checkedToday = stats.recentCheckins.contains(todayKey());
        }
      });
    } catch (_) {
      // 原站 .catch(() => {})：同步失败不打扰，保留旧状态。
    }
  }

  void showToast(String msg) {
    _toastTimer?.cancel();
    setState(() {
      _toastMsg = msg;
      _toastKey++;
    });
    // 原站 Toast 2 秒自动消失（components.tsx）。
    _toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toastMsg = '');
    });
  }

  Future<void> sidebarCheckin(VoidCallback goMe) async {
    final source = checkinSource;
    if (source == null || checkinBusy) return;
    if (checkedToday) {
      goMe(); // 已打卡：点一下去个人中心看详情
      return;
    }
    final prevStreak = streakDays;
    // 乐观更新（与个人中心同款）：立刻变已打卡 + 连续天数先 +1。
    setState(() {
      checkinBusy = true;
      checkedToday = true;
      if (prevStreak != null) streakDays = prevStreak + 1;
    });
    try {
      await source.checkin();
      showToast('打卡成功');
      await loadCheckin(streakOnly: true);
    } catch (e) {
      if (mounted) {
        setState(() {
          checkedToday = false;
          streakDays = prevStreak;
        });
      }
      showToast(_checkinErr(e));
    } finally {
      if (mounted) setState(() => checkinBusy = false);
    }
  }

  String _checkinErr(Object e) {
    if (e is ProfileUnavailable) return '打卡失败';
    final text = e.toString().replaceFirst('Exception: ', '');
    return text.isEmpty ? '打卡失败' : text;
  }

  void disposeCheckin() => _toastTimer?.cancel();

  /// .toast：fixed 底部居中，桌面 bottom 28、手机 tab-h+28。
  Widget toastOverlay(bool desktop) {
    if (_toastMsg.isEmpty) return const SizedBox.shrink();
    return Positioned(
      left: 0,
      right: 0,
      bottom: desktop ? 28 : Tokens.tabHeight + 28,
      child: Center(
        child: _Toast(msg: _toastMsg, key: ValueKey(_toastKey)),
      ),
    );
  }
}

/// tabIn（styles.css .tabview）：250ms --ease，
/// opacity 0 + translateY(8px) → 正常。只动 tab 内容，
/// 底栏/边栏不动；旧 tab 同帧隐藏，不并排不覆盖。
class _TabIn extends StatefulWidget {
  const _TabIn({required this.tick, required this.child});
  final int tick;
  final Widget child;

  @override
  State<_TabIn> createState() => _TabInState();
}

class _TabInState extends State<_TabIn> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
  );
  late final Animation<double> _animation = CurvedAnimation(
    parent: _controller,
    curve: toolsEase,
  );

  @override
  void initState() {
    super.initState();
    _controller.forward();
  }

  @override
  void didUpdateWidget(_TabIn oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 切回重播，但不换 key：子页状态（草稿/滚动）原样保留
    if (widget.tick != oldWidget.tick) _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return widget.child;
    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) => Opacity(
        opacity: _animation.value,
        child: Transform.translate(
          offset: Offset(0, 8 * (1 - _animation.value)),
          child: child,
        ),
      ),
      child: widget.child,
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.tab,
    this.model,
    this.preferences,
    this.authRepository,
    this.profileRepository = const UnavailableProfileRepository(),
    this.explanationTopic,
    this.initialItem,
    required this.recentTitles,
    this.assistantRepository = const UnavailableAssistantRepository(),
    this.toolsRepository = const UnavailableToolsRepository(),
    this.briefingRepository = const UnavailableBriefingRepository(),
    this.platform = const PlatformAdapter(),
  });

  final AppTab tab;
  final ProfilePreferences? preferences;
  final AuthRepository? authRepository;
  final ProfileRepository profileRepository;
  final ValueNotifier<ModelOption>? model;
  final String? explanationTopic;
  final LibraryItem? initialItem;
  final List<String> recentTitles;
  final AssistantRepository assistantRepository;
  final ToolsRepository toolsRepository;
  final BriefingRepository briefingRepository;
  final PlatformAdapter platform;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with _CheckinMixin {
  late AppTab _tab;
  late final Set<AppTab> _visited;

  /// tabIn 重播计数：原站 .tabview display none→block 时
  /// tabIn 动画（250ms 淡入 + 上移 8px）每次切回都重播。
  final _tabTicks = <AppTab, int>{};
  ShellMeView _meView = ShellMeView.profile;

  /// 设置重置计数（原站 App.tsx settingsKey）：点「设置」递增，
  /// ProfilePage 只重置设置子页回初级菜单，不整页重挂载
  /// （原站 Profile/Report 常驻不卸载，统计状态不丢）。
  int _settingsNonce = 0;
  bool _desktopCheckinLoaded = false;

  void _maybeLoadCheckin(bool desktop) {
    if (!desktop || _desktopCheckinLoaded) return;
    _desktopCheckinLoaded = true;
    loadCheckin();
  }

  @override
  ProfileStatsRepository? get checkinSource =>
      widget.profileRepository is ProfileStatsRepository
      ? widget.profileRepository as ProfileStatsRepository
      : null;

  @override
  void initState() {
    super.initState();
    _tab = widget.tab;
    _visited = {widget.tab};
  }

  @override
  void didUpdateWidget(AppShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.tab != oldWidget.tab && widget.tab != _tab) {
      _visited.add(widget.tab);
      _tab = widget.tab;
      if (_tab != AppTab.me) _meView = ShellMeView.profile;
      if (MediaQuery.sizeOf(context).width >= Tokens.desktop) loadCheckin();
    }
    if (widget.profileRepository != oldWidget.profileRepository) {
      _desktopCheckinLoaded = false;
      if (MediaQuery.sizeOf(context).width >= Tokens.desktop) loadCheckin();
    }
  }

  @override
  void dispose() {
    disposeCheckin();
    super.dispose();
  }

  /// 原站 goTab：首次访问才挂载、之后只显隐；重复点个人中心回主页；
  /// 切到非个人中心时 meView 回 profile。外层 .main 滚动回顶在
  /// flutter 是各页内滚动，按任务要求保留草稿/滚动，不回顶。
  void _goTab(AppTab next) {
    final prev = _tab;
    setState(() {
      _visited.add(next);
      if (next != prev) _tabTicks[next] = (_tabTicks[next] ?? 0) + 1;
      // 重复点个人中心 / 离开个人中心都回主页（原站 goMeView('profile')），
      // 不重挂载：回主页时 ProfilePage 靠 active 变真原地刷新统计。
      if (next == AppTab.me && prev == AppTab.me) {
        _meView = ShellMeView.profile;
      }
      if (next != AppTab.me) {
        _meView = ShellMeView.profile;
      }
      _tab = next;
    });
    if (next != prev && MediaQuery.sizeOf(context).width >= Tokens.desktop) {
      loadCheckin();
    }
  }

  /// 原站 goMeView：点子项切二级页；点「设置」永远回初级菜单
  /// （原站 settingsKey 只重挂载 Settings，本页只重置设置子页）。
  void _goMeView(ShellMeView view) {
    setState(() {
      _meView = view;
      if (view == ShellMeView.settings) _settingsNonce++;
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final desktop = width >= Tokens.desktop;
        _maybeLoadCheckin(desktop);
        // 收藏继续提问是独立页（基线行为）：不显示边栏/底栏。
        final hideNav = widget.initialItem is AssistantFavorite;
        final maxWidth = desktop
            ? width
            : width >= Tokens.tablet
            ? Tokens.tabletMax
            : Tokens.phoneMax;
        final sidebar = _Sidebar(
          tab: _tab,
          meView: _meView,
          streakDays: streakDays,
          checkedToday: checkedToday,
          checkinBusy: checkinBusy,
          checkinEnabled: checkinEnabled,
          onTab: _goTab,
          onMeView: _goMeView,
          onCheckin: () => sidebarCheckin(() => _goTab(AppTab.me)),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            const GlassBackground(),
            Center(
              child: SizedBox(
                width: math.min(width, maxWidth),
                height: constraints.maxHeight,
                child: Scaffold(
                  backgroundColor: Colors.transparent,
                  // 边栏单份常驻在 tab 页外（原站 App.tsx 边栏与
                  // display 显隐的 tab 页并列）：旧版三页各一份边栏、
                  // 整页 Offstage 切换，切页时边栏元素换人、hover 丢失，
                  // 且离屏页 TickerMode 冻结的 150ms 高亮动画会在切回
                  // 时重放，与新页内容重叠撕裂。单份后高亮只原地动画。
                  body: Row(
                    children: [
                      if (desktop && !hideNav) RepaintBoundary(child: sidebar),
                      Expanded(
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            for (final tab in AppTab.values)
                              if (_visited.contains(tab))
                                KeyedSubtree(
                                  key: ValueKey(tab),
                                  child: Offstage(
                                    offstage: tab != _tab,
                                    child: TickerMode(
                                      enabled: tab == _tab,
                                      // 页间隔离重绘：助手页多块玻璃
                                      // BackdropFilter 的重栅格不连带
                                      // 边栏/其他页整层重绘。
                                      child: RepaintBoundary(
                                        child: _TabIn(
                                          tick: _tabTicks[tab] ?? 0,
                                          child: _page(tab, desktop, width),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  bottomNavigationBar: desktop || hideNav
                      ? null
                      : _TabBar(tab: _tab, onTab: _goTab),
                ),
              ),
            ),
            toastOverlay(desktop),
          ],
        );
      },
    );
  }

  Widget _page(AppTab tab, bool desktop, double viewportWidth) {
    return switch (tab) {
      // 助手页断点按视口宽判（原站 CSS 媒体查询口径），边栏在页外
      // 占 240 后 1024–1263 宽会话栏仍显示。
      AppTab.assistant => AssistantPage(
        active: _tab == AppTab.assistant,
        // 错题条生产接线（原站 getStats/listMistakes）：未掌握数走统计，
        // 点条取最多 5 道未掌握拼原站出题问题。
        unmasteredLoader: checkinSource == null
            ? null
            : () async {
                final stats = await checkinSource!.loadStats();
                final n = stats.mistakeCount - stats.masteredMistakeCount;
                return n < 0 ? 0 : n;
              },
        quizLoader: () async {
          final all = await widget.toolsRepository.mistakes();
          final un = all.where((m) => !m.mastered).take(5).toList();
          if (un.isEmpty) return null;
          final lines = [
            for (var i = 0; i < un.length; i++)
              '${i + 1}. 【${un[i].subject}】${un[i].question.trim().isEmpty ? '图片题，见错题本' : un[i].question.trim().substring(0, un[i].question.trim().length > 60 ? 60 : un[i].question.trim().length)}',
          ];
          return '请根据下面这几道我还没掌握的错题出题考我，一次出一道，等我答完再讲对错：\n${lines.join('\n')}';
        },
        model: widget.model,
        initialItem: widget.initialItem,
        explanationTopic: widget.explanationTopic,
        repository: widget.assistantRepository,
        briefingRepository: widget.briefingRepository,
        platform: widget.platform,
        viewportWidth: viewportWidth,
      ),
      AppTab.tools => KeyedSubtree(
        key: const ValueKey('shell-tools'),
        child: SafeArea(
          child: ToolsHome(
            recentTitles: widget.recentTitles,
            statsLoader: checkinSource == null
                ? null
                : () async {
                    final stats = await checkinSource!.loadStats();
                    return (
                      mistakeCount: stats.mistakeCount,
                      noteCount: stats.noteCount,
                      wordCount: stats.wordCount,
                    );
                  },
          ),
        ),
      ),
      AppTab.me => KeyedSubtree(
        key: const ValueKey('shell-me'),
        child: SafeArea(
          child: ProfilePage(
            view: _meView.name,
            active: _tab == AppTab.me && _meView == ShellMeView.profile,
            settingsNonce: _settingsNonce,
            authRepository: widget.authRepository,
            repository: widget.profileRepository,
            preferences: widget.preferences,
            desktop: desktop,
            onMeViewChanged: (view) {
              final next = ShellMeView.values.byName(view);
              if (next != _meView && mounted) {
                setState(() => _meView = next);
              }
            },
          ),
        ),
      ),
    };
  }
}

/// 子页覆盖层（工具工作区/设置/报告/查漏/早报）：原站边栏/底栏常驻，
/// 查漏时高亮学习工具（router 传 tab=tools）。桌面显示左边栏、
/// 手机底栏盖在内容最下层。打卡/子项激活态需要 router 传
/// profileRepository/meView，未传时打卡禁用、子项无激活态（接线缺口）。
class TabOverlay extends StatefulWidget {
  const TabOverlay({
    super.key,
    required this.tab,
    required this.child,
    this.meView,
    this.profileRepository = const UnavailableProfileRepository(),
  });

  final AppTab tab;
  final Widget child;
  final ShellMeView? meView;
  final ProfileRepository profileRepository;

  @override
  State<TabOverlay> createState() => _TabOverlayState();
}

class _TabOverlayState extends State<TabOverlay> with _CheckinMixin {
  bool _desktopCheckinLoaded = false;
  @override
  ProfileStatsRepository? get checkinSource =>
      widget.profileRepository is ProfileStatsRepository
      ? widget.profileRepository as ProfileStatsRepository
      : null;

  @override
  void dispose() {
    disposeCheckin();
    super.dispose();
  }

  void _goTab(AppTab next) {
    final navigator = Navigator.of(context);
    if (next == widget.tab) {
      // 重复点个人中心回主页（原站 goTab）；其余 tab 重复点无操作。
      if (next == AppTab.me) {
        navigator.pushNamedAndRemoveUntil('/?tab=me', (r) => false);
      }
      return;
    }
    // 原站切 tab：旧 tabview 同帧隐藏、新 tabview tabIn 入场
    navigator.pushNamedAndRemoveUntil('/?tab=${next.name}', (r) => false);
  }

  void _goMeView(ShellMeView view) {
    final navigator = Navigator.of(context);
    if (view == ShellMeView.profile) {
      navigator.pushNamedAndRemoveUntil('/?tab=me', (r) => false);
    } else {
      navigator.pushReplacementNamed('/?tab=me&view=${view.name}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final desktop = width >= Tokens.desktop;
    if (desktop && !_desktopCheckinLoaded) {
      _desktopCheckinLoaded = true;
      loadCheckin();
    }
    final sidebar = _Sidebar(
      tab: widget.tab,
      meView: widget.meView,
      streakDays: streakDays,
      checkedToday: checkedToday,
      checkinBusy: checkinBusy,
      checkinEnabled: checkinEnabled,
      onTab: _goTab,
      onMeView: _goMeView,
      onCheckin: () => sidebarCheckin(() => _goTab(AppTab.me)),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        const GlassBackground(),
        // 覆盖层不在 Scaffold 内：不包 Material，子页 Text 会继承
        // 框架错误 DefaultTextStyle（黄下划线，设置页实测）。
        Positioned.fill(
          child: Material(
            type: MaterialType.transparency,
            child: desktop
                ? Row(
                    children: [
                      sidebar,
                      Expanded(child: widget.child),
                    ],
                  )
                : widget.child,
          ),
        ),
        if (!desktop)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _TabBar(tab: widget.tab, onTab: _goTab),
          ),
        toastOverlay(desktop),
      ],
    );
  }
}

/// 桌面左边栏（styles.css .sidebar 及 2141 行覆盖层）：
/// 宽 240、padding 20/14、右线 1px line、底
/// linear-gradient(180deg, color-mix(blue 16%, card), card 380px)。
class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.tab,
    required this.meView,
    required this.streakDays,
    required this.checkedToday,
    required this.checkinBusy,
    required this.checkinEnabled,
    required this.onTab,
    required this.onMeView,
    required this.onCheckin,
  });

  final AppTab tab;
  final ShellMeView? meView;
  final int? streakDays;
  final bool checkedToday;
  final bool checkinBusy;
  final bool checkinEnabled;
  final ValueChanged<AppTab> onTab;
  final ValueChanged<ShellMeView> onMeView;
  final VoidCallback onCheckin;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : 800.0;
        return Container(
          key: const ValueKey('app-sidebar'),
          width: Tokens.railWidth,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color.lerp(colors.card, colors.blue, .16)!, colors.card],
              stops: [0, (380 / height).clamp(0.0, 1.0)],
            ),
            border: Border(right: BorderSide(color: colors.line)),
          ),
          padding: const EdgeInsets.fromLTRB(14, 20, 14, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const _SidebarBrand(),
              for (final (index, item) in AppTab.values.indexed) ...[
                if (index > 0) const SizedBox(height: 4),
                _SidebarTab(
                  tab: item,
                  active: item == tab,
                  onTap: () => onTab(item),
                ),
              ],
              if (tab == AppTab.me) ...[
                Container(
                  margin: const EdgeInsets.only(top: 16),
                  padding: const EdgeInsets.only(top: 12),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: colors.line)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, view)
                          in ShellMeView.values.indexed) ...[
                        if (index > 0) const SizedBox(height: 2),
                        _SidebarSubItem(
                          view: view,
                          active: view == meView,
                          onTap: () => onMeView(view),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              const Spacer(),
              _CheckinButton(
                streakDays: streakDays,
                checkedToday: checkedToday,
                busy: checkinBusy,
                enabled: checkinEnabled,
                onTap: onCheckin,
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 品牌区（.sidebar-brand 覆盖层）：渐变块 130deg
/// #2563eb→#7c3aed 68%→#c026d3 130%、radius 18、padding 16/14、
/// margin-bottom 18、阴影 0 12 26 rgba(99,102,241,.36)；
/// 右上光晕圆 130px；logo 44 radius 13 白 .22；名 21/800；
/// slogan 11.5/600 白 .85 nowrap。
class _SidebarBrand extends StatelessWidget {
  const _SidebarBrand();

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: const LinearGradient(
          begin: Alignment(-0.766, -0.643),
          end: Alignment(0.766, 0.643),
          colors: [Color(0xff2563eb), Color(0xff7c3aed), Color(0xffc026d3)],
          stops: [0, 0.68, 1],
        ),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(99, 102, 241, .36),
            offset: Offset(0, 12),
            blurRadius: 26,
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: Stack(
          children: [
            const Positioned(
              right: -34,
              top: -52,
              child: SizedBox(
                width: 130,
                height: 130,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        Color.fromRGBO(255, 255, 255, .32),
                        Color.fromRGBO(255, 255, 255, 0),
                      ],
                      stops: [0, 0.68],
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 16, 14, 16),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: const Color.fromRGBO(255, 255, 255, .22),
                      borderRadius: BorderRadius.circular(13),
                      boxShadow: const [
                        BoxShadow(
                          color: Color.fromRGBO(15, 27, 45, .25),
                          offset: Offset(0, 6),
                          blurRadius: 14,
                        ),
                      ],
                    ),
                    child: const Stack(
                      children: [
                        // inset 0 1px 0 rgba(255,255,255,.5) 顶部高光
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          height: 1,
                          child: ColoredBox(
                            color: Color.fromRGBO(255, 255, 255, .5),
                          ),
                        ),
                        Center(
                          child: Text(
                            'L',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 24,
                              fontWeight: FontWeight.w800,
                              height: 1,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Linverse',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 21,
                            fontWeight: FontWeight.w800,
                            letterSpacing: .2,
                            height: 1.15,
                          ),
                        ),
                        Padding(
                          padding: EdgeInsets.only(top: 3),
                          child: Text(
                            'AI 学习助手 · 33 本课本在库',
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.clip,
                            style: TextStyle(
                              color: Color.fromRGBO(255, 255, 255, .85),
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                            ),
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
      ),
    );
  }
}

/// 边栏 tab（.sidebar-tab）：padding 11/12/11/10、radius 12、
/// 图标 22 + gap 12、15/600 ink2；hover blue-soft；
/// active 渐变 120deg 蓝.20→紫.20 + blue-deep + 内描边蓝 30%
/// + 左侧竖条（left -14、top 20%、高 60%、宽 4、
/// linear #38bdf8→#8b5cf6）；transition .15s ease。无按下缩放。
class _SidebarTab extends StatefulWidget {
  const _SidebarTab({
    required this.tab,
    required this.active,
    required this.onTap,
  });

  final AppTab tab;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_SidebarTab> createState() => _SidebarTabState();
}

class _SidebarTabState extends State<_SidebarTab> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final active = widget.active;
    final fg = active ? colors.blueDeep : colors.ink2;
    return Semantics(
      button: true,
      selected: active,
      label: widget.tab.label,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (active)
            const Positioned(
              left: -14,
              top: 8.8,
              width: 4,
              height: 26.4,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.only(
                    topRight: Radius.circular(4),
                    bottomRight: Radius.circular(4),
                  ),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xff38bdf8), Color(0xff8b5cf6)],
                  ),
                ),
              ),
            ),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                key: ValueKey('sidebar-tab-${widget.tab.name}'),
                onTap: widget.onTap,
                splashColor: Colors.transparent,
                highlightColor: Colors.transparent,
                hoverColor: Colors.transparent,
                borderRadius: BorderRadius.circular(12),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  curve: _ease,
                  // border 1px 常驻（active 内描边），padding 相应减 1，
                  // 总高 44 与原站 padding 11×2+图标 22 一致。
                  padding: const EdgeInsets.fromLTRB(9, 10, 11, 10),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: LinearGradient(
                      begin: const Alignment(-0.866, -0.5),
                      end: const Alignment(0.866, 0.5),
                      colors: active
                          ? const [
                              Color.fromRGBO(59, 130, 246, .20),
                              Color.fromRGBO(139, 92, 246, .20),
                            ]
                          : _hover
                          ? [colors.blueSoft, colors.blueSoft]
                          : const [Colors.transparent, Colors.transparent],
                    ),
                    border: Border.all(
                      color: active
                          ? colors.blue.withValues(alpha: .3)
                          : Colors.transparent,
                    ),
                  ),
                  child: Row(
                    children: [
                      _AnimatedIconColor(
                        color: fg,
                        duration: const Duration(milliseconds: 150),
                        builder: (color) => _ShellIcon(
                          tab: widget.tab,
                          filled: active,
                          size: 22,
                          color: color,
                        ),
                      ),
                      const SizedBox(width: 12),
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 150),
                        curve: _ease,
                        style: TextStyle(
                          fontFamily: 'NotoSansSC',
                          color: fg,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                        child: Text(widget.tab.label),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 个人中心子项（.sidebar-subitem）：padding 9/12/9/46、radius 10、
/// 14px ink2；hover blue-soft；active blue-deep 700。
class _SidebarSubItem extends StatefulWidget {
  const _SidebarSubItem({
    required this.view,
    required this.active,
    required this.onTap,
  });

  final ShellMeView view;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_SidebarSubItem> createState() => _SidebarSubItemState();
}

class _SidebarSubItemState extends State<_SidebarSubItem> {
  bool _hover = false;

  String get _label => switch (widget.view) {
    ShellMeView.profile => '个人中心',
    ShellMeView.settings => '设置',
    ShellMeView.report => '学习报告',
  };

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Semantics(
      button: true,
      selected: widget.active,
      label: _label,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey('sidebar-sub-${widget.view.name}'),
            onTap: widget.onTap,
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            hoverColor: Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              padding: const EdgeInsets.fromLTRB(46, 9, 12, 9),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: _hover ? colors.blueSoft : Colors.transparent,
              ),
              child: Text(
                _label,
                style: TextStyle(
                  color: widget.active ? colors.blueDeep : colors.ink2,
                  fontSize: 14,
                  fontWeight: widget.active
                      ? FontWeight.w700
                      : FontWeight.normal,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 边栏底部打卡按钮（.sidebar-checkin 及覆盖层）：padding 13/14、
/// radius 16、渐变 130deg 橙、边 rgba(249,115,22,.35)、
/// 阴影 0 8 18 rgba(234,88,12,.14)；done 绿渐变/绿边/ink2；
/// 火焰 18 橙（done 绿）；主文 14/700、副文 12 ink2；
/// hover blue-soft2（done blue-soft）、按下 scale .98、
/// 禁用 opacity .6。
class _CheckinButton extends StatefulWidget {
  const _CheckinButton({
    required this.streakDays,
    required this.checkedToday,
    required this.busy,
    required this.enabled,
    required this.onTap,
  });

  final int? streakDays;
  final bool checkedToday;
  final bool busy;
  final bool enabled;
  final VoidCallback onTap;

  @override
  State<_CheckinButton> createState() => _CheckinButtonState();
}

class _CheckinButtonState extends State<_CheckinButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final done = widget.checkedToday;
    final main = widget.streakDays == null
        ? '每日打卡'
        : '连续打卡 ${widget.streakDays} 天';
    final sub = done
        ? '✓ 今日已打卡'
        : widget.busy
        ? '打卡中…'
        : '今日未打卡，点一下打卡';
    final gradient = _hover && widget.enabled
        ? LinearGradient(
            colors: done
                ? [colors.blueSoft, colors.blueSoft]
                : [colors.blueSoft2, colors.blueSoft2],
          )
        : LinearGradient(
            begin: const Alignment(-0.766, -0.643),
            end: const Alignment(0.766, 0.643),
            colors: done
                ? const [
                    Color.fromRGBO(52, 211, 153, .20),
                    Color.fromRGBO(16, 185, 129, .12),
                  ]
                : const [
                    Color.fromRGBO(251, 191, 36, .22),
                    Color.fromRGBO(249, 115, 22, .16),
                  ],
          );
    final button = MouseRegion(
      cursor: widget.enabled
          ? SystemMouseCursors.click
          : SystemMouseCursors.basic,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('sidebar-checkin'),
          onTap: widget.enabled ? widget.onTap : null,
          splashColor: Colors.transparent,
          highlightColor: Colors.transparent,
          hoverColor: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            curve: _ease,
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              gradient: gradient,
              border: Border.all(
                color: done
                    ? const Color.fromRGBO(16, 185, 129, .35)
                    : const Color.fromRGBO(249, 115, 22, .35),
              ),
              boxShadow: const [
                BoxShadow(
                  color: Color.fromRGBO(234, 88, 12, .14),
                  offset: Offset(0, 8),
                  blurRadius: 18,
                ),
              ],
            ),
            child: Row(
              children: [
                _ShellIcon.flame(
                  size: 18,
                  color: done ? Tokens.green : Tokens.orange,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        main,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: done ? colors.ink2 : colors.ink,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          height: 1.3,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.ink2,
                          fontSize: 12,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      enabled: widget.enabled,
      label: done ? '今日已打卡，去个人中心' : '每日打卡',
      child: Opacity(
        opacity: widget.enabled ? 1 : .6,
        child: widget.enabled ? PressScale(scale: .98, child: button) : button,
      ),
    );
  }
}

/// 底部三 tab（.tabbar/.tab）：高 64+安全区、G1 玻璃、图标 24、
/// gap 3、11px；未选 ink3、选中填充图标+blue+600；
/// 按下 scale .92、颜色 transition .2s ease。
class _TabBar extends StatelessWidget {
  const _TabBar({required this.tab, required this.onTab});

  final AppTab tab;
  final ValueChanged<AppTab> onTab;

  @override
  Widget build(BuildContext context) {
    return GlassBar(
      topBorder: true,
      child: SafeArea(
        top: false,
        child: SizedBox(
          key: const ValueKey('app-tabbar'),
          height: Tokens.tabHeight,
          child: Row(
            children: [
              for (final item in AppTab.values)
                Expanded(
                  child: _TabBarItem(
                    tab: item,
                    active: item == tab,
                    onTap: () => onTab(item),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TabBarItem extends StatelessWidget {
  const _TabBarItem({
    required this.tab,
    required this.active,
    required this.onTap,
  });

  final AppTab tab;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final fg = active ? colors.blue : colors.ink3;
    return Semantics(
      button: true,
      selected: active,
      label: tab.label,
      child: PressScale(
        scale: .92,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey('tabbar-tab-${tab.name}'),
            onTap: onTap,
            splashColor: Colors.transparent,
            highlightColor: Colors.transparent,
            hoverColor: Colors.transparent,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _AnimatedIconColor(
                  color: fg,
                  duration: const Duration(milliseconds: 200),
                  builder: (color) => _ShellIcon(
                    tab: tab,
                    filled: active,
                    size: 24,
                    color: color,
                  ),
                ),
                const SizedBox(height: 3),
                AnimatedDefaultTextStyle(
                  duration: const Duration(milliseconds: 200),
                  curve: _ease,
                  style: TextStyle(
                    fontFamily: 'NotoSansSC',
                    color: fg,
                    fontSize: 11,
                    fontWeight: active ? FontWeight.w700 : FontWeight.normal,
                  ),
                  child: Text(tab.label),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 图标颜色 transition（CSS transition: color）。
class _AnimatedIconColor extends StatelessWidget {
  const _AnimatedIconColor({
    required this.color,
    required this.duration,
    required this.builder,
  });

  final Color color;
  final Duration duration;
  final Widget Function(Color color) builder;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: color),
      duration: duration,
      curve: _ease,
      builder: (context, value, child) => builder(value ?? color),
    );
  }
}

/// .toast：rgba(15,27,45,.92) 药丸、padding 10/18、radius 20、
/// 14px 白字、blur 14 saturate 150%、toastIn .25s（上移 10+淡入）。
class _Toast extends StatelessWidget {
  const _Toast({super.key, required this.msg});

  final String msg;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 250),
      curve: _ease,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 10 * (1 - t)),
          child: child,
        ),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: BackdropFilter(
          filter: glassFilter(7, 1.5),
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * .9,
            ),
            padding: const EdgeInsets.fromLTRB(18, 10, 18, 10),
            color: const Color.fromRGBO(15, 27, 45, .92),
            child: Text(
              msg,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontSize: 14),
            ),
          ),
        ),
      ),
    );
  }
}

/// 原站线条图标（frontend/src/components.tsx PATHS，24 视图、
/// 描边 2、圆头圆角）：chat/grid/user 及填充版、flame。
class _ShellIcon extends StatelessWidget {
  const _ShellIcon({
    required AppTab this.tab,
    required this.filled,
    required this.size,
    required this.color,
  }) : flame = false;

  const _ShellIcon.flame({required this.size, required this.color})
    : tab = null,
      filled = false,
      flame = true;

  final AppTab? tab;
  final bool filled;
  final bool flame;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(
        painter: _ShellIconPainter(
          tab: tab,
          filled: filled,
          flame: flame,
          color: color,
        ),
      ),
    );
  }
}

class _ShellIconPainter extends CustomPainter {
  const _ShellIconPainter({
    required this.tab,
    required this.filled,
    required this.flame,
    required this.color,
  });

  final AppTab? tab;
  final bool filled;
  final bool flame;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    canvas.scale(s);
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()..color = color;
    if (flame) {
      // M12 3s5 4.2 5 9a5 5 0 0 1-10 0c0-2 1-3.8 1-3.8
      // s.3 1.2 1.5 1.8C9 7.5 10 5 12 3Z
      final path = Path()
        ..moveTo(12, 3)
        ..cubicTo(12, 3, 17, 7.2, 17, 12)
        ..arcToPoint(
          const Offset(7, 12),
          radius: const Radius.circular(5),
          clockwise: true,
        )
        ..cubicTo(7, 10, 8, 8.2, 8, 8.2)
        ..cubicTo(8, 8.2, 8.3, 9.4, 9.5, 10)
        ..cubicTo(9, 7.5, 10, 5, 12, 3)
        ..close();
      canvas.drawPath(path, stroke);
      return;
    }
    switch (tab!) {
      case AppTab.assistant:
        // chat / chatFilled:
        // M21 12a8 8 0 0 1-8 8H5l-2 2V12a8 8 0 0 1 8-8h2a8 8 0 0 1 8 8Z
        final path = Path()
          ..moveTo(21, 12)
          ..arcToPoint(
            const Offset(13, 20),
            radius: const Radius.circular(8),
            clockwise: true,
          )
          ..lineTo(5, 20)
          ..lineTo(3, 22)
          ..lineTo(3, 12)
          ..arcToPoint(
            const Offset(11, 4),
            radius: const Radius.circular(8),
            clockwise: true,
          )
          ..lineTo(13, 4)
          ..arcToPoint(
            const Offset(21, 12),
            radius: const Radius.circular(8),
            clockwise: true,
          )
          ..close();
        canvas.drawPath(path, filled ? fill : stroke);
        if (!filled) {
          // M8.5 12h.01M12 12h.01M15.5 12h.01（圆头描边点）
          for (final x in [8.5, 12.0, 15.5]) {
            canvas.drawCircle(Offset(x, 12), 1, fill);
          }
        }
      case AppTab.tools:
        // grid / gridFilled: 四个 rect x/y 4|13、7×7、rx 1.5
        for (final x in [4.0, 13.0]) {
          for (final y in [4.0, 13.0]) {
            final rect = RRect.fromRectAndRadius(
              Rect.fromLTWH(x, y, 7, 7),
              const Radius.circular(1.5),
            );
            canvas.drawRRect(rect, filled ? fill : stroke);
          }
        }
      case AppTab.me:
        // user / userFilled: circle cx12 cy8 r4 +
        // M4 20c1.5-3.5 4.5-5 8-5s6.5 1.5 8 5
        canvas.drawCircle(const Offset(12, 8), 4, filled ? fill : stroke);
        final shoulders = Path()
          ..moveTo(4, 20)
          ..cubicTo(5.5, 16.5, 8.5, 15, 12, 15)
          ..cubicTo(15.5, 15, 18.5, 16.5, 20, 20);
        if (filled) shoulders.close();
        canvas.drawPath(shoulders, filled ? fill : stroke);
    }
  }

  @override
  bool shouldRepaint(_ShellIconPainter old) =>
      old.tab != tab ||
      old.filled != filled ||
      old.flame != flame ||
      old.color != color;
}
