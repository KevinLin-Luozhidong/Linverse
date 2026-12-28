import 'package:flutter/material.dart';

import 'auth_form.dart';
import 'repository.dart';
import 'validation.dart';

class LoginPage extends AuthPage {
  const LoginPage({super.key, super.repository});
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
        Navigator.pushNamedAndRemoveUntil(context, '/', (_) => false);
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
    SegmentedButton<bool>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(value: false, label: Text('密码登录')),
        ButtonSegment(value: true, label: Text('验证码登录')),
      ],
      selected: {byCode},
      onSelectionChanged: busy ? null : (values) => switchMode(values.single),
    ),
    if (byCode) ...[
      emailField(fieldKey: emailKey),
      sendButton(CodePurpose.login, send),
      codeField(submit: submit),
      const Text('仅限已注册邮箱，不会自动注册。'),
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
    CheckboxListTile(
      contentPadding: EdgeInsets.zero,
      controlAffinity: ListTileControlAffinity.leading,
      title: const Text('记住登录'),
      value: remember,
      onChanged: busy ? null : (value) => setState(() => remember = value!),
    ),
    primary('登录', submit),
    Wrap(
      alignment: WrapAlignment.spaceBetween,
      children: [
        TextButton(
          onPressed: busy ? null : () => open('/recover'),
          child: const Text('忘记密码？'),
        ),
        TextButton(
          onPressed: busy ? null : () => open('/register'),
          child: const Text('注册账号'),
        ),
      ],
    ),
  ]);
}
