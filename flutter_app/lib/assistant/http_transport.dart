import 'http_transport_stub.dart'
    if (dart.library.io) 'http_transport_io.dart'
    if (dart.library.js_interop) 'http_transport_web.dart'
    as platform;
import 'repository.dart';

/// 真实流式传输（集成线）：Web 走 fetch + ReadableStream + AbortController，
/// 原生走 dart:io HttpClient。契约见 [AssistantHttpTransport]：
/// 响应体逐块交付不整包缓冲，abort 真终止底层请求且幂等，
/// 取消响应体订阅同样终止请求，HTTP 状态码原样返回不抛错。
/// 仓储的请求（ask/upload/回落）全是 POST，传输层按 POST 发送。
AssistantHttpTransport createAssistantHttpTransport() =>
    platform.createAssistantHttpTransport();
