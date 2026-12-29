import 'dart:async';
import 'dart:io';

import 'repository.dart';

/// 原生真流式：dart:io HttpClient，响应体逐块透传不缓冲。
/// 每次调用独占一个 HttpClient：abort 直接 close(force:true) 销毁
/// 连接（建连、上传、等响应头、读流全程真断；仅
/// HttpClientRequest.abort() 在响应头回来后停不了读流），同时取消
/// 响应订阅并以错误收尾输出流；取消订阅走同一路径。abort 幂等。
/// 代价是 ask 不复用连接池，SSE 长连接本就不该占池，可接受。
/// 注意：本站点密码 cookie 不与 HttpApiClient 的内存 jar 共享，
/// 原生端若后端开了站点密码门，ask 会收到 need_site_password；
/// Web 同源靠浏览器 cookie 无此问题（登记 P1）。
AssistantHttpTransport createAssistantHttpTransport() => (request) {
  final client = HttpClient();
  late StreamController<List<int>> out;
  StreamSubscription<List<int>>? sub;
  var aborted = false;
  var finished = false;

  void shutdown({required bool abort}) {
    if (finished) return;
    finished = true;
    if (abort) {
      client.close(force: true);
      unawaited(sub?.cancel());
      if (!out.isClosed) {
        out.addError(const HttpException('请求已取消'));
        unawaited(out.close());
      }
    } else {
      client.close();
      if (!out.isClosed) unawaited(out.close());
    }
  }

  void abort() {
    if (aborted) return;
    aborted = true;
    shutdown(abort: true);
  }

  out = StreamController<List<int>>(
    onPause: () => sub?.pause(),
    onResume: () => sub?.resume(),
    onCancel: abort,
  );

  Future<AssistantHttpResponse> send() async {
    final req = await client.postUrl(request.uri);
    if (aborted) throw const HttpException('请求已取消');
    req.followRedirects = false;
    request.headers.forEach(req.headers.set);
    req.contentLength = request.body.length;
    req.add(request.body);
    final response = await req.close();
    if (aborted) throw const HttpException('请求已取消');
    sub = response.listen(
      (chunk) {
        if (!out.isClosed) out.add(chunk);
      },
      onError: (Object error) {
        if (!out.isClosed) out.addError(error);
        shutdown(abort: false);
      },
      onDone: () => shutdown(abort: false),
    );
    return AssistantHttpResponse(
      statusCode: response.statusCode,
      body: out.stream,
    );
  }

  return AssistantHttpCall(response: send(), abort: abort);
};
