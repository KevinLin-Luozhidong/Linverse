import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/glass_input.dart';
import '../theme/tokens.dart';
import 'repository.dart';
import 'validation.dart';

// 账号页共用表单骨架：原站没有登录/注册页，按原站设计语言对齐——
// 玻璃拟态（G2 卡 blur 14 + --g2-bd 边）、背景光晕（body::before 四层）、
// .input 玻璃凹槽、.btn 主按钮、.seg 分段、.dots 步骤点、.empty/.spin 空与加载、
// 深浅两套 token。文案只用账号口径本身，不写「尚未接入」之类自创话术：
// 服务不可用时用原站式合理错误表达（暂时无法完成，请稍后再试）。

const authEase = Cubic(0.32, 0.72, 0, 1);

bool authDark(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

/// --blue-soft：浅 .12 / 深 .14
Color authBlueSoft(BuildContext context) =>
    Tokens.palette(context).blue
        .withValues(alpha: authDark(context) ? .14 : .12);

/// G2 伪玻璃卡：--g2-bg 底 + --g2-bd 边 + 高光阴影，不做 BackdropFilter。
/// 2026-12-30 用户真机录屏：iOS Safari 键盘收起时整页撕裂卡顿——
/// 键盘动画每帧改视口高度，大卡 blur 14 + 顶栏 blur 12 每帧重画模糊，
/// CanvasKit 跟不上。伪玻璃底色/边/高光/noise 与真玻璃同值，只少一层
/// 对渐变背景的模糊（原站长列表同走伪玻璃性能红线），键盘/滚动不再重画。
class AuthGlassCard extends StatelessWidget {
  const AuthGlassCard({
    super.key,
    required this.child,
    this.radius = 20,
    this.padding,
  });
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      tier: GlassTier.g2Pseudo,
      borderRadius: BorderRadius.circular(radius),
      padding: (padding ?? EdgeInsets.zero).add(const EdgeInsets.all(1)),
      child: child,
    );
  }
}

/// .spin：26 圆、3 边、顶边蓝、0.8s 线性转。
class AuthSpin extends StatefulWidget {
  const AuthSpin({super.key});
  @override
  State<AuthSpin> createState() => _AuthSpinState();
}

class _AuthSpinState extends State<AuthSpin>
    with SingleTickerProviderStateMixin {
  late final controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  )..repeat();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Semantics(
      label: '加载中',
      child: RotationTransition(
        turns: controller,
        child: Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: colors.blue.withValues(
                alpha: authDark(context) ? .26 : .20,
              ),
              width: 3,
            ),
          ),
          child: CustomPaint(painter: _SpinTopPainter(colors.blue)),
        ),
      ),
    );
  }
}

class _SpinTopPainter extends CustomPainter {
  const _SpinTopPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawArc(
      Offset.zero & size,
      -math.pi / 2 - 0.7,
      1.4,
      false,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_SpinTopPainter old) => old.color != color;
}

/// 原站 sparkle 线条图标（components.tsx PATHS.sparkle）。
class AuthSparkle extends StatelessWidget {
  const AuthSparkle({super.key, required this.size, required this.color});
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size.square(size), painter: _SparklePainter(color));
}

class _SparklePainter extends CustomPainter {
  const _SparklePainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    const lines = [
      (Offset(12, 3), Offset(12, 7)),
      (Offset(12, 17), Offset(12, 21)),
      (Offset(3, 12), Offset(7, 12)),
      (Offset(17, 12), Offset(21, 12)),
      (Offset(6, 6), Offset(8.5, 8.5)),
      (Offset(15.5, 15.5), Offset(18, 18)),
      (Offset(18, 6), Offset(15.5, 8.5)),
      (Offset(8.5, 15.5), Offset(6, 18)),
    ];
    for (final (a, b) in lines) {
      canvas.drawLine(a, b, paint);
    }
  }

  @override
  bool shouldRepaint(_SparklePainter old) => old.color != color;
}

abstract class AuthPage extends StatefulWidget {
  const AuthPage({
    super.key,
    this.repository = const UnavailableAuthRepository(),
  });
  final AuthRepository repository;
}

