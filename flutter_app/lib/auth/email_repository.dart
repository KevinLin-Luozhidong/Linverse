import '../api/api_client.dart';
import '../api/http_api_client.dart';
import 'repository.dart';

/// 邮箱账号仓储（2026-12-29 后端已实现但默认关闭）。
/// 后端未配置时接口回 503 unavailable，本类如实映射为
/// [AuthError.unavailable]，不编假流程。生产接线默认仍用
/// [HttpAuthRepository]（旧 profiles+站点门）；启用邮箱账号须
/// 后端配齐（发信域名/DNS/Resend/迁移）后以
/// --dart-define=EMAIL_AUTH=true 构建切换。
/// 会话 token 复用 [ProfileSessionStore]：profileId 存用户名、
/// token 存后端会话 token（请求头 x-session-token）。
class EmailAuthRepository implements AuthRepository {
  EmailAuthRepository(this.client, {ProfileSessionStore? sessionStore})
    : sessionStore = sessionStore ?? createProfileSessionStore();

  final HttpApiClient client;
  final ProfileSessionStore sessionStore;

  static const enabled = bool.fromEnvironment('EMAIL_AUTH');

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
    if (data case {'sessionToken': final String token}
        when token.isNotEmpty) {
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
    await _call('/email-auth/login/password', body: {
      'identifier': request.identifier.trim(),
      'password': request.password,
      'remember': request.remember,
    }),
  );

  @override
  Future<void> loginWithCode(CodeLogin request) async => _signedIn(
    await _call('/email-auth/login/code', body: {
      'email': request.email.trim(),
      'code': request.code,
      'remember': request.remember,
    }),
  );

  @override
  Future<void> sendLoginCode(String email) async {
    await _call('/email-auth/login/code/send', body: {'email': email.trim()});
  }

  @override
  Future<void> startRegistration(Registration request) async {
    await _call('/email-auth/register/start', body: {
      'email': request.email.trim(),
      'password': request.password,
    });
  }

  @override
  Future<void> resendRegistrationCode(String email) async {
    await _call('/email-auth/register/resend', body: {'email': email.trim()});
  }

  @override
  Future<String> verifyRegistration(EmailCode request) async {
    final data = await _call('/email-auth/register/verify', body: {
      'email': request.email.trim(),
      'code': request.code,
    });
    if (data case {'verification': final String v} when v.isNotEmpty) return v;
    throw const AuthFailure(AuthError.unknown);
  }

  @override
  Future<AuthResult> finishRegistration(Profile request) async {
    final data = await _call('/email-auth/register/finish', body: {
      'verification': request.verification,
      'username': request.username.trim(),
      'nickname': request.nickname,
    });
    await _signedIn(data);
    return _result(data);
  }

  @override
  Future<void> sendRecoveryCode(String email) async {
    await _call('/email-auth/recovery/send', body: {'email': email.trim()});
  }

  @override
  Future<void> resetPassword(ResetPassword request) async {
    await _call('/email-auth/recovery/reset', body: {
      'email': request.email.trim(),
      'code': request.code,
      'password': request.password,
    });
  }

  @override
  Future<AuthResult> changePassword(ChangePassword request) async =>
      _result(
        await _call('/email-auth/change-password', authed: true, body: {
          'password': request.password,
          'newPassword': request.newPassword,
        }),
      );

  @override
  Future<AuthResult> changeUsername(ChangeUsername request) async =>
      _result(
        await _call('/email-auth/change-username', authed: true, body: {
          'password': request.password,
          'username': request.username.trim(),
        }),
      );

  @override
  Future<void> sendOldEmailCode(String password) async {
    await _call('/email-auth/change-email/old-code',
        authed: true, body: {'password': password});
  }

  @override
  Future<void> sendNewEmailCode(
    ({String password, String email}) request,
  ) async {
    await _call('/email-auth/change-email/new-code', authed: true, body: {
      'password': request.password,
      'email': request.email.trim(),
    });
  }

  @override
  Future<AuthResult> changeEmail(ChangeEmail request) async => _result(
    await _call('/email-auth/change-email', authed: true, body: {
      'password': request.password,
      'oldCode': request.oldCode,
      'email': request.email.trim(),
      'newCode': request.newCode,
    }),
  );

  @override
  Future<AuthResult> logout({required bool allDevices}) async {
    try {
      return _result(
        await _call('/email-auth/logout',
            authed: true, body: {'allDevices': allDevices}),
      );
    } finally {
      await sessionStore.clear();
    }
  }
}
