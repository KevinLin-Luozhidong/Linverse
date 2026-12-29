import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../auth/repository.dart' show AuthRepository;
import '../platform/image_attachment.dart';
import '../platform/local_storage.dart';
import '../platform/platform_adapter.dart';
import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/glass_input.dart';
import '../theme/tokens.dart';
import 'avatar_crop.dart';
import 'preferences.dart';
import 'repository.dart';
import 'settings_local.dart';

/// 个人中心 / 学习报告 / 设置：逐项对照原站
/// frontend/src/pages/{Profile,Report,Settings}.tsx + styles.css。
/// 原站数值（尺寸/颜色/圆角/间距/字号/按下缩放）直接抄在下面各处注释里。
///
/// 数据口径：统计/徽章/打卡/账号状态走可选接口 [ProfileStatsRepository]；
/// 设置整套（多账号/AI 接口/外观字体/存储/密码/关于）与头像上传走
/// [SettingsRepository] + 本机 [SettingsLocal]（原站 localStorage 同键）；
/// 未接入时按原站已有的加载失败态呈现，不自创话术、不造假数据。

class ProfileStats {
  const ProfileStats({
    required this.streakDays,
    required this.mistakeCount,
    this.masteredMistakeCount = 0,
    this.noteCount = 0,
    this.wordCount = 0,
    this.checkinDays = 0,
    this.recentCheckins = const [],
  });

  final int streakDays;
  final int mistakeCount;
  final int masteredMistakeCount;
  final int noteCount;
  final int wordCount;
  final int checkinDays;

  /// 最近打卡日期，`yyyy-MM-dd`，与原站 recentCheckins 同口径。
  final List<String> recentCheckins;
}

class ProfileBadge {
  const ProfileBadge(this.id, this.unlocked);
  final String id;
  final bool unlocked;
}

class ProfileAccountState {
  const ProfileAccountState({this.id, this.avatarUrl, this.passwordSet});
  final String? id;
  final String? avatarUrl;

  /// null = 还没查到（原站此时不显示设密码提示横幅）。
  final bool? passwordSet;
}

/// 可选接入面：统计 / 徽章 / 账号状态 / 打卡。未实现时走原站错误态。
abstract interface class ProfileStatsRepository {
  Future<ProfileStats> loadStats();
  Future<List<ProfileBadge>> loadBadges();
  Future<ProfileAccountState> loadAccountState();
  Future<void> checkin();
}

/// 学习建议：与原站 Report.tsx getSuggestions 逐条一致（最多 3 条）。
List<String> profileSuggestions(ProfileStats s) {
  final result = <String>[];
  if (s.streakDays == 0) {
    result.add('今天还没打卡，点一次每日打卡，开始攒连续天数');
  }
  if (s.mistakeCount >= 10) {
    result.add('攒了 ${s.mistakeCount} 道错题，花 10 分钟过一遍，比刷 50 道新题管用');
  }
  if (s.wordCount >= 20) {
    result.add('生词 ${s.wordCount} 个，词典页按记忆曲线复习一轮');
  }
  if (s.noteCount >= 5) {
    result.add('笔记 ${s.noteCount} 篇，周末花半小时整理成知识卡');
  }
  if (s.streakDays >= 7) {
    result.add('已经连续打卡 ${s.streakDays} 天，继续保持，7 天解锁七日连击徽章');
  }
  if (result.isEmpty) return ['数据还不够多，先去用一用，报告会越来越准'];
  return result.take(3).toList();
}

class ProfilePage extends StatefulWidget {
  const ProfilePage({
    super.key,
    required this.repository,
    required this.desktop,
    this.preferences,
    this.authRepository,
    this.view,
    this.platform = const PlatformAdapter(),
    this.localStorage,
    this.onMeViewChanged,
    this.active = true,
    this.settingsNonce = 0,
  });

  final ProfileRepository repository;

  /// 'settings' / 'report' 直达二级页，其余为个人中心主页。
  final String? view;

  /// 个人中心主页当前是否可见（原站 Profile 的 active prop：
  /// tab==='me' && meView==='profile'）。原站三视图常驻挂载只显隐，
  /// Profile/Report 从不重挂载；本页同理常驻，active 由假变真时
  /// 原地刷新资料/统计/密码状态（不清空已有统计，刷新失败保留旧值
  /// 只弹 toast，与原站 stats 在时错误块不出现的呈现一致）。
  final bool active;

  /// 设置重置计数（原站 App.tsx settingsKey）：外壳每次点「设置」
  /// 递增，本页只把设置子页重置回初级菜单并重读设置数据，
  /// 不整页重挂载（统计/打卡/草稿状态不丢）。
  final int settingsNonce;
  final AuthRepository? authRepository;
  final bool desktop;
  final ProfilePreferences? preferences;

  /// 选图（头像）；默认走平台实现，壳层未传时 Web 仍可真实选图。
  final PlatformAdapter platform;

  /// 本机键值存储；为空时用平台实现（Web 与原站共用 localStorage）。
  final LocalStorage? localStorage;

  /// 页内切换个人中心/设置/学习报告时通知外壳同步边栏子项高亮。
  final ValueChanged<String>? onMeViewChanged;

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

enum _MeView { profile, settings, report }

enum _SetView {
  menu,
  profile,
  accounts,
  ai,
  appearance,
  font,
  storage,
  about,
  password,
}

/// 关于页版本：原站 v{__APP_VERSION__}（frontend/package.json version，
/// 当前 0.5.0）。构建时可用 --dart-define=APP_VERSION=x.y.z 注入同步，
/// 默认值随原站发版更新。
const _appVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '0.5.0',
);

const _setTitles = {
  _SetView.menu: '设置',
  _SetView.profile: '个人资料',
  _SetView.accounts: '多账号',
  _SetView.ai: 'AI 接口',
  _SetView.appearance: '外观',
  _SetView.font: '字体大小',
  _SetView.storage: '存储空间',
  _SetView.about: '关于',
  _SetView.password: '密码',
};

class _BadgeDef {
  const _BadgeDef(
    this.icon,
    this.color,
    this.ids,
    this.name,
    this.desc,
    this.unlock,
    this.progress,
  );
  final IconData icon;
  final Color color;
  final List<String> ids;
  final String name;
  final String desc;
  final bool Function(ProfileStats) unlock;
  final String? Function(ProfileStats) progress;
}

// 徽章定义与原站 BADGE_DEFS 一致：后端 id 优先，数值阈值兜底。
final _badgeDefs = <_BadgeDef>[
  _BadgeDef(
    Icons.auto_awesome_outlined,
    const Color(0xff3b82f6),
    const ['first-mistake'],
    '初露锋芒',
    '完成第 1 道题',
    (s) => s.mistakeCount >= 1,
    (_) => null,
  ),
  _BadgeDef(
    Icons.local_fire_department_outlined,
    const Color(0xfff59e0b),
    const ['streak-7'],
    '七日连击',
    '连续打卡 7 天',
    (s) => s.streakDays >= 7,
    (s) => '${s.streakDays.clamp(0, 7)}/7',
  ),
  _BadgeDef(
    Icons.track_changes,
    const Color(0xff22c55e),
    const ['mistake-50'],
    '百题斩',
    '累计刷题 100 道',
    (s) => s.mistakeCount >= 100,
    (s) => '${s.mistakeCount.clamp(0, 100)}/100',
  ),
  _BadgeDef(
    Icons.menu_book_outlined,
    const Color(0xff3b82f6),
    const [],
    '错题猎手',
    '收集错题 20 道',
    (s) => s.mistakeCount >= 20,
    (s) => '${s.mistakeCount.clamp(0, 20)}/20',
  ),
  _BadgeDef(
    Icons.dark_mode_outlined,
    const Color(0xff94a3b8),
    const [],
    '夜之学者',
    '夜间学习 10 次',
    (_) => false,
    (_) => null,
  ),
  _BadgeDef(
    Icons.emoji_events_outlined,
    const Color(0xff94a3b8),
    const [],
    '登峰造极',
    '累计刷题 1000 道',
    (s) => s.mistakeCount >= 1000,
    (s) => '${s.mistakeCount.clamp(0, 1000)}/1000',
  ),
];

