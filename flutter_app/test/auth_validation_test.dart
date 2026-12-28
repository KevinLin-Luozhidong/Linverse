import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/auth/validation.dart';

void main() {
  test('密码按字符检查下限，按 UTF-8 字节检查上限', () {
    expect(validatePassword('abcdefg'), isNotNull);
    expect(validatePassword('abcdefgh'), isNull);
    expect(validatePassword('学习' * 12), isNull);
    expect(validatePassword('${'学习' * 12}a'), isNotNull);
    expect(validatePassword('PassWord123'), isNotNull);
    expect(validatePassword('12345678'), isNotNull);
  });
  test('用户名长度、字符、保留词', () {
    for (final value in [
      'abc',
      'a' * 21,
      '1abc',
      '用户名1',
      'a-bc',
      'Admin',
      'ROOT',
      'Linverse',
      'Support',
      'Official',
    ]) {
      expect(validateUsername(value), isNotNull);
    }
    expect(validateUsername('a_01'), isNull);
    expect(validateUsername('a' * 20), isNull);
  });
  test('邮箱与验证码', () {
    expect(validateEmail('a.b+test@mail.example.org'), isNull);
    for (final value in ['a@b', 'a@b..com', 'x y@example.org', 'a@@b.org']) {
      expect(validateEmail(value), isNotNull);
    }
    expect(validateCode('012345'), isNull);
    for (final value in ['12345', '1234567', 'abc123', '１２３４５６']) {
      expect(validateCode(value), isNotNull);
    }
  });
}
