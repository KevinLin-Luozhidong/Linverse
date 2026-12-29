/// 查漏补缺最小 fetch 封装（Web）：A 线统一 HTTP 层
/// （lib/api/http_api_client.dart）落地前，diagnosis 自带这一份，
/// 后续统一时整文件删除、改走注入的 DiagnosisTransport。
///
/// 行为对齐原站 frontend/src/api.ts 的 req()：JSON 头、同源请求
/// 自动带 HttpOnly 会话 Cookie（credentials: same-origin）、
/// AbortController 超时。账号 profile 头不在这里编造，
/// 由统一 HTTP 层/注入 transport 负责。
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

/// 发一个请求，返回 (HTTP 状态码, 响应文本)。
/// 超时抛 [TimeoutException]；断网等网络层失败原样抛出，
/// 由 repository 映射成原站文案。
Future<({int status, String body})> diagnosisFetch(
  String url, {
  required String method,
  String? jsonBody,
  required Duration timeout,
}) async {
  final controller = web.AbortController();
  final timer = Timer(timeout, () => controller.abort());
  try {
    final headers = web.Headers()..set('Content-Type', 'application/json');
    final init = web.RequestInit(
      method: method,
      headers: headers,
      body: jsonBody?.toJS,
      credentials: 'same-origin',
      signal: controller.signal,
    );
    final response = await web.window.fetch(url.toJS, init).toDart;
    final text = await response.text().toDart;
    return (status: response.status, body: text.toDart);
  } catch (_) {
    // 原站把 AbortError（超时）与断网分开提示，这里同样区分。
    if (controller.signal.aborted) {
      throw TimeoutException('diagnosis fetch timeout', timeout);
    }
    rethrow;
  } finally {
    timer.cancel();
  }
}