class _ProfilePageState extends State<ProfilePage>
    with SingleTickerProviderStateMixin {
  _MeView _meView = _MeView.profile;

  void _setMeView(_MeView view) {
    _meView = view;
    widget.onMeViewChanged?.call(view.name);
  }

  _SetView _sub = _SetView.menu;
  _SetView? _leaving;
  late final AnimationController _subAnim;
  double _subDragX = 0;
  Offset? _subDragStart;
  double _reportDragX = 0;
  Offset? _reportDragStart;

  bool _started = false;
  bool _signedOut = false;
  Profile? _profile;
  ProfileStats? _stats;
  List<ProfileBadge> _badges = const [];
  ProfileAccountState? _accountState;
  String? _statsError;
  bool _checkinDone = false;
  bool _checkinBusy = false;

  String _toastMsg = '';
  int _toastKey = 0;
  Timer? _toastTimer;
  Timer? _appearTimer;

  // 设置本机数据（原站 localStorage 同键）+ 当前账号
  late final SettingsLocal _local;
  String? _profileId;
  List<LocalProfile> _profiles = const [];
  int _settingsGen = 0; // 账号切换时旧回包作废（原站 cancelled 同款）

  // 头像上传
  bool _uploadingAvatar = false;
  String? _avatarUrlOverride;

  // 设置：个人资料 / 多账号
  final _displayName = TextEditingController(text: '学习者');
  bool _nameEdited = false;
  bool _savingName = false;
  final _newName = TextEditingController();
  final _findId = TextEditingController();
  final _findPw = TextEditingController();
  final _editingName = TextEditingController();
  String? _editingId;
  String? _delId;
  bool _addingProfile = false;
  bool _renameBusy = false;
  bool _findBusy = false;

  // 设置：AI 接口（Key/模型名按供应商分开存本机，见 SettingsLocal）
  String _provider = 'custom';
  bool _providerLoaded = false; // 设置读回来之前菜单行显示「加载中…」
  final _aiModel = TextEditingController();
  final _customName = TextEditingController(text: '智谱');
  final _endpoint = TextEditingController();
  String _lastEndpoint = ''; // 改地址推断名称时要跟旧地址比
  final _aiKey = TextEditingController();
  List<String>? _modelList;
  bool _loadingModels = false;
  bool _savingAi = false;

  // 设置：外观 / 字体（原站默认 跟随系统 / 标准）
  String _theme = 'system';
  String _fontSize = 'medium';

  // 设置：存储
  String _cacheMB = '0.0';
  bool _confirmClear = false;
  bool _confirmWipe = false;
  bool _wiping = false;
  final _wipePw = TextEditingController();

  // 设置：密码（状态读回来之前菜单行显示「加载中…」，原站 pwLoaded）
  bool _pwSet = false;
  bool _pwLoaded = false;
  bool _acctPwSet = false;
  bool _dangerSet = false;
  bool _signupAllow = true;
  final _newAcctPw = TextEditingController();
  final _curAcctPw = TextEditingController();
  final _oldDanger = TextEditingController();
  final _newDanger = TextEditingController();
  final _ownerVerifyPw = TextEditingController();
  final _signupPw = TextEditingController();
  final _newSitePw = TextEditingController();
  final _sitePwDanger = TextEditingController();
  bool _savingAcctPw = false;
  bool _clearingAcctPw = false;
  bool _savingDangerPw = false;
  bool _verifyingOwner = false;
  bool _togglingSignup = false;
  bool _savingSitePw = false;
  String _dangerPwErr = '';
  String _ownerVerifyErr = '';
  String _signupErr = '';
  String _sitePwErr = '';

  // 收藏

  ProfileStatsRepository? get _statsSource =>
      widget.repository is ProfileStatsRepository
      ? widget.repository as ProfileStatsRepository
      : null;

  SettingsRepository? get _settingsSource =>
      widget.repository is SettingsRepository
      ? widget.repository as SettingsRepository
      : null;

  /// 接口失败文案：后端原文优先，没有就用原站兜底文案。
  String _settingsErr(Object e, String fallback) =>
      e is SettingsFailure && e.message.isNotEmpty ? e.message : fallback;

  /// 所有者密码类报错翻译（原站 ownerPwErrorText 逐条一致）。
  String _ownerPwErrorText(Object e) {
    final msg = e is SettingsFailure ? e.message : '操作失败';
    final code = e is SettingsFailure ? e.code : '';
    if (msg.contains('15 分钟') ||
        code == 'pwchange_locked' ||
        code == 'owner_verify_locked') {
      return msg;
    }
    if (code == 'owner_password_invalid' ||
        msg.contains('所有者密码不对') ||
        msg.contains('所有者密码不正确') ||
        msg.contains('旧的所有者密码不对')) {
      return '所有者密码不对，请再试一次';
    }
    return msg;
  }

  @override
  void initState() {
    super.initState();
    _meView = switch (widget.view) {
      'settings' => _MeView.settings,
      'report' => _MeView.report,
      _ => _MeView.profile,
    };
    _subAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 320),
    );
    final prefs = widget.preferences;
    if (prefs != null) {
      _theme = switch (prefs.mode) {
        ThemeMode.system => 'system',
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
      };
      _fontSize = prefs.size.settingValue;
    }
    // 账号列表/名字先从本机缓存顶上（原站 getCachedProfiles），
    // 一打开就是对的，后端回来再刷新。
    _local = SettingsLocal(widget.localStorage ?? createLocalStorage());
    _profileId = _local.profileId;
    _profiles = _local.cachedProfiles();
    final me = _profiles.where((p) => p.id == _profileId).firstOrNull;
    if (me != null) _displayName.text = me.name;
    _customName.text = _local.customName();
    _cacheMB = _local.cacheMB();
    _displayName.addListener(() => _nameEdited = true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  @override
  void didUpdateWidget(ProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.view != widget.view) {
      final target = switch (widget.view) {
        'settings' => _MeView.settings,
        'report' => _MeView.report,
        _ => _MeView.profile,
      };
      // 页内切换会经 onMeViewChanged 同步回外壳再以 view 回传，
      // 那时 _meView 已经是 target，是回声不是外部导航，不重置子页
      // （点名字直达个人资料子页不能被回声打回初级菜单）。
      if (target != _meView) {
        _meView = target;
        if (target == _MeView.settings) _resetSettings();
      }
    }
    // 外壳点「设置」永远回初级菜单（原站 settingsKey 重挂载 Settings，
    // 这里只重置设置子页 + 重读设置，不整页重挂载丢统计状态）。
    if (oldWidget.settingsNonce != widget.settingsNonce &&
        _meView == _MeView.settings) {
      _resetSettings();
    }
    // 回到个人中心主页时原地刷新（原站 active 变 true 重拉密码状态；
    // 统计/资料一并原地刷新但不清空，失败保留旧值）。
    if (!oldWidget.active && widget.active && _started) {
      unawaited(_load(settings: false));
    }
    if (oldWidget.repository != widget.repository ||
        oldWidget.authRepository != widget.authRepository) {
      _load(reload: true);
    }
  }

  /// 设置子页重置回初级菜单并重读设置数据（原站 Settings 重挂载的
  /// 等价行为，范围只限设置本身）。
  void _resetSettings() {
    _sub = _SetView.menu;
    _leaving = null;
    _subDragX = 0;
    _cacheMB = _local.cacheMB(); // 原站 cacheMB 随 view 重算
    unawaited(_loadSettings());
  }

  @override
  void dispose() {
    _subAnim.dispose();
    _toastTimer?.cancel();
    _appearTimer?.cancel();
    for (final c in [
      _displayName,
      _newName,
      _findId,
      _findPw,
      _editingName,
      _aiModel,
      _customName,
      _endpoint,
      _aiKey,
      _wipePw,
      _newAcctPw,
      _curAcctPw,
      _oldDanger,
      _newDanger,
      _ownerVerifyPw,
      _signupPw,
      _newSitePw,
      _sitePwDanger,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _toast(String msg) {
    _toastTimer?.cancel();
    setState(() {
      _toastMsg = msg;
      _toastKey++;
    });
    // 原站 Toast 2 秒自动消失
    _toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _toastMsg = '');
    });
  }

  String _errText(Object e, String fallback) {
    if (e is ProfileUnavailable) return fallback;
    final text = e.toString().replaceFirst('Exception: ', '');
    return text.isEmpty ? fallback : text;
  }

  static String _todayKey() {
    final d = DateTime.now();
    return '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  /// [reload] 为真时先清空统计走骨架屏（重试/换仓库，原站 reloadKey
  /// effect 先 setStats(null)）；为假时原地刷新，旧统计保留到新数据
  /// 回来、失败也不清（原站 stats 在时错误块不出现）。
  /// [settings] 为假时不重读设置数据（active 刷新只刷资料/统计，
  /// 免得覆盖设置页未保存的外观/AI 字段；设置重读走 _resetSettings）。
  Future<void> _load({bool reload = false, bool settings = true}) async {
    final auth = widget.authRepository;
    if (auth != null && await auth.currentAccount() == null) {
      if (!mounted) return;
      // 原站 profileId 为空的呈现：名字「我」、无账号 ID 行、统计骨架屏、更多区照常
      setState(() {
        _signedOut = true;
        _profile = null;
        _stats = null;
        _badges = const [];
        _accountState = null;
        _statsError = null;
        _checkinDone = false;
      });
      if (settings) unawaited(_loadSettings());
      return;
    }
    if (!mounted) return;
    setState(() {
      _signedOut = false;
      if (reload) {
        _stats = null;
        _statsError = null;
      }
    });
    if (settings) unawaited(_loadSettings());
    final source = _statsSource;
    // 资料与统计独立请求（原站 getStats/listProfiles 各自成败互不影响）
    unawaited(
      widget.repository
          .load()
          .then((profile) {
            if (!mounted) return;
            setState(() {
              _profile = profile;
              if (!_nameEdited) {
                _displayName.text = profile.nickname;
                _nameEdited = false;
              }
            });
          })
          .catchError((Object _) {
            // 名字保持原站兜底（主页「我」/ 设置「学习者」），不弹自创话术
          }),
    );
    if (source == null) {
      // 统计未接入：原站加载失败态（原因常驻 + 重试 + 先打卡）
      setState(() {
        _statsError = '加载失败';
      });
      return;
    }
    unawaited(
      source
          .loadBadges()
          .then((badges) {
            if (mounted) setState(() => _badges = badges);
          })
          .catchError((Object _) {}),
    );
    unawaited(
      source
          .loadAccountState()
          .then((state) {
            if (!mounted) return;
            setState(() {
              _accountState = state;
              if (state.passwordSet != null) _acctPwSet = state.passwordSet!;
              if (_profileId == null && state.id != null) {
                _profileId = state.id;
              }
            });
          })
          .catchError((Object _) {}),
    );
    try {
      final stats = await source.loadStats();
      if (!mounted) return;
      setState(() {
        _stats = stats;
        _statsError = null;
        if (stats.recentCheckins.contains(_todayKey())) _checkinDone = true;
      });
    } catch (e) {
      if (!mounted) return;
      final msg = _errText(e, '加载失败');
      _toast(msg);
      setState(() {
        _statsError = msg;
      });
    }
  }

  Future<void> _doCheckin() async {
    if (_checkinBusy || _checkinDone) return;
    final source = _statsSource;
    if (source == null || _signedOut) {
      _toast('打卡失败');
      return;
    }
    // 乐观更新（与原站同款）：点了立刻变「✓ 今日已打卡」+ 统计先 +1，
    // 不等接口回来（冷启动时接口要几秒，以前按钮一直停在「打卡中…」）；
    // 接口失败回滚按钮与统计并按原站文案提示。连续天数口径：今天未打卡时
    // 后端 streak 从昨天数，所以乐观值 = streak+1（0 变 1）。
    final prevStats = _stats;
    final today = _todayKey();
    setState(() {
      _checkinBusy = true;
      _checkinDone = true;
      if (prevStats != null) {
        _stats = ProfileStats(
          streakDays: prevStats.streakDays + 1,
          mistakeCount: prevStats.mistakeCount,
          masteredMistakeCount: prevStats.masteredMistakeCount,
          noteCount: prevStats.noteCount,
          wordCount: prevStats.wordCount,
          checkinDays: prevStats.checkinDays + 1,
          recentCheckins: prevStats.recentCheckins.contains(today)
              ? prevStats.recentCheckins
              : [...prevStats.recentCheckins, today],
        );
      }
    });
    try {
      await source.checkin();
      if (!mounted) return;
      _toast('打卡成功');
      // 打完立刻重拉统计，连续天数和 7 天圆点当场点亮（原站同款）
      unawaited(
        source
            .loadStats()
            .then((stats) {
              if (mounted) {
                setState(() {
                  _stats = stats;
                  _statsError = null;
                });
              }
            })
            .catchError((Object _) {}),
      );
    } catch (e) {
      // 回滚乐观更新，按钮回到可打卡状态（原站失败文案提示）
      if (mounted) {
        setState(() {
          _checkinDone = false;
          _stats = prevStats;
        });
        _toast(_errText(e, '打卡失败'));
      }
    } finally {
      if (mounted) setState(() => _checkinBusy = false);
    }
  }

  // ================= 设置数据（Settings.tsx 逻辑逐项移植） =================

  /// 外观即时生效（原站 applyAppearance 写 html 属性，CSS 变量自动切换；
  /// 这里写 preferences，MaterialApp themeMode/字号随之切换，
  /// 跟随系统时系统深浅变化自动跟随）。
  void _applyAppearance(String fontSize, String theme) {
    final prefs = widget.preferences;
    if (prefs == null) return;
    prefs.setMode(switch (theme) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    });
    prefs.setSize(FontSize.fromSetting(fontSize));
  }

  void _changeAppearance(String fontSize, String theme) {
    setState(() {
      _fontSize = fontSize;
      _theme = theme;
    });
    _applyAppearance(fontSize, theme);
    final pid = _profileId;
    if (pid == null) return;
    // 防抖：300ms 内连点只发最后一次保存（原站同款）
    _appearTimer?.cancel();
    _appearTimer = Timer(const Duration(milliseconds: 300), () async {
      final source = _settingsSource;
      if (source == null) {
        if (mounted) _toast('保存失败');
        return;
      }
      try {
        await source.saveSettings(pid, {'fontSize': fontSize, 'theme': theme});
        if (mounted) _toast('已保存');
      } catch (e) {
        // 别吞后端原文（原站同款注释）
        if (mounted) _toast(_settingsErr(e, '保存失败'));
      }
    });
  }

  /// 读账号列表 + 设置 + 密码状态（原站挂载 effect + 状态 effect 合并）。
  Future<void> _loadSettings() async {
    final source = _settingsSource;
    final gen = ++_settingsGen;
    bool stale() => !mounted || gen != _settingsGen;
    if (source == null) {
      // 接口未接入：与原站请求失败后的呈现一致（加载中结束、初始值）
      if (mounted) {
        setState(() {
          _pwLoaded = true;
          _providerLoaded = true;
        });
      }
      return;
    }
    unawaited(
      source
          .sitePasswordSet()
          .then((value) {
            if (!stale()) {
              setState(() {
                _pwSet = value;
                _pwLoaded = true;
              });
            }
          })
          .catchError((Object _) {
            if (!stale()) setState(() => _pwLoaded = true);
          }),
    );
    unawaited(
      source
          .dangerPasswordSet()
          .then((value) {
            if (!stale()) setState(() => _dangerSet = value);
          })
          .catchError((Object _) {}),
    );
    unawaited(
      source
          .signupAllowed()
          .then((value) {
            if (!stale()) setState(() => _signupAllow = value);
          })
          .catchError((Object _) {}),
    );
    final pid = await source.currentProfileId() ?? _local.profileId;
    if (stale()) return;
    if (pid != _profileId) setState(() => _profileId = pid);
    if (pid == null) {
      // 原站无账号分支：Key/模型名读 custom 本机值，直接标记已加载
      setState(() {
        _aiKey.text = _local.aiKey('custom', null);
        _aiModel.text = _local.aiModel('custom', null);
        _providerLoaded = true;
      });
      return;
    }
    unawaited(
      source
          .accountPasswordSet(pid)
          .then((value) {
            if (!stale()) setState(() => _acctPwSet = value);
          })
          .catchError((Object _) {}),
    );
    unawaited(_reloadProfiles(gen: gen));
    try {
      final s = await source.loadSettings(pid);
      if (stale()) return;
      // GPT 是内置默认，设置页只管自填 Key 的供应商：gpt 映射到智谱栏显示
      final rawPv = s.aiProvider != null && s.aiProvider != 'demo'
          ? s.aiProvider!
          : 'custom';
      final pv = rawPv == 'gpt' || rawPv == 'builtin' ? 'custom' : rawPv;
      _local.seedCustomModel(pid, s.aiModel, s.aiEndpoint);
      setState(() {
        _fontSize = (s.fontSize?.isNotEmpty ?? false) ? s.fontSize! : 'medium';
        _theme = (s.theme?.isNotEmpty ?? false) ? s.theme! : 'system';
        _provider = pv;
        _aiKey.text = _local.aiKey(pv, pid);
        _aiModel.text = _local.aiModel(pv, pid);
        _endpoint.text = s.aiEndpoint ?? '';
        _lastEndpoint = _endpoint.text;
        _customName.text = _local.customName(s.aiEndpoint ?? '');
        _providerLoaded = true;
      });
      _applyAppearance(_fontSize, _theme);
    } catch (_) {
      if (!stale()) setState(() => _providerLoaded = true);
    }
  }

  Future<void> _reloadProfiles({int? gen}) async {
    final source = _settingsSource;
    if (source == null) return;
    try {
      final current = await source.fetchProfiles();
      if (!mounted || (gen != null && gen != _settingsGen)) return;
      final list = _local.mergeProfiles([
        for (final p in current)
          LocalProfile(id: p.id, name: p.name, avatarUrl: p.avatarUrl),
      ]);
      setState(() {
        _profiles = list;
        final me = list.where((p) => p.id == _profileId).firstOrNull;
        if (me != null && !_nameEdited) {
          _displayName.text = me.name;
          _nameEdited = false;
        }
      });
    } catch (_) {
      // 原站 listProfiles 失败静默，保留本机缓存列表
    }
  }

  /// 切换当前账号（原站 onProfileChange：换 pid 后各页按新账号重拉）。
  Future<void> _onProfileChange(String id) async {
    final source = _settingsSource;
    _local.setProfileId(id);
    if (source != null) {
      await source.switchProfile(id, _local.profileToken(id));
    }
    if (!mounted) return;
    setState(() {
      _profileId = id;
      _profile = null;
      _stats = null;
      _badges = const [];
      _accountState = null;
      _statsError = null;
      _checkinDone = false;
      _avatarUrlOverride = null;
      _nameEdited = false;
      _editingId = null;
      _delId = null;
      _modelList = null;
      final me = _profiles.where((p) => p.id == id).firstOrNull;
      if (me != null) {
        _displayName.text = me.name;
        _nameEdited = false;
      }
    });
    await _load(reload: true);
  }

  Future<void> _saveDisplayName() async {
    final pid = _profileId;
    final source = _settingsSource;
    if (pid == null || _savingName) return;
    setState(() => _savingName = true);
    final name = _displayName.text.trim().isEmpty
        ? '学习者'
        : _displayName.text.trim();
    try {
      if (source == null) throw const SettingsFailure('保存失败');
      final updated = await source.renameProfile(
        pid,
        name,
        token: _local.profileToken(pid),
      );
      _local.rememberProfiles([
        LocalProfile(
          id: updated.id,
          name: updated.name,
          avatarUrl: updated.avatarUrl,
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _displayName.text = name;
        _nameEdited = false;
        _profiles = _local.cachedProfiles();
        final profile = _profile;
        if (profile != null) {
          _profile = Profile(
            nickname: name,
            username: profile.username,
            email: profile.email,
            report: profile.report,
            favorites: profile.favorites,
          );
        }
      });
      _toast('已保存');
    } catch (e) {
      if (mounted) _toast(_settingsErr(e, '保存失败'));
    } finally {
      if (mounted) setState(() => _savingName = false);
    }
  }

  Future<void> _addProfile() async {
    final name = _newName.text.trim();
    if (name.isEmpty) {
      _toast('先输入名字');
      return;
    }
    if (_addingProfile) return;
    setState(() => _addingProfile = true);
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('创建失败');
      final created = await source.createProfile(name);
      _local.rememberProfiles([
        LocalProfile(
          id: created.id,
          name: created.name,
          avatarUrl: created.avatarUrl,
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _newName.clear();
        _profiles = _local.cachedProfiles();
      });
      await _onProfileChange(created.id); // 新建后直接切换过去（原站同款）
    } catch (e) {
      if (mounted) _toast(_settingsErr(e, '创建失败'));
    } finally {
      if (mounted) setState(() => _addingProfile = false);
    }
  }

  /// 换设备恢复：账号 ID + 账号密码登录，失败保持本机原账号不变。
  Future<void> _doFind() async {
    final id = _findId.text.trim();
    final password = _findPw.text.trim();
    if (id.isEmpty || password.isEmpty) {
      _toast('请输入账号 ID 和账号密码');
      return;
    }
    if (_findBusy) return;
    setState(() => _findBusy = true);
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('找回失败');
      final restored = await source.restoreProfile(id, password);
      _local.rememberProfiles([
        LocalProfile(
          id: restored.id,
          name: restored.name,
          avatarUrl: restored.avatarUrl,
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _findId.clear();
        _findPw.clear();
        _profiles = _local.cachedProfiles();
      });
      await _onProfileChange(restored.id);
      if (mounted) _toast('账号恢复成功');
    } catch (e) {
      if (mounted) _toast(_settingsErr(e, '找回失败'));
    } finally {
      if (mounted) setState(() => _findBusy = false);
    }
  }

  Future<void> _doRename(String id) async {
    final name = _editingName.text.trim();
    if (name.isEmpty) {
      setState(() => _editingId = null);
      return;
    }
    if (_renameBusy) return;
    setState(() => _renameBusy = true);
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('改名失败');
      final updated = await source.renameProfile(
        id,
        name,
        token: _local.profileToken(id),
      );
      _local.rememberProfiles([
        LocalProfile(
          id: updated.id,
          name: updated.name,
          avatarUrl: updated.avatarUrl,
        ),
      ]);
      if (!mounted) return;
      setState(() {
        _editingId = null;
        _profiles = _local.cachedProfiles();
        if (id == _profileId && !_nameEdited) {
          _displayName.text = name;
          _nameEdited = false;
        }
      });
      unawaited(_reloadProfiles());
      _toast('已保存');
    } catch (e) {
      if (mounted) _toast(_settingsErr(e, '改名失败'));
    } finally {
      if (mounted) setState(() => _renameBusy = false);
    }
  }

  /// 只从本设备移除：不删服务端账号和数据（原站 doDelete）。
  void _doDelete(String id) {
    if (_delId != id) {
      setState(() => _delId = id);
      return;
    }
    if (_profiles.length <= 1) {
      _toast('至少保留一个账号');
      setState(() => _delId = null);
      return;
    }
    _local.removeProfileFromDevice(id);
    setState(() {
      _delId = null;
      _profiles = _local.cachedProfiles();
    });
    if (id == _profileId) {
      // 移除的是当前账号就切到第一个
      unawaited(_onProfileChange(_profiles.first.id));
    } else {
      unawaited(_reloadProfiles());
    }
  }

  /// 保存 AI 设置：Key/模型名写本机，其余写后端（原站 saveAi）。
  /// 返回是否存上：选择模型时要先把接口地址存到后端再拉列表。
  Future<bool> _saveAi() async {
    final pid = _profileId;
    if (pid == null || _savingAi) return false;
    if (!_providerLoaded) {
      _toast('设置还在加载，稍等一下再保存');
      return false;
    }
    setState(() => _savingAi = true);
    _local.setAiKey(_aiKey.text.trim(), _provider, pid);
    _local.setAiModel(_aiModel.text.trim(), _provider, pid);
    if (_provider == 'custom') {
      _local.setCustomName(
        _customName.text != SettingsLocal.deriveCustomName(_endpoint.text)
            ? _customName.text
            : '',
      );
    }
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('保存失败');
      await source.saveSettings(pid, {
        'aiProvider': _provider,
        // 后端 aiModel 只存智谱的模型名（老版本兼容兜底），原站同款
        if (_provider == 'custom') 'aiModel': _aiModel.text.trim(),
        if (_provider == 'custom') 'aiEndpoint': _endpoint.text.trim(),
      });
      _local.setCurrentModel(_provider, pid, manual: true);
      if (_provider == 'custom') {
        _local.setCustomModelOrigin(
          SettingsLocal.customModelOriginKey(pid, _endpoint.text),
        );
      }
      if (mounted) _toast('已保存');
      return true;
    } catch (e) {
      if (mounted) _toast(_settingsErr(e, '保存失败'));
      return false;
    } finally {
      if (mounted) setState(() => _savingAi = false);
    }
  }

  void _switchProvider(String next) {
    if (next == _provider) return;
    // 设置还没读回来时别切：框里还是空值，切过去会把已存的名字清掉
    if (!_providerLoaded) return;
    final pid = _profileId;
    _local.setAiKey(_aiKey.text.trim(), _provider, pid);
    _local.setAiModel(_aiModel.text.trim(), _provider, pid);
    if (_provider == 'custom') {
      _local.setCustomName(
        _customName.text != SettingsLocal.deriveCustomName(_endpoint.text)
            ? _customName.text
            : '',
      );
    }
    setState(() {
      _provider = next;
      _aiKey.text = _local.aiKey(next, pid);
      _aiModel.text = _local.aiModel(next, pid);
      _modelList = null;
      if (next == 'custom') {
        _customName.text = _local.customName(_endpoint.text);
      }
    });
  }

  /// 选择模型：实时从供应商拉取（原站按钮逻辑逐项一致）。
  Future<void> _toggleModelList() async {
    if (_modelList != null) {
      setState(() => _modelList = null);
      return;
    }
    final pid = _profileId;
    if (_aiKey.text.trim().isNotEmpty) {
      _local.setAiKey(_aiKey.text.trim(), _provider, pid);
    }
    if (_provider == 'custom') {
      if (_endpoint.text.trim().isEmpty) {
        _toast('先填接口地址');
        return;
      }
      if (!await _saveAi()) {
        if (mounted) _toast('地址没存上，先检查网络再试');
        return;
      }
    }
    final provider = _provider; // 回包时核对供应商/账号没变
    setState(() => _loadingModels = true);
    try {
      final source = _settingsSource;
      if (source == null || pid == null) {
        throw const SettingsFailure('拉取失败');
      }
      final list = await source.listModels(
        provider: provider,
        profileId: pid,
        aiKey: _local.aiKey(provider, pid),
      );
      if (!mounted || provider != _provider || pid != _profileId) return;
      // 当前模型名即使不在列表里也放第一行，别把它选没了
      final current = _local.aiModel(provider, pid);
      setState(() {
        _modelList = current.isNotEmpty && !list.contains(current)
            ? [current, ...list]
            : list;
      });
      if (list.isEmpty) _toast('没拉到模型列表，检查 Key 是否有效');
    } catch (e) {
      if (mounted && provider == _provider && pid == _profileId) {
        _toast(_settingsErr(e, '拉取失败'));
      }
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  void _clearCache() {
    if (!_confirmClear) {
      setState(() => _confirmClear = true);
      return;
    }
    _local.clearCache(_profileId);
    setState(() {
      _confirmClear = false;
      _cacheMB = _local.cacheMB();
    });
    _toast('已清理');
  }

  Future<void> _wipeAll() async {
    if (!_confirmWipe) {
      setState(() => _confirmWipe = true);
      return;
    }
    final danger = _wipePw.text.trim();
    if (danger.isEmpty) {
      _toast('请输入所有者密码');
      return;
    }
    if (_wiping) return;
    setState(() {
      _wiping = true;
      _confirmWipe = false;
    });
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('清空失败');
      await source.wipeAll(danger);
      await source.clearSession();
      _local.clearProfileId();
      _local.clearProfileAuth();
      _local.setOwnerToken('');
      if (!mounted) return;
      setState(() => _wipePw.clear());
      _toast('已清空，重新开始');
      // 原站 900ms 后整页刷新；这里重置到个人中心并按无账号重拉
      Timer(const Duration(milliseconds: 900), () {
        if (!mounted) return;
        setState(() {
          _profileId = null;
          _profiles = const [];
          _profile = null;
          _stats = null;
          _accountState = null;
          _avatarUrlOverride = null;
          _setMeView(_MeView.profile);
          _sub = _SetView.menu;
          _cacheMB = _local.cacheMB();
        });
        unawaited(_load(reload: true));
      });
    } catch (e) {
      if (mounted) _toast(_settingsErr(e, '清空失败'));
    } finally {
      if (mounted) setState(() => _wiping = false);
    }
  }

  /// 进密码子页刷新状态（原站 view==='password' effect）。
  void _refreshPasswordStatus() {
    final source = _settingsSource;
    if (source == null) return;
    unawaited(
      source
          .sitePasswordSet()
          .then((value) {
            if (mounted) {
              setState(() {
                _pwSet = value;
                _pwLoaded = true;
              });
            }
          })
          .catchError((Object _) {}),
    );
    final pid = _profileId;
    if (pid != null) {
      unawaited(
        source
            .accountPasswordSet(pid)
            .then((value) {
              if (mounted) setState(() => _acctPwSet = value);
            })
            .catchError((Object _) {}),
      );
    }
  }

  Future<void> _saveSitePw() async {
    final password = _newSitePw.text.trim();
    if (password.length < 8) {
      _toast('密码至少 8 位');
      return;
    }
    if (_pwSet && _sitePwDanger.text.trim().isEmpty) {
      _toast('请输入所有者密码');
      return;
    }
    if (_savingSitePw) return;
    setState(() {
      _sitePwErr = '';
      _savingSitePw = true;
    });
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('设置失败');
      await source.setSitePassword(
        password,
        dangerPassword: _pwSet ? _sitePwDanger.text.trim() : null,
      );
      _local.storage.write('linverse.sitePwSet', '1');
      if (!mounted) return;
      final wasSet = _pwSet;
      setState(() {
        _pwSet = true;
        _newSitePw.clear();
        _sitePwDanger.clear();
      });
      _toast(wasSet ? '访问密码已修改，记得告诉朋友新密码' : '访问密码已设置，朋友打开网址要先输这个密码');
    } catch (e) {
      if (mounted) {
        setState(() => _sitePwErr = _ownerPwErrorText(e));
        _toast(_settingsErr(e, '设置失败'));
      }
    } finally {
      if (mounted) setState(() => _savingSitePw = false);
    }
  }

  Future<void> _saveAcctPw() async {
    final pid = _profileId;
    if (pid == null) return;
    final password = _newAcctPw.text.trim();
    if (password.length < 8) {
      _toast('密码至少 8 位');
      return;
    }
    if (_acctPwSet && _curAcctPw.text.trim().isEmpty) {
      _toast('请输入当前密码');
      return;
    }
    if (_savingAcctPw) return;
    setState(() => _savingAcctPw = true);
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('设置失败');
      final passwordSet = await source.setAccountPassword(
        pid,
        password,
        currentPassword: _acctPwSet ? _curAcctPw.text.trim() : null,
      );
      if (!mounted) return;
      final wasSet = _acctPwSet;
      setState(() {
        _acctPwSet = passwordSet;
        _newAcctPw.clear();
        _curAcctPw.clear();
        final state = _accountState;
        if (state != null) {
          _accountState = ProfileAccountState(
            id: state.id,
            avatarUrl: state.avatarUrl,
            passwordSet: passwordSet,
          );
        }
      });
      _toast(wasSet ? '账号密码已修改' : '账号密码已设置，换设备时用账号 ID 加密码就能登录');
    } catch (e) {
      if (mounted) _toast(_settingsErr(e, '设置失败'));
    } finally {
      if (mounted) setState(() => _savingAcctPw = false);
    }
  }

  Future<void> _clearAcctPw() async {
    final pid = _profileId;
    if (pid == null) return;
    if (_acctPwSet && _curAcctPw.text.trim().isEmpty) {
      _toast('请输入当前密码');
      return;
    }
    if (_clearingAcctPw) return;
    setState(() => _clearingAcctPw = true);
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('清除失败');
      final passwordSet = await source.setAccountPassword(
        pid,
        '',
        currentPassword: _curAcctPw.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _acctPwSet = passwordSet;
        _newAcctPw.clear();
        _curAcctPw.clear();
        final state = _accountState;
        if (state != null) {
          _accountState = ProfileAccountState(
            id: state.id,
            avatarUrl: state.avatarUrl,
            passwordSet: passwordSet,
          );
        }
      });
      _toast('账号密码已清除');
    } catch (e) {
      if (mounted) _toast(_settingsErr(e, '清除失败'));
    } finally {
      if (mounted) setState(() => _clearingAcctPw = false);
    }
  }

  Future<void> _verifyOwner() async {
    final password = _ownerVerifyPw.text.trim();
    if (password.isEmpty) {
      _toast('请输入所有者密码');
      return;
    }
    if (_verifyingOwner) return;
    setState(() {
      _ownerVerifyErr = '';
      _verifyingOwner = true;
    });
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('所有者验证失败');
      final token = await source.verifyOwner(password);
      _local.setOwnerToken(token);
      if (!mounted) return;
      setState(() => _ownerVerifyPw.clear());
      _toast('所有者验证通过，管理权限 30 分钟有效');
    } catch (e) {
      if (mounted) {
        setState(() => _ownerVerifyErr = _ownerPwErrorText(e));
        _toast(_settingsErr(e, '所有者验证失败'));
      }
    } finally {
      if (mounted) setState(() => _verifyingOwner = false);
    }
  }

  Future<void> _toggleSignup() async {
    final password = _signupPw.text.trim();
    if (password.isEmpty) {
      _toast('请输入所有者密码');
      return;
    }
    if (_togglingSignup) return;
    setState(() {
      _signupErr = '';
      _togglingSignup = true;
    });
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('设置失败');
      final allow = await source.setSignupAllowed(!_signupAllow, password);
      if (!mounted) return;
      setState(() {
        _signupAllow = allow;
        _signupPw.clear();
      });
      _toast(allow ? '已允许新账号注册' : '已关闭新账号注册，新设备打不开了');
    } catch (e) {
      if (mounted) {
        setState(() => _signupErr = _ownerPwErrorText(e));
        _toast(_settingsErr(e, '设置失败'));
      }
    } finally {
      if (mounted) setState(() => _togglingSignup = false);
    }
  }

  Future<void> _saveDangerPw() async {
    if (!_pwSet) {
      _toast('请先设置访问密码，再设置所有者密码');
      return;
    }
    final password = _newDanger.text.trim();
    if (password.length < 8) {
      _toast('密码至少 8 位');
      return;
    }
    if (_savingDangerPw) return;
    setState(() {
      _dangerPwErr = '';
      _savingDangerPw = true;
    });
    try {
      final source = _settingsSource;
      if (source == null) throw const SettingsFailure('设置失败');
      await source.setDangerPassword(
        password,
        oldPassword: _dangerSet ? _oldDanger.text.trim() : null,
      );
      _local.setOwnerToken('');
      if (!mounted) return;
      final wasSet = _dangerSet;
      setState(() {
        _dangerSet = true;
        _oldDanger.clear();
        _newDanger.clear();
      });
      _toast(wasSet ? '所有者密码已修改' : '所有者密码已设置：清空数据时必须输对它');
    } catch (e) {
      if (mounted) {
        setState(() => _dangerPwErr = _ownerPwErrorText(e));
        _toast(_settingsErr(e, '设置失败'));
      }
    } finally {
      if (mounted) setState(() => _savingDangerPw = false);
    }
  }

  /// 换头像：选图 → 裁剪（可直接用原图）→ 上传 → 存到账号上
  /// （原站 Profile.tsx changeAvatar/onCropDone）。
  Future<void> _changeAvatar() async {
    if (_uploadingAvatar) return;
    final pid = _profileId;
    if (pid == null) return;
    final PickedFile? file;
    try {
      file = await widget.platform.pickFile();
    } on ImageProblem catch (e) {
      _toast(e.message);
      return;
    } catch (_) {
      _toast('上传失败');
      return;
    }
    if (file == null || !mounted) return;
    final ImageAttachment image;
    try {
      image = ImageAttachment.fromFile(file);
    } on ImageProblem catch (e) {
      _toast(e.message);
      return;
    }
    final result = await Navigator.push<AvatarCropResult>(
      context,
      MaterialPageRoute(builder: (_) => AvatarCropPage(image: image)),
    );
    if (result == null || !mounted) return;
    final source = _settingsSource;
    if (source == null) {
      _toast('上传失败');
      return;
    }
    setState(() => _uploadingAvatar = true);
    try {
      final ext = switch (result.mimeType) {
        'image/png' => 'png',
        'image/gif' => 'gif',
        'image/webp' => 'webp',
        _ => 'jpg',
      };
      final url = await source.uploadImage(
        result.bytes,
        filename: 'avatar.$ext',
        mimeType: result.mimeType,
      );
      final updated = await source.setAvatar(pid, url);
      _local.rememberProfiles([
        LocalProfile(id: pid, name: updated.name, avatarUrl: url),
      ]);
      _local.storage.write('linverse.cache.$pid.avatar', url);
      if (!mounted) return;
      setState(() {
        _avatarUrlOverride = url;
        _profiles = _local.cachedProfiles();
      });
      _toast('头像已更换');
    } catch (e) {
      if (mounted) _toast(_settingsErr(e, '上传失败'));
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  // ---- 个人中心二级导航（原站 App.tsx meView） ----
  void _openSettings([_SetView sub = _SetView.menu]) {
    setState(() {
      _setMeView(_MeView.settings);
      _sub = sub;
      _leaving = null;
      _subDragX = 0;
      _cacheMB = _local.cacheMB(); // 原站 cacheMB 随 view 重算
    });
    if (sub == _SetView.password) _refreshPasswordStatus();
    // 点「设置」永远回到初级菜单；点名字/密码横幅直达子页（推入动画）
    if (sub != _SetView.menu) _subAnim.forward(from: 0);
  }

  void _goSub(_SetView sub) {
    setState(() {
      _leaving = null;
      _sub = sub;
      _subDragX = 0;
      _cacheMB = _local.cacheMB();
    });
    if (sub == _SetView.password) _refreshPasswordStatus();
    _subAnim.forward(from: 0); // pushIn 0.32s var(--ease)
  }

  void _goBackSub() {
    if (_sub == _SetView.menu) {
      setState(() => _setMeView(_MeView.profile));
      return;
    }
    final leaving = _sub;
    setState(() {
      _leaving = leaving;
      _sub = _SetView.menu;
      _subDragX = 0;
    });
    // popOutFrom 0.35s：从当前位置向右滑出，露出底下菜单
    _subAnim.duration = const Duration(milliseconds: 350);
    _subAnim.reverse().whenComplete(() {
      _subAnim.duration = const Duration(milliseconds: 320);
      if (mounted) setState(() => _leaving = null);
    });
  }

  bool _badgeUnlocked(_BadgeDef b, ProfileStats s) =>
      b.ids.any((id) => _badges.any((x) => x.id == id && x.unlocked)) ||
      b.unlock(s);

  @override
  Widget build(BuildContext context) {
    final pal = _Pal.of(context);
    final width = MediaQuery.sizeOf(context).width;
    final page = switch (_meView) {
      _MeView.profile => _profileHome(pal, width),
      _MeView.settings => _settings(pal, width),
      _MeView.report => _report(pal, width),
    };
    return Stack(
      fit: StackFit.expand,
      children: [
        const GlassBackground(),
        page,
        if (_toastMsg.isNotEmpty)
          Positioned(
            // .toast bottom: tab-h + 28；桌面 28
            bottom: width >= Tokens.desktop ? 28 : Tokens.tabHeight + 28,
            left: 0,
            right: 0,
            child: Center(
              child: _ToastBubble(msg: _toastMsg, key: ValueKey(_toastKey)),
            ),
          ),
      ],
    );
  }

  // ================= 个人中心主页（Profile.tsx） =================
  Widget _profileHome(_Pal pal, double width) {
    final desktop = width >= Tokens.desktop;
    final name = _profile?.nickname ?? '我';
    final accountId = _accountState?.id;
    return SingleChildScrollView(
      // .me-sec padding 18/16/90；桌面 max-width 880、padding 28/24/56
      padding: desktop
          ? const EdgeInsets.fromLTRB(24, 28, 24, 56)
          : const EdgeInsets.fromLTRB(16, 18, 16, 90),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: desktop ? 880 : double.infinity,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _meTop(pal, name, desktop),
              if (accountId != null && accountId.isNotEmpty) ...[
                const SizedBox(height: 14),
                _idRow(pal, accountId),
              ] else
                const SizedBox(height: 14),
              if (_accountState?.passwordSet == false) ...[
                // 没设账号密码才提示（原站横幅，marginTop 10 在 idrow 之后）
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: pal.blueSoft,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text.rich(
                    TextSpan(
                      text: '给账号设个密码，换设备时用账号 ID 加密码就能登录',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.6,
                        color: pal.colors.ink2,
                      ),
                      children: [
                        WidgetSpan(
                          child: GestureDetector(
                            onTap: () => _openSettings(_SetView.password),
                            child: Text(
                              ' 去设置账号密码',
                              style: TextStyle(
                                fontSize: 13,
                                height: 1.6,
                                color: pal.colors.blue,
                                decoration: TextDecoration.underline,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
              ],
              if (_stats != null)
                _statsContent(pal, _stats!, desktop)
              else if (_statsError != null && !_signedOut)
                _loadError(pal, _statsError!)
              else
                _statsSkeleton(pal),
              // 更多：设置 / 学习报告（我的收藏在 AI 助手抽屉，原站主页没有）
              _secTitle(pal, '更多'),
              _GlassCard(
                radius: 20,
                child: Column(
                  children: [
                    _Row(
                      pal: pal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 15,
                      ),
                      sqSize: 36,
                      sqRadius: 11,
                      sqColors: _sqGray,
                      icon: Icons.settings_outlined,
                      iconSize: 20,
                      label: '设置',
                      onTap: () => _openSettings(),
                    ),
                    Divider(height: 1, thickness: 1, color: pal.colors.line),
                    _Row(
                      pal: pal,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 15,
                      ),
                      sqSize: 36,
                      sqRadius: 11,
                      sqColors: _sqBlue,
                      icon: Icons.bar_chart,
                      iconSize: 20,
                      label: '学习报告',
                      onTap: () => setState(() => _setMeView(_MeView.report)),
                    ),
                  ],
                ),
              ),
              // InstallCard 是 PWA 专属，已批准不搬（P-41）
            ],
          ),
        ),
      ),
    );
  }

  Widget _meTop(_Pal pal, String name, bool desktop) {
    final avatarUrl = _avatarUrlOverride ?? _accountState?.avatarUrl;
    // .me-top 渐变横幅 120deg #2563eb→#7c3aed 62%→#c026d3 125%，padding 20/18（桌面 26/28）
    return Container(
      padding: desktop
          ? const EdgeInsets.symmetric(horizontal: 28, vertical: 26)
          : const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(desktop ? 24 : 22),
        gradient: const LinearGradient(
          begin: Alignment(-0.87, -0.5),
          end: Alignment(0.87, 0.5),
          colors: [Color(0xff2563eb), Color(0xff7c3aed), Color(0xffc026d3)],
          stops: [0, 0.62, 1],
        ),
        boxShadow: const [
          BoxShadow(
            color: Color.fromRGBO(99, 102, 241, .34),
            offset: Offset(0, 14),
            blurRadius: 30,
          ),
        ],
      ),
      child: Stack(
        children: [
          // .me-top::after 右上光晕圆
          Positioned(
            right: -46,
            top: -70,
            child: Container(
              width: 190,
              height: 190,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    Color.fromRGBO(255, 255, 255, .34),
                    Color.fromRGBO(255, 255, 255, 0),
                  ],
                  stops: [0, 0.68],
                ),
              ),
            ),
          ),
          Row(
            children: [
              Semantics(
                button: true,
                label: '更换头像',
                child: GestureDetector(
                  // 上传中不可再点、整体 opacity .6（原站 me-avatar）
                  onTap: _uploadingAvatar ? null : _changeAvatar,
                  child: Opacity(
                    opacity: _uploadingAvatar ? 0.6 : 1,
                    child: Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: pal.avatarBg,
                        border: Border.all(
                          color: const Color.fromRGBO(255, 255, 255, .9),
                          width: 3,
                        ),
                        boxShadow: const [
                          BoxShadow(
                            color: Color.fromRGBO(15, 27, 45, .3),
                            offset: Offset(0, 8),
                            blurRadius: 18,
                          ),
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      alignment: Alignment.center,
                      child: avatarUrl != null && avatarUrl.isNotEmpty
                          ? Image.network(
                              avatarUrl,
                              width: 76,
                              height: 76,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => _avatarChar(pal, name),
                            )
                          : _uploadingAvatar
                          ? const _Spin()
                          : _avatarChar(pal, name),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '个人中心',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: Color.fromRGBO(255, 255, 255, .85),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Semantics(
                      button: true,
                      label: '改名字',
                      child: GestureDetector(
                        onTap: () => _openSettings(_SetView.profile),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: 30,
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 1,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            const Icon(
                              Icons.edit_outlined,
                              size: 16,
                              color: Color.fromRGBO(255, 255, 255, .8),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _avatarChar(_Pal pal, String name) => Text(
    name.isEmpty ? '我' : name.characters.first,
    style: TextStyle(
      fontSize: 32,
      fontWeight: FontWeight.w800,
      color: pal.avatarInk,
    ),
  );

  Widget _idRow(_Pal pal, String accountId) {
    // .me-idrow padding 2/4；复制 chip 按下 scale .94
    return Semantics(
      button: true,
      label: '复制账号 ID',
      child: GestureDetector(
        onTap: () async {
          try {
            await Clipboard.setData(ClipboardData(text: accountId));
            _toast('账号 ID 已复制，换设备时凭它找回');
          } catch (_) {
            _toast('复制失败，长按手动复制');
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '账号 ID $accountId',
                style: TextStyle(fontSize: 13, color: pal.colors.ink3),
              ),
              PressScale(
                scale: 0.94,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.content_copy_outlined,
                      size: 13,
                      color: pal.colors.blue,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '复制',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: pal.colors.blue,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // 加载失败块：Profile.tsx / Report.tsx 同款
  Widget _loadError(_Pal pal, String error) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
      child: Column(
        children: [
          Text(
            '加载失败：$error',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 14, color: Tokens.red),
          ),
          const SizedBox(height: 8),
          Text(
            '如果是账号问题，先去恢复账号再重试',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: pal.colors.ink2),
          ),
          const SizedBox(height: 16),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              _Btn(pal: pal, label: '重试', onTap: () => _load(reload: true)),
              const SizedBox(width: 10),
              _Btn(
                pal: pal,
                label: _checkinDone
                    ? '✓ 今日已打卡'
                    : _checkinBusy
                    ? '打卡中…'
                    : '先打卡',
                ghost: true,
                enabled: !_checkinDone && !_checkinBusy,
                onTap: _doCheckin,
              ),
            ],
          ),
        ],
      ),
    );
  }

  // 骨架屏：占位尺寸与最终布局一致（统计 84 / 打卡 118 / 徽章 108×132）
  Widget _statsSkeleton(_Pal pal) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Sk(height: 84),
        const SizedBox(height: 14),
        const _Sk(height: 118),
        const SizedBox(height: 18),
        _secKicker(pal, '成长记录'),
        _secTitle(pal, '成就徽章'),
        SizedBox(
          height: 140,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
            itemCount: 3,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, _) =>
                const SizedBox(width: 108, child: _Sk(height: 132, radius: 18)),
          ),
        ),
        const SizedBox(height: 10),
      ],
    );
  }

  Widget _statsContent(_Pal pal, ProfileStats stats, bool desktop) {
    final statCard = _GlassCard(
      edgeLight: true,
      radius: 22,
      child: IntrinsicHeight(
        child: Row(
          children: [
            Expanded(
              child: _meStat(
                pal,
                Icons.local_fire_department_outlined,
                _flameGrad,
                stats.streakDays,
                '连续打卡',
              ),
            ),
            Container(
              width: 1,
              margin: const EdgeInsets.symmetric(vertical: 16),
              color: pal.colors.line,
            ),
            Expanded(
              child: _meStat(
                pal,
                Icons.track_changes,
                _targetGrad,
                stats.mistakeCount,
                '累计刷题',
              ),
            ),
          ],
        ),
      ),
    );
    final weekCard = _GlassCard(
      radius: 22,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '最近 7 天',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: pal.colors.blue,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '学习打卡',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: pal.colors.ink,
                    ),
                  ),
                ],
              ),
              Text(
                '已掌握 ${stats.masteredMistakeCount}/${stats.mistakeCount}',
                style: TextStyle(fontSize: 14, color: pal.colors.ink2),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final day in _weekDays()) _meDay(pal, day, stats),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _Btn(
            pal: pal,
            label: _checkinDone
                ? '✓ 今日已打卡'
                : _checkinBusy
                ? '打卡中…'
                : '每日打卡',
            full: true,
            enabled: !_checkinDone && !_checkinBusy,
            onTap: _doCheckin,
          ),
        ],
      ),
    );
    final unlocked = _badgeDefs.where((b) => _badgeUnlocked(b, stats)).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (desktop)
          // .me-cards 桌面横排 flex 1 / 1.25，gap 14，margin-bottom 14
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 100, child: statCard),
                  const SizedBox(width: 14),
                  Expanded(flex: 125, child: weekCard),
                ],
              ),
            ),
          )
        else ...[
          statCard,
          const SizedBox(height: 14),
          weekCard,
          const SizedBox(height: 18),
        ],
        _secKicker(pal, '成长记录'),
        _secTitle(pal, '成就徽章', trailing: '$unlocked/6'),
        if (desktop)
          // 桌面徽章一排六个 grid
          Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, b) in _badgeDefs.indexed) ...[
                  if (i > 0) const SizedBox(width: 10),
                  Expanded(child: _badge(pal, b, stats, desktop: true)),
                ],
              ],
            ),
          )
        else
          SizedBox(
            height: 168,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              // .me-badge-row margin 0 -16 18，padding 4/16/8：横滑贴边
              padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
              clipBehavior: Clip.none,
              itemCount: _badgeDefs.length,
              separatorBuilder: (_, _) => const SizedBox(width: 10),
              itemBuilder: (_, i) => SizedBox(
                width: 108,
                child: _badge(pal, _badgeDefs[i], stats),
              ),
            ),
          ),
        const SizedBox(height: 10),
      ],
    );
  }

  List<DateTime> _weekDays() {
    final now = DateTime.now();
    return [
      for (var i = 6; i >= 0; i--) DateTime(now.year, now.month, now.day - i),
    ];
  }

  Widget _meDay(_Pal pal, DateTime day, ProfileStats stats) {
    const dow = ['日', '一', '二', '三', '四', '五', '六'];
    final key =
        '${day.year}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';
    final lit = stats.recentCheckins.contains(key);
    return Column(
      children: [
        // .me-dot 15 圆；点亮 scale 1.4 + 5px 光环
        AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: const Cubic(0.32, 0.72, 0, 1),
          width: 15,
          height: 15,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: lit ? pal.meNum : pal.meDot,
            boxShadow: lit
                ? [
                    BoxShadow(
                      color: pal.meNum.withValues(alpha: .18),
                      spreadRadius: 5,
                    ),
                  ]
                : null,
          ),
          transform: Matrix4.diagonal3Values(lit ? 1.4 : 1, lit ? 1.4 : 1, 1),
          transformAlignment: Alignment.center,
        ),
        const SizedBox(height: 8),
        Text(
          dow[day.weekday % 7],
          style: TextStyle(fontSize: 15, color: pal.colors.ink2),
        ),
      ],
    );
  }

  Widget _meStat(
    _Pal pal,
    IconData icon,
    List<Color> grad,
    int num,
    String label,
  ) {
    // .me-stat padding 18/8/16/22；图标 34 圆角 11；数字 42/700 me-num；标签 15 ink2 mt6
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 8, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(11),
              gradient: LinearGradient(
                begin: const Alignment(-0.9, -1),
                end: const Alignment(0.9, 1),
                colors: grad,
              ),
              boxShadow: [
                BoxShadow(
                  color: grad.last.withValues(alpha: .35),
                  offset: const Offset(0, 6),
                  blurRadius: 14,
                ),
              ],
            ),
            child: Icon(icon, size: 17, color: Colors.white),
          ),
          const SizedBox(height: 8),
          Text(
            '$num',
            style: TextStyle(
              fontSize: 42,
              height: 1.1,
              fontWeight: FontWeight.w700,
              color: pal.meNum,
            ),
          ),
          const SizedBox(height: 6),
          Text(label, style: TextStyle(fontSize: 15, color: pal.colors.ink2)),
        ],
      ),
    );
  }

  Widget _badge(
    _Pal pal,
    _BadgeDef b,
    ProfileStats stats, {
    bool desktop = false,
  }) {
    final unlocked = _badgeUnlocked(b, stats);
    final prog = unlocked ? null : b.progress(stats);
    // .me-badge 108 宽、圆角 18、padding 12/10/10（桌面 12/8/10），按下 scale .96，锁定 opacity .55
    return PressScale(
      scale: 0.96,
      child: Opacity(
        opacity: unlocked ? 1 : 0.55,
        child: _GlassCard(
          radius: 18,
          blur: false,
          padding: EdgeInsets.fromLTRB(
            desktop ? 8 : 10,
            12,
            desktop ? 8 : 10,
            10,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: desktop ? 36 : 40,
                height: desktop ? 36 : 40,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  color: unlocked
                      ? b.color.withValues(alpha: .15)
                      : pal.blueSoft,
                ),
                child: Icon(
                  b.icon,
                  size: 20,
                  color: unlocked ? b.color : pal.colors.ink3,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                b.name,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: pal.colors.ink,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                b.desc,
                style: TextStyle(fontSize: 11, color: pal.colors.ink2),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 16,
                child: Text(
                  unlocked ? '已获得' : prog ?? '',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: unlocked ? pal.colors.blue : pal.colors.ink2,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _secKicker(_Pal pal, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        color: pal.colors.blue,
      ),
    ),
  );

  Widget _secTitle(_Pal pal, String text, {String? trailing}) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 0, 4, 10),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(
          text,
          style: TextStyle(
            fontSize: 24,
            fontWeight: FontWeight.w700,
            color: pal.colors.ink,
          ),
        ),
        if (trailing != null)
          Text(
            trailing,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w500,
              color: pal.colors.ink3,
            ),
          ),
      ],
    ),
  );

  // ================= 学习报告（Report.tsx） =================
  Widget _report(_Pal pal, double width) {
    // 右滑返回跟手：左边缘出发、>60 返回（useSwipeBack）
    return Listener(
      onPointerDown: (d) {
        if (d.position.dx < 120) _reportDragStart = d.position;
      },
      onPointerMove: (d) {
        final start = _reportDragStart;
        if (start == null) return;
        final dx = d.position.dx - start.dx;
        final dy = d.position.dy - start.dy;
        if (dy.abs() > dx.abs() * 1.2) {
          _reportDragStart = null;
          setState(() => _reportDragX = 0);
          return;
        }
        if (dx > 0) setState(() => _reportDragX = dx.clamp(0, 320));
      },
      onPointerUp: (_) {
        final back = _reportDragX > 60;
        _reportDragStart = null;
        setState(() => _reportDragX = 0);
        if (back) setState(() => _setMeView(_MeView.profile));
      },
      onPointerCancel: (_) {
        _reportDragStart = null;
        setState(() => _reportDragX = 0);
      },
      child: AnimatedContainer(
        duration: _reportDragStart == null
            ? const Duration(milliseconds: 280)
            : Duration.zero,
        curve: const Cubic(0.32, 0.72, 0, 1),
        transform: Matrix4.translationValues(_reportDragX, 0, 0),
        child: Column(
          children: [
            _TopBar(
              pal: pal,
              title: '学习报告',
              onBack: () => setState(() => _setMeView(_MeView.profile)),
            ),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 90),
                child: _stats != null
                    ? _reportContent(pal, _stats!)
                    : _statsError != null && !_signedOut
                    ? _loadError(pal, _statsError!)
                    : const Padding(
                        padding: EdgeInsets.only(top: 24),
                        child: _Spin(),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _reportContent(_Pal pal, ProfileStats stats) {
    final unlocked = _badges.where((b) => b.unlocked).length;
    Widget statCard(int num, String label, Color? color) => Expanded(
      child: _GlassCard(
        radius: 20,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
        child: Column(
          children: [
            Text(
              '$num',
              style: TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w800,
                color: color ?? pal.colors.blue,
              ),
            ),
            const SizedBox(height: 4),
            Text(label, style: TextStyle(fontSize: 13, color: pal.colors.ink2)),
          ],
        ),
      ),
    );
    Widget row(String label, String? value) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: _GlassCard(
        radius: 12,
        blur: false,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Text(label, style: TextStyle(fontSize: 15, color: pal.colors.ink)),
            if (value != null) ...[
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  value,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: pal.colors.blue,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            statCard(stats.streakDays, '连续打卡天', Tokens.orange),
            const SizedBox(width: 10),
            statCard(stats.mistakeCount, '刷题量', null),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            statCard(stats.noteCount, '笔记数', Tokens.green),
            const SizedBox(width: 10),
            statCard(stats.wordCount, '生词数', null),
          ],
        ),
        const SizedBox(height: 22),
        row('累计打卡', '${stats.checkinDays} 天'),
        row('徽章进度', '$unlocked / ${_badges.length}'),
        row(
          '最近打卡',
          stats.recentCheckins.isNotEmpty
              ? stats.recentCheckins.join('、')
              : '暂无打卡记录',
        ),
        const SizedBox(height: 2),
        _Btn(
          pal: pal,
          label: _checkinDone
              ? '✓ 今日已打卡'
              : _checkinBusy
              ? '打卡中…'
              : '每日打卡',
          full: true,
          enabled: !_checkinDone && !_checkinBusy,
          onTap: _doCheckin,
        ),
        const SizedBox(height: 12),
        row('学习建议', null),
        _SafeNote(
          pal: pal,
          marginTop: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (i, sug) in profileSuggestions(stats).indexed)
                Padding(
                  padding: EdgeInsets.only(top: i > 0 ? 8 : 0),
                  child: Text(sug),
                ),
            ],
          ),
        ),
      ],
    );
  }

  // ================= 设置（Settings.tsx） =================
  Widget _settings(_Pal pal, double width) {
    final desktop = width >= Tokens.desktop;
    final providerLabel = _provider == 'custom'
        ? _customName.text
        : const {
            'deepseek': 'DeepSeek',
            'gemini': 'Gemini',
            'openai': 'OpenAI',
          }[_provider]!;
    final themeLabel = _theme == 'system'
        ? '跟随系统'
        : _theme == 'light'
        ? '浅色'
        : '深色';
    final fontLabel = _fontSize == 'small'
        ? '小'
        : _fontSize == 'large'
        ? '大'
        : '标准';
    Widget group(List<Widget> rows) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: _GlassCard(
        radius: 20,
        child: Column(
          children: [
            for (final (i, r) in rows.indexed) ...[
              if (i > 0)
                Divider(height: 1, thickness: 1, color: pal.colors.line),
              r,
            ],
          ],
        ),
      ),
    );
    Widget row(
      _SetView v,
      IconData icon,
      List<Color> sq,
      String label, [
      String? val,
    ]) => _Row(
      pal: pal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      sqSize: 40,
      sqRadius: 13,
      sqColors: sq,
      icon: icon,
      iconSize: 21,
      label: label,
      value: val,
      onTap: () => _goSub(v),
    );
    final g1 = group([
      row(
        _SetView.profile,
        Icons.person_outline,
        _sqBlue,
        '个人资料',
        _displayName.text,
      ),
      row(
        _SetView.ai,
        Icons.vpn_key_outlined,
        _sqGreen,
        'AI 接口',
        _providerLoaded ? providerLabel : '加载中…',
      ),
      row(
        _SetView.accounts,
        Icons.people_outline,
        _sqOrange,
        '多账号',
        '共 ${_profiles.length} 个',
      ),
    ]);
    final g2 = group([
      row(
        _SetView.appearance,
        Icons.dark_mode_outlined,
        _sqBlue,
        '外观',
        themeLabel,
      ),
      row(_SetView.font, Icons.text_fields, _sqGreen, '字体大小', fontLabel),
      row(
        _SetView.password,
        Icons.lock_outline,
        _sqGray,
        '密码',
        _pwLoaded ? (_pwSet ? '已设置' : '未设置') : '加载中…',
      ),
      row(
        _SetView.storage,
        Icons.storage_outlined,
        _sqOrange,
        '存储空间',
        '缓存 $_cacheMB MB',
      ),
    ]);
    final g3 = group([row(_SetView.about, Icons.info_outline, _sqGray, '关于')]);
    final menu = SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 90),
      // 桌面一级菜单三组卡两列（grid 2 列、gap 16）
      child: desktop
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Column(children: [g1, g3])),
                const SizedBox(width: 16),
                Expanded(child: g2),
              ],
            )
          : Column(children: [g1, g2, g3]),
    );
    final overlayView = _sub != _SetView.menu ? _sub : _leaving;
    return Column(
      children: [
        _TopBar(pal: pal, title: _setTitles[_sub]!, onBack: _goBackSub),
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              menu,
              if (overlayView != null)
                AnimatedBuilder(
                  animation: _subAnim,
                  builder: (context, child) {
                    final offset = (1 - _subAnim.value) * width + _subDragX;
                    return Transform.translate(
                      offset: Offset(offset, 0),
                      child: child,
                    );
                  },
                  child: Listener(
                    // 子页右滑退出：左边缘出发、跟手、>60 返回
                    onPointerDown: (d) {
                      if (_sub != _SetView.menu && d.position.dx < 120) {
                        _subDragStart = d.position;
                      }
                    },
                    onPointerMove: (d) {
                      final start = _subDragStart;
                      if (start == null) return;
                      final dx = d.position.dx - start.dx;
                      final dy = d.position.dy - start.dy;
                      if (dy.abs() > dx.abs() * 1.2) {
                        _subDragStart = null;
                        setState(() => _subDragX = 0);
                        return;
                      }
                      if (dx > 0) setState(() => _subDragX = dx.clamp(0, 320));
                    },
                    onPointerUp: (_) {
                      final back = _subDragX > 60;
                      _subDragStart = null;
                      if (back) {
                        _goBackSub();
                      } else {
                        setState(() => _subDragX = 0);
                      }
                    },
                    onPointerCancel: (_) {
                      _subDragStart = null;
                      setState(() => _subDragX = 0);
                    },
                    child: GlassSurface(
                      tier: GlassTier.page,
                      borderRadius: BorderRadius.zero,
                      border: const Border(),
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 90),
                        child: _subContent(pal, overlayView),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _subContent(_Pal pal, _SetView view) => switch (view) {
    _SetView.profile => _subProfile(pal),
    _SetView.accounts => _subAccounts(pal),
    _SetView.ai => _subAi(pal),
    _SetView.appearance => _subAppearance(pal),
    _SetView.font => _subFont(pal),
    _SetView.storage => _subStorage(pal),
    _SetView.about => _subAbout(pal),
    _SetView.password => _subPassword(pal),
    _SetView.menu => const SizedBox.shrink(),
  };

  Widget _subProfile(_Pal pal) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Field(pal: pal, label: '显示名', controller: _displayName),
        _Btn(
          pal: pal,
          label: _savingName ? '保存中…' : '保存',
          full: true,
          enabled: !_savingName,
          onTap: _saveDisplayName,
        ),
      ],
    );
  }

  Widget _subAccounts(_Pal pal) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final profile in _profiles)
          GlassSurface(
            tier: GlassTier.g2,
            margin: const EdgeInsets.only(bottom: 10),
            padding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 12) +
                const EdgeInsets.all(1.5),
            // .profile-item border 1.5 line，当前账号 blue
            border: Border.all(
              color: profile.id == _profileId
                  ? pal.colors.blue
                  : pal.colors.line,
              width: 1.5,
            ),
            borderRadius: BorderRadius.circular(12),
            child: Row(
              children: [
                Expanded(
                  child: _editingId == profile.id
                      ? _Input(
                          pal: pal,
                          controller: _editingName,
                          autofocus: true,
                          onSubmitted: (_) => _doRename(profile.id),
                        )
                      : GestureDetector(
                          // 点名字切换当前账号（原站 profile-name onClick）
                          onTap: profile.id == _profileId
                              ? null
                              : () => _onProfileChange(profile.id),
                          child: Text(
                            profile.id == _profileId
                                ? '${profile.name}（当前）'
                                : profile.name,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              color: pal.colors.ink,
                            ),
                          ),
                        ),
                ),
                const SizedBox(width: 10),
                if (_editingId == profile.id)
                  _MiniBtn(
                    pal: pal,
                    label: _renameBusy ? '保存中…' : '确定',
                    enabled: !_renameBusy,
                    onTap: () => _doRename(profile.id),
                  )
                else
                  _MiniBtn(
                    pal: pal,
                    label: '改名',
                    onTap: () => setState(() {
                      _editingId = profile.id;
                      _editingName.text = profile.name;
                    }),
                  ),
                const SizedBox(width: 10),
                if (_delId == profile.id)
                  _MiniBtn(
                    pal: pal,
                    label: '确认移除',
                    color: Tokens.red,
                    onTap: () => _doDelete(profile.id),
                  )
                else
                  _MiniBtn(
                    pal: pal,
                    label: '从本设备移除',
                    color: pal.colors.ink3,
                    onTap: () => _doDelete(profile.id),
                  ),
              ],
            ),
          ),
        _SafeNote(
          pal: pal,
          marginTop: 6,
          text: '从本设备移除只清掉这台设备上的记录，账号和数据还留在服务器上，随时能用账号 ID 加密码加回来。',
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: _Input(pal: pal, controller: _newName, hint: '新账号名字'),
            ),
            const SizedBox(width: 10),
            SizedBox(
              width: 58,
              child: _Btn(
                pal: pal,
                label: _addingProfile ? '添加中…' : '添加',
                full: true,
                enabled: !_addingProfile,
                onTap: _addProfile,
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _FieldLabel(pal: pal, text: '在新设备恢复账号'),
        _Field(pal: pal, controller: _findId, hint: '账号 ID'),
        _Field(pal: pal, controller: _findPw, hint: '账号密码', obscure: true),
        _Btn(
          pal: pal,
          label: _findBusy ? '验证中…' : '验证并恢复',
          full: true,
          enabled: !_findBusy,
          onTap: _doFind,
        ),
      ],
    );
  }

  Widget _subAi(_Pal pal) {
    const providers = [
      ('deepseek', 'DeepSeek'),
      ('gemini', 'Gemini'),
      ('openai', 'OpenAI'),
      ('custom', ''),
    ];
    const placeholders = {
      'deepseek': '比如 deepseek-flash',
      'gemini': '比如 gemini-2.0-flash',
      'openai': '比如 gpt-4o-mini',
      'custom': '比如 glm-4v-flash',
    };
    String labelOf(String v, String label) =>
        v == 'custom' ? _customName.text : label;
    final savedKeys = _local.aiKeyMap(_profileId);
    final savedLabels = [
      for (final (v, label) in providers)
        if ((savedKeys[v] ?? '').isNotEmpty) labelOf(v, label),
    ];
    final hasKey =
        _local.aiKey(_provider, _profileId).isNotEmpty ||
        _aiKey.text.trim().isNotEmpty;
    // 深度思考开时实际用的是推理模型名，与输入框不一致时提示（原站同款）
    final effective = _local.effectiveModelName(
      _provider,
      _profileId,
      _local.deepThink,
    );
    final effectiveHint =
        effective.isNotEmpty && effective != _aiModel.text.trim()
        ? effective
        : '';
    // 旧全局 Key 待迁移：归属不明未自动启用，点「采用」才转入当前账号
    final legacyMap = _local.legacyKeyMap();
    final legacyPending = [
      for (final (v, label) in providers)
        if ((legacyMap[v] ?? '').isNotEmpty &&
            _local.aiKey(v, _profileId).isEmpty)
          (v, labelOf(v, label)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _FieldLabel(pal: pal, text: '供应商'),
        _Seg(
          pal: pal,
          options: [for (final (v, label) in providers) (v, labelOf(v, label))],
          value: _provider,
          onChanged: _switchProvider,
        ),
        const SizedBox(height: 14),
        _FieldLabel(pal: pal, text: '模型名（可改）'),
        _Input(
          pal: pal,
          controller: _aiModel,
          hint: placeholders[_provider],
          onChanged: (_) => setState(() {}),
        ),
        _SafeNote(pal: pal, text: '每个供应商的模型名分开保存，聊天页切换模型时显示的就是这里填的名字'),
        if (effectiveHint.isNotEmpty)
          _SafeNote(pal: pal, text: '深度思考已开，聊天时实际用的是 $effectiveHint'),
        if (hasKey) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: _Btn(
              pal: pal,
              label: _loadingModels
                  ? '拉取中…'
                  : _modelList != null
                  ? '收起列表'
                  : '选择模型',
              enabled: !_loadingModels,
              onTap: _toggleModelList,
            ),
          ),
          if (_modelList != null) ...[
            const SizedBox(height: 8),
            _SafeNote(
              pal: pal,
              marginTop: 0,
              text: '从供应商实时拉取的，能选的都在这（新模型上线自动出现）；列表里没有就直接在上面手填',
            ),
            for (final m in _modelList!)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: _Btn(
                  pal: pal,
                  label: _aiModel.text == m ? '$m ✓' : m,
                  full: true,
                  alignLeft: true,
                  bold: _aiModel.text == m,
                  onTap: () => setState(() {
                    _aiModel.text = m;
                    // 点选立刻存本机：不用等按保存（原站同款）
                    _local.setAiModel(m, _provider, _profileId);
                    _modelList = null;
                  }),
                ),
              ),
          ],
        ],
        const SizedBox(height: 14),
        if (_provider == 'custom') ...[
          _FieldLabel(pal: pal, text: '名称'),
          _Input(
            pal: pal,
            controller: _customName,
            hint: '比如 智谱',
            onChanged: (_) => setState(() {}),
          ),
          _SafeNote(pal: pal, text: '这栏的名字：换成别的供应商时改成对应的名字，聊天页切换模型时显示的就是它'),
          const SizedBox(height: 14),
          _FieldLabel(pal: pal, text: '接口地址'),
          _Input(
            pal: pal,
            controller: _endpoint,
            hint: 'https://…/v1/chat/completions',
            onChanged: (value) {
              // 换地址时名字跟着换（前提是名字还是按旧地址推断的、没自己改过）
              if (_customName.text ==
                  SettingsLocal.deriveCustomName(_lastEndpoint)) {
                _customName.text = SettingsLocal.deriveCustomName(value);
              }
              _lastEndpoint = value;
              setState(() {});
            },
          ),
          const SizedBox(height: 14),
        ],
        _FieldLabel(pal: pal, text: 'Key'),
        _Input(
          pal: pal,
          controller: _aiKey,
          hint: '粘贴你的 API Key',
          obscure: true,
          onChanged: (_) => setState(() {}),
        ),
        _SafeNote(
          pal: pal,
          text: 'Key 只保存在这台设备的浏览器里，不会上传到服务器，换设备需要重新填写；每个供应商的 Key 分开保存，切换供应商时 Key 跟着换',
        ),
        _SafeNote(
          pal: pal,
          text: '已保存的 Key：${savedLabels.isEmpty ? '无' : savedLabels.join('、')}',
        ),
        if (legacyPending.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '旧版全局 Key 待迁移（未自动启用）：${legacyPending.map((e) => e.$2).join('、')}',
                  style: TextStyle(fontSize: 13, color: pal.colors.ink2),
                ),
                for (final (v, label) in legacyPending)
                  _MiniBtn(
                    pal: pal,
                    label: '采用$label旧 Key',
                    onTap: () {
                      _local.setAiKey(legacyMap[v]!, v, _profileId);
                      setState(() {
                        if (v == _provider) _aiKey.text = legacyMap[v]!;
                      });
                      _toast('已采用旧 $label Key');
                    },
                  ),
              ],
            ),
          ),
        const SizedBox(height: 14),
        _Btn(
          pal: pal,
          label: _savingAi ? '保存中…' : '保存',
          full: true,
          enabled: !_savingAi,
          onTap: () => _saveAi(),
        ),
      ],
    );
  }

  Widget _subAppearance(_Pal pal) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _FieldLabel(pal: pal, text: '深浅色'),
      _Seg(
        pal: pal,
        options: const [('system', '跟随系统'), ('light', '浅色'), ('dark', '深色')],
        value: _theme,
        onChanged: (v) => _changeAppearance(_fontSize, v),
      ),
    ],
  );

  Widget _subFont(_Pal pal) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _FieldLabel(pal: pal, text: '字体大小'),
      _Seg(
        pal: pal,
        options: const [('small', '小'), ('medium', '标准'), ('large', '大')],
        value: _fontSize,
        onChanged: (v) => _changeAppearance(v, _theme),
      ),
    ],
  );

  Widget _subStorage(_Pal pal) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GlassCard(
          radius: 12,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '本地缓存',
                style: TextStyle(fontSize: 15, color: pal.colors.ink),
              ),
              Text(
                '$_cacheMB MB',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: pal.colors.blue,
                ),
              ),
            ],
          ),
        ),
        _SafeNote(pal: pal, text: '清理只清除界面偏好等临时缓存，账号、错题、笔记、生词和 Key 不受影响'),
        const SizedBox(height: 12),
        _Btn(
          pal: pal,
          label: _confirmClear ? '再点一次确认清理' : '清理缓存',
          full: true,
          ghost: !_confirmClear,
          danger: _confirmClear,
          onTap: _clearCache,
        ),
        const SizedBox(height: 16),
        _SafeNote(pal: pal, marginTop: 0, text: '危险区', textColor: Tokens.red),
        _SafeNote(
          pal: pal,
          text: '清空所有账号、错题、笔记、生词和会话，账号 ID 从 1 重新开始，访问密码保留。必须输入所有者密码，只有网站主人能操作。',
        ),
        const SizedBox(height: 12),
        _Field(
          pal: pal,
          label: '所有者密码',
          controller: _wipePw,
          hint: '输入所有者密码',
          obscure: true,
        ),
        _Btn(
          pal: pal,
          label: _wiping
              ? '清空中…'
              : _confirmWipe
              ? '再点一次确认清空'
              : '清空所有数据',
          full: true,
          ghost: !_confirmWipe,
          danger: _confirmWipe,
          enabled: !_wiping,
          onTap: _wipeAll,
        ),
      ],
    );
  }

  Widget _subAbout(_Pal pal) {
    return _GlassCard(
      radius: 20,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                const _Sq(
                  colors: _sqBlue,
                  size: 40,
                  radius: 13,
                  icon: Icons.auto_awesome_outlined,
                  iconSize: 21,
                ),
                const SizedBox(width: 12),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Linverse',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: pal.colors.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '专为中国高中生打造的 AI 学习助手',
                      style: TextStyle(fontSize: 12, color: pal.colors.ink2),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: pal.colors.line),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              children: [
                Text(
                  '版本',
                  style: TextStyle(
                    fontFamily: 'NotoSansSC',
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: pal.colors.ink,
                  ),
                ),
                const Spacer(),
                Text(
                  'v$_appVersion',
                  style: TextStyle(fontSize: 14, color: pal.colors.ink2),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _subPassword(_Pal pal) {
    Widget group(List<Widget> children) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: _GlassCard(
        radius: 20,
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
    Widget note(
      String text, {
      double marginTop = 0,
      double marginBottom = 12,
    }) => Padding(
      padding: EdgeInsets.only(top: marginTop, bottom: marginBottom),
      child: _SafeNote(pal: pal, marginTop: 0, text: text),
    );
    Widget gateErr(String err) => err.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              err,
              style: const TextStyle(fontSize: 13, color: Tokens.red),
            ),
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        group([
          _FieldLabel(pal: pal, text: '访问密码'),
          note(
            _pwSet
                ? '访问密码是进站的大门钥匙：别人打开网址要先输对它才能用，告诉朋友这个密码就行。改访问密码去下面「所有者密码」那一节，只有网站主人能改。'
                : '访问密码是进站的大门钥匙：设好后，朋友打开网址要先输这个密码，把密码告诉他们就行。去下面「所有者密码」那一节设置。',
          ),
          _FieldLabel(pal: pal, text: '我的账号密码'),
          note(
            _acctPwSet
                ? '这个账号已设密码，换设备时用账号 ID 加这个密码就能登录。'
                : '给这个账号设个密码，换设备时用账号 ID 加这个密码就能登录。',
          ),
          if (_acctPwSet)
            _Field(
              pal: pal,
              label: '当前密码',
              controller: _curAcctPw,
              hint: '输入当前密码',
              obscure: true,
            ),
          _Field(
            pal: pal,
            label: '${_acctPwSet ? '新密码' : '账号密码'}（至少 8 位）',
            controller: _newAcctPw,
            hint: _acctPwSet ? '输入新密码' : '定一个密码',
            obscure: true,
          ),
          _Btn(
            pal: pal,
            label: _savingAcctPw
                ? '保存中…'
                : _acctPwSet
                ? '修改账号密码'
                : '设置账号密码',
            full: true,
            enabled: !_savingAcctPw,
            onTap: _saveAcctPw,
          ),
          if (_acctPwSet) ...[
            const SizedBox(height: 8),
            _Btn(
              pal: pal,
              label: _clearingAcctPw ? '清除中…' : '清除账号密码',
              full: true,
              ghost: true,
              enabled: !_clearingAcctPw,
              onTap: _clearAcctPw,
            ),
          ],
        ]),
        group([
          _FieldLabel(pal: pal, text: '所有者密码'),
          note(
            _dangerSet
                ? '所有者密码是网站主人的保险柜钥匙：只有网站主人知道，清空所有数据、帮别人找回账号时必须输对它，别人不知道这个密码就动不了数据。'
                : _pwSet
                ? '所有者密码是网站主人的保险柜钥匙：只有网站主人知道，清空所有数据、帮别人找回账号时必须输对它。'
                : '请先设置访问密码，再设置所有者密码',
          ),
          if (_dangerSet)
            _Field(
              pal: pal,
              label: '旧的所有者密码',
              controller: _oldDanger,
              hint: '输入旧密码',
              obscure: true,
              onChanged: (_) => setState(() => _dangerPwErr = ''),
            ),
          _Field(
            pal: pal,
            label: '${_dangerSet ? '新的所有者密码' : '所有者密码'}（至少 8 位）',
            controller: _newDanger,
            hint: _dangerSet ? '输入新密码' : '定一个只有网站主人知道的密码',
            obscure: true,
          ),
          _Btn(
            pal: pal,
            label: _savingDangerPw
                ? '保存中…'
                : _dangerSet
                ? '修改所有者密码'
                : '设置所有者密码',
            full: true,
            enabled: !_savingDangerPw,
            onTap: _saveDangerPw,
          ),
          gateErr(_dangerPwErr),
          note('验证所有者身份后，知识库入库、删除等管理操作会获得 30 分钟授权。', marginTop: 24),
          _Field(
            pal: pal,
            label: '验证所有者密码',
            controller: _ownerVerifyPw,
            hint: '输入所有者密码',
            obscure: true,
            onChanged: (_) => setState(() => _ownerVerifyErr = ''),
          ),
          _Btn(
            pal: pal,
            label: _verifyingOwner ? '验证中…' : '验证所有者身份（30 分钟）',
            full: true,
            enabled: !_verifyingOwner,
            onTap: _verifyOwner,
          ),
          gateErr(_ownerVerifyErr),
          const SizedBox(height: 16),
          _FieldLabel(pal: pal, text: '注册开关'),
          note(
            _signupAllow
                ? '只有网站主人能改。新账号注册：开着，新设备打开网址会自动建账号。'
                : '只有网站主人能改。新账号注册：关着，新设备打不开了，只有已建好的账号能用。',
          ),
          _Field(
            pal: pal,
            label: '所有者密码（改这个开关要验证）',
            controller: _signupPw,
            hint: '输入所有者密码',
            obscure: true,
            onChanged: (_) => setState(() => _signupErr = ''),
          ),
          _Btn(
            pal: pal,
            label: _togglingSignup
                ? '设置中…'
                : _signupAllow
                ? '关闭新账号注册'
                : '允许新账号注册',
            full: true,
            enabled: !_togglingSignup,
            onTap: _toggleSignup,
          ),
          gateErr(_signupErr),
          const SizedBox(height: 16),
          _FieldLabel(pal: pal, text: '修改访问密码'),
          note('只有网站主人能改。访问密码是进站的大门钥匙，朋友都知道，改完记得告诉他们新密码。'),
          _Field(
            pal: pal,
            label: '新访问密码（至少 8 位）',
            controller: _newSitePw,
            hint: '输入新访问密码',
            obscure: true,
          ),
          if (_pwSet)
            _Field(
              pal: pal,
              label: '所有者密码（改访问密码要验证）',
              controller: _sitePwDanger,
              hint: '输入所有者密码',
              obscure: true,
              onChanged: (_) => setState(() => _sitePwErr = ''),
            ),
          _Btn(
            pal: pal,
            label: _savingSitePw
                ? '保存中…'
                : _pwSet
                ? '修改访问密码'
                : '设置访问密码',
            full: true,
            enabled: !_savingSitePw,
            onTap: _saveSitePw,
          ),
          gateErr(_sitePwErr),
        ]),
      ],
    );
  }
}

