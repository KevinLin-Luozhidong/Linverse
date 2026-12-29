import '../api/api_client.dart';
import '../api/http_api_client.dart';
import 'repository.dart';

/// 正常邮箱账号仓储：邮箱/用户名+密码、邮箱验证码登录、验邮注册、
/// 邮箱找回密码（/recover）。后端未配置时接口回 503 unavailable，
/// 本类如实映射为 [AuthError.unavailable]，不编假流程。
/// 会话存独立键名（[createAccountSessionStore]）：profileId 存
/// 用户名、token 存后端会话 token（请求头 x-session-token），
/// 不与数据 API 会话互相覆盖。
class EmailAuthRepository implements AuthRepository {
  EmailAuthRepository(this.client, {ProfileSessionStore? sessionStore})
    : sessionStore = sessionStore ?? createAccountSessionStore();

  final HttpApiClient client;
  final ProfileSessionStore sessionStore;

  Future<Map<String, String>> _headers() async {
    final session = await sessionStore.read();
    return session == null ? const {} : {'x-session-token': session.token};
  }

  Future<Object?> _call(
    String path, {
    Object? body,
    bool authed = false,
    String method = 'POST',
  }) async {
    try {
      return await client.request(
        path,
        method: method,
        body: body,
        headers: authed ? await _headers() : const {},
      );
    } on HttpApiError catch (error) {
      throw AuthFailure(switch (error.code) {
        'unavailable' => AuthError.unavailable,
        'credentials' => AuthError.credentials,
        'code' => AuthError.code,
        'username_taken' => AuthError.usernameTaken,
        'throttled' => AuthError.throttled,
        'expired' => AuthError.expired,
        'restricted' => AuthError.restricted,
        _ => AuthError.unknown,
      });
    } on ApiError {
      throw const AuthFailure(AuthError.unknown);
    }
  }

  Account _account(Object? data) {
    if (data case {
      'account': {
        'username': final String username,
        'email': final String email,
        'nickname': final nickname,
      },
    }) {
      return (
        username: username,
        email: email,
        nickname: nickname is String ? nickname : null,
      );
    }
    throw const AuthFailure(AuthError.unknown);
  }

  Future<void> _signedIn(Object? data) async {
    final account = _account(data);
    if (data case {'sessionToken': final String token} when token.isNotEmpty) {
      await sessionStore.write(account.username, token);
      return;
    }
    throw const AuthFailure(AuthError.unknown);
  }

  AuthResult _result(Object? data) {
    if (data case {
      'message': final String message,
      'requiresLogin': final bool requiresLogin,
    }) {
      return (message: message, requiresLogin: requiresLogin);
    }
    throw const AuthFailure(AuthError.unknown);
  }

  @override
  Future<Account?> currentAccount() async {
    if (await sessionStore.read() == null) return null;
    try {
      return _account(
        await _call('/email-auth/me', authed: true, method: 'GET'),
      );
    } on AuthFailure catch (error) {
      if (error.code == AuthError.expired) {
        await sessionStore.clear();
        return null;
      }
      rethrow;
    }
  }

  @override
  Future<void> loginWithPassword(PasswordLogin request) async => _signedIn(
    await _call(
      '/email-auth/login/password',
      body: {
        'identifier': request.identifier.trim(),
        'password': request.password,
        'remember': request.remember,
      },
    ),
  );

  @override
  Future<void> loginWithCode(CodeLogin request) async => _signedIn(
    await _call(
      '/email-auth/login/code',
      body: {
        'email': request.email.trim(),
        'code': request.code,
        'remember': request.remember,
      },
    ),
  );

  @override
  Future<void> sendLoginCode(String email) async {
    await _call('/email-auth/login/code/send', body: {'email': email.trim()});
  }

  @override
  Future<void> startRegistration(Registration request) async {
    await _call(
      '/email-auth/register/start',
      body: {'email': request.email.trim(), 'password': request.password},
    );
  }

  @override
  Future<void> resendRegistrationCode(String email) async {
    await _call('/email-auth/register/resend', body: {'email': email.trim()});
  }

  @override
  Future<String> verifyRegistration(EmailCode request) async {
    final data = await _call(
      '/email-auth/register/verify',
      body: {'email': request.email.trim(), 'code': request.code},
    );
    if (data case {'verification': final String v} when v.isNotEmpty) return v;
    throw const AuthFailure(AuthError.unknown);
  }

  @override
  Future<AuthResult> finishRegistration(Profile request) async {
    final data = await _call(
      '/email-auth/register/finish',
      body: {
        'verification': request.verification,
        'username': request.username.trim(),
        'nickname': request.nickname,
      },
    );
    await _signedIn(data);
    return _result(data);
  }

  @override
  Future<void> sendRecoveryCode(String email) async {
    await _call('/email-auth/recovery/send', body: {'email': email.trim()});
  }

