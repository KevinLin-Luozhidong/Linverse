import 'package:flutter/material.dart';

import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import 'auth_form.dart';
import 'repository.dart';
import 'validation.dart';

/// 正常账号安全：邮箱 / 用户名 / 改密码 / 换绑邮箱 / 退出登录。
///
/// 独立路由 `/account` 用整页（横幅 + 标题）；设置页内嵌时
/// [embedded] 为真，只渲染内容本身（设置页已有顶栏和滚动区），
/// 两处共用同一套状态与接口，不各写一份。
/// 改密/换绑/退出成功后经 [onAccountChanged] 通知宿主刷新登录态。
class AccountPage extends AuthPage {
  @override
  String get nativeFormIdentity => embedded ? 'account-embedded' : 'account';

  const AccountPage({
    super.key,
    super.repository,
    this.embedded = false,
    this.onAccountChanged,
  });

  final bool embedded;
  final VoidCallback? onAccountChanged;

  @override
  State<AccountPage> createState() => _AccountState();
}

enum _Edit { password, username, email }

class _AccountState extends AuthState<AccountPage> {
  Account? account;
  _Edit? edit;
  final passwordKey = GlobalKey<FormFieldState<String>>();
  final emailKey = GlobalKey<FormFieldState<String>>();

  @override
  String? get autofillAccount => account?.email;

  @override
  void initState() {
    super.initState();
    load();
  }

  void load() {
    run(repo.currentAccount, (value) => account = value, validate: false);
  }

  void select(_Edit? next) => transition(() {
    clearSecrets();
    input('email').clear();
    input('username').clear();
    edit = next;
  });

  void save() {
    run(
      () => switch (edit!) {
        _Edit.password => repo.changePassword((
          password: password,
          newPassword: newPassword,
        )),
        _Edit.username => repo.changeUsername((
          password: password,
          username: input('username').text,
        )),
        _Edit.email => repo.changeEmail((
          password: password,
          oldCode: input('oldCode').text,
          email: email,
          newCode: code,
        )),
      },
      (result) {
        select(null);
        account = null;
        if (!result.requiresLogin) {
          load();
        }
        notice = result.message;
        widget.onAccountChanged?.call();
      },
    );
  }

  void send(bool old) {
    if (!passwordKey.currentState!.validate() ||
        (!old && !emailKey.currentState!.validate())) {
      return;
    }
    run(
      () => old
          ? repo.sendOldEmailCode(password)
          : repo.sendNewEmailCode((password: password, email: email)),
      (_) {
        input(old ? 'oldCode' : 'code').clear();
        sent(old ? CodePurpose.oldEmail : CodePurpose.newEmail);
      },
      validate: false,
    );
  }

  Future<void> logout(bool all) async {
    final title = all ? '退出所有设备' : '退出登录';
    final colors = Tokens.palette(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: IntrinsicWidth(
          child: IntrinsicHeight(
            child: GlassSurface(
              tier: GlassTier.g3,
              borderRadius: BorderRadius.circular(20),
              child: AlertDialog(
                backgroundColor: Colors.transparent,
                insetPadding: EdgeInsets.zero,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(20),
                ),
                title: Text(
                  '确认$title？',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                    color: colors.ink,
                  ),
                ),
                content: Text(
                  all ? '包括当前设备在内，所有设备都需要重新登录。' : '下次使用账号时需要重新登录。',
                  style: TextStyle(
                    fontSize: 14,
                    color: colors.ink2,
                    height: 1.6,
                  ),
                ),
                actions: [
                  PressScale(
                    scale: .96,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: authBlueSoft(dialog),
                        foregroundColor: colors.blueDeep,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(Tokens.radiusSm),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 11,
                        ),
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('取消'),
                    ),
                  ),
                  PressScale(
                    scale: .96,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: Tokens.red,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(Tokens.radiusSm),
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 11,
                        ),
                        textStyle: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('确认退出'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    if (!mounted || confirmed != true) {
      return;
    }
    run(() => repo.logout(allDevices: all), (result) {
      account = null;
      if (!result.requiresLogin) {
        load();
      }
      notice = result.message;
      widget.onAccountChanged?.call();
    }, validate: false);
  }

  // .sq 多彩圆角方块图标：40px、圆角 13、135deg 渐变、白图标 21
  Widget _sq(IconData icon, List<Color> gradient) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(13),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: gradient,
      ),
    ),
    alignment: Alignment.center,
    child: Icon(icon, size: 21, color: Colors.white),
  );

