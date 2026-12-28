import 'package:flutter/material.dart';

import 'auth_form.dart';
import 'repository.dart';
import 'validation.dart';

class AccountPage extends AuthPage {
  const AccountPage({super.key, super.repository});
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
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text('确认$title？'),
        content: Text(all ? '包括当前设备在内，所有设备都需要重新登录。' : '下次使用账号时需要重新登录。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('确认退出'),
          ),
        ],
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
    }, validate: false);
  }

  Widget row(String label, {String? value, VoidCallback? action}) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(label),
    subtitle: value == null ? null : Text(value),
    trailing: action == null ? null : const Icon(Icons.chevron_right),
    onTap: busy ? null : action,
    textColor: action == null ? null : Theme.of(context).colorScheme.primary,
  );

  @override
  Widget build(BuildContext context) {
    final current = account;
    if (current == null) {
      return screen(
        '账号设置',
        busy
            ? '正在读取账号…'
            : error != null
            ? '暂时无法读取账号。'
            : '请登录后管理账号。',
        [
          if (!busy)
            primary(
              '去登录',
              () => Navigator.pushReplacementNamed(context, '/login'),
            ),
          if (error != null)
            TextButton(onPressed: load, child: const Text('重新读取')),
        ],
      );
    }
    if (edit == null) {
      return PopScope(
        canPop: !busy,
        child: screen('账号设置', '管理你的个人资料和登录安全。', [
          Column(
            spacing: 0,
            children: [
              row('用户名', value: current.username),
              const Divider(),
              row('邮箱', value: current.email),
              const Divider(),
              row('昵称', value: current.nickname ?? '未设置'),
              const Divider(),
              row('修改密码', action: () => select(_Edit.password)),
              const Divider(),
              row('修改用户名', action: () => select(_Edit.username)),
              const Divider(),
              row('换绑邮箱', action: () => select(_Edit.email)),
              const Divider(),
              row('退出登录', action: () => logout(false)),
              const Divider(),
              row('退出所有设备', action: () => logout(true)),
            ],
          ),
        ], back: busy ? () {} : null),
      );
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !busy) {
          select(null);
        }
      },
      child: screen(
        switch (edit!) {
          _Edit.password => '修改密码',
          _Edit.username => '修改用户名',
          _Edit.email => '换绑邮箱',
        },
        switch (edit!) {
          _Edit.password => '修改后可能退出所有设备，需要重新登录。',
          _Edit.username => '每 30 天可修改一次，旧名保护 90 天。修改后可能需要重新登录。',
          _Edit.email => '换绑冷却期为 15 天，找回密码后 24 小时内受限，由后端判定。换绑后可能需要重新登录。',
        },
        [
          if (edit == _Edit.password) ...[
            passwordField(label: '原密码'),
            ...passwordPair(save),
          ] else if (edit == _Edit.username) ...[
            field(
              'username',
              '新用户名',
              AutofillHints.newUsername,
              check: validateUsername,
            ),
            passwordField(label: '复核密码', submit: save),
          ] else ...[
            passwordField(label: '复核密码', fieldKey: passwordKey),
            Text('旧邮箱：${current.email}'),
            sendButton(
              CodePurpose.oldEmail,
              () => send(true),
              label: '发送旧邮箱验证码',
            ),
            codeField(key: 'oldCode', label: '旧邮箱验证码'),
            emailField(label: '新邮箱', fieldKey: emailKey),
            sendButton(
              CodePurpose.newEmail,
              () => send(false),
              label: '发送新邮箱验证码',
            ),
            codeField(label: '新邮箱验证码', submit: save),
          ],
          primary('保存修改', save),
        ],
        back: () => select(null),
      ),
    );
  }
}
