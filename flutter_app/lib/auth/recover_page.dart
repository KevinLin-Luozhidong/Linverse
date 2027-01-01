import 'package:flutter/material.dart';

import 'auth_form.dart';
import 'repository.dart';

class RecoverPage extends AuthPage {
  @override
  String get nativeFormIdentity => 'recover';

  const RecoverPage({super.key, super.repository});
  @override
  State<RecoverPage> createState() => _RecoverState();
}

class _RecoverState extends AuthState<RecoverPage> {
  bool verifying = false;
  bool done = false;
  static const purpose = CodePurpose.recovery;
  @override
  String? get autofillAccount => verifying ? email : null;
  void send() {
    if (seconds(purpose) > 0) {
      return;
    }
    run(() => repo.sendRecoveryCode(email), (_) {
      verifying = true;
      input('code').clear();
      sent(purpose);
    }, validate: !verifying);
  }

  void reset() {
    run(
      () =>
          repo.resetPassword((email: email, code: code, password: newPassword)),
      (_) {
        clearSecrets();
        verifying = false;
        done = true;
      },
    );
  }

  void previous() => transition(() {
    clearSecrets();
    verifying = false;
  });

  void goToLogin() {
    Navigator.pushNamedAndRemoveUntil(context, '/login', (_) => false);
  }

  @override
  Widget build(BuildContext context) {
    if (done) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) {
            goToLogin();
          }
        },
        child: screen('密码已重置', '', [
          emptyBlock('请使用新密码重新登录。'),
          primary('重新登录', goToLogin),
        ], back: goToLogin),
      );
    }
    return PopScope(
      canPop: !verifying,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && verifying && !busy) {
          previous();
        }
      },
      child: screen(
        '找回密码',
        verifying ? '验证 $email 并设置新密码。' : '输入注册邮箱，获取重置密码的验证码。',
        [
          if (!verifying) ...[
            emailField(submit: send),
            primary(
              seconds(purpose) > 0 ? '${seconds(purpose)} 秒后重发' : '发送验证码',
              send,
              disabled: seconds(purpose) > 0,
            ),
          ] else ...[
            codeField(),
            sendButton(purpose, send, label: '重新发送'),
            ...passwordPair(reset),
            primary('重置密码', reset),
          ],
        ],
        back: verifying ? previous : null,
      ),
    );
  }
}