  static const _sqBlue = [Color(0xff3b82f6), Color(0xff60a5fa)];
  static const _sqGreen = [Color(0xff22c55e), Color(0xff4ade80)];
  static const _sqOrange = [Color(0xfff59e0b), Color(0xfffbbf24)];
  static const _sqGray = [Color(0xff94a3b8), Color(0xffcbd5e1)];

  // .set-row：padding 14px 16px、gap 12、15px 600，按下 scale .99 + --blue-soft
  Widget _row(
    String label, {
    required IconData icon,
    required List<Color> gradient,
    String? value,
    VoidCallback? action,
  }) {
    final colors = Tokens.palette(context);
    final content = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        spacing: 12,
        children: [
          _sq(icon, gradient),
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: colors.ink,
              ),
            ),
          ),
          if (value != null)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 14, color: colors.ink2),
              ),
            ),
          if (action != null)
            Icon(Icons.chevron_right, size: 16, color: colors.ink3),
        ],
      ),
    );
    if (action == null) return content;
    return PressScale(
      scale: .99,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          highlightColor: authBlueSoft(context),
          splashColor: Colors.transparent,
          onTap: busy ? null : action,
          child: content,
        ),
      ),
    );
  }

  // .set-group：玻璃卡圆角 20、行间 1px --line 分隔
  Widget _group(List<Widget> rows) {
    final colors = Tokens.palette(context);
    return AuthGlassCard(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Column(
          children: [
            for (final (index, row) in rows.indexed) ...[
              if (index > 0)
                Divider(height: 1, thickness: 1, color: colors.line),
              row,
            ],
          ],
        ),
      ),
    );
  }

  // .me-top 渐变横幅：120deg 蓝紫粉、圆角 22、padding 20px 18px、白字、头像白环
  Widget _banner(Account current) {
    final dark = authDark(context);
    final name = current.nickname ?? current.username;
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
          colors: [Color(0xff2563eb), Color(0xff7c3aed), Color(0xffc026d3)],
          stops: [0, .62, 1],
        ),
        boxShadow: const [
          BoxShadow(
            offset: Offset(0, 14),
            blurRadius: 30,
            color: Color.fromRGBO(99, 102, 241, .34),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Stack(
          children: [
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
                    stops: [0, .68],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
              child: Row(
                spacing: 14,
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: dark
                          ? const Color(0xff8fb9e8)
                          : const Color(0xffbcd7f5),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: .9),
                        width: 3,
                      ),
                      boxShadow: const [
                        BoxShadow(
                          offset: Offset(0, 8),
                          blurRadius: 18,
                          color: Color.fromRGBO(15, 27, 45, .3),
                        ),
                      ],
                    ),
                    child: Text(
                      name.isEmpty ? '?' : name.characters.first.toUpperCase(),
                      style: TextStyle(
                        fontSize: 32,
                        fontWeight: FontWeight.w800,
                        color: dark
                            ? const Color(0xff16263f)
                            : const Color(0xff1e3a5f),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text(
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
                        Text(
                          '${current.username} · ${current.email}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            color: Colors.white.withValues(alpha: .8),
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

  String get _editTitle => switch (edit!) {
    _Edit.password => '修改密码',
    _Edit.username => '修改用户名',
    _Edit.email => '换绑邮箱',
  };

  List<Widget> _signedOutChildren() => [
    if (busy) ...[
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: AuthSpin()),
      ),
      emptyBlock('正在读取账号…'),
    ] else ...[
      emptyBlock(error != null ? '暂时无法读取账号。' : '请登录后管理账号。'),
      primary('去登录', () => Navigator.pushReplacementNamed(context, '/login')),
      if (error != null) ghost('重新读取', load),
    ],
  ];

  List<Widget> _menuChildren(Account current) => [
    // 整页时用户名在横幅展示，资料组只列邮箱与昵称，避免同屏重复；
    // 内嵌设置页没有横幅，直接列邮箱 + 用户名两行，昵称不在这里管。
    _group([
      _row(
        '邮箱',
        icon: Icons.mail_outline,
        gradient: _sqGreen,
        value: current.email,
      ),
      if (widget.embedded)
        _row(
          '用户名',
          icon: Icons.person_outline,
          gradient: _sqBlue,
          value: current.username,
        )
      else
        _row(
          '昵称',
          icon: Icons.badge_outlined,
          gradient: _sqOrange,
          value: current.nickname ?? '未设置',
        ),
    ]),
    _group([
      _row(
        '修改密码',
        icon: Icons.lock_outline,
        gradient: _sqBlue,
        action: () => select(_Edit.password),
      ),
      _row(
        '修改用户名',
        icon: Icons.person_outline,
        gradient: _sqGreen,
        action: () => select(_Edit.username),
      ),
      _row(
        '换绑邮箱',
        icon: Icons.mail_outline,
        gradient: _sqOrange,
        action: () => select(_Edit.email),
      ),
    ]),
    _group([
      _row(
        '退出登录',
        icon: Icons.logout,
        gradient: _sqGray,
        action: () => logout(false),
      ),
      _row(
        '退出所有设备',
        icon: Icons.devices_outlined,
        gradient: _sqGray,
        action: () => logout(true),
      ),
    ]),
  ];

  List<Widget> _editChildren(Account current) => [
    // 内嵌时没有整页标题，先给一行「返回 + 当前操作」，不绕回设置菜单
    if (widget.embedded)
      Row(
        children: [
          linkButton('返回', () => select(null)),
          const SizedBox(width: 4),
          Text(
            _editTitle,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: Tokens.palette(context).ink,
            ),
          ),
        ],
      ),
    note(switch (edit!) {
      _Edit.password => '修改后可能退出所有设备，需要重新登录。',
      _Edit.username => '每 30 天可修改一次，旧名保护 90 天。修改后可能需要重新登录。',
      _Edit.email => '换绑冷却期为 15 天，找回密码后 24 小时内受限，由后端判定。换绑后可能需要重新登录。',
    }),
    if (edit == _Edit.password) ...[
      passwordField(label: '原密码'),
      ...passwordPair(save),
    ] else if (edit == _Edit.username) ...[
      field(
        'username',
        '新用户名',
        AutofillHints.newUsername,
        check: validateUsername,
        helper: '4–20 位，英文字母开头，可用数字和下划线',
      ),
      passwordField(label: '复核密码', submit: save),
    ] else ...[
      passwordField(label: '复核密码', fieldKey: passwordKey),
      Text(
        '旧邮箱：${current.email}',
        style: TextStyle(fontSize: 14, color: Tokens.palette(context).ink2),
      ),
      sendButton(CodePurpose.oldEmail, () => send(true), label: '发送旧邮箱验证码'),
      codeField(key: 'oldCode', label: '旧邮箱验证码'),
      emailField(label: '新邮箱', fieldKey: emailKey),
      sendButton(CodePurpose.newEmail, () => send(false), label: '发送新邮箱验证码'),
      codeField(label: '新邮箱验证码', submit: save),
    ],
    primary('保存修改', save),
  ];

  /// 内嵌外壳：设置页已有顶栏/滚动/背景，这里只给表单本身；
  /// 错误与成功提示的呈现与整页 screen() 一致。
  Widget _embedded(List<Widget> children) {
    return AutofillGroup(
      onDisposeAction: AutofillContextAction.cancel,
      child: Form(
        key: form,
        child: Column(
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
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = account;
    if (current == null) {
      final children = _signedOutChildren();
      return widget.embedded
          ? _embedded(children)
          : screen('账号设置', '', children);
    }
    if (edit == null) {
      final children = _menuChildren(current);
      if (widget.embedded) return _embedded(children);
      return PopScope(
        canPop: !busy,
        child: screen(
          '账号设置',
          '管理你的个人资料和登录安全。',
          children,
          header: _banner(current),
          bare: true,
          back: busy ? () {} : null,
        ),
      );
    }
    final children = _editChildren(current);
    if (widget.embedded) return _embedded(children);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !busy) {
          select(null);
        }
      },
      child: screen(_editTitle, '', children, back: () => select(null)),
    );
  }
}
