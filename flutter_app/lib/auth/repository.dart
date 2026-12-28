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
