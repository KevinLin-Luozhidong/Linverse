import '../pdf/pdf_source.dart';
import '../platform/image_attachment.dart';

sealed class LibraryItem {
  const LibraryItem(this.id, this.title);

  final String id;
  final String title;
}

class ConversationSummary extends LibraryItem {
  const ConversationSummary(super.id, super.title, {this.starred = false});

  final bool starred;
}

class AssistantFavorite extends LibraryItem {
  const AssistantFavorite(
    super.id,
    super.title, {
    required this.conversationId,
    required this.message,
  });

  final String conversationId;
  final AssistantMessage message;
}

/// 原站 KbRef（api.ts:193-198）：book/chapter/section/page_start/
/// page_end/sourceNo/faq。已核验引用与未核验候选共用同一结构，
/// 位置文案只用结构化字段拼（Assistant.tsx:366,384），不解析 excerpt；
/// excerpt 仅保留给旧构造兼容，真实仓储不再往里塞位置串。
class KbCitation {
  const KbCitation({
    required this.book,
    this.page = 0,
    this.excerpt = '',
    this.chapter = '',
    this.section = '',
    this.pageEnd,
    this.sourceNo,
    this.faq = false,
    this.pdf,
    this.lastBookPage,
  });

  final String book;

  /// page_start（<=0 为前言）。
  final int page;
  final String excerpt;
  final String chapter;
  final String section;

  /// page_end；缺失按 page_start 算（原站 dedupeKbRefs 口径）。
  final int? pageEnd;
  final int? sourceNo;
  final bool faq;
  final PdfBook? pdf;

  /// 该书最后有印刷页码的书页（原站 KB_PDF.lastBookPage），
  /// 打开 PDF 时传给查看器做尾页双口径显示。
  final int? lastBookPage;

  int get effectivePageEnd => pageEnd ?? page;

  /// 候选旧字段名兼容。
  String get title => book;

  /// 页码文案：原站 `第{start}–{end}页`／`第{start}页`／`前言`。
  String get pageText => page > 0
      ? (effectivePageEnd > page ? '第$page–$effectivePageEnd页' : '第$page页')
      : '前言';

  /// 引用行位置（原站 .ans-ref-loc）：章节 · 节 · 页码/前言。
  /// 结构化字段为空但旧 excerpt 带位置串时才回退解析（旧构造兼容，
  /// 真实数据不走这条）。
  String get loc {
    final parts = [
      if (chapter.trim().isNotEmpty) chapter.trim(),
      if (section.trim().isNotEmpty) section.trim(),
    ];
    if (parts.isEmpty && excerpt.trim().isNotEmpty) {
      final legacy = [
        for (final part in excerpt.split('·'))
          if (part.trim().isNotEmpty) part.trim().replaceAll(' ', ''),
      ];
      if (legacy.any((part) => part.startsWith('第') && part.endsWith('页'))) {
        return legacy.join(' · ');
      }
      parts.addAll(legacy);
    }
    return [...parts, pageText].join(' · ');
  }
}

typedef VerifiedCitation = KbCitation;
typedef UnverifiedCandidate = KbCitation;
typedef WebSource = ({String title, String url});

/// 原站 richText.tsx splitWebSources 逐行移植：回答末尾
/// 「信息来源：链接」段拆成来源列表，正文剥掉该段；拆不干净
/// （尾巴有正文/无链接/>10 条/正文为空）返回 null，原文保留。
({String body, List<WebSource> sources})? splitWebSources(String text) {
  final urlRe = RegExp(r"https?://[^\s。）（()\[\]<>\x22\x27，。；、]+");
  final lines = text.split('\n');
  var marker = -1;
  for (var i = lines.length - 1; i >= 0; i--) {
    if (RegExp(r'^\s*[-*•]?\s*信息来源[:：]').hasMatch(lines[i])) {
      marker = i;
      break;
    }
  }
  if (marker < 0) return null;
  final urls = <String>[];
  final tail = lines.sublist(marker);
  for (var j = 0; j < tail.length; j++) {
    var t = tail[j].trim();
    if (t.isEmpty) continue;
    if (j == 0) {
      t = t.replaceFirst(RegExp(r'^[-*•]?\s*信息来源[:：]\s*'), '');
      if (t.isEmpty) continue;
    }
    final found = urlRe.allMatches(t).map((m) => m.group(0)!).toList();
    if (found.isEmpty) return null;
    final stripped = t.replaceAll(urlRe, '').trim();
    if (RegExp(r'[^\s,;，。、]').hasMatch(stripped)) return null;
    urls.addAll(found);
  }
  if (urls.isEmpty || urls.length > 10) return null;
  final body = lines
      .sublist(0, marker)
      .join('\n')
      .replaceAll(RegExp(r'\s+$'), '');
  if (body.trim().isEmpty) return null;
  return (
    body: body,
    sources: [
      for (final u in {...urls}) (title: u, url: u),
    ],
  );
}

