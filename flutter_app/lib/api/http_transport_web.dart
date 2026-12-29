import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'http_api_client.dart';

HttpTransport createTransport() => _FetchTransport();

extension on web.Headers {
  external void forEach(JSFunction callback);
}

class _FetchTransport implements HttpTransport {
  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    final requestHeaders = web.Headers();
    headers.forEach((name, value) => requestHeaders.set(name, value));
    final init = web.RequestInit(
      method: method,
      headers: requestHeaders,
      credentials: 'include',
      redirect: 'error',
      body: bodyBytes != null
          ? Uint8List.fromList(bodyBytes).toJS
          : body?.toJS,
    );
    final response = await web.window.fetch(uri.toString().toJS, init).toDart;
    final result = <String, String>{};
    response.headers.forEach(
      ((String value, String name, web.Headers _) {
        result[name] = value;
      }).toJS,
    );
    final buffer = await response.arrayBuffer().toDart;
    final bytes = buffer.toDart.asUint8List();
    return (
      statusCode: response.status,
      body: utf8.decode(bytes, allowMalformed: true),
      bytes: bytes,
      headers: result,
    );
  }
}
