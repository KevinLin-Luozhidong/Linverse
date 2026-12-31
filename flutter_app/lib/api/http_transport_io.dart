import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'http_api_client.dart';

HttpTransport createTransport() => _IoTransport();

class _IoTransport implements DownloadTransport {
  final _client = HttpClient();
  final _jar = <({String origin, String path, String name}), Cookie>{};

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
    DownloadProgress? onProgress,
  }) async {
    final request = await _client.openUrl(method, uri);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    final now = DateTime.now();
    _jar.removeWhere((key, cookie) => cookie.expires?.isAfter(now) == false);
    for (final entry in _jar.entries) {
      final path = entry.key.path;
      if (entry.key.origin == uri.origin &&
          (uri.path == path ||
              uri.path.startsWith(path.endsWith('/') ? path : '$path/')) &&
          (!entry.value.secure || uri.scheme == 'https')) {
        request.cookies.add(entry.value);
      }
    }
    if (bodyBytes != null) {
      request.add(bodyBytes);
    } else if (body != null) {
      request.add(utf8.encode(body));
    }
    final response = await request.close();
    for (final cookie in response.cookies) {
      final age = cookie.maxAge;
      if (age != null) {
        cookie.expires = DateTime.now().add(Duration(seconds: age));
      }
      final slash = uri.path.lastIndexOf('/');
      final path =
          cookie.path ?? (slash > 0 ? uri.path.substring(0, slash) : '/');
      _jar[(origin: uri.origin, path: path, name: cookie.name)] = cookie;
    }
    final result = <String, String>{};
    response.headers.forEach(
      (name, values) => result[name] = values.join(', '),
    );
    final bytes = BytesBuilder(copy: false);
    final total =
        response.contentLength > 0 &&
            response.compressionState !=
                HttpClientResponseCompressionState.decompressed
        ? response.contentLength
        : null;
    await for (final chunk in response) {
      bytes.add(chunk);
      onProgress?.call(bytes.length, total);
    }
    final data = bytes.takeBytes();
    return (
      statusCode: response.statusCode,
      body: utf8.decode(data, allowMalformed: true),
      bytes: data,
      headers: result,
    );
  }
}
