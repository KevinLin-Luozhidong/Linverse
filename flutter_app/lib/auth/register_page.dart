import 'package:flutter/material.dart';

import 'auth_form.dart';
import 'repository.dart';
import 'validation.dart';

class RegisterPage extends AuthPage {
  @override
  String get nativeFormIdentity => 'register';

  const RegisterPage({super.key, super.repository, this.onAuthenticated});

  /// 站点门未登录屏里注册成功且无需再登录时的回调（进主界面）。
  final VoidCallback? onAuthenticated;
  @override
  State<RegisterPage> createState() => _RegisterState();
}

enum _Step { credentials, verify, profile, done }

class _RegisterState extends AuthState<RegisterPage> {
  _Step step = _Step.credentials;
  String? verification;
  String pendingPassword = '';
  bool requiresLogin = true;
  static const purpose = CodePurpose.registration;

  void resetVerification() {
    verification = null;
    clearSecrets();
    step = _Step.verify;
  }

  void send() {
    if (seconds(purpose) > 0) {
      return;
    }
    final starting = step == _Step.credentials;
    final submitted = starting ? newPassword : pendingPassword;
    run(
      () => starting
          ? repo.startRegistration((email: email, password: submitted))
          : repo.resendRegistrationCode(email),
      (_) {
        pendingPassword = submitted;
        resetVerification();
        sent(purpose);
      },
      validate: starting,
    );
  }

  void verify() {
    if (verification != null) {
      transition(() => step = _Step.profile);
      return;
    }
    run(() => repo.verifyRegistration((email: email, code: code, password: pendingPassword)), (ticket) {
      verification = ticket;
      clearSecrets();
      step = _Step.profile;
    });
  }

  void finish() {
    final nickname = input('nickname').text.trim();
    run(
      () => repo.finishRegistration((
        verification: verification!,
        username: input('username').text,
        nickname: nickname.isEmpty ? null : nickname,
      )),
      (result) {
        verification = null;
        pendingPassword = '';
        requiresLogin = result.requiresLogin;
        notice = result.message;
        step = _Step.done;
      },
      onFailure: (failure) {
        if (failure.code == AuthError.expired) {
          resetVerification();
        }
      },
    );
  }

  void previous() => transition(() {
    if (step == _Step.profile) {
      step = _Step.verify;
    } else {
      verification = null;
      pendingPassword = '';
      input('code').clear();
      step = _Step.credentials;
    }
  });

  @override
  Widget build(BuildContext context) {
    final canReturn = step == _Step.verify || step == _Step.profile;
    return PopScope(
      canPop: !canReturn,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && canReturn && !busy) {
          previous();
        }
      },
      child: screen(
        step == _Step.done ? '注册成功' : '注册账号',
        switch (step) {
          _Step.credentials => '设置邮箱和密码，开启学习之旅。',
          _Step.verify => '验证邮箱 $email',
          _Step.profile => '为自己取一个用户名。',
          _Step.done => '欢迎加入 Linverse！',
        },
        switch (step) {
          _Step.credentials => [
            steps(0, 3),
            emailField(),
            ...passwordPair(send, label: '密码'),
            primary(
              seconds(purpose) > 0 ? '${seconds(purpose)} 秒后重发' : '发送验证码',
              send,
              disabled: seconds(purpose) > 0,
            ),
          ],
          _Step.verify => [
            steps(1, 3),
            if (verification == null)
              codeField(submit: verify)
            else
              note('邮箱已验证。', icon: Icons.check_circle_outline),
            sendButton(purpose, send, label: '重新发送'),
            primary('下一步', verify),
          ],
          _Step.profile => [
            steps(2, 3),
            field(
              'username',
              '用户名',
              AutofillHints.newUsername,
              check: validateUsername,
              helper: '4–20 位，英文字母开头，可用数字和下划线',
            ),
            field('nickname', '昵称（选填）', AutofillHints.nickname, submit: finish),
            primary('完成注册', finish),
          ],
          _Step.done => [
            note('欢迎信将由后端自动发送。', icon: Icons.mail_outline),
            primary('开始使用', () {
              final onAuthenticated = widget.onAuthenticated;
              if (!requiresLogin && onAuthenticated != null) {
                onAuthenticated();
              } else {
                Navigator.pushNamedAndRemoveUntil(
                  context,
                  requiresLogin ? '/login' : '/',
                  (_) => false,
                );
              }
            }),
          ],
        },
        back: canReturn ? previous : null,
      ),
    );
  }
}
