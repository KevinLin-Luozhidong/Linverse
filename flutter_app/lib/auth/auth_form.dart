import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'repository.dart';
import 'validation.dart';

abstract class AuthPage extends StatefulWidget {
  const AuthPage({
    super.key,
    this.repository = const UnavailableAuthRepository(),
  });
  final AuthRepository repository;
}

abstract class AuthState<Page extends AuthPage> extends State<Page> {
  final form = GlobalKey<FormState>();
  final _inputs = <String, TextEditingController>{};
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
    for (final controller in _inputs.values) {
      controller.dispose();
    }
    super.dispose();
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
          error = login && failure.code == AuthError.usernameTaken
              ? const AuthFailure(AuthError.credentials).message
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

  Widget sendButton(
    CodePurpose purpose,
    VoidCallback send, {
    String label = '发送验证码',
  }) {
    final left = seconds(purpose);
    return TextButton(
      onPressed: busy || left > 0 ? null : send,
      child: Text(left > 0 ? '$left 秒后重发' : label),
    );
  }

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
  }) {
    final hidden = !_visible.contains(key);
    return TextFormField(
      key: fieldKey ?? ValueKey(key),
      controller: input(key),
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
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        helperMaxLines: 4,
        errorMaxLines: 4,
        border: const OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(Tokens.radiusSm)),
        ),
        suffixIcon: secret
            ? IconButton(
                tooltip: hidden ? '显示$label' : '隐藏$label',
                icon: Icon(
                  hidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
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
              )
            : null,
      ),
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
  );
  Widget primary(String label, VoidCallback action, {bool disabled = false}) =>
      FilledButton(
        style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
        onPressed: busy || disabled ? null : action,
        child: Text(label),
      );

  Widget screen(
    String title,
    String description,
    List<Widget> children, {
    VoidCallback? back,
  }) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final card = Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: theme.brightness == Brightness.light
          ? Colors.white
          : colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(Tokens.radius),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: AutofillGroup(
          onDisposeAction: AutofillContextAction.cancel,
          child: Form(
            key: form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                if (busy) const LinearProgressIndicator(semanticsLabel: '正在处理'),
                ...children,
                if (error != null || notice != null)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      error ?? notice!,
                      style: TextStyle(
                        color: error != null ? colors.error : colors.primary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    final panel = Flexible(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Tokens.phoneMax),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 16,
          children: [
            Text(
              title,
              style: theme.textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              description,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            card,
          ],
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: const Text('Linverse'),
        leading: BackButton(
          onPressed: () {
            if (back != null) {
              if (!busy) {
                back();
              }
            } else if (Navigator.canPop(context)) {
              Navigator.pop(context);
            } else {
              Navigator.pushReplacementNamed(context, '/?tab=me');
            }
          },
        ),
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (constraints.maxWidth >= Tokens.desktop)
                    _learningArt(theme),
                  panel,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _learningArt(ThemeData theme) {
    final colors = theme.colorScheme;
    return ExcludeSemantics(
      child: SizedBox(
        width: 360,
        child: Column(
          spacing: 24,
          children: [
            CircleAvatar(
              radius: 96,
              backgroundColor: colors.primary.withValues(alpha: 0.10),
              child: Icon(
                Icons.auto_stories_rounded,
                size: 112,
                color: colors.primary,
              ),
            ),
            Text(
              '每一天，学一点。',
              style: theme.textTheme.headlineSmall?.copyWith(
                color: colors.primary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
