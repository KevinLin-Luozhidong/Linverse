import 'dart:async';
import 'dart:convert';

import 'models.dart';

abstract interface class AssistantRepository {
  Future<List<ModelOption>> myModels();
  Future<List<ConversationSummary>> conversations();
  Future<List<AssistantFavorite>> favorites();
  Future<ConversationSummary> createConversation();
  Future<List<AssistantMessage>> messages(String conversationId);
  Future<void> setStarred(String conversationId, bool starred);
  Future<void> deleteConversations(Set<String> ids);
  Future<void> deleteFavorites(Set<String> ids);
  Future<void> favorite(String conversationId, String messageId);
  Future<void> saveMistake(String conversationId, String messageId);
  Stream<AssistantEvent> ask(AssistantRequest request);
}

class UnavailableAssistantRepository implements AssistantRepository {
  const UnavailableAssistantRepository();

  Future<Never> _fail() async => throw AssistantFailure.unavailable;

  @override
  Future<List<ModelOption>> myModels() => _fail();
  @override
  Future<List<ConversationSummary>> conversations() => _fail();
  @override
  Future<List<AssistantFavorite>> favorites() => _fail();
  @override
  Future<ConversationSummary> createConversation() => _fail();
  @override
  Future<List<AssistantMessage>> messages(String conversationId) => _fail();
  @override
  Future<void> setStarred(String conversationId, bool starred) => _fail();
  @override
  Future<void> deleteConversations(Set<String> ids) => _fail();
  @override
  Future<void> deleteFavorites(Set<String> ids) => _fail();
  @override
  Future<void> favorite(String conversationId, String messageId) => _fail();
  @override
  Future<void> saveMistake(String conversationId, String messageId) => _fail();
  @override
  Stream<AssistantEvent> ask(AssistantRequest request) =>
      Stream.value(const AssistantError(AssistantFailure.unavailable));
}

/// 最小 HTTP 传输契约（C 线自带，避免与其他线共改网络层）。
///
/// 本文件被全站 import 且阶段 1 首要目标是 Web：这里不能 import
/// `dart:io`（Web 编译失败），也不能 import Web 专属库（VM 测试与
/// 原生平台失败）。真实传输由集成线按平台注入（Web 用 fetch、
/// 原生用 HttpClient），本仓储负责原站协议本身：请求体、SSE 解析、
/// 回落、引用映射与失败分类。注入的传输必须满足：
/// - [AssistantHttpCall.abort] 真正终止底层请求（等待响应、读流、
///   上传、回落全程可取消），超时同样走 abort；
/// - 取消响应体订阅也应终止底层请求；abort 必须幂等；
/// - 响应体按原始字节流逐块交付（真流式，禁止整包缓冲），
///   保留 HTTP 状态码与错误正文，传输层禁止自动重试；
/// - 网络层失败以抛错报告，HTTP 状态码原样返回不抛错。
class AssistantHttpRequest {
  const AssistantHttpRequest({
    required this.uri,
    required this.headers,
    required this.body,
  });

  final Uri uri;
  final Map<String, String> headers;
  final List<int> body;
}

class AssistantHttpResponse {
  const AssistantHttpResponse({required this.statusCode, required this.body});

  final int statusCode;
  final Stream<List<int>> body;
}

class AssistantHttpCall {
  const AssistantHttpCall({required this.response, required this.abort});

  final Future<AssistantHttpResponse> response;
  final void Function() abort;
}

typedef AssistantHttpTransport = AssistantHttpCall Function(
  AssistantHttpRequest request,
);

/// 原站 `frontend/src/api.ts` 的常驻提示：生成异常与额度用完。
/// 收到后不回落整段 ask、不重问、不当正常回答存档。
const _persistentMessages = {
  '本次回答生成异常，请重试',
  '内置额度已用完，在设置里填自己的 Key 就可以继续提问',
  '你的 Key 额度已用完，请检查 Key 的余额或换一个 Key',
};

class _AskFailure implements Exception {
  const _AskFailure(
    this.message, {
    this.persistent = false,
    this.auth = false,
    this.interrupted = false,
  });