// ================= 原站共享小件 =================

// .sq 渐变（135deg）
const _sqBlue = [Color(0xff3b82f6), Color(0xff60a5fa)];
const _sqGreen = [Color(0xff22c55e), Color(0xff4ade80)];
const _sqOrange = [Color(0xfff59e0b), Color(0xfffbbf24)];
const _sqGray = [Color(0xff94a3b8), Color(0xffcbd5e1)];
const _flameGrad = [Color(0xfffbbf24), Color(0xffea580c)];
const _targetGrad = [Color(0xff38bdf8), Color(0xff2563eb)];

/// styles.css 变量（Tokens 未收录的部分），深浅两套逐值抄。
class _Pal {
  const _Pal(this.colors, this.dark);
  final GlassPalette colors;
  final bool dark;

  factory _Pal.of(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return _Pal(dark ? Tokens.dark : Tokens.light, dark);
  }

  Color get blueSoft => dark
      ? const Color.fromRGBO(91, 155, 255, .14)
      : const Color.fromRGBO(59, 130, 246, .12);
  Color get blueSoft2 => dark
      ? const Color.fromRGBO(91, 155, 255, .26)
      : const Color.fromRGBO(59, 130, 246, .20);
  Color get meNum => dark ? const Color(0xffa9cdee) : const Color(0xff2563eb);
  Color get avatarBg =>
      dark ? const Color(0xff8fb9e8) : const Color(0xffbcd7f5);
  Color get avatarInk =>
      dark ? const Color(0xff16263f) : const Color(0xff1e3a5f);
  Color get meDot => dark ? const Color(0xff2b3c5c) : const Color(0xffd7e3f5);
}

