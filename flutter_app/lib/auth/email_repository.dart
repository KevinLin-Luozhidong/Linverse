import '../api/api_client.dart';
import '../api/http_api_client.dart';
import '../platform/local_storage.dart';
import 'repository.dart';

/// 正常邮箱账号仓储：邮箱/用户名+密码、邮箱验证码登录、验邮注册、
/// 邮箱找回密码（/recover）。后端未配置时接口回 503 unavailable，
/// 本类如实映射为 [AuthError.unavailable]，不编假流程。
/// 会话存独立键名（[createAccountSessionStore]）：profileId 存
/// 用户名、token 存后端会话 token（请求头 x-session-token），
/// 不与数据 API 会话互相覆盖。
class EmailAuthRepository implements AuthRepository {
  EmailAuthRepository(
    this.client, {
    ProfileSessionStore? sessionStore,
    LocalStorage? migrationStorage,
    this.onSessionEnded,
  }) : sessionStore = sessionStore ?? createAccountSessionStore(),
       migrationStorage = migrationStorage ?? InMemoryLocalStorage();

  final HttpApiClient client;
  final ProfileSessionStore sessionStore;
  final LocalStorage migrationStorage;
  static const migrationKey = 'linverse.pendingProfileMigration';
  final Future<void> Function()? onSessionEnded;

  Future<void> endSession() async {
    await sessionStore.clear();
    await onSessionEnded?.call();
  }

  Future<void> stageLegacyProfile(ProfileSessionStore store) async {
    final data = await store.read();
    if (data == null || data.token.startsWith('email:')) return;
    migrationStorage.write(migrationKey, '${data.profileId}:${data.token}');
    await store.clear();
  }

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
    final headers = <String, String>{if (authed) ...await _headers()};
    if (path == '/email-auth/data-profile') {
      final pending = migrationStorage.read(migrationKey) ?? '';
      final separator = pending.indexOf(':');
      if (separator > 0) {
        headers['x-profile-id'] = pending.substring(0, separator);
        headers['x-profile-token'] = pending.substring(separator + 1);
      }
    }
    try {
      Future<Object?> request() =>
          client.request(path, method: method, body: body, headers: headers);
      final data = path == '/email-auth/me' && method == 'GET'
          ? await retryTransientRead(
              request,
              canRetry: () async =>
                  (await sessionStore.read())?.token ==
                  headers['x-session-token'],
            )
          : await request();
      if (authed && data is Map && data['requiresLogin'] == true &&
          path != '/email-auth/logout' &&
          (await sessionStore.read())?.token == headers['x-session-token']) {
        await endSession();
      }
      return data;
    } on HttpApiError catch (error) {
      if (authed && error.code == 'expired' && path != '/email-auth/logout' &&
          (await sessionStore.read())?.token == headers['x-session-token']) {
        await endSession();
      }
      final code = switch (error.code) {
        'invalid_email' => AuthError.invalidEmail,
        'invalid_username' => AuthError.invalidUsername,
        'reserved_username' => AuthError.reservedUsername,
        'password_too_short' => AuthError.passwordTooShort,
        'password_too_long' => AuthError.passwordTooLong,
        'password_too_weak' => AuthError.passwordTooWeak,
        'unavailable' => AuthError.unavailable,
        'credentials' => AuthError.credentials,
        'code' => AuthError.code,
        'username_taken' => AuthError.usernameTaken,
        'throttled' => AuthError.throttled,
        'expired' => AuthError.expired,
        'restricted' => AuthError.restricted,
        'signup_closed' => AuthError.signupClosed,
        _ => AuthError.unknown,
      };
      throw AuthFailure(code, reason: error.message?.trim());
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
      await sessionStore.clear();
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
      body: {'email': request.email.trim(), 'code': request.code, 'password': request.password},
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
      await endSession();
    }
  }

  Future<void> bindDataProfile(ProfileSessionStore dataStore) async {
    await stageLegacyProfile(dataStore);
    final session = await sessionStore.read();
    if (session == null) throw const AuthFailure(AuthError.expired);
    final data = await _call('/email-auth/data-profile', authed: true);
    if (data case {'id': final int id, 'userId': final String owner} when owner.isNotEmpty && id > 0) {
      if (await sessionStore.read() != session) throw const AuthFailure(AuthError.expired);
      await dataStore.clear();
      await dataStore.write('$id', 'email:${session.token}');
      migrationStorage.remove(migrationKey);
      return;
    }
    throw const AuthFailure(AuthError.unknown);
  }
}

/// 正常账号登录/注册成功后，为数据 API 开通数据会话的过渡包装。
/// 服务端按邮箱用户 ID 取回学习账号，首次登录可迁移原数据会话。
class ProvisioningAuthRepository implements AuthRepository {
  ProvisioningAuthRepository(
    this.inner, {
    required this.dataStore,
  });

  final EmailAuthRepository inner;
  final ProfileSessionStore dataStore;

  Future<void> _provision() async {
    try {
      await inner.bindDataProfile(dataStore);
    } catch (_) {
      await inner.endSession();
      rethrow;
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
  Future<AuthResult> logout({required bool allDevices}) => inner.logout(allDevices: allDevices);
}