  /// 原站文案（诊断用）。UI 只能显示 [AssistantFailure] 枚举句，
  /// 逐字透传需 models/controller 线给 AssistantError 加 message 字段。
  final String message;
  final bool persistent;
  final bool auth;
  final bool interrupted;
}

/// 真实 `/api/ask` 流式仓储，协议逐项对齐原站
/// `frontend/src/api.ts` 的 askStream/ask 与 `Assistant.tsx` 的 send：
/// - POST `{base}/api/ask` 带 `stream:true`，SSE 事件
///   status/token/partial/reset/done/error；
/// - 流式失败且未收到任何词、非常驻提示、非鉴权失败时，回落一次
///   整段 ask（同参数去 stream）；已收到词只报中断、不重问；
/// - 图片先 POST `/api/upload`（multipart 字段 file）拿 url 再提问，
///   回落复用同一 url；
/// - done.answer 是最终正文（覆盖流式拼接），kbRefs 是核验通过的
///   引用、kbCandidates 是未核验候选，分别映射 citations/candidates。
///
/// 未接能力（请求模型无对应字段，不静默冒充）：
/// - historyMsgs 多轮历史、directAnswerTo 语义、status 状态文案、
///   notice/searchError/thinkSeconds 等 done 附带信息无 UI 通道，
///   notice 只保留在 [lastNotice] 供集成线取用；
/// - 会话/收藏/模型列表等其余接口仍走 unavailable，属其他线。
class HttpAssistantRepository extends UnavailableAssistantRepository {
  HttpAssistantRepository({
    required this.transport,
    required this.profileId,
    this.baseUrl = const String.fromEnvironment('API_BASE_URL'),
    this.headers,
    this.useKb = true,
    this.aiKeyFor,
    this.modelNameFor,
    this.searchKey,
    this.timeout = const Duration(seconds: 120),
  });

  final AssistantHttpTransport transport;

  /// 当前账号 ID（后端必填）。为空直接失败，不发请求、不猜账号。
  final String? Function() profileId;

  /// API 根地址；为空走同源相对路径 `/api/...`（与原站 BASE='' 一致，
  /// Web 同源可用，原生平台须由集成线传绝对地址）。
  final String baseUrl;

  /// 鉴权头提供方（x-profile-id/x-profile-token/x-site-token 等由
  /// 账号线决定，本仓储不猜头名）。每次请求时取最新值。
  final Map<String, String> Function()? headers;

  /// 查课本开关，原站默认开（localStorage `linverse.useKb` !== '0'）。
  final bool useKb;

  /// 自填模型 Key / 模型名 / 联网搜索 Key（设置线注入）；
  /// 内置 gpt/builtin 后端忽略客户端 Key，不传也不影响。
  final String? Function(String modelId)? aiKeyFor;
  final String? Function(String modelId)? modelNameFor;
  final String? Function()? searchKey;

  /// 单次请求总超时（上传、流式、回落各自计时），原站 120 秒。
  final Duration timeout;

  /// 最近一次失败的原站文案（诊断用，见 [_AskFailure.message]）。
  String? lastErrorMessage;

  /// 最近一次 done 的 notice（如 GPT 兜底智谱提示），原站以 toast 显示。
  String? lastNotice;

  static var _messageSeq = 0;

  Uri _uri(String path) {
    final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base$path');
  }

  Map<String, String> _headers(Map<String, String> own) => {
    ...?headers?.call(),
    ...own,
  };