/// G2 玻璃卡：--g2-bg + blur14 + --g2-bd 边 + --g2-sh 阴影；
/// blur=false 为原站伪玻璃（长列表卡，只透明+阴影不 blur）。
class _GlassCard extends StatelessWidget {
  const _GlassCard({
    this.edgeLight = false,
    required this.radius,
    required this.child,
    this.padding,
    this.blur = true,
  });
  final bool edgeLight;
  final double radius;
  final Widget child;
  final EdgeInsets? padding;
  final bool blur;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      tier: blur ? GlassTier.g2 : GlassTier.g2Pseudo,
      edgeLight: edgeLight,
      borderRadius: BorderRadius.circular(radius),
      padding: padding,
      child: child,
    );
  }
}

class _Sq extends StatelessWidget {
  const _Sq({
    required this.colors,
    required this.size,
    required this.radius,
    required this.icon,
    required this.iconSize,
  });
  final List<Color> colors;
  final double size;
  final double radius;
  final IconData icon;
  final double iconSize;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(radius),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: colors,
      ),
    ),
    child: Icon(icon, size: iconSize, color: Colors.white),
  );
}

/// .set-row / .more-row：按下 scale .99 + blue-soft 底
class _Row extends StatefulWidget {
  const _Row({
    required this.pal,
    required this.padding,
    required this.sqSize,
    required this.sqRadius,
    required this.sqColors,
    required this.icon,
    required this.iconSize,
    required this.label,
    this.value,
    required this.onTap,
  });
  final _Pal pal;
  final EdgeInsets padding;
  final double sqSize;
  final double sqRadius;
  final List<Color> sqColors;
  final IconData icon;
  final double iconSize;
  final String label;
  final String? value;
  final VoidCallback onTap;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final pal = widget.pal;
    return Semantics(
      button: true,
      label: widget.label,
      child: GestureDetector(
        onTap: widget.onTap,
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        child: PressScale(
          scale: 0.99,
          child: Container(
            color: _down ? pal.blueSoft : Colors.transparent,
            padding: widget.padding,
            child: Row(
              children: [
                _Sq(
                  colors: widget.sqColors,
                  size: widget.sqSize,
                  radius: widget.sqRadius,
                  icon: widget.icon,
                  iconSize: widget.iconSize,
                ),
                const SizedBox(width: 12),
                Text(
                  widget.label,
                  style: TextStyle(
                    fontFamily: 'NotoSansSC',
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: pal.colors.ink,
                  ),
                ),
                Expanded(
                  child: widget.value == null
                      ? const SizedBox.shrink()
                      : Text(
                          widget.value!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: TextStyle(
                            fontFamily: 'NotoSansSC',
                            fontSize: 14,
                            color: pal.colors.ink2,
                          ),
                        ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.chevron_right, size: 16, color: pal.colors.ink3),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// .topbar：G1 玻璃、padding 10/12、标题 17/700 居中、返回钮 40 圆按下 scale .88
class _TopBar extends StatelessWidget {
  const _TopBar({required this.pal, required this.title, required this.onBack});
  final _Pal pal;
  final String title;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return GlassBar(
      child: Padding(
        padding:
            const EdgeInsets.symmetric(horizontal: 12, vertical: 10) +
            const EdgeInsets.only(bottom: 1),
        child: Row(
          children: [
            Semantics(
              button: true,
              label: '返回',
              child: GestureDetector(
                onTap: onBack,
                child: PressScale(
                  scale: 0.88,
                  child: SizedBox(
                    width: 40,
                    height: 40,
                    child: Icon(
                      Icons.chevron_left,
                      size: 22,
                      color: pal.colors.ink,
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: 'NotoSansSC',
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: pal.colors.ink,
                ),
              ),
            ),
            const SizedBox(width: 40),
          ],
        ),
      ),
    );
  }
}

/// .btn：圆角 12、padding 11/18、16/600、按下 scale .96、禁用 opacity .5
class _Btn extends StatelessWidget {
  const _Btn({
    required this.pal,
    required this.label,
    required this.onTap,
    this.full = false,
    this.ghost = false,
    this.danger = false,
    this.enabled = true,
    this.alignLeft = false,
    this.bold = true,
  });
  final _Pal pal;
  final String label;
  final VoidCallback onTap;
  final bool full;
  final bool ghost;
  final bool danger;
  final bool enabled;
  final bool alignLeft;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final bg = danger
        ? Tokens.red
        : ghost
        ? pal.blueSoft
        : pal.colors.blue;
    final fg = ghost && !danger ? pal.colors.blueDeep : Colors.white;
    return Semantics(
      button: true,
      label: label,
      enabled: enabled,
      child: GestureDetector(
        onTap: enabled ? onTap : null,
        child: PressScale(
          scale: 0.96,
          child: Opacity(
            opacity: enabled ? 1 : 0.5,
            child: Container(
              width: full ? double.infinity : null,
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                label,
                textAlign: alignLeft ? TextAlign.left : TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: bold ? FontWeight.w700 : FontWeight.w400,
                  color: fg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// .mini-btn：圆角 14、padding 6/12、12/600、按下 scale .94
class _MiniBtn extends StatelessWidget {
  const _MiniBtn({
    required this.pal,
    required this.label,
    required this.onTap,
    this.color,
    this.enabled = true,
  });
  final _Pal pal;
  final String label;
  final VoidCallback onTap;
  final Color? color;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    enabled: enabled,
    child: GestureDetector(
      onTap: enabled ? onTap : null,
      child: PressScale(
        scale: 0.94,
        child: Opacity(
          opacity: enabled ? 1 : 0.5,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: pal.colors.card,
              border: Border.all(color: pal.colors.edge),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: color ?? pal.colors.blueDeep,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel({required this.pal, required this.text});
  final _Pal pal;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: pal.colors.ink2,
      ),
    ),
  );
}

/// .input：1.5 边、圆角 12、玻璃凹槽底、padding 11/13、16 字、聚焦蓝边
class _Input extends StatelessWidget {
  const _Input({
    required this.pal,
    required this.controller,
    this.hint,
    this.obscure = false,
    this.autofocus = false,
    this.onChanged,
    this.onSubmitted,
  });
  final _Pal pal;
  final TextEditingController controller;
  final String? hint;
  final bool obscure;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: const BorderSide(color: Colors.transparent, width: 1.5),
    );
    return GlassInput(
      borderRadius: BorderRadius.circular(12),
      child: TextField(
        controller: controller,
        obscureText: obscure,
        autofocus: autofocus,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        style: TextStyle(fontSize: 16, color: pal.colors.ink),
        decoration: InputDecoration(
          hintText: hint,
          hintStyle: TextStyle(fontSize: 16, color: pal.colors.ink3),
          filled: false,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 13,
            vertical: 11,
          ),
          border: border,
          enabledBorder: border,
          focusedBorder: border,
        ),
      ),
    );
  }
}

/// .field：margin-bottom 14，标签 13/600 ink2
class _Field extends StatelessWidget {
  const _Field({
    required this.pal,
    required this.controller,
    this.label,
    this.hint,
    this.obscure = false,
    this.onChanged,
  });
  final _Pal pal;
  final TextEditingController controller;
  final String? label;
  final String? hint;
  final bool obscure;
  final ValueChanged<String>? onChanged;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (label != null) _FieldLabel(pal: pal, text: label!),
        _Input(
          pal: pal,
          controller: controller,
          hint: hint,
          obscure: obscure,
          onChanged: onChanged,
        ),
      ],
    ),
  );
}

/// .seg：blue-soft 底圆角 14 padding 3；选中块 g-seg-on + blue-deep
class _Seg extends StatelessWidget {
  const _Seg({
    required this.pal,
    required this.options,
    required this.value,
    required this.onChanged,
  });
  final _Pal pal;
  final List<(String, String)> options;
  final String value;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(3),
    decoration: BoxDecoration(
      color: pal.blueSoft,
      borderRadius: BorderRadius.circular(14),
    ),
    child: Row(
      children: [
        for (final (i, (v, label)) in options.indexed) ...[
          if (i > 0) const SizedBox(width: 2),
          Expanded(
            child: Semantics(
              button: true,
              label: label,
              selected: v == value,
              child: GestureDetector(
                onTap: () => onChanged(v),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: v == value ? pal.colors.segOn : Colors.transparent,
                    borderRadius: BorderRadius.circular(11),
                    boxShadow: v == value
                        ? const [
                            BoxShadow(
                              color: Color.fromRGBO(0, 0, 0, .08),
                              offset: Offset(0, 1),
                              blurRadius: 4,
                            ),
                          ]
                        : null,
                  ),
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: v == value ? pal.colors.blueDeep : pal.colors.ink2,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    ),
  );
}

/// .safe-note：12 字 ink2 行高 1.7、blue-soft 底圆角 12、padding 10/12、margin-top 10
class _SafeNote extends StatelessWidget {
  const _SafeNote({
    required this.pal,
    this.text,
    this.child,
    this.marginTop = 10,
    this.textColor,
  });
  final _Pal pal;
  final String? text;
  final Widget? child;
  final double marginTop;
  final Color? textColor;

  @override
  Widget build(BuildContext context) => Container(
    margin: EdgeInsets.only(top: marginTop),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: pal.blueSoft,
      borderRadius: BorderRadius.circular(12),
    ),
    child: DefaultTextStyle(
      style: TextStyle(
        fontSize: 12,
        height: 1.7,
        color: textColor ?? pal.colors.ink2,
      ),
      child: child ?? Text(text ?? ''),
    ),
  );
}

/// .spin：26 圆、3 边 blue-soft2、顶部 blue、0.8s 转
class _Spin extends StatelessWidget {
  const _Spin();

  @override
  Widget build(BuildContext context) {
    final pal = _Pal.of(context);
    return Semantics(
      label: '加载中',
      child: Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(
            strokeWidth: 3,
            color: pal.colors.blue,
            backgroundColor: pal.blueSoft2,
          ),
        ),
      ),
    );
  }
}

/// .sk 骨架块：line 底圆角 14 + 1.2s shimmer
class _Sk extends StatefulWidget {
  const _Sk({required this.height, this.radius = 14});
  final double height;
  final double radius;

  @override
  State<_Sk> createState() => _SkState();
}

class _SkState extends State<_Sk> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = _Pal.of(context);
    return ClipRRect(
      borderRadius: BorderRadius.circular(widget.radius),
      child: Container(
        height: widget.height,
        color: pal.colors.line,
        child: AnimatedBuilder(
          animation: _anim,
          builder: (context, _) => Transform.translate(
            offset: Offset((_anim.value * 2 - 1) * 200, 0),
            child: Container(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Colors.transparent,
                    Color.fromRGBO(255, 255, 255, .35),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// .toast：深色药丸 rgba(15,27,45,.92)、padding 10/18、圆角 20、14 字、入场上移淡入
class _ToastBubble extends StatelessWidget {
  const _ToastBubble({super.key, required this.msg});
  final String msg;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: const Duration(milliseconds: 250),
    curve: const Cubic(0.32, 0.72, 0, 1),
    builder: (context, t, child) => Opacity(
      opacity: t,
      child: Transform.translate(offset: Offset(0, 10 * (1 - t)), child: child),
    ),
    child: Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.9,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
      decoration: BoxDecoration(
        color: const Color.fromRGBO(15, 27, 45, .92),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        msg,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 14, color: Colors.white),
      ),
    ),
  );
}
