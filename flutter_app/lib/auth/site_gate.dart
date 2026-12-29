import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/glass.dart';
import '../theme/press_scale.dart';
import '../theme/tokens.dart';
import 'gate_icon.dart';
import 'repository.dart';
import 'site_gate_cache_memory.dart'
    if (dart.library.js_interop) 'site_gate_cache_web.dart'
    as cache_platform;

/// 原站 App.tsx 的 gate 三态：loading 查状态中，open 要输访问密码，
/// pass 通过（没设密码也算通过）。
enum SiteGatePhase { loading, open, pass }

/// 站点门 + 账号初始化状态机，逐条对照原站 App.tsx / SiteGate.tsx：
/// - 启动先问 /site/status；本地记得「没设密码」直接放行不等后端，
///   后台再确认；2.5 秒后端没回话先放行，确认要密码再弹门；
///   后端连不上先放行，页面内再提示。
/// - 过门后才初始化账号：本机记得 ID 且有凭证就校验账号还在；
///   记得 ID 没凭证走重新认领；没记得就新建「我」，绝不自动认领
///   库里已有账号。
/// - 账号真卡住（没凭证，或凭证与账号对不上）才拦下给恢复屏；
///   纯网络抖动不拦。
/// - 任何请求回 401 need_site_password 都弹回访问密码门
///   （原站 api.ts 派 linverse:site-locked 事件，App 监听）。
class SiteGateController extends ChangeNotifier {
  SiteGateController(
    this.repository, {
    SiteGateCache? cache,
    this.fallbackDelay = const Duration(milliseconds: 2500),
  }) : cache = cache ?? cache_platform.createSiteGateCache();

  final SiteGateRepository repository;
  final SiteGateCache cache;

  /// 原站开屏兜底 2.5 秒；测试可注入更短/更长。
  final Duration fallbackDelay;

  SiteGatePhase phase = SiteGatePhase.loading;

  /// 账号卡住屏的红色错误文案，null 表示没卡住。
  String? accountError;

  /// 注册关闭屏（新设备自动建号被注册总闸拒绝时）。
  bool signupBlocked = false;

  /// 当前账号 ID（原站 profileId），初始化/切换成功后更新。
  String? profileId;

  /// 本机记得的账号 ID（原站 getPid()），恢复屏文案与认领按钮用。
  String? rememberedId;

  bool _started = false;
  bool _statusDone = false;
  bool _bootstrapping = false;
  bool _bootstrapQueued = false;
  Timer? _fallbackTimer;

  ProfileSessionStore get _store => repository.sessionStore;

  void start() {
    if (_started) return;
    _started = true;
    unawaited(_start());
  }

  Future<void> _start() async {
    rememberedId = await _store.rememberedProfileId();
    profileId = rememberedId;
    final cached = await cache.readPasswordSet();
    final cachedNoPw = cached == false;
    if (cachedNoPw) _pass();
    _fallbackTimer = Timer(fallbackDelay, () {
      // 原站只看 gateDone；这里多守一条：已被 need_site_password
      // 弹回门时不许兜底放行把门顶掉。
      if (!_statusDone && phase == SiteGatePhase.loading) _pass();
    });
    try {
      final status = await repository.siteStatus();
      _statusDone = true;
      _fallbackTimer?.cancel();
      await cache.writePasswordSet(status.passwordSet);
      if (status.passwordSet && !status.authed) {
        phase = SiteGatePhase.open;
        notifyListeners();
      } else {
        _pass();
      }
    } catch (_) {
      _statusDone = true;
      _fallbackTimer?.cancel();
      // 后端连不上：先放行，页面内再提示（原站 catch 同款）。
      if (!cachedNoPw && phase == SiteGatePhase.loading) _pass();
    }
  }

  /// need_site_password 时弹回访问密码门（原站 onLock）。
  void lock() {
    if (phase == SiteGatePhase.open) return;
    phase = SiteGatePhase.open;
    notifyListeners();
  }