  @override
  Stream<AssistantEvent> ask(AssistantRequest request) {
    late StreamController<AssistantEvent> controller;
    var cancelled = false;
    var terminal = false;
    AssistantHttpCall? currentCall;
    StreamSubscription<List<int>>? bodySub;
    Timer? timer;
    void Function()? cancelPending;

    void cleanup() {
      timer?.cancel();
      timer = null;
      bodySub?.cancel().ignore();
      bodySub = null;
    }

    void abortCurrent() {
      cleanup();
      currentCall?.abort();
      currentCall = null;
    }

    void finish(AssistantEvent event) {
      if (cancelled || terminal) {
        return;
      }
      terminal = true;
      abortCurrent();
      controller.add(event);
      controller.close().ignore();
    }

    void fail(_AskFailure failure) {
      lastErrorMessage = failure.message;
      finish(
        AssistantError(
          failure.interrupted
              ? AssistantFailure.interrupted
              : AssistantFailure.failed,
        ),
      );
    }

    // 单次 HTTP 往返：等响应头与读完整响应体共用一个超时；
    // onChunk 逐块回调（SSE），返回全部字节（整段 JSON/上传用）。
    Future<(int, List<int>)> roundTrip(
      AssistantHttpRequest httpRequest, {
      void Function(List<int> chunk)? onChunk,
    }) {
      final completer = Completer<(int, List<int>)>();
      final bytes = <int>[];
      var statusCode = 0;
      var settled = false;

      void settleError(Object error) {
        if (!settled) {
          settled = true;
          completer.completeError(error);
        }
      }

      timer?.cancel();
      timer = Timer(timeout, () {
        abortCurrent();
        settleError(const _AskFailure('请求超时了，网络有点慢，重试一次试试'));
      });

      cancelPending = () => settleError(const _AskFailure('cancelled'));
      final AssistantHttpCall call;
      try {
        call = transport(httpRequest);
      } catch (_) {
        settleError(const _AskFailure('连不上后端服务，确认后端已启动'));
        return completer.future;
      }
      currentCall = call;
      call.response.then(
        (response) {
          if (cancelled) {
            call.abort();
            settleError(const _AskFailure('cancelled'));
            return;
          }
          statusCode = response.statusCode;
          bodySub = response.body.listen(
            (chunk) {
              if (settled) {
                return;
              }
              bytes.addAll(chunk);
              try {
                onChunk?.call(chunk);
              } on _AskFailure catch (failure) {
                // SSE error 事件：终止读流并上抛，不等流自然结束。
                call.abort();
                bodySub?.cancel().ignore();
                settleError(failure);
              }
            },
            onError: (Object error) {
              // onChunk 抛出的 _AskFailure（SSE error 事件）原样上抛；
              // 其余读流错误按网络失败处理，与原站 fetch 失败同文案。
              settleError(
                error is _AskFailure
                    ? error
                    : const _AskFailure('连不上后端服务，确认后端已启动'),
              );
            },
            onDone: () {
              if (!settled) {
                settled = true;
                completer.complete((statusCode, bytes));
              }
            },
            cancelOnError: true,
          );
        },
        onError: (Object error) {
          settleError(
            error is _AskFailure ? error : const _AskFailure('连不上后端服务，确认后端已启动'),
          );
        },
      );
      return completer.future.whenComplete(() {
        timer?.cancel();
        timer = null;
        bodySub = null;
        cancelPending = null;
        if (identical(currentCall, call)) {
          currentCall = null;
        }
      });
    }

    Future<String> uploadImage(AssistantRequest request) async {
      final attachment = request.attachment!;
      final boundary =
          'linverse-${DateTime.now().microsecondsSinceEpoch}-${_messageSeq++}';
      final filename = attachment.name.replaceAll(RegExp(r'["\r\n]'), '_');
      final head = utf8.encode(
        '--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; '
        'filename="$filename"\r\n'
        'Content-Type: ${attachment.mimeType}\r\n\r\n',
      );
      final tail = utf8.encode('\r\n--$boundary--\r\n');
      final (status, bytes) = await roundTrip(
        AssistantHttpRequest(
          uri: _uri('/api/upload'),
          headers: _headers({
            'Content-Type': 'multipart/form-data; boundary=$boundary',
          }),
          body: [...head, ...attachment.bytes, ...tail],
        ),
      );
      final json = _tryJson(bytes);
      if (status == 401) {
        final code = json?['error'];
        throw _AskFailure(
          code == 'need_site_password'
              ? '请输入访问密码'
              : (json?['message'] as String?) ?? '账号验证失败，请用账号 ID 加密码重新登录',
          auth: true,
        );
      }
      final url = json?['url'];
      if (status < 200 || status >= 300 || url is! String || url.isEmpty) {
        throw const _AskFailure('图片上传失败');
      }
      return url;
    }

    Map<String, Object?> payload(
      AssistantRequest request,
      String profile,
      String question,
      String? imageUrl, {
      required bool stream,
    }) {
      // 内置智谱行在后端叫 builtin；custom 是用户自填智谱线路。
      final model = request.model.id == 'zhipu' ? 'builtin' : request.model.id;
      final aiKey = aiKeyFor?.call(request.model.id)?.trim();
      final modelName = modelNameFor?.call(request.model.id)?.trim();
      final search = request.webSearch ? searchKey?.call()?.trim() : null;
      return {
        'profileId': profile,
        if (request.conversationId != null &&
            request.conversationId!.isNotEmpty)
          'conversationId': request.conversationId,
        'question': question,
        if (imageUrl != null) 'imageUrl': imageUrl,
        'model': model,
        'deepThink': request.deepThinking,
        if (aiKey != null && aiKey.isNotEmpty) 'aiKey': aiKey,
        if (modelName != null && modelName.isNotEmpty) 'modelName': modelName,
        'webSearch': request.webSearch,
        if (search != null && search.isNotEmpty) 'searchKey': search,
        'useKb': useKb,
        if (stream) 'stream': true,
      };
    }

    AssistantDone doneEvent(
      AssistantRequest request,
      Map<String, Object?> json,
    ) {
      final answer = json['answer'];
      final conversationId = json['conversationId'];
      if (answer is! String || answer.trim().isEmpty) {
        throw const _AskFailure('刚才没收到回答，点重试', interrupted: true);
      }
      if (conversationId is! String ||
          conversationId.isEmpty ||
          (request.conversationId != null &&
              request.conversationId!.isNotEmpty &&
              request.conversationId != conversationId)) {
        throw const _AskFailure('流式回答中断了，没收到完整结果', interrupted: true);
      }
      final notice = json['notice'];
      lastNotice = notice is String && notice.isNotEmpty ? notice : null;
      return AssistantDone(
        conversationId: conversationId,
        // 后端 done 不带 messageId（原站消息也无 id）。本地临时 ID
        // 只供本机展示/去重，禁止拿去调收藏等服务端接口。
        messageId:
            'local:$conversationId:'
            '${DateTime.now().microsecondsSinceEpoch}:${_messageSeq++}',
        text: answer,
        citations: _citations(json['kbRefs']),
        candidates: _candidates(json['kbCandidates']),
      );
    }

    _AskFailure httpFailure(int status, List<int> bytes) {
      final json = _tryJson(bytes);
      final code = json?['error'];
      if (status == 401 && code == 'need_site_password') {
        return const _AskFailure('请输入访问密码', auth: true);
      }
      final message = json?['message'];
      final text = message is String && message.isNotEmpty
          ? message
          : code is String && code.isNotEmpty
          ? code
          : '请求失败';
      return _AskFailure(
        text,
        persistent: _persistentMessages.contains(text),
        auth: status == 401,
      );
    }

    Future<void> run() async {
      final profile = profileId()?.trim() ?? '';
      if (profile.isEmpty) {
        fail(const _AskFailure('profileId 必填', auth: true));
        return;
      }
      var question = request.question.trim();
      if (question.isEmpty && request.attachment != null) {
        // 原站：只发图不打字时用这句提问。
        question = '请讲讲这张图里的题目';
      }
      if (question.isEmpty) {
        fail(const _AskFailure('question 不能为空'));
        return;
      }

      String? imageUrl;
      try {
        if (request.attachment != null) {
          imageUrl = await uploadImage(request);
        }
      } on _AskFailure catch (failure) {
        if (!cancelled) {
          fail(failure);
        }
        return;
      }
      if (cancelled) {
        return;
      }

      // 流式状态：full 是已收全文；partial 全文替换与已发增量对不上
      // （覆盖/回退/reset）时停止发 Token，等 done.text 全文纠正，
      // 避免把两段不同正文拼在一起。received 一旦为真不清除，
      // reset 后失败也不回落（原站 full 清空但已扣费风险仍在）。
      var full = '';
      var received = false;
      var diverged = false;
      Map<String, Object?>? doneJson;

      void emitToken(String text) {
        if (text.isEmpty || cancelled || terminal) {
          return;
        }
        controller.add(AssistantToken(text));
      }

      final parser = _SseParser((event, data) {
        final json = _tryJsonText(data);
        if (json == null) {
          return;
        }
        switch (event) {
          case 'token':
            final text = json['text'];
            if (text is String && text.isNotEmpty) {
              received = true;
              full += text;
              if (!diverged) {
                emitToken(text);
              }
            }
          case 'partial':
            final text = json['text'];
            if (text is String && text.isNotEmpty) {
              received = true;
              if (!diverged && text.startsWith(full)) {
                emitToken(text.substring(full.length));
              } else if (text != full) {
                diverged = true;
              }
              full = text;
            }
          case 'reset':
            diverged = true;
            full = '';
          case 'done':
            doneJson = json;
          case 'error':
            final message = json['message'];
            final text = message is String && message.isNotEmpty
                ? message
                : '流式回答失败';
            throw _AskFailure(
              text,
              persistent: _persistentMessages.contains(text),
            );
          default:
            // status 等无对应事件：忽略，不编造状态文案。
            break;
        }
      });

      _AskFailure? streamFailure;
      try {
        final (status, bytes) = await roundTrip(
          AssistantHttpRequest(
            uri: _uri('/api/ask'),
            headers: _headers({
              'Content-Type': 'application/json',
              'Accept': 'text/event-stream',
            }),
            body: utf8.encode(
              jsonEncode(
                payload(request, profile, question, imageUrl, stream: true),
              ),
            ),
          ),
          onChunk: parser.add,
        );
        parser.close();
        if (status < 200 || status >= 300) {
          throw httpFailure(status, bytes);
        }
        if (doneJson == null) {
          throw const _AskFailure('流式回答中断了，没收到完整结果');
        }
      } on _AskFailure catch (failure) {
        streamFailure = failure;
      }
      if (cancelled || terminal) {
        return;
      }

      if (streamFailure == null) {
        try {
          finish(doneEvent(request, doneJson!));
        } on _AskFailure catch (failure) {
          fail(failure);
        }
        return;
      }

      // 原站回落条件：未收到词 + 非常驻提示 + 非鉴权失败，最多一次。
      // 已收到词：保留已显示部分，报中断不重问，避免重复扣费。
      if (received) {
        fail(
          _AskFailure(
            streamFailure.persistent
                ? streamFailure.message
                : '回答中断了，只收到一部分，再问一次试试',
            interrupted: !streamFailure.persistent,
          ),
        );
        return;
      }
      if (streamFailure.persistent || streamFailure.auth) {
        fail(streamFailure);
        return;
      }

      try {
        final (status, bytes) = await roundTrip(
          AssistantHttpRequest(
            uri: _uri('/api/ask'),
            headers: _headers({'Content-Type': 'application/json'}),
            body: utf8.encode(
              jsonEncode(
                payload(request, profile, question, imageUrl, stream: false),
              ),
            ),
          ),
        );
        if (cancelled || terminal) {
          return;
        }
        if (status < 200 || status >= 300) {
          throw httpFailure(status, bytes);
        }
        final json = _tryJson(bytes);
        if (json == null) {
          throw const _AskFailure('请求失败');
        }
        finish(doneEvent(request, json));
      } on _AskFailure catch (failure) {
        if (!cancelled) {
          fail(failure);
        }
      }
    }

    controller = StreamController<AssistantEvent>(
      onListen: () {
        () async {
          try {
            await run();
          } catch (_) {
            if (!cancelled && !terminal) {
              fail(const _AskFailure('连不上后端服务，确认后端已启动'));
            }
          }
        }().ignore();
      },
      onCancel: () {
        cancelled = true;
        cancelPending?.call();
        abortCurrent();
      },
    );
    return controller.stream;
  }

