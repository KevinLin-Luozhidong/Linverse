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

/// 站点门 + 登录状态机：
/// - 启动先问 /site/status；本地记得「没设密码」直接放行不等后端，
///   后台再确认；2.5 秒后端没回话先放行，确认要密码再弹门；
///   后端连不上先放行，页面内再提示。
/// - 过门后校验本机数据会话：有完整会话且账号还在就进主界面；
///   没有会话、会话与账号对不上，一律按未登录走正常登录页
///   （邮箱/用户名登录、注册、邮箱找回密码）。旧「账号 ID +
///   账号密码恢复/认领」流程已删除，不再自动建号、不再认领。
/// - 纯网络抖动不把已登录用户踢回登录页。
/// - 任何请求回 401 need_site_password 都弹回访问密码门
///   （原站 api.ts 派 linverse:site-locked 事件，App 监听）。
class SiteGateController extends ChangeNotifier {
  SiteGateController(
    this.repository, {
    this.validateAccount,
    this.onInvalidSession,
    SiteGateCache? cache,
    this.fallbackDelay = const Duration(milliseconds: 2500),
  }) : cache = cache ?? cache_platform.createSiteGateCache();

  final SiteGateRepository repository;
  final Future<bool> Function()? validateAccount;
  final Future<void> Function()? onInvalidSession;
  final SiteGateCache cache;
  bool checkingSession = false;
  int _generation = 0;

  void showLogin() {
    _generation++;
    profileId = null;
    checkingSession = false;
    needsLogin = true;
    notifyListeners();
  }

  /// 原站开屏兜底 2.5 秒；测试可注入更短/更长。
  final Duration fallbackDelay;

  SiteGatePhase phase = SiteGatePhase.loading;

  /// 未登录：过门后没有可用数据会话，显示正常登录页。
  bool needsLogin = false;

  /// 当前数据账号 ID，校验/登录成功后更新（主界面按它重挂载）。
  String? profileId;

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
    final cached = await cache.readPasswordSet();
    final cachedNoPw = cached == false;
    if (cachedNoPw) _pass();
    _fallbackTimer = Timer(fallbackDelay, () {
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
      if (!cachedNoPw && phase == SiteGatePhase.loading) _pass();
    }
  }

  /// need_site_password 时弹回访问密码门（原站 onLock）。
  void lock() {
    if (phase == SiteGatePhase.open) return;
    _generation++;
    phase = SiteGatePhase.open;
    notifyListeners();
  }

  void _pass() {
    final wasPass = phase == SiteGatePhase.pass;
    if (!wasPass) checkingSession = true;
    phase = SiteGatePhase.pass;
    notifyListeners();
    if (!wasPass) unawaited(_bootstrap());
  }

  /// 访问密码门「进入」：验证成功服务端种 cookie，随后过门校验会话。
  Future<void> enterWithPassword(String password) async {
    await repository.siteVerify(password);
    _pass();
  }

  /// 正常登录/注册成功后重新校验会话，进主界面。
  Future<void> refreshAfterLogin() => _bootstrap();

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
    final generation = _generation;
    try {
      if (validateAccount != null && !await validateAccount!()) {
        if (generation == _generation) showLogin();
        return;
      }
    } catch (_) {
      if (generation == _generation) showLogin();
      return;
    }
    final session = await _store.read();
    if (generation != _generation) return;
    if (session == null) {
      showLogin();
      return;
    }
    try {
      final profiles = await repository.listProfilesForGate();
      if (generation != _generation) return;
      if (!profiles.any((p) => p.username == session.profileId)) {
        await (onInvalidSession?.call() ?? _store.clear());
        if (generation == _generation) showLogin();
        return;
      }
    } on GateFailure catch (error) {
      if (generation != _generation) return;
      if (error.needSitePassword) {
        lock();
        return;
      }
      if (error.statusCode == 401 || error.code == 'need_profile_auth') {
        await (onInvalidSession?.call() ?? _store.clear());
        if (generation == _generation) showLogin();
        return;
      }
      if (validateAccount != null) return showLogin();
    } catch (_) {
      if (generation != _generation) return;
      if (validateAccount != null) return showLogin();
    }
    checkingSession = false;
    profileId = session.profileId;
    needsLogin = false;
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
    this.obscureText = false,
    this.textAlign = TextAlign.start,
    this.autofocus = false,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final String placeholder;
  final bool obscureText;
  final TextAlign textAlign;
  final bool autofocus;
  final ValueChanged<String>? onSubmitted;

  @override
  State<_GateInput> createState() => _GateInputState();
}

class _GateInputState extends State<_GateInput> {
  late final FocusNode _focusNode = FocusNode();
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
    _focusNode.dispose();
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

/// .btn：padding 11/18，radius 12，16px/600，按下 scale .96，禁用 opacity .5。
class _GateButton extends StatelessWidget {
  const _GateButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final enabled = onPressed != null;
    final button = TextButton(
      onPressed: onPressed,
      style: ButtonStyle(
        backgroundColor: WidgetStatePropertyAll(colors.blue),
        foregroundColor: const WidgetStatePropertyAll(Colors.white),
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
          TextStyle(
            fontFamily: 'NotoSansSC',
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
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
  const _GateError(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 18),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 13, color: Tokens.red),
      ),
    );
  }
}

/// 访问密码门：只输访问密码进入。门上不再有找回账号入口，
/// 账号登录/注册/找回密码都在过门后的正常登录页。
class SiteGateScreen extends StatefulWidget {
  const SiteGateScreen({super.key, required this.controller});

  final SiteGateController controller;

  @override
  State<SiteGateScreen> createState() => _SiteGateScreenState();
}

class _SiteGateScreenState extends State<SiteGateScreen> {
  final _sitePassword = TextEditingController();
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _sitePassword.dispose();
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

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    Widget constrained(Widget child) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 300),
      child: SizedBox(width: double.infinity, child: child),
    );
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
            '输入访问密码进入',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: colors.ink3),
          ),
        ),
        constrained(
          _GateInput(
            controller: _sitePassword,
            placeholder: '访问密码',
            obscureText: true,
            textAlign: TextAlign.center,
            autofocus: true,
            onSubmitted: (_) => _submit(),
          ),
        ),
        if (_error.isNotEmpty) _GateError(_error),
        constrained(
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _GateButton(
              label: _busy ? '验证中…' : '进入',
              onPressed: _busy ? null : _submit,
            ),
          ),
        ),
      ],
    );
  }
}