  void _pass() {
    final wasPass = phase == SiteGatePhase.pass;
    phase = SiteGatePhase.pass;
    notifyListeners();
    if (!wasPass) unawaited(_bootstrap());
  }

  /// 访问密码门「进入」：验证成功服务端种 cookie，随后过门初始化。
  Future<void> enterWithPassword(String password) async {
    await repository.siteVerify(password);
    _pass();
  }

  /// 门上找回账号：先过访问密码门，再凭账号 ID + 账号密码登录切换。
  /// 失败恢复本机原账号，不清空——清空了下次进站会再造一个空号。
  Future<void> recoverAtGate({
    required String sitePassword,
    required String id,
    required String password,
  }) async {
    final previousId = await _store.rememberedProfileId();
    final previousToken = previousId == null
        ? null
        : await _store.profileToken(previousId);
    try {
      await repository.siteVerify(sitePassword);
      final account = await repository.accountLogin(id, password);
      profileId = account.username;
      rememberedId = account.username;
      accountError = null;
      signupBlocked = false;
      _pass();
    } catch (_) {
      await _store.writeProfileToken(id, '');
      if (previousId != null) {
        await _store.rememberProfileId(previousId);
        await _store.writeProfileToken(previousId, previousToken ?? '');
      } else {
        await _store.clearRememberedProfileId();
      }
      rememberedId = previousId;
      rethrow;
    }
  }

  Future<void> _bootstrap() async {
    if (_bootstrapping) {
      _bootstrapQueued = true;
      return;
    }
    _bootstrapping = true;
    try {
      do {
        _bootstrapQueued = false;
        await _bootstrapOnce();
      } while (_bootstrapQueued && phase == SiteGatePhase.pass);
    } finally {
      _bootstrapping = false;
    }
  }

  Future<void> _bootstrapOnce() async {
    if (phase != SiteGatePhase.pass) return;
    final saved = await _store.rememberedProfileId();
    rememberedId = saved;
    try {
      if (saved != null) {
        final token = await _store.profileToken(saved);
        if (token == null) {
          // 旧版本账号首次升级：用站点访问权限绑定独立随机凭证。
          final profile = await repository.claimProfileForGate(saved);
          profileId = profile.username;
          rememberedId = profile.username;
        } else {
          final profiles = await repository.listProfilesForGate();
          if (!profiles.any((p) => p.username == saved)) {
            throw const GateFailure('账号凭证与当前账号不匹配，请检查本设备保存的账号信息');
          }
          profileId = saved;
        }
      } else {
        // 新设备只创建新账号，不枚举或自动认领数据库里的其他账号。
        final profile = await repository.createProfileForGate('我');
        profileId = profile.username;
        rememberedId = profile.username;
      }
      // 原站初始化成功不清 accountError，need_site_password 弹门后
      // 过门重跑成功仍卡在恢复屏；这里清掉，让状态正确退出。
      accountError = null;
      signupBlocked = false;
      notifyListeners();
    } on GateFailure catch (error) {
      if (error.needSitePassword) lock();
      if (saved == null && error.signupClosed) {
        // 原站 signupBlocked 屏在 App.tsx 里从未被置 true（死代码），
        // 注册关闭时实际落到账号卡住屏；这里按该屏的设计意图接线：
        // 新设备建号被总闸拒绝就进注册关闭屏，仍可恢复已有账号。
        signupBlocked = true;
        accountError = null;
        notifyListeners();
        return;
      }
      final token = saved == null ? null : await _store.profileToken(saved);
      final stuck =
          token == null || RegExp(r'凭证|不匹配|找不到当前账号').hasMatch(error.message);
      if (stuck) {
        accountError = error.message;
        notifyListeners();
      }
      // 非卡住错误原站只弹 toast 留在 App 内；Flutter 暂无原站
      // toast 组件，父代理接线时补（见报告 P1）。
    } catch (_) {
      // 非 GateFailure 的意外错误按原站兜底文案处理。
      final token = saved == null ? null : await _store.profileToken(saved);
      if (token == null) {
        accountError = '账号验证失败，请重试';
        notifyListeners();
      }
    }
  }

