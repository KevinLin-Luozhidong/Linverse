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
typedef EmailCode = ({String email, String code, String password});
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
  invalidEmail,
  invalidUsername,
  reservedUsername,
  passwordTooShort,
  passwordTooLong,
  passwordTooWeak,
  throttled,
  expired,
  restricted,
  signupClosed,
  unknown,
}

class AuthFailure implements Exception {
  const AuthFailure(this.code, {this.reason});
  final AuthError code;
  final String? reason;

  String get message => switch (code) {
    AuthError.unavailable => '账号服务尚未接入。',
    AuthError.credentials => '账号或密码错误。',
    AuthError.code => '验证码错误或已过期，请重新输入。',
    AuthError.usernameTaken => '这个用户名已被使用，请换一个。',
    AuthError.invalidEmail => '请输入正确的邮箱地址。',
    AuthError.invalidUsername => '请输入 4–20 位用户名，以字母开头，只用英文字母、数字或下划线。',
    AuthError.reservedUsername => '这是保留名称，请换一个。',
    AuthError.passwordTooShort => '密码至少需要 8 位。',
    AuthError.passwordTooLong => '密码不能超过 72 字节。',
    AuthError.passwordTooWeak => '这个密码太容易猜到，请换一个。',
    AuthError.throttled => '操作太频繁，请稍后再试。',
    AuthError.expired => '验证已过期，请重新验证。',
    AuthError.restricted => (reason?.isNotEmpty ?? false)
        ? reason!
        : '暂时不能进行此操作，请检查限制时间。',
    AuthError.signupClosed => '站长暂未开放新账号注册',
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

/// 本机会话存储，只剩 read/write/clear 三件事。
/// 旧「记得账号 ID、凭证丢了再认领/恢复」的状态已删除：没有完整
/// 会话就是未登录，走正常登录页。数据 API 暂时仍靠这份会话
/// （x-profile-id/x-profile-token）鉴权，正常邮箱账号会话用同一
/// 接口、不同键名分开存（见 [createAccountSessionStore]）。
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

/// 数据 API 会话（旧 profiles 键名，兼容已有登录态）。
ProfileSessionStore createProfileSessionStore() => platform.createStore();

/// 正常邮箱账号会话（独立键名，不与数据会话互相覆盖）。
ProfileSessionStore createAccountSessionStore() =>
    platform.createStore(account: true);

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

/// 站点门的失败：文案逐字透传后端（原站 api.ts 的 req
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

/// 站点门 + 数据会话校验用到的后端接口。正常账号登录/注册/找回
/// 走邮箱账号仓储（email_repository.dart），不在这里。
abstract interface class SiteGateRepository {
  ProfileSessionStore get sessionStore;
  Future<SiteStatus> siteStatus();
  Future<void> siteVerify(String password);

  /// 正常账号登录后为数据 API 开通一份数据会话（过渡残留：
  /// 数据接口还不认邮箱会话 token，只能先建 profiles 数据账号）。
  Future<Account> provisionDataProfile(String name);
  Future<List<Account>> listProfilesForGate();
}

/// 站点门仓储：只管访问密码门与数据会话，不再提供账号 ID 登录、
/// 认领或恢复。正常账号系统见 EmailAuthRepository。
class HttpAuthRepository implements SiteGateRepository {
  HttpAuthRepository(this.client, {ProfileSessionStore? sessionStore})
    : sessionStore = sessionStore ?? createProfileSessionStore();

  final HttpApiClient client;
  @override
  final ProfileSessionStore sessionStore;
  static final _digits = RegExp(r'^[0-9]+$');

  /// 站点门专用：错误文案逐字透传后端。need_site_password 统一
  /// 「请输入访问密码」；其余取后端 message，没有取 error 本身；
  /// 断网「连不上后端服务，确认后端已启动」。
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
  @override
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
  @override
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

  /// POST /profiles：正常账号登录后开通数据会话（过渡残留，见
  /// [SiteGateRepository.provisionDataProfile]）。注册总闸关掉时
  /// 后端 403「站长暂未开放新账号注册」。
  @override
  Future<Account> provisionDataProfile(String name) => _gateRun(() async {
    final data = await client.post('/profiles', body: {'name': name});
    final account = _gateAccount(data);
    if (data case {'authToken': final String token} when token.isNotEmpty) {
      await sessionStore.write(account.username, token);
      return account;
    }
    throw const GateFailure('请求失败');
  });

  /// GET /profiles：只返回当前已认证数据账号（后端不枚举其他账号）。
  @override
  Future<List<Account>> listProfilesForGate() => _gateRun(() async {
    final data = await client.get('/profiles');
    if (data is List) return [for (final item in data) _gateAccount(item)];
    throw const GateFailure('请求失败');
  });
}
