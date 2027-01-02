import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'api_client.dart';
import 'http_transport_stub.dart'
    if (dart.library.io) 'http_transport_io.dart'
    if (dart.library.js_interop) 'http_transport_web.dart';

typedef HttpTransportResponse = ({
  int statusCode,
  String body,
  Uint8List bytes,
  Map<String, String> headers,
});

abstract interface class HttpTransport {
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  });
}

typedef DownloadProgress = void Function(int received, int? total);

abstract interface class DownloadTransport implements HttpTransport {
  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
    DownloadProgress? onProgress,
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

  Future<Object?> get(String path, {Duration? timeout}) =>
      request(path, method: 'GET', timeout: timeout);
  Future<Object?> post(String path, {Object? body}) =>
      request(path, method: 'POST', body: body);
  Future<Object?> put(String path, {Object? body}) =>
      request(path, method: 'PUT', body: body);
  Future<Object?> patch(String path, {Object? body}) =>
      request(path, method: 'PATCH', body: body);
  Future<Object?> delete(String path) => request(path, method: 'DELETE');

  /// 二进制下载（原书 PDF / 离线词典包）：与 JSON 请求共用鉴权头与
  /// 错误口径，成功返回原始字节，不做文本解码。
  Future<Uint8List> getBytes(
    String path, {
    Duration? timeout,
    Map<String, String> headers = const {},
  }) async {
    final response = await _send(
      path,
      method: 'GET',
      timeout: timeout ?? const Duration(seconds: 120),
      extraHeaders: headers,
    );
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return response.bytes;
    }
    throw _error(response);
  }

  Future<Map<String, String>> headersForRequest({
    String accept = 'application/json',
    Map<String, String> extraHeaders = const {},
  }) async {
    return {
      'Accept': accept,
      ...extraHeaders,
      ...?await headersProvider?.call(),
    };
  }

  /// 站点根静态文件（离线词典包 ecdict.v2.json 在站点根，不在 /api 下）。
  Future<Uint8List> getSiteBytes(
    String path, {
    Duration? timeout,
    DownloadProgress? onProgress,
  }) async {
    final base = config.baseUrl
        .replaceFirst(RegExp(r'/+$'), '')
        .replaceFirst(RegExp(r'/api$'), '');
    final uri = Uri.parse('$base/${path.replaceFirst(RegExp(r'^/+'), '')}');
    try {
      final headers = {...?await headersProvider?.call()};
      final transport = _transport;
      final request = transport is DownloadTransport
          ? transport.send(
              method: 'GET',
              uri: uri,
              headers: headers,
              onProgress: onProgress,
            )
          : transport.send(method: 'GET', uri: uri, headers: headers);
      final response = await request.timeout(
        timeout ?? const Duration(seconds: 120),
      );
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return response.bytes;
      }
      throw _error(response);
    } on TimeoutException {
      throw const ApiError('timeout', message: '下载超时，请重试');
    } catch (e) {
      if (e is ApiError) rethrow;
      throw const ApiError('network_error');
    }
  }

  /// 图片上传（原站 uploadImage：POST /api/upload，multipart 字段 file，
  /// 120 秒超时），返回服务端图片 url。
  Future<String> uploadImage(
    List<int> bytes, {
    required String filename,
    required String mimeType,
  }) async {
    final boundary =
        'linverse-${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}';
    final safeName = filename.replaceAll(RegExp(r'["\r\n]'), '_');
    final head = utf8.encode(
      '--$boundary\r\n'
      'Content-Disposition: form-data; name="file"; filename="$safeName"\r\n'
      'Content-Type: $mimeType\r\n\r\n',
    );
    final tail = utf8.encode('\r\n--$boundary--\r\n');
    final response = await _send(
      '/upload',
      method: 'POST',
      bodyBytes: [...head, ...bytes, ...tail],
      contentType: 'multipart/form-data; boundary=$boundary',
      timeout: const Duration(seconds: 120),
    );
    final data = _decode(response);
    if (data case {'url': final String url} when url.isNotEmpty) return url;
    throw const ApiError('invalid_response', message: '图片上传失败');
  }

  HttpApiError _error(HttpTransportResponse response) {
    Object? data;
    try {
      data = jsonDecode(response.body.trim());
    } on FormatException {
      data = null;
    }
    final code = data is Map ? data['error'] : null;
    final message = data is Map ? data['message'] : null;
    return HttpApiError(
      code is String && code.isNotEmpty ? code : 'http_${response.statusCode}',
      message: message is String ? message : null,
      statusCode: response.statusCode,
    );
  }

  Object? _decode(HttpTransportResponse response) {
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
    throw _error(response);
  }

  Future<HttpTransportResponse> _send(
    String path, {
    required String method,
    Object? body,
    List<int>? bodyBytes,
    String? contentType,
    Duration? timeout,
    Map<String, String> extraHeaders = const {},
  }) async {
    final uri = resolveUri(path);
    final encoded = body == null ? null : jsonEncode(body);
    try {
      final headers = {
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json',
        if (contentType != null) 'Content-Type': contentType,
        ...extraHeaders,
        ...?await headersProvider?.call(),
      };
      return await _transport
          .send(
            method: method,
            uri: uri,
            headers: headers,
            body: encoded,
            bodyBytes: bodyBytes,
          )
          .timeout(timeout ?? this.timeout);
    } on TimeoutException {
      throw const ApiError('timeout', message: '请求超时了，网络有点慢，重试一次试试');
    } catch (e) {
      if (e is ApiError) rethrow;
      throw const ApiError('network_error');
    }
  }

  @override
  Future<Object?> request(
    String path, {
    required String method,
    Object? body,
    Duration? timeout,
    Map<String, String> headers = const {},
  }) async {
    return _decode(
      await _send(
        path,
        method: method,
        body: body,
        timeout: timeout,
        extraHeaders: headers,
      ),
    );
  }

  // SSE 的流式事件与取消由助手线接入。
  @override
  Stream<SseEvent> ask(Map<String, Object?> payload) => Stream.error(
    const ApiError('sse_not_implemented', message: '暂时无法完成，请稍后重试。'),
  );
}
