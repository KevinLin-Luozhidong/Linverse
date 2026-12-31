import 'dart:convert';

String? validateEmail(String value) =>
    RegExp(
      r'^[^\s@.]+(?:\.[^\s@.]+)*@(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]*[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$',
    ).hasMatch(value.trim())
    ? null
    : '请输入正确的邮箱地址。';

String? validateCode(String value) =>
    RegExp(r'^[0-9]{6}$').hasMatch(value) ? null : '请输入 6 位数字验证码。';

String? validatePassword(String value) {
  if (value.runes.length < 8) {
    return '密码至少需要 8 位。';
  }
  if (utf8.encode(value).length > 72) {
    return '密码不能超过 72 字节。';
  }
  if (const {
        '12345678',
        '123456789',
        '1234567890',
        'password',
        'password1',
        'password123',
        'qwertyui',
        'qwerty123',
        'abc12345',
        'iloveyou',
        '87654321',
        'admin123',
      }.contains(value.trim().toLowerCase()) ||
      value.trim().isEmpty ||
      value.runes.toSet().length == 1) {
    return '这个密码太容易猜到，请换一个。';
  }
  return null;
}

String? validateUsername(String value) {
  if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{3,19}$').hasMatch(value)) {
    return '请输入 4–20 位用户名，以字母开头，只用英文字母、数字或下划线。';
  }
  if (const {
    'admin',
    'administrator',
    'root',
    'linverse',
    'support',
    'official',
    'system',
    'help',
    'security',
    'api',
    'www',
    'mail',
    'owner',
    'moderator',
    'null',
    'undefined',
  }.contains(value.toLowerCase())) {
    return '这是保留名称，请换一个。';
  }
  return null;
}