  /// 恢复屏「重新认领本账号」。
  Future<void> retryClaim() async {
    final saved = await _store.rememberedProfileId();
    if (saved == null) return;
    try {
      final profile = await repository.claimProfileForGate(saved);
      profileId = profile.username;
      rememberedId = profile.username;
      accountError = null;
      notifyListeners();
    } on GateFailure catch (error) {
      if (error.needSitePassword) lock();
      accountError = error.message;
      notifyListeners();
    }
  }

  /// 恢复屏「新建一个账号」：旧账号数据不会丢，仍在服务器上。
  Future<void> createNewAccount() async {
    try {
      final profile = await repository.createProfileForGate('我');
      profileId = profile.username;
      rememberedId = profile.username;
      accountError = null;
      notifyListeners();
    } on GateFailure catch (error) {
      if (error.needSitePassword) lock();
      accountError = error.message;
      notifyListeners();
    }
  }

  /// 恢复屏 / 注册关闭屏「验证并恢复账号」：账号 ID + 账号密码登录。
  /// 失败抛 GateFailure 给表单显示，不碰本机已存账号 ID。
  Future<void> restoreByPassword(String id, String password) async {
    final account = await repository.accountLogin(id, password);
    profileId = account.username;
    rememberedId = account.username;
    accountError = null;
    signupBlocked = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _fallbackTimer?.cancel();
    super.dispose();
  }
}

/// .gate：全屏居中，padding 24，子元素 gap 6，msgIn .25s 入场。
class _GateScaffold extends StatelessWidget {
  const _GateScaffold({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          const GlassBackground(),
          LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 250),
                    curve: const Cubic(0.32, 0.72, 0, 1),
                    builder: (context, t, child) => Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, 6 * (1 - t)),
                        child: child,
                      ),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        for (final (index, child) in children.indexed) ...[
                          if (index > 0) const SizedBox(height: 6),
                          child,
                        ],
                      ],
                    ),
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

/// .gate-title：26px / 800 / letter-spacing .5px。
class _GateTitle extends StatelessWidget {
  const _GateTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Text(
      text,
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 26,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.5,
        color: colors.ink,
      ),
    );
  }
}

/// .spin：26px 圆环，3px 边，顶部蓝，.8s 线性旋转。
class GateSpin extends StatefulWidget {
  const GateSpin({super.key});

  @override
  State<GateSpin> createState() => _GateSpinState();
}

class _GateSpinState extends State<GateSpin>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Semantics(
      label: '加载中',
      child: SizedBox(
        width: 26,
        height: 26,
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) => CustomPaint(
            painter: _SpinPainter(
              track: colors.blueSoft2,
              head: colors.blue,
              turns: _controller.value,
            ),
          ),
        ),
      ),
    );
  }
}

class _SpinPainter extends CustomPainter {
  const _SpinPainter({
    required this.track,
    required this.head,
    required this.turns,
  });

  final Color track;
  final Color head;
  final double turns;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    paint.color = track;
    canvas.drawCircle(rect.center, (size.width - 3) / 2, paint);
    paint.color = head;
    canvas.drawArc(
      rect.deflate(1.5),
      -math.pi / 2 + turns * 2 * math.pi,
      math.pi / 2,
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(_SpinPainter old) =>
      old.turns != turns || old.track != track || old.head != head;
}

/// gate loading：Linverse + Spin（App.tsx gate==='loading'）。
class GateLoadingScreen extends StatelessWidget {
  const GateLoadingScreen({super.key});

