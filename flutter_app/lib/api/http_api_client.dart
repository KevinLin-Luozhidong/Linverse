import 'dart:async';
import 'dart:convert';

import 'api_client.dart';
import 'http_transport_stub.dart'
    if (dart.library.io) 'http_transport_io.dart'
    if (dart.library.js_interop) 'http_transport_web.dart';

typedef HttpTransportResponse = ({
  int statusCode,
  String body,
  Map<String, String> headers,
});

abstract interface class HttpTransport {
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
  });
}

class HttpApiError extends ApiError {
  const HttpApiError(super.code, {super.message, required this.statusCode});
  final int statusCode;

  @override
  String toString() => displayMessage;
}

class HttpApiClient implements ApiClient {
  HttpApiClient({
    this.config = const ApiConfig(),
    HttpTransport? transport,
    this.headersProvider,
    this.timeout = const Duration(seconds: 20),
  }) : _transport = transport ?? createTransport();

  @override
  final ApiConfig config;
  final HttpTransport _transport;
  final FutureOr<Map<String, String>> Function()? headersProvider;
  final Duration timeout;

  Uri resolveUri(String path) {
    final base = config.baseUrl.replaceFirst(RegExp(r'/+$'), '');
    final root = base.endsWith('/api') ? base : '$base/api';
    final route = path.replaceFirst(RegExp(r'^/?api(?=/|\?|$)'), '');
    final separator = route.startsWith('/') || route.startsWith('?') ? '' : '/';
    return Uri.parse('$root$separator$route');
  }

  Future<Object?> get(String path) => request(path, method: 'GET');
  Future<Object?> post(String path, {Object? body}) =>
      request(path, method: 'POST', body: body);
  Future<Object?> put(String path, {Object? body}) =>
      request(path, method: 'PUT', body: body);
  Future<Object?> patch(String path, {Object? body}) =>
      request(path, method: 'PATCH', body: body);
  Future<Object?> delete(String path) => request(path, method: 'DELETE');

  @override
  Future<Object?> request(
    String path, {
    required String method,
    Object? body,
  }) async {
    final uri = resolveUri(path);
    final encoded = body == null ? null : jsonEncode(body);
    final HttpTransportResponse response;
    try {
      final headers = {
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json',
        ...?await headersProvider?.call(),
      };
      response = await _transport
          .send(method: method, uri: uri, headers: headers, body: encoded)
          .timeout(timeout);
    } on TimeoutException {
      throw const ApiError('timeout', message: '请求超时了，网络有点慢，重试一次试试');
    } catch (_) {
      throw const ApiError('network_error');
    }

    final status = response.statusCode;
    final ok = status >= 200 && status < 300;
    final text = response.body.trim();
    if (ok && (status == 204 || text.isEmpty)) return null;
    Object? data;
    try {
      data = jsonDecode(text);
    } on FormatException {
      if (ok) throw const ApiError('invalid_response');
    }
    if (ok) return data;
    final code = data is Map ? data['error'] : null;
    final message = data is Map ? data['message'] : null;
    throw HttpApiError(
      code is String && code.isNotEmpty ? code : 'http_$status',
      message: message is String ? message : null,
      statusCode: status,
    );
  }

  // SSE 的流式事件与取消由助手线接入。
  @override
  Stream<SseEvent> ask(Map<String, Object?> payload) => Stream.error(
    const ApiError('sse_not_implemented', message: '暂时无法完成，请稍后重试。'),
  );
}
