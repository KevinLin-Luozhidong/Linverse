import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'repository.dart';

/// Web 真流式：fetch 拿到响应头即返回，body 用 ReadableStream
/// reader 逐块读出（不 text() 整包缓冲）；abort 走 AbortController，
/// 等待响应头、读流、上传全程可取消；取消订阅同样 abort。
/// credentials:'include' 与原站一致：同源站点密码 cookie 自动带。
AssistantHttpTransport createAssistantHttpTransport() => (request) {
  final controller = web.AbortController();
  var aborted = false;
  void abort() {
    if (aborted) return;
    aborted = true;
    controller.abort();
  }

  Future<AssistantHttpResponse> send() async {
    final headers = web.Headers();
    request.headers.forEach((name, value) => headers.set(name, value));
    final init = web.RequestInit(
      method: 'POST',
      headers: headers,
      credentials: 'include',
      signal: controller.signal,
      body: Uint8List.fromList(request.body).toJS,
    );
    final response = await web.window
        .fetch(request.uri.toString().toJS, init)
        .toDart;
    final body = response.body;
    if (body == null) {
      return AssistantHttpResponse(
        statusCode: response.status,
        body: const Stream.empty(),
      );
    }
    final reader = web.ReadableStreamDefaultReader(body);
    late StreamController<List<int>> out;
    var cancelled = false;
    var paused = false;
    Completer<void>? resumeGate;

    Future<void> pump() async {
      try {
        while (!cancelled) {
          if (paused) {
            resumeGate = Completer<void>();
            await resumeGate!.future;
            continue;
          }
          final result = await reader.read().toDart;
          if (cancelled) return;
          if (result.done) break;
          final value = result.value;
          if (value != null) {
            out.add((value as JSUint8Array).toDart);
          }
        }
        if (!cancelled) await out.close();
      } catch (error) {
        // abort 后 reader.read() 以 AbortError 拒绝；订阅已取消时
        // 不再往外抛，仓储靠自己的取消路径收尾。未取消时错误后
        // 必须关闭输出流，否则不用 cancelOnError 的订阅者等不到结束。
        if (!cancelled) {
          out.addError(error);
          await out.close();
        }
      }
    }

    out = StreamController<List<int>>(
      onListen: pump,
      onPause: () => paused = true,
      onResume: () {
        paused = false;
        resumeGate?.complete();
        resumeGate = null;
      },
      onCancel: () async {
        cancelled = true;
        resumeGate?.complete();
        abort();
        try {
          await reader.cancel().toDart;
        } catch (_) {
          // 已 abort/已关闭时 cancel 可能拒绝，忽略。
        }
      },
    );
    return AssistantHttpResponse(statusCode: response.status, body: out.stream);
  }

  return AssistantHttpCall(response: send(), abort: abort);
};