/// name=菜单主名（有效模型名，如 deepseek-flash），hint=右侧小字
/// （供应商名/不用填 Key），照原站 renderModelRow。
typedef ModelOption = ({String id, String name, String? hint});
typedef ModelGroup = ({String label, List<ModelOption> options});

/// 原站 searchAvailability + getAiKey/isZhipu 汇总（Assistant.tsx
/// 569-605）：内置/GPT 行是否出现、内置标签、联网搜索是否可用、
/// 哪些自填模型已填 Key（决定未填 Key 胶囊与内置提示行）。
typedef ModelAvailability = ({
  bool builtinAvailable,
  String builtinLabel,
  bool gptAvailable,
  bool searchAvailable,
  Set<String> keyedModels,
});

const ModelGroup builtInModels = (
  label: '内置模型',
  options: [
    (id: 'gpt', name: 'GPT', hint: '不用填 Key · 默认'),
    (id: 'zhipu', name: '智谱', hint: '不用填 Key'),
  ],
);

class AssistantMessage {
  const AssistantMessage({
    required this.id,
    required this.question,
    required this.answer,
    required this.modelName,
    this.imageUrl,
    this.userOnly = false,
    this.inlineRefs,
    this.citations = const [],
    this.candidates = const [],
    this.sources = const [],
    this.citationStatus,
    this.thinkSeconds = 0,
    this.deepThink = false,
    this.webSearched = false,
    this.kbUsed = false,
    this.fallback = false,
  });

  final String id;
  final String question;
  final String answer;
  final String modelName;
  final String? imageUrl;
  final bool userOnly;
  final Map<int, String>? inlineRefs;
  final List<VerifiedCitation> citations;
  final List<UnverifiedCandidate> candidates;
  final List<WebSource> sources;

  /// 原站 citationStatus：verified/unverified/none；候选块只在
  /// 无已核验引用且 unverified 时展示（Assistant.tsx:377）。
  final String? citationStatus;

  /// 原站 ChatMsg 耗时标注字段（api.ts:91/94 done 事件带回，
  /// Assistant.tsx:1020/1055 落到消息上）：thinkSeconds 为 0 不显示，
  /// deepThink 决定「已深度思考」还是「用时」（thinkLabel，
  /// Assistant.tsx:471-475）。历史消息原站不还原这组字段
  /// （openConv 只还原引用），故默认全关、历史卡无此行。
  final num thinkSeconds;
  final bool deepThink;
  final bool webSearched;
  final bool kbUsed;
  final bool fallback;

  /// 回答完成后的 .ans-think 文案：原站 Assistant.tsx:1466-1470
  /// 四项 filter(Boolean).join(' · ') 逐字照抄，顺序不可换。
  String get thinkText => [
    if (webSearched) '已联网搜索',
    if (kbUsed) '已查课本',
    if (fallback) '备用模型回答',
    if (thinkSeconds != 0)
      deepThink
          ? '已深度思考 · ${_secondsText(thinkSeconds)} 秒'
          : '用时 ${_secondsText(thinkSeconds)} 秒',
  ].join(' · ');
}

/// JS 模板串插值口径：整数秒不带小数点（3 而非 3.0），
/// 小数原样（1.2）。
String _secondsText(num value) =>
    value == value.roundToDouble() ? '${value.toInt()}' : '$value';

