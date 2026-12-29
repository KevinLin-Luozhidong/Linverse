import 'dart:js_interop';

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
  }) async {
    final requestHeaders = web.Headers();
    headers.forEach((name, value) => requestHeaders.set(name, value));
    final init = web.RequestInit(
      method: method,
      headers: requestHeaders,
      credentials: 'include',
      redirect: 'error',
      body: body?.toJS,
    );
    final response = await web.window.fetch(uri.toString().toJS, init).toDart;
    final result = <String, String>{};
    response.headers.forEach(
      ((String value, String name, web.Headers _) {
        result[name] = value;
      }).toJS,
    );
    return (
      statusCode: response.status,
      body: (await response.text().toDart).toDart,
      headers: result,
    );
  }
}
