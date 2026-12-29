import '../api/api_client.dart';
import '../api/http_api_client.dart';
import 'session_store_memory.dart'
    if (dart.library.js_interop) 'session_store_web.dart'
    as platform;

typedef Account = ({String username, String email, String? nickname});

enum IdentifierKind { email, username }

enum CodePurpose { login, registration, recovery, oldEmail, newEmail }

typedef PasswordLogin = ({
  IdentifierKind kind,
  String identifier,
  String password,
  bool remember,
});
typedef CodeLogin = ({String email, String code, bool remember});
typedef EmailCode = ({String email, String code});
typedef Registration = ({String email, String password});
typedef Profile = ({String verification, String username, String? nickname});
typedef ResetPassword = ({String email, String code, String password});
typedef ChangePassword = ({String password, String newPassword});
typedef ChangeUsername = ({String password, String username});
typedef ChangeEmail = ({
  String password,
  String oldCode,
  String email,
  String newCode,
});
typedef AuthResult = ({String message, bool requiresLogin});

enum AuthError {
  unavailable,
  credentials,
  code,
  usernameTaken,
  throttled,
  expired,
  restricted,
  unknown,
}

class AuthFailure implements Exception {
  const AuthFailure(this.code);
  final AuthError code;

  String get message => switch (code) {
    AuthError.unavailable => '账号服务尚未接入。',
    AuthError.credentials => '账号或密码错误。',
    AuthError.code => '验证码错误或已过期，请重新输入。',
    AuthError.usernameTaken => '这个用户名已被使用，请换一个。',
    AuthError.throttled => '操作太频繁，请稍后再试。',
    AuthError.expired => '验证已过期，请重新验证。',
    AuthError.restricted => '暂时不能进行此操作，请检查限制时间。',
    AuthError.unknown => '暂时无法完成，请稍后再试。',
  };
}

abstract interface class AuthRepository {
  Future<Account?> currentAccount();
  Future<void> loginWithPassword(PasswordLogin request);
  Future<void> loginWithCode(CodeLogin request);
  Future<void> sendLoginCode(String email);
  Future<void> startRegistration(Registration request);
  Future<void> resendRegistrationCode(String email);
  Future<String> verifyRegistration(EmailCode request);
  Future<AuthResult> finishRegistration(Profile request);
  Future<void> sendRecoveryCode(String email);
  Future<void> resetPassword(ResetPassword request);
  Future<AuthResult> changePassword(ChangePassword request);
  Future<AuthResult> changeUsername(ChangeUsername request);
  Future<void> sendOldEmailCode(String password);
  Future<void> sendNewEmailCode(({String password, String email}) request);
  Future<AuthResult> changeEmail(ChangeEmail request);
  Future<AuthResult> logout({required bool allDevices});
}

class UnavailableAuthRepository implements AuthRepository {
  const UnavailableAuthRepository();
  Future<Never> _fail() async => throw const AuthFailure(AuthError.unavailable);
  @override
  Future<Account?> currentAccount() => _fail();
  @override
  Future<void> loginWithPassword(PasswordLogin request) => _fail();
  @override
  Future<void> loginWithCode(CodeLogin request) => _fail();
  @override
  Future<void> sendLoginCode(String email) => _fail();
  @override
  Future<void> startRegistration(Registration request) => _fail();
  @override
  Future<void> resendRegistrationCode(String email) => _fail();
  @override
  Future<String> verifyRegistration(EmailCode request) => _fail();
  @override
  Future<AuthResult> finishRegistration(Profile request) => _fail();
  @override
  Future<void> sendRecoveryCode(String email) => _fail();
  @override
  Future<void> resetPassword(ResetPassword request) => _fail();
  @override
  Future<AuthResult> changePassword(ChangePassword request) => _fail();
  @override
  Future<AuthResult> changeUsername(ChangeUsername request) => _fail();
  @override
  Future<void> sendOldEmailCode(String password) => _fail();
  @override
  Future<void> sendNewEmailCode(({String password, String email}) request) =>
      _fail();
  @override
  Future<AuthResult> changeEmail(ChangeEmail request) => _fail();
  @override
  Future<AuthResult> logout({required bool allDevices}) => _fail();
}

typedef ProfileSession = ({String profileId, String token});

abstract interface class ProfileSessionStore {
  Future<ProfileSession?> read();
  Future<void> write(String profileId, String token);
  Future<void> clear();
}

class InMemoryProfileSessionStore implements ProfileSessionStore {
  ProfileSession? _session;

  @override
  Future<ProfileSession?> read() async => _session;

  @override
  Future<void> write(String profileId, String token) async {
    _session = (profileId: profileId, token: token);
  }

  @override
  Future<void> clear() async {
    _session = null;
  }
}

ProfileSessionStore createProfileSessionStore() => platform.createStore();

/// 带同步快照的会话 store（集成线）：助手仓储的 profileId/headers
/// 是同步回调，拿不到异步 read()；本包装把最近一次读/写/清的会话
/// 缓存在内存里供同步取用。启动时 main 先 await [refresh] 预热，
/// 之后每次异步 read/write/clear 都刷新快照（登录、登出立刻生效）。
/// 其他标签页改了 localStorage 时快照要等下一次异步 read 才更新，
/// HttpApiClient 的 headersProvider 每次请求都 read，天然刷新。
class CachedProfileSessionStore implements ProfileSessionStore {
  CachedProfileSessionStore(this.inner);

  final ProfileSessionStore inner;
  ProfileSession? _cached;
  var _generation = 0;