  @override
  Future<void> resetPassword(ResetPassword request) async {
    await _call(
      '/email-auth/recovery/reset',
      body: {
        'email': request.email.trim(),
        'code': request.code,
        'password': request.password,
      },
    );
  }

  @override
  Future<AuthResult> changePassword(ChangePassword request) async => _result(
    await _call(
      '/email-auth/change-password',
      authed: true,
      body: {'password': request.password, 'newPassword': request.newPassword},
    ),
  );

  @override
  Future<AuthResult> changeUsername(ChangeUsername request) async => _result(
    await _call(
      '/email-auth/change-username',
      authed: true,
      body: {'password': request.password, 'username': request.username.trim()},
    ),
  );

  @override
  Future<void> sendOldEmailCode(String password) async {
    await _call(
      '/email-auth/change-email/old-code',
      authed: true,
      body: {'password': password},
    );
  }

  @override
  Future<void> sendNewEmailCode(
    ({String password, String email}) request,
  ) async {
    await _call(
      '/email-auth/change-email/new-code',
      authed: true,
      body: {'password': request.password, 'email': request.email.trim()},
    );
  }

  @override
  Future<AuthResult> changeEmail(ChangeEmail request) async => _result(
    await _call(
      '/email-auth/change-email',
      authed: true,
      body: {
        'password': request.password,
        'oldCode': request.oldCode,
        'email': request.email.trim(),
        'newCode': request.newCode,
      },
    ),
  );

  @override
  Future<AuthResult> logout({required bool allDevices}) async {
    try {
      return _result(
        await _call(
          '/email-auth/logout',
          authed: true,
          body: {'allDevices': allDevices},
        ),
      );
    } finally {
      await sessionStore.clear();
    }
  }
}

/// 正常账号登录/注册成功后，为数据 API 开通数据会话的过渡包装。
/// 数据接口暂时还不认邮箱会话 token（只认 x-profile-id/
/// x-profile-token），所以登录成功后若本机还没有数据会话，
/// 就开通一份；已有数据会话则保留，本机学习数据不断档。
/// 退出登录时两份会话一起清。等数据接口改认邮箱会话后，
/// 本包装与数据会话一并删除。
class ProvisioningAuthRepository implements AuthRepository {
  ProvisioningAuthRepository(
    this.inner, {
    required this.ensureDataProfile,
    required this.clearDataProfile,
  });

  final AuthRepository inner;
  final Future<void> Function(String name) ensureDataProfile;
  final Future<void> Function() clearDataProfile;

  Future<void> _provision() async {
    final account = await inner.currentAccount();
    final name = account?.nickname?.trim();
    try {
      await ensureDataProfile(
        name != null && name.isNotEmpty ? name : (account?.username ?? '我'),
      );
    } on GateFailure catch (error) {
      throw AuthFailure(
        error.signupClosed ? AuthError.restricted : AuthError.unknown,
      );
    }
  }

  @override
  Future<Account?> currentAccount() => inner.currentAccount();

  @override
  Future<void> loginWithPassword(PasswordLogin request) async {
    await inner.loginWithPassword(request);
    await _provision();
  }

  @override
  Future<void> loginWithCode(CodeLogin request) async {
    await inner.loginWithCode(request);
    await _provision();
  }

  @override
  Future<void> sendLoginCode(String email) => inner.sendLoginCode(email);

  @override
  Future<void> startRegistration(Registration request) =>
      inner.startRegistration(request);

  @override
  Future<void> resendRegistrationCode(String email) =>
      inner.resendRegistrationCode(email);

  @override
  Future<String> verifyRegistration(EmailCode request) =>
      inner.verifyRegistration(request);

  @override
  Future<AuthResult> finishRegistration(Profile request) async {
    final result = await inner.finishRegistration(request);
    if (!result.requiresLogin) await _provision();
    return result;
  }

  @override
  Future<void> sendRecoveryCode(String email) => inner.sendRecoveryCode(email);

  @override
  Future<void> resetPassword(ResetPassword request) =>
      inner.resetPassword(request);

  @override
  Future<AuthResult> changePassword(ChangePassword request) =>
      inner.changePassword(request);

  @override
  Future<AuthResult> changeUsername(ChangeUsername request) =>
      inner.changeUsername(request);

  @override
  Future<void> sendOldEmailCode(String password) =>
      inner.sendOldEmailCode(password);

  @override
  Future<void> sendNewEmailCode(({String password, String email}) request) =>
      inner.sendNewEmailCode(request);

  @override
  Future<AuthResult> changeEmail(ChangeEmail request) =>
      inner.changeEmail(request);

  @override
  Future<AuthResult> logout({required bool allDevices}) async {
    try {
      return await inner.logout(allDevices: allDevices);
    } finally {
      await clearDataProfile();
    }
  }
}
