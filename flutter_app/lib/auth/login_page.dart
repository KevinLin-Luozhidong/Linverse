import 'package:flutter/material.dart';

import '../theme/press_scale.dart';
import '../theme/tokens.dart';
import 'auth_form.dart';
import 'repository.dart';
import 'validation.dart';

class LoginPage extends AuthPage {
  @override
  String get nativeFormIdentity => 'login';

  const LoginPage({super.key, super.repository, this.onLoggedIn});

  /// 站点门未登录屏里登录成功后的回调（进主界面）；
  /// 普通路由下为空，登录成功清栈进助手页。
  final VoidCallback? onLoggedIn;
  @override
  State<LoginPage> createState() => _LoginState();
}

class _LoginState extends AuthState<LoginPage> {
  bool byCode = false;
  bool remember = false;
  final emailKey = GlobalKey<FormFieldState<String>>();
  String get identifier => input('identifier').text.trim();

  void switchMode(bool next) {
    if (byCode == next) {
      return;
    }
    transition(() {
      if (next && identifier.contains('@')) {
        input('email').text = identifier;
      }
      if (!next && email.isNotEmpty) {
        input('identifier').text = email;
      }
      byCode = next;
      clearSecrets();
    });
  }

  void send() {
    if (!emailKey.currentState!.validate()) {
      return;
    }
    run(
      () => repo.sendLoginCode(email),
      (_) {
        input('code').clear();
        sent(CodePurpose.login);
      },
      validate: false,
      login: true,
    );
  }

  void submit() {
    run(
      () => byCode
          ? repo.loginWithCode((email: email, code: code, remember: remember))
          : repo.loginWithPassword((
              kind: identifier.contains('@')
                  ? IdentifierKind.email
                  : IdentifierKind.username,
              identifier: identifier,
              password: password,
              remember: remember,
            )),
      (_) {
        clearSecrets();
        final onLoggedIn = widget.onLoggedIn;
        if (onLoggedIn != null) {
          onLoggedIn();
        } else {
          Navigator.pushNamedAndRemoveUntil(context, '/', (_) => false);
        }
      },
      login: true,
    );
  }

  void open(String route) {
    clearSecrets();
    Navigator.pushNamed(context, route);
  }

  @override
  Widget build(BuildContext context) => screen('登录', '欢迎回来，继续你的学习计划。', [
    seg<bool>(const [(false, '密码登录'), (true, '验证码登录')], byCode, switchMode),
    if (byCode) ...[
      emailField(fieldKey: emailKey),
      sendButton(CodePurpose.login, send),
      codeField(submit: submit),
      note('仅限已注册邮箱，不会自动注册。'),
    ] else ...[
      field(
        'identifier',
        '邮箱或用户名',
        AutofillHints.username,
        check: (value) => value.trim().isEmpty
            ? '请输入邮箱或用户名。'
            : value.contains('@')
            ? validateEmail(value)
            : null,
      ),
      passwordField(submit: submit),
    ],
    Row(
      children: [
        Expanded(
          child: PressScale(
            scale: .99,
            child: InkWell(
              onTap: busy ? null : () => setState(() => remember = !remember),
              borderRadius: BorderRadius.circular(12),
              splashColor: Colors.transparent,
              highlightColor: authBlueSoft(context),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Checkbox(
                    value: remember,
                    activeColor: Tokens.palette(context).blue,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                    onChanged: busy
                        ? null
                        : (value) => setState(() => remember = value!),
                  ),
                  Text(
                    '记住登录',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Tokens.palette(context).ink,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        linkButton('忘记密码？', () => open('/recover')),
      ],
    ),
    primary('登录', submit),
    Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          '还没有账号？',
          style: TextStyle(fontSize: 14, color: Tokens.palette(context).ink2),
        ),
        linkButton('注册账号', () => open('/register')),
      ],
    ),
  ], glowFollow: true);
}