/// 原站 splitKnowledge（Assistant.tsx:158-170）：把正文里
/// 「相关知识点：A、B」行拆出单独渲染，知识点按 、，, 切分；
/// 冒号后为空的行不拆、留在正文。
({String body, List<String> know}) splitKnowledge(String text) {
  final know = <String>[];
  final rest = <String>[];
  final lineRe = RegExp(r'^相关知识点[:：]\s*(.*)');
  for (final line in text.split('\n')) {
    final match = lineRe.firstMatch(line.trim());
    if (match != null && match.group(1)!.isNotEmpty) {
      know.addAll(
        match
            .group(1)!
            .split(RegExp(r'[、，,]'))
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty),
      );
    } else {
      rest.add(line);
    }
  }
  return (body: rest.join('\n'), know: know);
}

class AssistantRequest {
  const AssistantRequest({
    required this.question,
    required this.model,
    this.conversationId,
    this.deepThinking = false,
    this.webSearch = false,
    this.useKb = true,
    this.directAnswerTo,
    this.historyMsgs = const [],
    this.attachment,
  });

  final String question;
  final ModelOption model;
  final String? conversationId;
  final bool deepThinking;
  final bool webSearch;
  final bool useKb;
  final String? directAnswerTo;
  final List<Map<String, String>> historyMsgs;
  final ImageAttachment? attachment;
}

enum AssistantFailure implements Exception {
  unavailable('AI 助手服务尚未接入。'),
  interrupted('回答中断了，请重试。'),
  failed('暂时没能完成，请稍后重试。');

  const AssistantFailure(this.message);
  final String message;

  static String describe(Object error) =>
      error is AssistantFailure ? error.message : failed.message;
}

sealed class AssistantEvent {
  const AssistantEvent();
}

class AssistantToken extends AssistantEvent {
  const AssistantToken(this.text);
  final String text;
}

/// 原站 SSE status 事件（api.ts askStream onStatus）：流式进行中
/// 的状态文案（正在查课本/正在回答…），显示在 .ans-think 行。
/// 后端 reset（切兜底/重生成）：已显示的半截作废，清空后等新词。
/// 旧实现仓储吞掉 reset 且停发后续 Token，界面冻结在半截上像中断。
class AssistantReset extends AssistantEvent {
  const AssistantReset();
}

class AssistantStatus extends AssistantEvent {
  const AssistantStatus(this.text);
  final String text;
}

class AssistantDone extends AssistantEvent {
  const AssistantDone({
    this.inlineRefs,
    this.notice,
    this.searchError,
    required this.conversationId,
    required this.messageId,
    this.text,
    this.citations = const [],
    this.candidates = const [],
    this.sources = const [],
    this.citationStatus,
    this.typewriter = false,
    this.thinkSeconds = 0,
    this.webSearched = false,
    this.kbUsed = false,
    this.fallback = false,
  });

  final String conversationId;
  final String messageId;
  final Map<int, String>? inlineRefs;
  final String? notice;
  final String? searchError;

  String? toastFor(bool webSearch) {
    if (notice?.isNotEmpty == true) return notice;
    if (!webSearch || webSearched) return null;
    return switch (searchError) {
      'quota' => '今日内置搜索次数已用完（每账号每天 20 次），这次按普通问答回的',
      'invalid_key' => '你填的智谱 Key 无效，联网搜索没用上',
      'no_key' => '没配智谱 Key，联网搜索用不了',
      'rate_limited' => '搜得太快了，稍等一下再试',
      'busy' => '搜索正忙，稍后再试',
      _ => '联网搜索没搜到，这次按普通问答回的',
    };
  }

  final String? text;
  final List<VerifiedCitation> citations;
  final List<UnverifiedCandidate> candidates;
  final List<WebSource> sources;
  final String? citationStatus;

  /// 整段回落 ask 的回答走打字机（原站 TypeMsg：6 字/28ms，
  /// 直接回答跳过显全文）；流式回答不走打字机、无直接回答按钮。
  final bool typewriter;

  /// done 事件附带标注（api.ts:94 AskResult）：耗时/联网/查课本/
  /// 备用模型，贯通到 AssistantMessage 拼 .ans-think 行。
  final num thinkSeconds;
  final bool webSearched;
  final bool kbUsed;
  final bool fallback;
}

class AssistantError extends AssistantEvent {
  const AssistantError(this.failure, {this.message});
  final AssistantFailure failure;
  final String? message;
}