  @override
  Widget build(BuildContext context) =>
      const _GateScaffold(children: [_GateTitle('Linverse'), GateSpin()]);
}

/// .input：padding 11/13，1.5px --line 边，radius 12，
/// 玻璃凹槽底 --g-input-bg，focus 边变蓝 + 3px 蓝色光环。
class _GateInput extends StatefulWidget {
  const _GateInput({
    required this.controller,
    required this.placeholder,
    this.focusNode,
    this.obscureText = false,
    this.textAlign = TextAlign.start,
    this.autofocus = false,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String placeholder;
  final FocusNode? focusNode;
  final bool obscureText;
  final TextAlign textAlign;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  @override
  State<_GateInput> createState() => _GateInputState();
}

class _GateInputState extends State<_GateInput> {
  late final FocusNode _focusNode = widget.focusNode ?? FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocus);
  }

  void _onFocus() {
    if (mounted) setState(() => _focused = _focusNode.hasFocus);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocus);
    if (widget.focusNode == null) _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(Tokens.radiusSm),
      borderSide: BorderSide(
        color: _focused ? colors.blue : colors.line,
        width: 1.5,
      ),
    );
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
        boxShadow: _focused
            ? const [
                BoxShadow(
                  color: Color.fromRGBO(59, 130, 246, .18),
                  spreadRadius: 3,
                ),
              ]
            : null,
      ),
      child: TextField(
        controller: widget.controller,
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        obscureText: widget.obscureText,
        textAlign: widget.textAlign,
        onSubmitted: widget.onSubmitted,
        cursorColor: colors.ink,
        style: TextStyle(fontSize: 16, color: colors.ink),
        decoration: InputDecoration(
          isDense: true,
          filled: true,
          fillColor: colors.input,
          hintText: widget.placeholder,
          hintStyle: TextStyle(fontSize: 16, color: colors.ink3),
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

/// .btn：padding 11/18，radius 12，16px/600，按下 scale .96，
/// 禁用 opacity .5；.btn-ghost 蓝软底 + 深蓝字。
class _GateButton extends StatelessWidget {
  const _GateButton({
    required this.label,
    required this.onPressed,
    this.ghost = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool ghost;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final enabled = onPressed != null;
    final button = TextButton(
      onPressed: onPressed,
      style: ButtonStyle(
        backgroundColor: WidgetStatePropertyAll(
          ghost ? colors.blueSoft : colors.blue,
        ),
        foregroundColor: WidgetStatePropertyAll(
          ghost ? colors.blueDeep : Colors.white,
        ),
        overlayColor: const WidgetStatePropertyAll(Colors.transparent),
        splashFactory: NoSplash.splashFactory,
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 18, vertical: 11),
        ),
        minimumSize: const WidgetStatePropertyAll(Size.zero),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
          ),
        ),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(fontFamily: 'NotoSansSC', fontSize: 16, fontWeight: FontWeight.w700),
        ),
      ),
      child: Text(label),
    );
    final sized = SizedBox(width: double.infinity, child: button);
    if (!enabled) return Opacity(opacity: 0.5, child: sized);
    return PressScale(scale: 0.96, child: sized);
  }
}

/// .gate-err：红色 13px，最小高 18。
class _GateError extends StatelessWidget {
  const _GateError(this.text, {this.center = true});

  final String text;
  final bool center;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 18),
      child: Text(
        text,
        textAlign: center ? TextAlign.center : TextAlign.start,
        style: const TextStyle(fontSize: 13, color: Tokens.red),
      ),
    );
  }
}

/// 访问密码门（SiteGate.tsx）：进入模式 + 找回账号模式。
/// 门上不列出账号：公开入口列出账号等于告诉别人有哪些账号 ID 能试。
class SiteGateScreen extends StatefulWidget {
  const SiteGateScreen({super.key, required this.controller});

  final SiteGateController controller;

  @override
  State<SiteGateScreen> createState() => _SiteGateScreenState();
}