abstract class AuthState<Page extends AuthPage> extends State<Page> {
  // 入场动画 tween 固定同一对象：每帧 new Tween 会让
  // TweenAnimationBuilder 每次重建（倒计时每秒 setState）都重启动画判定。
  static final _entrance = Tween<double>(begin: 0, end: 1);
  final form = GlobalKey<FormState>();
  final _inputs = <String, TextEditingController>{};
  final _nodes = <String, FocusNode>{};
  ContextMenuController? _pasteMenu;
  final _visible = <String>{};
  final _remaining = <CodePurpose, int>{};
  Timer? _timer;
  bool busy = false;
  String? error;
  String? notice;
  AuthRepository get repo => widget.repository;
  TextEditingController input(String key) =>
      _inputs.putIfAbsent(key, TextEditingController.new);
  String get email => input('email').text.trim();
  String get password => input('password').text;
  String get newPassword => input('newPassword').text;
  String get code => input('code').text;

  void clearSecrets() {
    for (final key in [
      'password',
      'newPassword',
      'confirm',
      'code',
      'oldCode',
    ]) {
      _inputs[key]?.clear();
    }
    _visible.clear();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _pasteMenu?.remove();
    for (final controller in _inputs.values) {
      controller.dispose();
    }
    for (final node in _nodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  /// 输入框拿到焦点（点按/键盘「下一项」/自动填充）后，等键盘动画
  /// 走完再把框滚到键盘上方；已完整可见就不动，桌面点击不跳页。
  FocusNode _node(String key) => _nodes.putIfAbsent(key, () {
    final node = FocusNode();
    node.addListener(() {
      final fieldContext = node.context;
      if (node.hasFocus && fieldContext != null) {
        _reveal(fieldContext);
      }
    });
    return node;
  });

  void _reveal(BuildContext fieldContext) {
    Future.delayed(const Duration(milliseconds: 280), () {
      if (!mounted || !fieldContext.mounted) {
        return;
      }
      final keyboard = MediaQuery.viewInsetsOf(fieldContext).bottom;
      if (keyboard <= 0) {
        return;
      }
      final box = fieldContext.findRenderObject() as RenderBox?;
      if (box != null && box.hasSize) {
        final top = box.localToGlobal(Offset.zero).dy;
        final visibleBottom = MediaQuery.sizeOf(fieldContext).height - keyboard;
        // 框下方还要露出主按钮（间距 16 + 按钮约 46），不然填完
        // 确认密码/验证码，按钮正好被键盘盖住一半。
        if (top >= 64 && top + box.size.height + 76 <= visibleBottom - 16) {
          return;
        }
      }
      Scrollable.ensureVisible(
        fieldContext,
        alignment: .08,
        duration: const Duration(milliseconds: 250),
        curve: authEase,
      );
    });
  }

  void transition(VoidCallback change) {
    FocusScope.of(context).unfocus();
    setState(() {
      error = notice = null;
      _visible.clear();
      change();
    });
  }

  Future<void> run<Result>(
    Future<Result> Function() action,
    void Function(Result) success, {
    void Function(AuthFailure)? onFailure,
    bool validate = true,
    bool login = false,
  }) async {
    if (busy) {
      return;
    }
    setState(() {
      error = notice = null;
    });
    if (validate && !form.currentState!.validate()) {
      return;
    }
    if (form.currentState != null) {
      FocusScope.of(context).unfocus();
    }
    setState(() => busy = true);
    late Result result;
    try {
      result = await action();
    } catch (exception) {
      final failure = exception is AuthFailure
          ? exception
          : const AuthFailure(AuthError.unknown);
      if (mounted) {
        setState(() {
          // 未接入/未知故障都用合理错误表达，不把内部状态写上页面
          error = login && failure.code == AuthError.usernameTaken
              ? const AuthFailure(AuthError.credentials).message
              : failure.code == AuthError.unavailable
              ? const AuthFailure(AuthError.unknown).message
              : failure.message;
          onFailure?.call(failure);
        });
      }
      return;
    } finally {
      if (mounted) {
        setState(() => busy = false);
      }
    }
    if (mounted && ModalRoute.of(context)?.isCurrent != false) {
      setState(() => success(result));
    }
  }

  int seconds(CodePurpose purpose) => _remaining[purpose] ?? 0;
  void sent(CodePurpose purpose) {
    notice = '如符合条件，验证码已发送。';
    _remaining[purpose] = 60;
    _timer ??= Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        _timer = null;
        return;
      }
      setState(() {
        _remaining.updateAll((key, value) => value - 1);
        _remaining.removeWhere((key, value) => value <= 0);
        if (_remaining.isEmpty) {
          timer.cancel();
          _timer = null;
        }
      });
    });
  }

  /// .mini-btn：1 边、--card 底、--blue-deep 字、12px 600、圆角 14、
  /// padding 6px 12px，按下 scale .94
  Widget sendButton(
    CodePurpose purpose,
    VoidCallback send, {
    String label = '发送验证码',
  }) {
    final colors = Tokens.palette(context);
    final left = seconds(purpose);
    final enabled = !busy && left <= 0;
    return Align(
      alignment: Alignment.centerRight,
      child: PressScale(
        scale: .94,
        child: TextButton(
          style: TextButton.styleFrom(
            foregroundColor: colors.blueDeep,
            backgroundColor: colors.card,
            disabledForegroundColor: colors.ink3,
            side: BorderSide(color: colors.edge),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            minimumSize: Size.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            textStyle: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          onPressed: enabled ? send : null,
          child: Text(left > 0 ? '$left 秒后重发' : label),
        ),
      ),
    );
  }

  void _showPaste(String key) {
    final node = _node(key);
    final controller = input(key);
    if (busy || !node.hasFocus || controller.text.isNotEmpty) return;
    final editable = node.context?.findAncestorStateOfType<EditableTextState>();
    if (editable == null) return;

    editable.hideToolbar();
    _pasteMenu?.remove();
    final scroll = Scrollable.maybeOf(editable.context)?.position;
    late final ContextMenuController menu;
    menu = ContextMenuController(
      onRemove: () {
        node.removeListener(menu.remove);
        controller.removeListener(menu.remove);
        scroll?.removeListener(menu.remove);
        _pasteMenu = null;
      },
    );
    _pasteMenu = menu;
    node.addListener(menu.remove);
    controller.addListener(menu.remove);
    scroll?.addListener(menu.remove);
    final anchors = editable.contextMenuAnchors;
    menu.show(
      context: editable.context,
      contextMenuBuilder: (_) => TextFieldTapRegion(
        onTapOutside: (_) => menu.remove(),
        child: AdaptiveTextSelectionToolbar.buttonItems(
          anchors: anchors,
          buttonItems: [
            ContextMenuButtonItem(
              type: ContextMenuButtonType.paste,
              onPressed: () {
                menu.remove();
                _pasteEmpty(editable);
              },
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pasteEmpty(EditableTextState editable) async {
    String? text;
    try {
      text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    } on PlatformException {
      text = null;
    } on MissingPluginException {
      text = null;
    }
    if (!mounted ||
        !editable.mounted ||
        busy ||
        !editable.widget.focusNode.hasFocus ||
        editable.textEditingValue.text.isNotEmpty) {
      return;
    }
    if (text != null && text.isNotEmpty) {
      editable.userUpdateTextEditingValue(
        TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        ),
        SelectionChangedCause.toolbar,
      );
    }
    final message = const AuthFailure(AuthError.unknown).message;
    if (editable.textEditingValue.text.isEmpty) {
      setState(() => error = message);
    } else if (error == message) {
      setState(() => error = null);
    }
  }

  /// .field + .field-label（13px ink2 600，下距 6）+ .input 玻璃凹槽
  /// （--g-input-bg、1.5 边、圆角 12、padding 11px 13px、16px，聚焦蓝边）
  Widget field(
    String key,
    String label,
    String hint, {
    String? Function(String)? check,
    String? helper,
    bool secret = false,
    TextInputType? keyboard,
    VoidCallback? submit,
    GlobalKey<FormFieldState<String>>? fieldKey,
    List<TextInputFormatter>? formatters,
  }) {
    final colors = Tokens.palette(context);
    final hidden = !_visible.contains(key);
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(Tokens.radiusSm),
      borderSide: const BorderSide(color: Colors.transparent, width: 1.5),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: colors.ink2,
            ),
          ),
        ),
        GlassInput(
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
          child: TextFormField(
            key: fieldKey ?? ValueKey(key),
            controller: input(key),
            focusNode: _node(key),
            onTap: () => _showPaste(key),
            inputFormatters: formatters,
            enabled: !busy,
            autofillHints: [hint],
            obscureText: secret && hidden,
            enableSuggestions: !secret,
            autocorrect: false,
            keyboardType:
                keyboard ??
                (secret ? TextInputType.visiblePassword : TextInputType.text),
            textInputAction: submit == null
                ? TextInputAction.next
                : TextInputAction.done,
            onFieldSubmitted: submit == null ? null : (_) => submit(),
            validator: (value) => check?.call(value ?? ''),
            autovalidateMode: AutovalidateMode.onUserInteractionIfError,
            style: TextStyle(fontSize: 16, color: colors.ink),
            decoration: InputDecoration(
              hintText: label,
              hintStyle: TextStyle(fontSize: 16, color: colors.ink3),
              // 要求/说明文字不放 decoration：GlassInput 包住整个
              // TextFormField，helper 会被画进玻璃框里把框撑高
              // （原站 .input 只是一行高，要求写在框外）。
              // helper 在下方框外单独一行渲染。
              errorStyle: const TextStyle(fontSize: 13, color: Tokens.red),
              errorMaxLines: 4,
              filled: false,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 13,
                vertical: 11,
              ),
              border: border,
              enabledBorder: border,
              disabledBorder: border,
              focusedBorder: border,
              errorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Tokens.radiusSm),
                borderSide: const BorderSide(color: Tokens.red, width: 1.5),
              ),
              focusedErrorBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(Tokens.radiusSm),
                borderSide: const BorderSide(color: Tokens.red, width: 1.5),
              ),
              suffixIcon: secret
                  ? PressScale(
                      scale: .88,
                      child: IconButton(
                        tooltip: hidden ? '显示$label' : '隐藏$label',
                        icon: Icon(
                          hidden
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
                          color: colors.ink3,
                        ),
                        onPressed: busy
                            ? null
                            : () => setState(() {
                                if (hidden) {
                                  _visible.add(key);
                                } else {
                                  _visible.remove(key);
                                }
                              }),
                      ),
                    )
                  : null,
            ),
          ),
        ),
        if (helper != null)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 2),
            child: Text(
              helper,
              style: TextStyle(fontSize: 12, color: colors.ink3),
            ),
          ),
      ],
    );
  }

  Widget emailField({
    String label = '邮箱',
    GlobalKey<FormFieldState<String>>? fieldKey,
    VoidCallback? submit,
  }) => field(
    'email',
    label,
    AutofillHints.email,
    keyboard: TextInputType.emailAddress,
    check: validateEmail,
    fieldKey: fieldKey,
    submit: submit,
  );
  Widget passwordField({
    String label = '密码',
    VoidCallback? submit,
    GlobalKey<FormFieldState<String>>? fieldKey,
  }) => field(
    'password',
    label,
    AutofillHints.password,
    secret: true,
    check: (value) => value.isEmpty ? '请输入$label。' : null,
    submit: submit,
    fieldKey: fieldKey,
  );
  List<Widget> passwordPair(VoidCallback submit, {String label = '新密码'}) => [
    field(
      'newPassword',
      label,
      AutofillHints.newPassword,
      secret: true,
      check: validatePassword,
      helper: '至少 8 位，最多 72 字节（UTF-8）',
    ),
    field(
      'confirm',
      '确认密码',
      AutofillHints.newPassword,
      secret: true,
      check: (value) => value == newPassword ? null : '两次密码不一致。',
      submit: submit,
    ),
  ];

  /// 验证码框：autofillHints oneTimeCode 让系统自动填充
  /// （Web 映射 autocomplete="one-time-code"，iOS 键盘上方直接出码），
  /// 数字键盘 + 只收 6 位数字，粘贴/自动填充带空格也不会进框。
  Widget codeField({
    String key = 'code',
    String label = '邮箱验证码',
    VoidCallback? submit,
  }) => field(
    key,
    label,
    AutofillHints.oneTimeCode,
    keyboard: TextInputType.number,
    check: validateCode,
    helper: '6 位数字，10 分钟内有效',
    submit: submit,
    formatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(6),
    ],
  );

  /// .btn：--blue 底白字、padding 11px 18px、圆角 12、16px 600，
  /// 按下 scale .96，禁用透明度 .5
  Widget primary(String label, VoidCallback action, {bool disabled = false}) {
    final colors = Tokens.palette(context);
    final enabled = !busy && !disabled;
    return PressScale(
      scale: .96,
      child: FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: colors.blue,
          foregroundColor: Colors.white,
          disabledBackgroundColor: colors.blue.withValues(alpha: .5),
          disabledForegroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
          minimumSize: const Size(0, 42),
          textStyle: const TextStyle(
            fontFamily: 'NotoSansSC',
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        onPressed: enabled ? action : null,
        child: Text(label),
      ),
    );
  }

  /// .btn-ghost：--blue-soft 底、--blue-deep 字
  Widget ghost(String label, VoidCallback action) {
    final colors = Tokens.palette(context);
    return PressScale(
      scale: .96,
      child: FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: authBlueSoft(context),
          foregroundColor: colors.blueDeep,
          disabledBackgroundColor: authBlueSoft(context),
          disabledForegroundColor: colors.ink3,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
          minimumSize: const Size(0, 42),
          textStyle: const TextStyle(
            fontFamily: 'NotoSansSC',
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        onPressed: busy ? null : action,
        child: Text(label),
      ),
    );
  }

  /// 文字链接：14px 600 --blue-deep，按下 scale .94
  Widget linkButton(String label, VoidCallback action) {
    final colors = Tokens.palette(context);
    return PressScale(
      scale: .94,
      child: TextButton(
        style: TextButton.styleFrom(
          foregroundColor: colors.blueDeep,
          disabledForegroundColor: colors.ink3,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          minimumSize: Size.zero,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: const TextStyle(
            fontFamily: 'NotoSansSC',
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
        onPressed: busy ? null : action,
        child: Text(label),
      ),
    );
  }

  /// .seg 分段：底 --blue-soft、圆角 14、padding 3、gap 2；
  /// 选中 --g-seg-on 底 + --blue-deep 字 + 小影
  Widget seg<T>(
    List<(T, String)> options,
    T selected,
    void Function(T) onChanged,
  ) {
    final colors = Tokens.palette(context);
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: authBlueSoft(context),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        spacing: 2,
        children: [
          for (final (value, label) in options)
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: value == selected ? colors.segOn : Colors.transparent,
                  borderRadius: BorderRadius.circular(11),
                  boxShadow: value == selected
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
                    onTap: busy ? null : () => onChanged(value),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 8,
                      ),
                      child: Text(
                        label,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: value == selected
                              ? colors.blueDeep
                              : colors.ink2,
                        ),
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

  /// .dots / .dot：7px 点、选中拉长 26px 蓝，.25s 过渡
  Widget steps(int current, int total) {
    final colors = Tokens.palette(context);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: 8,
      children: [
        for (var i = 0; i < total; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 250),
            curve: authEase,
            width: i == current ? 26 : 7,
            height: 7,
            decoration: BoxDecoration(
              color: i == current ? colors.blue : colors.line,
              borderRadius: BorderRadius.circular(4),
            ),
          ),
      ],
    );
  }

  /// .safe-note / .kb-footer-tip 式提示块：--blue-soft 底、圆角 12、
  /// padding 10px 12px、12px ink2 行高 1.7
  Widget note(String text, {IconData icon = Icons.info_outline}) {
    final colors = Tokens.palette(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: authBlueSoft(context),
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 7,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 14, color: colors.blue),
          ),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, color: colors.ink2, height: 1.7),
            ),
          ),
        ],
      ),
    );
  }

  /// .empty 空态块：64 圆底 + sparkle 30 + 14px ink3
  Widget emptyBlock(String text) {
    final colors = Tokens.palette(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: authBlueSoft(context),
            ),
            alignment: Alignment.center,
            child: AuthSparkle(size: 30, color: colors.blue),
          ),
          const SizedBox(height: 12),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 14, color: colors.ink3, height: 1.6),
          ),
        ],
      ),
    );
  }

  Widget screen(
    String title,
    String description,
    List<Widget> children, {
    VoidCallback? back,
    Widget? header,
    bool bare = false,
  }) {
    final colors = Tokens.palette(context);
    final formChildren = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        ...children,
        if (error != null || notice != null)
          Semantics(
            liveRegion: true,
            child: error != null
                ? Text(
                    error!,
                    style: const TextStyle(
                      fontSize: 13,
                      color: Tokens.red,
                      height: 1.6,
                    ),
                  )
                : note(notice!, icon: Icons.check_circle_outline),
          ),
      ],
    );
    final panel = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: Tokens.phoneMax),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // .gate-title 26px 800 字距 .5；说明 14px ink2
          Text(
            title,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              letterSpacing: .5,
              color: colors.ink,
            ),
          ),
          if (description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                description,
                style: TextStyle(fontSize: 14, color: colors.ink2, height: 1.6),
              ),
            ),
          if (header != null) ...[const SizedBox(height: 16), header],
          const SizedBox(height: 16),
          AutofillGroup(
            onDisposeAction: AutofillContextAction.cancel,
            child: Form(
              key: form,
              child: bare
                  ? formChildren
                  : AuthGlassCard(
                      padding: const EdgeInsets.all(20),
                      child: formChildren,
                    ),
            ),
          ),
        ],
      ),
    );
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Scaffold(
      backgroundColor: colors.bg,
      // 键盘不缩放整页：默认 resize 会让 Scaffold/背景光晕/玻璃卡
      // 跟着键盘动画每帧改高重排，iOS Safari 上收起慢、页面撕裂
      // （2026-12-30 真机录屏）。改成页面尺寸固定，键盘盖在上面，
      // 只给滚动区加等高底部留白，表单照样能滚到键盘上方。
      resizeToAvoidBottomInset: false,
      body: Stack(
        fit: StackFit.expand,
        children: [
          const RepaintBoundary(child: GlassBackground()),
          SafeArea(
            child: Column(
              children: [
                // brief-nav 式顶行：返回 icon-btn 40（按下 .88）+ 居中品牌 + 占位。
                // 顶栏同走伪玻璃（--g1-bg 底 + 下边，无 BackdropFilter），
                // 理由同 AuthGlassCard：键盘/滚动时不重画模糊。
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.bar,
                    border: Border(bottom: BorderSide(color: colors.edge)),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 2),
                    child: Row(
                      spacing: 8,
                      children: [
                        PressScale(
                          scale: .88,
                          child: IconButton(
                            tooltip: 'Back',
                            icon: Icon(
                              Icons.chevron_left,
                              size: 20,
                              color: colors.ink,
                            ),
                            style: IconButton.styleFrom(
                              fixedSize: const Size(40, 40),
                              shape: const CircleBorder(),
                              highlightColor: authBlueSoft(context),
                            ),
                            onPressed: () {
                              if (busy) return;
                              if (back != null) {
                                back();
                              } else if (Navigator.canPop(context)) {
                                Navigator.pop(context);
                              } else {
                                Navigator.pushReplacementNamed(
                                  context,
                                  '/?tab=me',
                                );
                              }
                            },
                          ),
                        ),
                        Expanded(
                          child: Text(
                            'Linverse',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: colors.ink,
                            ),
                          ),
                        ),
                        const SizedBox(width: 40),
                      ],
                    ),
                  ),
                ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      // 底部留白 = 键盘高：最后一项（按钮）也能滚出键盘上方；
                      // 拖动收键盘、钳制滚动防 iOS 回弹撕裂。
                      padding: EdgeInsets.fromLTRB(16, 16, 16, 32 + keyboard),
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      physics: const ClampingScrollPhysics(),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: TweenAnimationBuilder<double>(
                          tween: _entrance,
                          duration: const Duration(milliseconds: 250),
                          curve: authEase,
                          builder: (context, t, child) => Opacity(
                            opacity: t,
                            child: Transform.translate(
                              offset: Offset(0, 6 * (1 - t)),
                              child: child,
                            ),
                          ),
                          child: constraints.maxWidth >= Tokens.desktop
                              ? Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.center,
                                  spacing: 48,
                                  children: [_brandArt(context), panel],
                                )
                              : panel,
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
    );
  }

  // 桌面品牌区：.w-orb 渐变光球 88 + 品牌名 + 原站边栏 slogan
  Widget _brandArt(BuildContext context) {
    final colors = Tokens.palette(context);
    return ExcludeSemantics(
      child: SizedBox(
        width: 360,
        child: Column(
          spacing: 18,
          children: [
            Container(
              width: 88,
              height: 88,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: Tokens.gradient140(const [
                  Color(0xff38bdf8),
                  Color(0xff3b82f6),
                  Color(0xff8b5cf6),
                  Color(0xffd946ef),
                ], orb: true),
                boxShadow: const [
                  BoxShadow(
                    offset: Offset(0, 18),
                    blurRadius: 38,
                    color: Color.fromRGBO(99, 102, 241, .42),
                  ),
                ],
              ),
              child: const Icon(
                Icons.auto_stories_rounded,
                size: 40,
                color: Colors.white,
              ),
            ),
            Text(
              'Linverse',
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w800,
                letterSpacing: .5,
                color: colors.ink,
              ),
            ),
            Text(
              'AI 学习助手 · 33 本课本在库',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: colors.ink2,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