  ProfileSession? get session => _cached;
  String? get profileId => _cached?.profileId;
  Map<String, String> get authHeaders => switch (_cached) {
    null => const {},
    final session => {
      'x-profile-id': session.profileId,
      'x-profile-token': session.token,
    },
  };

  Future<void> refresh() async {
    final generation = _generation;
    final session = await inner.read();
    // 读的途中若已写入/清除新会话，旧读结果不许覆盖新快照。
    if (generation == _generation) _cached = session;
  }

  @override
  Future<ProfileSession?> read() async {
    await refresh();
    return _cached;
  }

  @override
  Future<void> write(String profileId, String token) async {
    _generation++;
    await inner.write(profileId, token);
    _cached = (profileId: profileId, token: token);
  }

  @override
  Future<void> clear() async {
    _generation++;
    await inner.clear();
    _cached = null;
  }
}

Future<Map<String, String>> profileAuthHeaders(
  ProfileSessionStore store,
) async {
  final session = await store.read();
  if (session == null) return {};
  return {'x-profile-id': session.profileId, 'x-profile-token': session.token};
}

/// 现有 profiles 只有数字 ID、显示名和密码；下列方法沿用父类的 unavailable：
/// - 无邮箱验证码登录：loginWithCode、sendLoginCode。
/// - 无验邮注册、欢迎信或 Supabase：startRegistration、resendRegistrationCode、
///   verifyRegistration、finishRegistration。
/// - 无找回和换绑：sendRecoveryCode、resetPassword、sendOldEmailCode、
///   sendNewEmailCode、changeEmail。
/// - 无唯一用户名：changeUsername；PUT 仅改显示名，不验密码。
class HttpAuthRepository extends UnavailableAuthRepository {
  HttpAuthRepository(this.client, {ProfileSessionStore? sessionStore})
    : sessionStore = sessionStore ?? createProfileSessionStore();

  final HttpApiClient client;
  final ProfileSessionStore sessionStore;
  static final _digits = RegExp(r'^[0-9]+$');

  Future<T> _run<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on HttpApiError catch (error) {
      // need_site_password 是独立站点密码门，交给接线层处理，不清账号。
      throw AuthFailure(switch ((error.statusCode, error.code)) {
        (401, 'login_failed') => AuthError.credentials,
        (429, 'login_locked') => AuthError.throttled,
        (400, '当前密码不对') => AuthError.credentials,
        (403, _) => AuthError.restricted,
        _ => AuthError.unknown,
      });
    } on ApiError {
      throw const AuthFailure(AuthError.unknown);
    }
  }

  Account _account(Object? data) {
    if (data case {'id': final id} when _digits.hasMatch('$id')) {
      // 旧账号没有邮箱字段，数字 ID 用作登录标识。
      final name = data['name'];
      return (
        username: '$id',
        email: '',
        nickname: name is String ? name : null,
      );
    }
    throw const AuthFailure(AuthError.unknown);
  }

  Future<String?> currentProfileId() async =>
      (await sessionStore.read())?.profileId;

  Future<String> _requireId() async =>
      await currentProfileId() ?? (throw const AuthFailure(AuthError.expired));

  @override
  Future<Account?> currentAccount() async {
    final session = await sessionStore.read();
    if (session == null) return null;
    try {
      final profiles = await client.get('/profiles');
      if (profiles is List && profiles.isNotEmpty) {
        return _account(profiles.first);
      }
      throw const AuthFailure(AuthError.unknown);
    } on ApiError catch (error) {
      if (error is! HttpApiError ||
          error.statusCode != 401 ||
          error.code != 'need_profile_auth') {
        throw const AuthFailure(AuthError.unknown);
      }
      if (await sessionStore.read() == session) await sessionStore.clear();
      return null;
    }
  }

  Future<Account> _signIn(String path, {Object? body}) => _run(() async {
    final data = await client.post(path, body: body);
    final account = _account(data);
    if (data case {'authToken': final String token} when token.isNotEmpty) {
      await sessionStore.write(account.username, token);
      return account;
    }
    throw const AuthFailure(AuthError.unknown);
  });

  @override
  Future<void> loginWithPassword(PasswordLogin request) async {
    // 不支持邮箱、非数字用户名或 remember 对应的会话期限。
    final id = request.identifier.trim();
    if (!_digits.hasMatch(id)) throw const AuthFailure(AuthError.unavailable);
    await _signIn(
      '/profiles/login',
      body: {'id': id, 'password': request.password},
    );
  }

  Future<Account> createAccount(String name) =>
      _signIn('/profiles', body: {'name': name});

  Future<Account> claimAccount(String id) async {
    if (!_digits.hasMatch(id.trim())) {
      throw const AuthFailure(AuthError.unavailable);
    }
    return _signIn('/profiles/${id.trim()}/claim');
  }

  Future<void> renameAccount(String name) => _run(() async {
    await client.put('/profiles/${await _requireId()}', body: {'name': name});
  });

  Future<bool> passwordStatus() => _run(() async {
    final status = await client.get(
      '/profiles/${await _requireId()}/password-status',
    );
    if (status case {'passwordSet': final bool value}) return value;
    throw const AuthFailure(AuthError.unknown);
  });

  @override
  Future<AuthResult> changePassword(ChangePassword request) => _run(() async {
    await client.post(
      '/profiles/${await _requireId()}/set-password',
      body: {
        'password': request.newPassword,
        'currentPassword': request.password,
      },
    );
    return (message: '密码已修改', requiresLogin: false);
  });

  @override
  Future<AuthResult> logout({required bool allDevices}) async {
    // 无服务端登出，allDevices 不能吊销其他设备；下次密码登录轮换旧 token。
    await sessionStore.clear();
    return (message: '已退出登录', requiresLogin: true);
  }
}