class _SiteGateScreenState extends State<SiteGateScreen> {
  final _sitePassword = TextEditingController();
  final _recoverId = TextEditingController();
  final _recoverPassword = TextEditingController();
  final _siteFocus = FocusNode();
  bool _recover = false;
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _sitePassword.dispose();
    _recoverId.dispose();
    _recoverPassword.dispose();
    _siteFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final password = _sitePassword.text.trim();
    if (password.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await widget.controller.enterWithPassword(password);
    } on GateFailure catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = '密码不对，再试一次');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submitRecover() async {
    final sitePassword = _sitePassword.text.trim();
    final id = _recoverId.text.trim();
    final password = _recoverPassword.text.trim();
    if (sitePassword.isEmpty || id.isEmpty || password.isEmpty) {
      setState(
        () => _error = sitePassword.isEmpty ? '请输入访问密码' : '请输入账号 ID 和账号密码',
      );
      return;
    }
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await widget.controller.recoverAtGate(
        sitePassword: sitePassword,
        id: id,
        password: password,
      );
    } on GateFailure catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = '登录失败');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _switchMode(bool recover) {
    setState(() {
      _recover = recover;
      _error = '';
    });
    // 原站切模式后访问密码框 autoFocus（新挂载的 input）。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _siteFocus.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    Widget gateInput({
      required TextEditingController controller,
      required String placeholder,
      bool obscure = false,
      FocusNode? focusNode,
      bool autofocus = false,
      required VoidCallback onSubmit,
    }) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 300),
        child: SizedBox(
          width: double.infinity,
          child: _GateInput(
            controller: controller,
            placeholder: placeholder,
            obscureText: obscure,
            textAlign: TextAlign.center,
            focusNode: focusNode,
            autofocus: autofocus,
            onSubmitted: (_) => onSubmit(),
          ),
        ),
      );
    }

    Widget gateButton(
      String label,
      VoidCallback? onPressed, {
      bool ghost = false,
      double marginTop = 8,
    }) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 300),
        child: Padding(
          padding: EdgeInsets.only(top: marginTop),
          child: SizedBox(
            width: double.infinity,
            child: _GateButton(
              label: label,
              onPressed: onPressed,
              ghost: ghost,
            ),
          ),
        ),
      );
    }

    return _GateScaffold(
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: Image.memory(
              gateIconPng,
              width: 84,
              height: 84,
              semanticLabel: 'Linverse',
            ),
          ),
        ),
        const _GateTitle('Linverse'),
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 14),
          child: Text(
            _recover ? '找回账号：账号 ID 加账号密码登录' : '输入访问密码进入',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: colors.ink3),
          ),
        ),
        gateInput(
          controller: _sitePassword,
          placeholder: '访问密码',
          obscure: true,
          focusNode: _siteFocus,
          autofocus: true,
          onSubmit: _recover ? _submitRecover : _submit,
        ),
        if (_recover) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: gateInput(
              controller: _recoverId,
              placeholder: '账号 ID',
              onSubmit: _submitRecover,
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: gateInput(
              controller: _recoverPassword,
              placeholder: '账号密码',
              obscure: true,
              onSubmit: _submitRecover,
            ),
          ),
        ],
        if (_error.isNotEmpty) _GateError(_error),
        if (!_recover) ...[
          gateButton(_busy ? '验证中…' : '进入', _busy ? null : _submit),
          gateButton(
            '找回账号',
            () => _switchMode(true),
            ghost: true,
            marginTop: 10,
          ),
        ] else ...[
          gateButton(
            _busy ? '验证中…' : '用密码登录并切换',
            _busy ? null : _submitRecover,
          ),
          gateButton(
            '返回',
            () => _switchMode(false),
            ghost: true,
            marginTop: 10,
          ),
        ],
      ],
    );
  }
}

/// 已有账号 ID + 账号密码恢复表单：账号问题屏与注册关闭屏共用
/// （App.tsx 两处同款输入与按钮，Enter 不提交，与原站一致）。
class _RestoreForm extends StatefulWidget {
  const _RestoreForm({required this.controller});

  final SiteGateController controller;

  @override
  State<_RestoreForm> createState() => _RestoreFormState();
}

class _RestoreFormState extends State<_RestoreForm> {
  final _id = TextEditingController();
  final _password = TextEditingController();
  bool _restoring = false;
  String _error = '';

