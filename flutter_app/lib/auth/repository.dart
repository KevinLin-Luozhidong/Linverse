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

/// 本机账号存储：原站 api.ts 的 getPid/setPid/clearPid +
/// getProfileToken/setProfileToken 一一对应。账号 ID 与凭证分开存：
/// 只记得 ID、凭证丢了是原站「账号验证出了问题」屏的触发状态，
/// 不能被 read() 的 null 吞掉；每个账号的凭证各存一份，
/// 找回失败时要能把本机原账号原样恢复回去（SiteGate.tsx）。
abstract interface class ProfileSessionStore {
  /// 当前账号 ID + 凭证，两者都在才算有会话。
  Future<ProfileSession?> read();

  /// 写当前账号（setPid + setProfileToken）。
  Future<void> write(String profileId, String token);

  /// 清当前账号 ID 与它的凭证（未来邮箱规格的退出登录用）。
  Future<void> clear();

  /// 本机记得的账号 ID（getPid），没有凭证也照样返回。
  Future<String?> rememberedProfileId();

  /// 只记账号 ID、不动凭证（setPid）。
  Future<void> rememberProfileId(String profileId);

  /// 只清账号 ID、保留各账号凭证（clearPid）。
  Future<void> clearRememberedProfileId();

  /// 某账号的凭证（getProfileToken(id)），没有返回 null。
  Future<String?> profileToken(String profileId);

  /// 写某账号的凭证、不切换当前账号（setProfileToken(token, id)）；
  /// token 为空等于删掉该账号凭证。
  Future<void> writeProfileToken(String profileId, String token);
}

class InMemoryProfileSessionStore implements ProfileSessionStore {
  String? _profileId;
  final _tokens = <String, String>{};

  @override
  Future<ProfileSession?> read() async {
    final id = _profileId;
    final token = id == null ? null : _tokens[id];
    if (id == null || token == null || token.isEmpty) return null;
    return (profileId: id, token: token);
  }

  @override
  Future<void> write(String profileId, String token) async {
    _tokens[profileId] = token;
    _profileId = profileId;
  }

  @override
  Future<void> clear() async {
    final id = _profileId;
    if (id != null) _tokens.remove(id);
    _profileId = null;
  }

  @override
  Future<String?> rememberedProfileId() async => _profileId;

  @override
  Future<void> rememberProfileId(String profileId) async {
    _profileId = profileId;
  }

  @override
  Future<void> clearRememberedProfileId() async {
    _profileId = null;
  }

  @override
  Future<String?> profileToken(String profileId) async {
    final token = _tokens[profileId];
    return token == null || token.isEmpty ? null : token;
  }

  @override
  Future<void> writeProfileToken(String profileId, String token) async {
    if (token.isEmpty) {
      _tokens.remove(profileId);
    } else {
      _tokens[profileId] = token;
    }
  }
}

/// 站点门本机缓存：原站 localStorage 的 linverse.sitePwSet。
/// true=后端设过访问密码，false=没设过，null=没记过。
abstract interface class SiteGateCache {
  Future<bool?> readPasswordSet();
  Future<void> writePasswordSet(bool passwordSet);
}

class InMemorySiteGateCache implements SiteGateCache {
  bool? _passwordSet;

  @override
  Future<bool?> readPasswordSet() async => _passwordSet;

  @override
  Future<void> writePasswordSet(bool passwordSet) async {
    _passwordSet = passwordSet;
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

  @override
  Future<String?> rememberedProfileId() => inner.rememberedProfileId();

  @override
  Future<void> rememberProfileId(String profileId) async {
    _generation++;
    await inner.rememberProfileId(profileId);
    await refresh();
  }

  @override
  Future<void> clearRememberedProfileId() async {
    _generation++;
    await inner.clearRememberedProfileId();
    _cached = null;
  }

  @override
  Future<String?> profileToken(String profileId) =>
      inner.profileToken(profileId);

  @override
  Future<void> writeProfileToken(String profileId, String token) async {
    _generation++;
    await inner.writeProfileToken(profileId, token);
    await refresh();
  }
}

Future<Map<String, String>> profileAuthHeaders(
  ProfileSessionStore store,
) async {
  final session = await store.read();
  if (session == null) return {};
  return {'x-profile-id': session.profileId, 'x-profile-token': session.token};
}

/// 站点门 / 账号恢复的失败：文案逐字透传后端（原站 api.ts 的 req
/// 取 body.message，没有就取 body.error 本身），不套未来邮箱规格的
/// AuthFailure 通用文案。code 保留后端 error 字段供状态分流。
class GateFailure implements Exception {
  const GateFailure(this.message, {this.code, this.statusCode});

  final String message;
  final String? code;
  final int? statusCode;

  /// 后端 401 need_site_password：原站统一抛「请输入访问密码」
  /// 并通知 App 弹访问密码门（api.ts needSitePasswordError）。
  bool get needSitePassword => code == 'need_site_password';

  /// 新建账号被注册总闸关掉（后端 403，error 就是这句文案）。
  bool get signupClosed => message == '站长暂未开放新账号注册';

