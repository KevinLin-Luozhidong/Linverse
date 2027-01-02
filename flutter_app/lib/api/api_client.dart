import 'dart:async';

/// 浏览器仅自动携带同源 HttpOnly + Secure + SameSite=Lax 会话 Cookie。
/// 客户端不读写 Cookie、不明文保存 token；Supabase 凭证仅在后端加密存储。
class ApiConfig {
  const ApiConfig({this.baseUrl = const String.fromEnvironment('API_BASE_URL')});

  final String baseUrl;
}

class ApiError implements Exception {
  const ApiError(this.code, {this.message});

  final String code;
  final String? message;

  @override
  String toString() => displayMessage;

  String get displayMessage {
    final text = message?.trim();
    if (text != null && text.isNotEmpty) {
      return text;
    }
    return switch (code) {
      'session_expired' => '登录已过期，请重新登录。',
      'network_error' => '网络连接失败，请检查网络后重试。',
      'client_upgrade_required' => '请更新后再继续使用。',
      _ => '暂时无法完成，请稍后重试。',
    };
  }
}

Future<T> retryTransientRead<T>(
  Future<T> Function() read, {
  required FutureOr<bool> Function() canRetry,
}) async {
  try {
    return await read();
  } on ApiError catch (error) {
    if (error.code != 'timeout' && error.code != 'network_error') rethrow;
    await Future<void>.delayed(const Duration(milliseconds: 800));
    if (!await canRetry()) rethrow;
    return read();
  }
}

enum SseEventType { status, token, partial, reset, done, error }

typedef SseEvent = ({SseEventType type, Object? data});

abstract interface class ApiClient {
  ApiConfig get config;
  Future<Object?> request(String path, {required String method, Object? body});
  Stream<SseEvent> ask(Map<String, Object?> payload);
}