  @override
  void dispose() {
    _id.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final id = _id.text.trim();
    final password = _password.text.trim();
    if (id.isEmpty || password.isEmpty) {
      setState(() => _error = '请输入账号 ID 和账号密码');
      return;
    }
    if (_restoring) return;
    setState(() {
      _restoring = true;
      _error = '';
    });
    try {
      await widget.controller.restoreByPassword(id, password);
      _password.clear();
    } on GateFailure catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) setState(() => _error = '账号恢复失败');
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GateInput(controller: _id, placeholder: '已有账号 ID'),
        const SizedBox(height: 8),
        _GateInput(
          controller: _password,
          placeholder: '账号密码',
          obscureText: true,
        ),
        if (_error.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _GateError(_error, center: false),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: _GateButton(
            label: _restoring ? '验证中…' : '验证并恢复账号',
            onPressed: _restoring ? null : _submit,
          ),
        ),
      ],
    );
  }
}

/// 恢复表单容器：width min(320px, 88vw)，margin-top 20。
class _RestoreBox extends StatelessWidget {
  const _RestoreBox({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final width = math.min(320.0, MediaQuery.sizeOf(context).width * 0.88);
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: SizedBox(width: width, child: child),
    );
  }
}

/// 账号验证出了问题屏（App.tsx accountError）：重新认领 / 新建 /
/// 账号密码恢复三条路。本机账号已不存在时藏起认领按钮，
/// 别让用户在一条死路上反复点。
class AccountProblemScreen extends StatefulWidget {
  const AccountProblemScreen({super.key, required this.controller});

  final SiteGateController controller;

  @override
  State<AccountProblemScreen> createState() => _AccountProblemScreenState();
}

class _AccountProblemScreenState extends State<AccountProblemScreen> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final controller = widget.controller;
    final error = controller.accountError ?? '';
    final rememberedGone = RegExp(r'不存在|找不到当前账号').hasMatch(error);
    final remembered = controller.rememberedId;
    return _GateScaffold(
      children: [
        const _GateTitle('账号验证出了问题'),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: Text(
              rememberedGone
                  ? '这台设备记得账号 ID ${remembered ?? '（未知）'}，但这个账号在服务器上不存在（可能是以前的测试账号，已被清理）。重新认领没用，请新建一个账号，或用账号 ID + 密码登录你的已有账号。'
                  : '这台设备记得账号 ID ${remembered ?? '（未知）'}，但登录凭证丢了（比如浏览器数据被清理），现在对话、词典、设置这些需要账号的功能都用不了。选一条路恢复：',
              style: TextStyle(fontSize: 14, height: 1.6, color: colors.ink2),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 320),
            child: _GateError(error, center: false),
          ),
        ),
        _RestoreBox(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (remembered != null && !rememberedGone)
                _GateButton(
                  label: _busy ? '认领中…' : '重新认领本账号',
                  onPressed: _busy ? null : () => _run(controller.retryClaim),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: _GateButton(
                  label: '新建一个账号',
                  ghost: true,
                  onPressed: _busy
                      ? null
                      : () => _run(controller.createNewAccount),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 20, bottom: 8),
                child: Text(
                  '或者用账号密码登录',
                  style: TextStyle(fontSize: 13, color: colors.ink3),
                ),
              ),
              _RestoreForm(controller: controller),
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '旧账号的数据不会丢：新建账号后，旧账号仍在。',
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: colors.ink3,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 注册关闭屏（App.tsx signupBlocked）：不允许新建账号，
/// 但仍提供恢复已有账号的入口。
class SignupBlockedScreen extends StatelessWidget {
  const SignupBlockedScreen({super.key, required this.controller});

  final SiteGateController controller;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return _GateScaffold(
      children: [
        const _GateTitle('Linverse'),
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(
            '站长暂未开放新账号注册',
            style: TextStyle(fontSize: 14, color: colors.ink2),
          ),
        ),
        _RestoreBox(child: _RestoreForm(controller: controller)),
      ],
    );
  }
}