  static Map<String, Object?>? _tryJson(List<int> bytes) =>
      _tryJsonText(utf8.decode(bytes, allowMalformed: true));

  static Map<String, Object?>? _tryJsonText(String text) {
    try {
      final decoded = jsonDecode(text);
      return decoded is Map
          ? decoded.map((key, value) => MapEntry('$key', value))
          : null;
    } on FormatException {
      return null;
    }
  }

  static List<VerifiedCitation> _citations(Object? refs) {
    if (refs is! List) {
      return const [];
    }
    final out = <VerifiedCitation>[];
    final seen = <String>{};
    for (final ref in refs) {
      if (ref is! Map) {
        continue;
      }
      final book = ref['book'];
      if (book is! String || book.trim().isEmpty) {
        continue;
      }
      final page = _page(ref['page_start']);
      // 展示去重口径与原站 dedupeKbRefs 一致：书/章/节/起止页。
      final key =
          '$book|${ref['chapter']}|${ref['section']}|'
          '$page|${_page(ref['page_end'], fallback: page)}';
      if (seen.add(key)) {
        out.add(
          VerifiedCitation(book: book, page: page, excerpt: _refText(ref)),
        );
      }
    }
    return out;
  }

  static List<UnverifiedCandidate> _candidates(Object? refs) {
    if (refs is! List) {
      return const [];
    }
    final out = <UnverifiedCandidate>[];
    final seen = <String>{};
    for (final ref in refs) {
      if (ref is! Map) {
        continue;
      }
      final book = ref['book'];
      if (book is! String || book.trim().isEmpty) {
        continue;
      }
      final page = _page(ref['page_start']);
      final key =
          '$book|${ref['chapter']}|${ref['section']}|'
          '$page|${_page(ref['page_end'], fallback: page)}';
      if (seen.add(key)) {
        out.add((title: book, excerpt: _refText(ref)));
      }
    }
    return out;
  }