  @override
  String toString() => message;
}

typedef SiteStatus = ({bool passwordSet, bool authed});

/// 原站站点门 / 账号恢复用到的后端接口（api.ts 对应函数）。
/// 未来邮箱规格的 AuthRepository 与此分开，互不冒充。
abstract interface class SiteGateRepository {
  ProfileSessionStore get sessionStore;
  Future<SiteStatus> siteStatus();
  Future<void> siteVerify(String password);
  Future<Account> accountLogin(String id, String password);
  Future<Account> createProfileForGate(String name);
  Future<Account> claimProfileForGate(String id);
  Future<List<Account>> listProfilesForGate();
}

/// 现有 profiles 只有数字 ID、显示名和密码；下列方法沿用父类的 unavailable：
/// - 无邮箱验证码登录：loginWithCode、sendLoginCode。
/// - 无验邮注册、欢迎信或 Supabase：startRegistration、resendRegistrationCode、
///   verifyRegistration、finishRegistration。
/// - 无找回和换绑：sendRecoveryCode、resetPassword、sendOldEmailCode、
///   sendNewEmailCode、changeEmail。
/// - 无唯一用户名：changeUsername；PUT 仅改显示名，不验密码。
class HttpAuthRepository extends UnavailableAuthRepository
    implements SiteGateRepository {
  HttpAuthRepository(this.client, {ProfileSessionStore? sessionStore})
    : sessionStore = sessionStore ?? createProfileSessionStore();

  final HttpApiClient client;
  @override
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

  /// 站点门专用：错误文案逐字原站 api.ts。need_site_password 统一
  /// 「请输入访问密码」；其余取后端 message，没有取 error 本身；
  /// 断网「连不上后端服务，确认后端已启动」，超时文案客户端已备好。
  Future<T> _gateRun<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on HttpApiError catch (error) {
      if (error.statusCode == 401 && error.code == 'need_site_password') {
        throw GateFailure(
          '请输入访问密码',
          code: error.code,
          statusCode: error.statusCode,
        );
      }
      final message = error.message?.trim();
      throw GateFailure(
        message != null && message.isNotEmpty ? message : error.code,
        code: error.code,
        statusCode: error.statusCode,
      );
    } on ApiError catch (error) {
      throw GateFailure(
        error.code == 'network_error'
            ? '连不上后端服务，确认后端已启动'
            : (error.message ?? '请求失败'),
        code: error.code,
      );
    }
  }

  /// GET /site/status：有没有设访问密码 + 本次请求带没带有效凭证
  /// （凭证是服务端种的 httpOnly cookie，传输层自动携带）。
  Future<SiteStatus> siteStatus() => _gateRun(() async {
    final data = await client.get('/site/status');
    if (data case {
      'passwordSet': final bool passwordSet,
      'authed': final bool authed,
    }) {
      return (passwordSet: passwordSet, authed: authed);
    }
    throw const GateFailure('请求失败');
  });

  /// POST /site/verify：成功后服务端把凭证种成 httpOnly cookie。
  Future<void> siteVerify(String password) => _gateRun(() async {
    await client.post('/site/verify', body: {'password': password});
  });

  Account _gateAccount(Object? data) {
    if (data case {'id': final id} when _digits.hasMatch('$id')) {
      final name = data['name'];
      return (
        username: '$id',
        email: '',
        nickname: name is String ? name : null,
      );
    }
    throw const GateFailure('请求失败');
  }

  Future<Account> _gateSignIn(String path, {Object? body}) =>
      _gateRun(() async {
        final data = await client.post(path, body: body);
        final account = _gateAccount(data);
        if (data case {'authToken': final String token} when token.isNotEmpty) {
          await sessionStore.write(account.username, token);
          return account;
        }
        throw const GateFailure('请求失败');
      });

  /// POST /profiles/login：账号 ID + 账号密码登录，成功发新凭证
  /// 并切换本机当前账号（原站 accountLogin + setPid/setProfileToken）。
  /// 非数字 ID 也照发，后端统一回通用报错，不在前端枚举。
  Future<Account> accountLogin(String id, String password) =>
      _gateSignIn('/profiles/login', body: {'id': id, 'password': password});

  /// POST /profiles：新建账号（原站 createProfile('我')）。
  /// 注册总闸关掉时后端 403「站长暂未开放新账号注册」。
  Future<Account> createProfileForGate(String name) =>
      _gateSignIn('/profiles', body: {'name': name});

  /// POST /profiles/:id/claim：旧账号重新认领绑定新凭证。
  Future<Account> claimProfileForGate(String id) =>
      _gateSignIn('/profiles/${Uri.encodeComponent(id)}/claim');

  /// GET /profiles：只返回当前已认证账号（后端不枚举其他账号）。
  Future<List<Account>> listProfilesForGate() => _gateRun(() async {
    final data = await client.get('/profiles');
    if (data is List) return [for (final item in data) _gateAccount(item)];
    throw const GateFailure('请求失败');
  });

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
