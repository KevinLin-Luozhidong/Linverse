import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import '../api/api_client.dart';
import '../api/http_api_client.dart';
import '../auth/repository.dart' show ProfileSessionStore;
import '../kb/catalog.dart';
import '../kb/file_save.dart';
import '../kb/repository.dart' show HttpPdfSource, KbBook;
import '../pdf/pdf_source.dart';
import 'local_store.dart';
import 'models.dart';
import 'physics_parser.dart';
import 'source_refs.dart';
import '../profile/settings_local.dart';

abstract interface class AssistantRepository {
  Future<List<ModelOption>> myModels();

  /// 原站 refreshBuiltin（Assistant.tsx:578-605）：查
  /// /search/availability + 设置 aiEndpoint + 已填 Key 表。
  Future<ModelAvailability> availability();
  Future<List<ConversationSummary>> conversations();
  Future<List<AssistantFavorite>> favorites();
  Future<ConversationSummary> createConversation();
  Future<List<AssistantMessage>> messages(String conversationId);
  Future<void> setStarred(String conversationId, bool starred);
  Future<void> deleteConversations(Set<String> ids);
  Future<void> deleteFavorites(Set<String> ids);
  Future<void> favorite(String conversationId, String messageId);

  /// subject=科目 select 当前值（手选或引用推断默认）；传了就按它存，
  /// 传「请选择科目」/非法科目如实失败（原站 toast 请先选择科目）。
  /// 不传时按引用书名推断（旧调用兼容），推不出同样失败。
  Future<void> saveMistake(
    String conversationId,
    String messageId, {
    String? subject,
  });
  Stream<AssistantEvent> ask(AssistantRequest request);
}

class UnavailableAssistantRepository implements AssistantRepository {
  const UnavailableAssistantRepository();

  Future<Never> _fail() async => throw AssistantFailure.unavailable;