  static int _page(Object? value, {int fallback = 0}) =>
      value is num ? value.toInt() : int.tryParse('$value') ?? fallback;

  static String _refText(Map<dynamic, dynamic> ref) {
    final parts = [
      for (final key in ['chapter', 'section'])
        if (ref[key] is String && (ref[key] as String).trim().isNotEmpty)
          (ref[key] as String).trim(),
    ];
    final start = _page(ref['page_start']);
    final end = _page(ref['page_end'], fallback: start);
    if (start > 0) {
      parts.add(end > start ? '第 $start–$end 页' : '第 $start 页');
    }
    return parts.join(' · ');
  }
}

/// SSE 分块解析：字节流可任意切分（含多字节 UTF-8 跨块），
/// 事件以空行分隔，支持 CRLF 与多行 data（按 SSE 规范以 \n 连接）。
class _SseParser {
  _SseParser(this.onEvent);

  final void Function(String event, String data) onEvent;
  final _decoder = const Utf8Decoder(allowMalformed: true);
  var _buffer = '';
  var _event = 'message';
  final _data = <String>[];

  void add(List<int> chunk) {
    _buffer += _decoder.convert(chunk);
    var index = _buffer.indexOf('\n');
    while (index >= 0) {
      var line = _buffer.substring(0, index);
      _buffer = _buffer.substring(index + 1);
      if (line.endsWith('\r')) {
        line = line.substring(0, line.length - 1);
      }
      _line(line);
      index = _buffer.indexOf('\n');
    }
  }

  void close() {
    _buffer += _decoder.convert(const []);
    if (_buffer.isNotEmpty) {
      _line(
        _buffer.endsWith('\r')
            ? _buffer.substring(0, _buffer.length - 1)
            : _buffer,
      );
      _buffer = '';
    }
    _dispatch();
  }

  void _line(String line) {
    if (line.isEmpty) {
      _dispatch();
    } else if (line.startsWith('event:')) {
      _event = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      var value = line.substring(5);
      if (value.startsWith(' ')) {
        value = value.substring(1);
      }
      _data.add(value);
    }
    // 注释行（: 开头）与其他字段忽略，与原站一致。
  }

  void _dispatch() {
    if (_data.isNotEmpty) {
      onEvent(_event, _data.join('\n'));
    }
    _event = 'message';
    _data.clear();
  }
}