  @override
  Future<List<ModelOption>> myModels() => _fail();
  @override
  Future<ModelAvailability> availability() async => (
    builtinAvailable: true,
    builtinLabel: '智谱',
    gptAvailable: true,
    searchAvailable: true,
    keyedModels: const <String>{},
  );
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
  Future<void> saveMistake(
    String conversationId,
    String messageId, {
    String? subject,
  }) => _fail();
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
const persistentAssistantErrors = {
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
/// 会话/收藏/模型列表（2026-12-29 接线，逐项对齐原站）：
/// - 会话走后端 `/conversations` 系列（api.ts listConversations/
///   createConversation/getConversation/toggleConversationFavorite/
///   batchDeleteConversations），星标置顶排序由后端保证；
/// - 收藏是原站纯前端 localStorage（favs.ts，键
///   `linverse.favs.<profileId>`，存问题+答案+时间），Web 版读写
///   同一键与原站共享；收藏动作按问题+答案前 64 字指纹去重；
/// - 我的模型是原站固定四行（Assistant.tsx MODELS：DeepSeek/
///   Gemini/OpenAI/自定义），自定义名按设置 aiEndpoint 推断
///   （api.ts deriveCustomName），本地存过名字优先。
/// - 存错题走 POST /mistakes（原站 createMistake），科目 select
///   当前值（手选优先、引用推断作默认）经 saveMistake(subject:)
///   真正传入；未选（请选择科目）如实失败不静默归科；
/// - 引用 pdf 按原站 KB_PDF 书名表（kb/catalog 33 本）构造：
///   在表内且有 JSON client 时给真实 HttpPdfSource（GET
///   /api/kb/pdf?book=，Range 查阅）+偏移+lastBookPage，表外
///   才暂无 PDF；信息来源按原站 splitWebSources 从正文末尾拆。
///
/// - 自填 Key/模型名由生产装配从 SettingsLocal 注入。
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
    this.onSiteLocked,
    this.onSessionExpired,
    this.timeout = const Duration(seconds: 360),
    this.idleTimeout = const Duration(seconds: 45),
    this.client,
    this.sessionStore,
    LocalStore? localStore,
  }) : localStore = localStore ?? createLocalStore();

  /// 会话/设置/错题等 JSON 接口共用客户端（与八仓储同一
  /// store/client）；为空时这些接口如实 unavailable（测试构造）。
  final HttpApiClient? client;
  final ProfileSessionStore? sessionStore;
  final LocalStore localStore;

  /// 已见消息缓存：收藏/存错题接口只给 conversationId+messageId，
  /// 正文从 ask 完成与历史加载时留底（原站卡片手里就有正文）。
  final _seen = <String, AssistantMessage>{};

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

  /// ask/upload 回 need_site_password 时通知宿主弹访问密码门
  /// （原站 api.ts linverse:site-locked）。
  final void Function()? onSiteLocked;
  final Future<void> Function(String?)? onSessionExpired;

  /// 单次请求总上限（上传、流式、回落各自计时）。旧值 120 秒与
  /// 后端预算（关卡/KB＋主模型 115 秒＋兜底 115 秒）对不上：
  /// 后端还在兜底生成，前端先 abort 报中断。流式真死活由
  /// [idleTimeout] 判，总上限只防无限挂。
  final Duration timeout;

  /// 流式空闲超时：多久没收到任何字节（含后端 15 秒心跳）判断流。
  /// 每收到一块就重置，长回答/慢推理不再被总时长误杀。
  final Duration idleTimeout;

  /// 最近一次失败的原站文案（诊断用，见 [_AskFailure.message]）。
  String? lastErrorMessage;

  /// 最近一次 done 的 notice（如 GPT 兜底智谱提示），原站以 toast 显示。
  String? lastNotice;

  static var _messageSeq = 0;

  Future<String> _pid() async {
    final id =
        (await sessionStore?.read())?.profileId ?? profileId()?.trim() ?? '';
    if (id.isEmpty) throw AssistantFailure.unavailable;
    return id;
  }

  HttpApiClient get _api => client ?? (throw AssistantFailure.unavailable);

  /// JSON 接口统一失败口径：ApiError 文案留 lastErrorMessage 诊断，
  /// UI 只见 AssistantFailure 枚举句（与 ask 一致）。
  Future<T> _guard<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on AssistantFailure {
      rethrow;
    } on ApiError catch (error) {
      lastErrorMessage = error.displayMessage;
      throw AssistantFailure.failed;
    } catch (_) {
      throw AssistantFailure.failed;
    }
  }

  static ConversationSummary _summary(Object? row) {
    final map = row as Map;
    final title = map['title'];
    return ConversationSummary(
      '${map['id']}',
      title is String && title.trim().isNotEmpty ? title : '新会话',
      starred: map['favorite'] == true || map['favorite'] == 1,
    );
  }

  @override
  Future<List<ConversationSummary>> conversations() => _guard(() async {
    final data = await _api.get(
      '/conversations?profileId=${Uri.encodeQueryComponent(await _pid())}',
    );
    if (data is! List) throw AssistantFailure.failed;
    return [
      for (final row in data)
        if (row is Map && row['id'] != null) _summary(row),
    ];
  });

  @override
  Future<ConversationSummary> createConversation() => _guard(() async {
    final data = await _api.post(
      '/conversations',
      body: {'profileId': await _pid()},
    );
    if (data is! Map || data['id'] == null) throw AssistantFailure.failed;
    return _summary(data);
  });

  @override
  Future<List<AssistantMessage>> messages(String conversationId) =>
      _guard(() async {
        final pid = Uri.encodeQueryComponent(await _pid());
        final data = await _api.get(
          '/conversations/${Uri.encodeComponent(conversationId)}'
          '?profileId=$pid',
        );
        if (data is! Map || data['messages'] is! List) {
          throw AssistantFailure.failed;
        }
        // 后端消息是 user/assistant 交替行（ChatMsg），Flutter 一轮
        // 一卡：user 行的问题配下一条 assistant 行的回答与引用。
        final out = <AssistantMessage>[];
        AssistantMessage? pending;
        for (final row in data['messages'] as List) {
          if (row is! Map) continue;
          final content = row['content'];
          if (row['role'] == 'user') {
            if (pending != null) out.add(pending);
            final url = row['imageUrl'];
            pending = AssistantMessage(
              id: '${row['id'] ?? 'user:$conversationId:${out.length}'}',
              question: content is String ? content : '',
              imageUrl: url is String && url.isNotEmpty
                  ? (url.startsWith('/uploads/') ? _uri(url).toString() : url)
                  : null,
              userOnly: true,
              answer: '',
              modelName: '',
            );
          } else if (row['role'] == 'assistant') {
            final meta = row['metadata'];
            // 原站 openConv 还原口径：kbRefs 优先 metadata 数组、
            // 否则顶层；kbCandidates/citationStatus 只认 metadata。
            final refs = (meta is Map && meta['kbRefs'] is List)
                ? meta['kbRefs']
                : row['kbRefs'];
            final candidates = meta is Map ? meta['kbCandidates'] : null;
            final status = meta is Map ? meta['citationStatus'] : null;
            final answer = content is String ? content : '';
            final message = AssistantMessage(
              id: '${row['id'] ?? out.length}',
              question: pending?.question ?? '',
              imageUrl: pending?.imageUrl,
              inlineRefs: inlineSourceLabels(refs),
              answer: answer,
              modelName: '',
              citations: _citations(refs),
              candidates: _citations(candidates),
              sources: splitWebSources(answer)?.sources ?? const [],
              citationStatus: status is String ? status : null,
            );
            pending = null;
            _seen['$conversationId/${message.id}'] = message;
            out.add(message);
          }
        }
        if (pending != null) out.add(pending);
        return out;
      });

  @override
  Future<void> setStarred(String conversationId, bool starred) =>
      _guard(() async {
        await _api.patch(
          '/conversations/${Uri.encodeComponent(conversationId)}/favorite',
          body: {'profileId': await _pid(), 'favorite': starred},
        );
      });

  @override
  Future<void> deleteConversations(Set<String> ids) => _guard(() async {
    if (ids.isEmpty) return;
    final pid = await _pid();
    final list = ids.toList();
    // 后端批量删除上限 200，超了分批（原站 ids 上限 200 约束）。
    for (var start = 0; start < list.length; start += 200) {
      await _api.post(
        '/conversations/batch-delete',
        body: {
          'profileId': pid,
          'ids': list.sublist(start, math.min(start + 200, list.length)),
        },
      );
    }
  });

  // ---- 收藏（原站 favs.ts：localStorage 按账号隔离） ----

  String _favKey(String pid) => 'linverse.favs.$pid';

  Future<List<Map<String, Object?>>> _readFavs(String pid) async {
    try {
      final raw = await localStore.read(_favKey(pid));
      final decoded = raw == null ? null : jsonDecode(raw);
      if (decoded is! List) return [];
      return [
        for (final row in decoded)
          if (row is Map) row.map((key, value) => MapEntry('$key', value)),
      ];
    } on FormatException {
      return [];
    }
  }

  Future<void> _writeFavs(String pid, List<Map<String, Object?>> list) =>
      localStore.write(_favKey(pid), jsonEncode(list));

  static String _fingerprint(String q, String a) =>
      '$q@@${a.length > 64 ? a.substring(0, 64) : a}';

  @override
  Future<List<AssistantFavorite>> favorites() async {
    final pid = await _pid();
    final list = await _readFavs(pid);
    return list.map((fav) {
      final message = AssistantMessage(
        id: 'fav:$pid:${fav['id']}',
        question: fav['q'] as String? ?? '',
        answer: fav['a'] as String? ?? '',
        modelName: '',
      );
      _seen[message.id] = message;
      return AssistantFavorite(
        '${fav['id']}',
        (fav['q'] as String?)?.trim().isNotEmpty == true
            ? fav['q'] as String
            : '收藏的回答',
        conversationId: fav['conversationId']?.toString() ?? '',
        message: message,
      );
    }).toList();
  }

  Future<AssistantMessage> _lookup(
    String conversationId,
    String messageId,
  ) async {
    if (messageId.startsWith('fav:')) {
      final pid = await _pid();
      if (!messageId.startsWith('fav:$pid:')) throw AssistantFailure.failed;
      return _seen[messageId] ?? (throw AssistantFailure.failed);
    }
    final cached = _seen['$conversationId/$messageId'];
    if (cached != null) return cached;
    await messages(conversationId);
    return _seen['$conversationId/$messageId'] ??
        (throw AssistantFailure.failed);
  }

  @override
  Future<void> favorite(String conversationId, String messageId) async {
    final pid = await _pid();
    final message = await _lookup(conversationId, messageId);
    final list = await _readFavs(pid);
    final fp = _fingerprint(message.question, message.answer);
    if (list.any(
      (fav) =>
          _fingerprint(fav['q'] as String? ?? '', fav['a'] as String? ?? '') ==
          fp,
    )) {
      return; // 已收藏：幂等，不重复加（原站指纹判重）
    }
    list.insert(0, {
      'id':
          '${DateTime.now().millisecondsSinceEpoch}-'
          '${math.Random().nextInt(0x7fffffff).toRadixString(36)}',
      'q': message.question,
      if (conversationId.isNotEmpty) 'conversationId': conversationId,
      'a': message.answer,
      'at': DateTime.now().toUtc().toIso8601String(),
    });
    await _writeFavs(pid, list);
  }

  @override
  Future<void> deleteFavorites(Set<String> ids) async {
    final pid = await _pid();
    final list = await _readFavs(pid)
      ..removeWhere((fav) => ids.contains('${fav['id']}'));
    await _writeFavs(pid, list);
  }

  @override
  Future<void> saveMistake(
    String conversationId,
    String messageId, {
    String? subject,
  }) => _guard(() async {
    final pid = await _pid();
    final message = await _lookup(conversationId, messageId);
    const subjects = ['语文', '数学', '英语', '物理', '化学', '生物', '历史', '地理', '政治'];
    // 手选/默认科目真正传入就按它存；未选或非法不静默归科
    // （原站 saveToMistakes：请选择科目 → toast 请先选择科目）。
    // 不传 subject 的旧调用按引用书名推断（别称思想政治/
    // 道德与法治→政治），只认出一种才存，推不出同样失败。
    var chosen = subject?.trim();
    if (chosen == null) {
      const aliases = <(String, String)>[
        ('语文', '语文'),
        ('数学', '数学'),
        ('英语', '英语'),
        ('物理', '物理'),
        ('化学', '化学'),
        ('生物', '生物'),
        ('历史', '历史'),
        ('地理', '地理'),
        ('思想政治', '政治'),
        ('道德与法治', '政治'),
        ('政治', '政治'),
      ];
      final found = <String>{};
      for (final citation in message.citations) {
        for (final (alias, name) in aliases) {
          if (citation.book.contains(alias)) {
            found.add(name);
            break;
          }
        }
      }
      chosen = found.length == 1 ? found.single : null;
    }
    if (chosen == null || !subjects.contains(chosen)) {
      lastErrorMessage = '请先选择科目';
      throw AssistantFailure.failed;
    }
    await _api.post(
      '/mistakes',
      body: {
        'profileId': pid,
        'subject': chosen,
        'questionText': message.question.isEmpty ? '（AI 问答）' : message.question,
        'questionImageUrl': '',
        'answerText': message.answer,
        'answerImageUrl': '',
        'reason': '',
        'mastered': false,
      },
    );
  });

  // ---- 我的模型（原站 Assistant.tsx MODELS 固定四行） ----

  static String _deriveCustomName(String endpoint) {
    if (endpoint.contains('bigmodel.cn')) return '智谱';
    if (endpoint.contains('localhost') || endpoint.contains('127.0.0.1')) {
      return '本地';
    }
    if (endpoint.contains('siliconflow')) return '硅基流动';
    if (endpoint.contains('deepseek')) return 'DeepSeek';
    if (endpoint.contains('openai')) return 'OpenAI';
    if (endpoint.contains('googleapis')) return 'Gemini';
    return '自定义';
  }

  /// 原站 linverse.aiModelsByProfile：{profileId: {provider: modelName}}，
  /// Web 版读同一键与原站共享；读不到按空（走建议值）。
  Future<Map<String, String>> _storedModelNames() async {
    try {
      final pid = await _pid();
      final raw = await localStore.read('linverse.aiModelsByProfile');
      final decoded = raw == null ? null : jsonDecode(raw);
      final mine = decoded is Map ? decoded[pid] : null;
      if (mine is! Map) return const {};
      return {
        for (final e in mine.entries)
          if (e.value is String) e.key.toString(): e.value as String,
      };
    } catch (_) {
      return const {};
    }
  }

  @override
  Future<ModelAvailability> availability() async {
    // 原站 refreshBuiltin：/search/availability 只回布尔+供应商名；
    // 失败抛给页面按 3 秒/8 秒重试（Assistant.tsx:578-605）。
    final data = await _api.get('/search/availability');
    if (data is! Map) throw AssistantFailure.failed;
    final builtinAvailable = data['builtinAvailable'] == true;
    final provider = data['builtinProvider'];
    final label = switch (provider) {
      'custom' => '智谱',
      'deepseek' => 'DeepSeek',
      'gemini' => 'Gemini',
      'openai' => 'OpenAI',
      _ => '',
    };
    // isZhipu 看设置 aiEndpoint 含 bigmodel.cn（Assistant.tsx:696-705），
    // 读不到按 false；联网搜索=(智谱栏且填了 Key)||内置搜索。
    var isZhipu = false;
    try {
      final settings = await _api.get(
        '/settings?profileId=${Uri.encodeQueryComponent(await _pid())}',
      );
      final endpoint = settings is Map ? settings['aiEndpoint'] : null;
      isZhipu = endpoint is String && endpoint.contains('bigmodel.cn');
    } catch (_) {}
    final keyed = <String>{
      for (final id in const ['deepseek', 'gemini', 'openai', 'custom'])
        if ((aiKeyFor?.call(id)?.trim() ?? '').isNotEmpty) id,
    };
    return (
      builtinAvailable: builtinAvailable,
      builtinLabel: label,
      gptAvailable: data['gptAvailable'] == true,
      searchAvailable:
          (isZhipu && keyed.contains('custom')) ||
          (builtinAvailable && data['searchSupported'] == true),
      keyedModels: keyed,
    );
  }

  @override
  Future<List<ModelOption>> myModels() async {
    // 没接 JSON 客户端（测试构造）如实 unavailable，不编列表。
    _api;
    var customName = (await localStore.read('linverse.customName'))?.trim();
    if (customName == null || customName.isEmpty) {
      var endpoint = '';
      try {
        final settings = await _api.get(
          '/settings?profileId=${Uri.encodeQueryComponent(await _pid())}',
        );
        if (settings is Map && settings['aiEndpoint'] is String) {
          endpoint = settings['aiEndpoint'] as String;
        }
      } catch (_) {
        // 设置读不到按原站默认（智谱）显示，不挡模型菜单。
      }
      customName = _deriveCustomName(endpoint);
    }
    // 主名=有效模型名（api.ts getAiModel：存的模型名， 没存用建议值），
    // 右侧小字=供应商 label，照原站 renderModelRow。
    final stored = await _storedModelNames();
    String effective(String id, String prefill) {
      final v = stored[id]?.trim() ?? '';
      if (v.isEmpty) return prefill;
      // 别家模型名串到本供应商名下是脏数据，照原站自愈回建议值。
      final family = switch (v.toLowerCase()) {
        final s when s.startsWith('glm-') => 'custom',
        final s when s.startsWith('deepseek-') => 'deepseek',
        final s when s.startsWith('gemini-') => 'gemini',
        final s when RegExp(r'^(gpt-|chatgpt-|o1|o3|o4)(-|$)').hasMatch(s) =>
          'openai',
        _ => null,
      };
      return id != 'custom' && family != null && family != id ? prefill : v;
    }

    return [
      (
        id: 'deepseek',
        name: effective('deepseek', 'deepseek-flash'),
        hint: 'DeepSeek',
      ),
      (
        id: 'gemini',
        name: effective('gemini', 'gemini-2.0-flash'),
        hint: 'Gemini',
      ),
      (id: 'openai', name: effective('openai', 'gpt-4o-mini'), hint: 'OpenAI'),
      (id: 'custom', name: effective('custom', customName), hint: customName),
    ];
  }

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
    final sessionToken = headers?.call()['x-profile-token'];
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
          message: failure.message,
        ),
      );
    }

    // 单次 HTTP 往返：等响应头与读完整响应体共用一个超时；
    // onChunk 逐块回调（SSE），返回全部字节（整段 JSON/上传用）。
    Future<(int, List<int>)> roundTrip(
      AssistantHttpRequest httpRequest, {
      void Function(List<int> chunk)? onChunk,
      bool idleReset = false,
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

      final deadline = DateTime.now().add(timeout);
      void armTimer() {
        timer?.cancel();
        final remaining = deadline.difference(DateTime.now());
        final wait = idleReset && idleTimeout < remaining
            ? idleTimeout
            : remaining;
        timer = Timer(wait.isNegative ? Duration.zero : wait, () {
          abortCurrent();
          settleError(const _AskFailure('请求超时了，网络有点慢，重试一次试试'));
        });
      }

      armTimer();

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
              if (idleReset) armTimer(); // 有字节（含心跳）就续命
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
        if (code == 'need_site_password') onSiteLocked?.call();
        if (code == 'need_profile_auth') {
          await onSessionExpired?.call(sessionToken);
        }
        throw _AskFailure(
          code == 'need_site_password'
              ? '请输入访问密码'
              : (json?['message'] as String?) ?? '账号验证失败，请重新登录',
          auth: true,
        );
      }
      final url = json?['url'];
      if (status < 200 || status >= 300 || url is! String || url.isEmpty) {
        final message = json?['message'];
        throw _AskFailure(
          message is String && message.isNotEmpty ? message : '图片上传失败',
        );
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
      final modelName = SettingsLocal.effectiveName(
        request.model.id, modelNameFor?.call(request.model.id)?.trim() ?? '', request.deepThinking,
      );
      final search = request.webSearch ? searchKey?.call()?.trim() : null;
      return {
        'profileId': profile,
        if (request.conversationId != null &&
            request.conversationId!.isNotEmpty)
          'conversationId': request.conversationId,
        'question': question,
        'historyMsgs': request.historyMsgs,
        if (imageUrl != null) 'imageUrl': imageUrl,
        'model': model,
        'deepThink': request.deepThinking,
        if (aiKey != null && aiKey.isNotEmpty) 'aiKey': aiKey,
        if (modelName.isNotEmpty) 'modelName': modelName,
        'webSearch': request.webSearch,
        if (search != null && search.isNotEmpty) 'searchKey': search,
        'useKb': request.useKb,
        if (stream) 'stream': true,
      };
    }

    AssistantDone doneEvent(
      AssistantRequest request,
      Map<String, Object?> json, {
      bool typewriter = false,
    }) {
      final rawAnswer = json['answer'];
      final answer = answerWithProse(rawAnswer is String ? rawAnswer : '');
      final conversationId = json['conversationId'];
      if (conversationId is! String ||
          conversationId.isEmpty ||
          (request.conversationId != null &&
              request.conversationId!.isNotEmpty &&
              request.conversationId != conversationId)) {
        throw const _AskFailure('流式回答中断了，没收到完整结果', interrupted: true);
      }
      final notice = json['notice'];
      lastNotice = notice is String && notice.isNotEmpty ? notice : null;
      final messageId =
          'local:$conversationId:'
          '${DateTime.now().microsecondsSinceEpoch}:${_messageSeq++}';
      final citations = _citations(json['kbRefs']);
      final candidates = _citations(json['kbCandidates']);
      final status = json['citationStatus'];
      final citationStatus = status is String ? status : null;
      // done 附带标注（api.ts:94 AskResult）：缺失/类型不对按原站
      // `r.thinkSeconds || 0`、`!!r.webSearched` 口径落默认值。
      final think = json['thinkSeconds'];
      final thinkSeconds = think is num ? think : 0;
      final webSearched = json['webSearched'] == true;
      final kbUsed = json['kbUsed'] == true;
      final fallback = json['fallback'] == true;
      // 信息来源不是后端字段：原站从正文末尾拆（splitWebSources）。
      final sources = splitWebSources(answer)?.sources ?? const <WebSource>[];
      // 正文留底：收藏（本地）/存错题只拿 id 来取，不调服务端
      // 消息接口（后端 done 不带 messageId，本地临时 ID 只供本机）。
      _seen['$conversationId/$messageId'] = AssistantMessage(
        id: messageId,
        question: request.question,
        answer: answer,
        modelName: request.model.name,
        citations: citations,
        candidates: candidates,
        sources: sources,
        citationStatus: citationStatus,
        thinkSeconds: thinkSeconds,
        deepThink: request.deepThinking,
        webSearched: webSearched,
        kbUsed: kbUsed,
        fallback: fallback,
      );
      return AssistantDone(
        inlineRefs: inlineSourceLabels(json['kbRefs']),
        notice: lastNotice,
        searchError: json['searchError'] is String
            ? json['searchError'] as String
            : null,
        conversationId: conversationId,
        messageId: messageId,
        text: answer,
        citations: citations,
        candidates: candidates,
        sources: sources,
        citationStatus: citationStatus,
        typewriter: typewriter,
        thinkSeconds: thinkSeconds,
        webSearched: webSearched,
        kbUsed: kbUsed,
        fallback: fallback,
      );
    }

    _AskFailure httpFailure(int status, List<int> bytes) {
      final json = _tryJson(bytes);
      final code = json?['error'];
      if (status == 401 && code == 'need_profile_auth') {
        unawaited(onSessionExpired?.call(sessionToken));
      }
      if (status == 401 && code == 'need_site_password') {
        onSiteLocked?.call();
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
        persistent: persistentAssistantErrors.contains(text),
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

      // 流式状态：full 是已收全文。partial 全文替换与已发增量对不上
      // 或收到 reset（切兜底/重生成）时，发 AssistantReset 清掉界面
      // 半截再续推新文——旧实现停发 Token 干等 done，兜底生成几十秒
      // 界面冻结在旧半截上，看着就是回答中断。received 一旦为真不
      // 清除，reset 后失败也不回落整段（已扣费风险仍在）。
      var full = '';
      var received = false;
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
              emitToken(text);
            }
          case 'partial':
            final text = json['text'];
            if (text is String && text.isNotEmpty) {
              received = true;
              if (text.startsWith(full)) {
                emitToken(text.substring(full.length));
              } else if (text != full) {
                if (!cancelled && !terminal) {
                  controller.add(const AssistantReset());
                }
                emitToken(text);
              }
              full = text;
            }
          case 'reset':
            full = '';
            if (!cancelled && !terminal) {
              controller.add(const AssistantReset());
            }
          case 'done':
            doneJson = json;
          case 'error':
            final message = json['message'];
            final text = message is String && message.isNotEmpty
                ? message
                : '流式回答失败';
            throw _AskFailure(
              text,
              persistent: persistentAssistantErrors.contains(text),
            );
          case 'status':
            // 原站 onStatus（api.ts askStream）：状态文案原样上抛，
            // 显示在回答卡 .ans-think 行（Assistant.tsx:1451）。
            final text = json['text'];
            if (text is String && !cancelled && !terminal) {
              controller.add(AssistantStatus(text));
            }
          default:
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
          idleReset: true,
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
        finish(doneEvent(request, json, typewriter: true));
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

  /// KbRef 解析（流式 done 与历史 metadata 同口径）：结构化字段
  /// chapter/section/page_start/page_end/sourceNo/faq 全保留；
  /// 展示去重照原站 dedupeKbRefs（书/章/节/起止页，空白规范化）。
  /// pdf 照原站 KB_PDF 书名表：表内 33 本给真实数据源，表外 null
  /// （暂无 PDF）；无 JSON client（测试构造）同样 null，不编造。
  List<KbCitation> _citations(Object? refs) {
    if (refs is! List) return const [];
    final out = <KbCitation>[];
    final seen = <String>{};
    for (final ref in refs) {
      if (ref is! Map) continue;
      final book = ref['book'];
      if (book is! String || book.trim().isEmpty) continue;
      String text(Object? v) => v is String ? v : '';
      final chapter = text(ref['chapter']);
      final section = text(ref['section']);
      final page = _page(ref['page_start']);
      final pageEnd = ref['page_end'] == null
          ? null
          : _page(ref['page_end'], fallback: page);
      String norm(String v) => v.replaceAll(RegExp(r'\s+'), ' ').trim();
      final key =
          '${norm(book)}|${norm(chapter)}|${norm(section)}|'
          '$page|${pageEnd ?? page}';
      if (!seen.add(key)) continue;
      final sourceNo = ref['sourceNo'];
      out.add(
        KbCitation(
          book: book,
          page: page,
          chapter: chapter,
          section: section,
          pageEnd: pageEnd,
          sourceNo: sourceNo is num ? sourceNo.toInt() : null,
          faq: ref['faq'] == true,
          pdf: _pdfFor(book),
          lastBookPage: _catalogBook(book)?.pages,
        ),
      );
    }
    return out;
  }

  static KbBook? _catalogBook(String book) {
    for (final meta in kbCatalog) {
      if (meta.title == book) return meta;
    }
    return null;
  }

  PdfBook? _pdfFor(String book) {
    final meta = _catalogBook(book);
    final api = client;
    if (meta == null || api == null) return null;
    return PdfBook(
      offset: meta.offset,
      source: HttpPdfSource(api, book),
      download: () => _downloadPdf(api, book),
    );
  }

  /// 与 kb 仓储同口径：download=1 计限额，超限 limited；
  /// 原生无保存通道先报 unavailable，不白扣限额。
  Future<DownloadResult> _downloadPdf(HttpApiClient api, String book) async {
    if (!canSaveDownload) return DownloadResult.unavailable;
    final bytes;
    try {
      bytes = await api.getBytes(
        '/kb/pdf?book=${Uri.encodeQueryComponent(book)}&download=1',
      );
    } on ApiError catch (e) {
      final message = e.message ?? '';
      if (message.contains('300') ||
          message.contains('上限') ||
          message.contains('够多')) {
        return DownloadResult.limited;
      }
      return DownloadResult.failed;
    } catch (_) {
      return DownloadResult.failed;
    }
    final saved = await saveDownloadedFile('$book.pdf', bytes);
    return saved ? DownloadResult.saved : DownloadResult.unavailable;
  }

  static int _page(Object? value, {int fallback = 0}) =>
      value is num ? value.toInt() : int.tryParse('$value') ?? fallback;
}

/// SSE 分块解析：字节流可任意切分（含多字节 UTF-8 跨块），
/// 事件以空行分隔，支持 CRLF 与多行 data（按 SSE 规范以 \n 连接）。
class _SseParser {
  _SseParser(this.onEvent) {
    // 增量解码：汉字跨网络块切开时不打成乱码（原站 TextDecoder
    // stream:true 同口径）；逐块 convert 会把半个汉字变替换符，
    // status 文案接线后才暴露。
    _sink = const Utf8Decoder(allowMalformed: true)
        .startChunkedConversion(_ChunkSink((text) => _buffer += text));
  }

  final void Function(String event, String data) onEvent;
  late final ByteConversionSink _sink;
  var _buffer = '';
  var _event = 'message';
  final _data = <String>[];

  void add(List<int> chunk) {
    _sink.add(chunk);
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
    _sink.close();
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

class _ChunkSink extends StringConversionSink {
  _ChunkSink(this.onText);

  final void Function(String text) onText;

  @override
  void add(String str) => onText(str);

  @override
  void addSlice(String str, int start, int end, bool isLast) =>
      onText(str.substring(start, end));

  @override
  void close() {}
}
