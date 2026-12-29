/// 查漏补缺「让 {当前模型} 讲讲」：按钮文案、预填问题、草稿追加。
///
/// 逐项对照原站：
/// - 按钮名 Diagnosis.tsx:150-165：每次渲染现读当前模型 + 深度思考，
///   自填 Key 模型写具体模型名（effectiveModelName），不用供应商类名
///   （getCustomName 没传接口地址时只会回「自定义」）；custom 没存
///   模型名时后端默认 glm-4v-flash，兜底同名。
/// - 有效模型名 api.ts:738-746 effectiveModelName + 654-712
///   getAiModel（没存过用建议值、别家模型名串名下自愈回建议值；
///   深度思考开时 OpenAI 切 o3、Gemini 切 gemini-2.5-flash，
///   已是推理模型不切，DeepSeek/智谱不换名）。
/// - 预填问题 Diagnosis.tsx:128-132 askGpt 长句。
/// - 草稿追加 Assistant.tsx:525-529：已有草稿时追加在草稿后
///   （空两行分隔）、不覆盖、不自动发送；App.tsx:47-50 每次点击
///   nonce 递增，同一问题连点也重新预填。
library;

import 'repository.dart';

/// 「让 X 讲讲」的当前模型输入。宿主传当前供应商即可；
/// 深度思考与存的模型名由诊断页每次 build 现读本机存储
/// （原站 Diagnosis.tsx:151-152 每次渲染现读 localStorage
/// linverse.deepThink + getAiModel，靠 focus/storage 重渲染；
/// Flutter 侧同口径现读，宿主传的值只作存储无记录时的兜底，
/// 解析口径见 [resolveDiagnosisAskModel]）。
class DiagnosisAskModel {
  const DiagnosisAskModel({
    required this.providerId,
    this.storedModelName,
    this.deepThink = false,
  });

  /// 当前选中供应商 id（原站 getCurrentModel 的返回值口径：
  /// 'gpt' / 'builtin' / 'deepseek' / 'gemini' / 'openai' /
  /// 'custom'）。Flutter 内置智谱选项 id 是 'zhipu'，等同
  /// 原站 'builtin'，同样显示「智谱」。
  final String providerId;

  /// 该供应商下用户存的具体模型名（原站 getAiModel 读的
  /// aiModels 表），null/空 = 没存过，按原站建议值/兜底算。
  /// 注意不要传供应商类名（自定义名/接口地址推断名，如
  /// 「智谱」「自定义」）：原站按钮写的是具体模型名，
  /// custom 没存模型名时写 glm-4v-flash，不是类名。
  final String? storedModelName;

  /// 深度思考是否开着（原站 localStorage linverse.deepThink == '1'）。
  final bool deepThink;

  /// 按钮里 X 的实时文案（Diagnosis.tsx:156-165）。
  String get displayName => diagnosisAskModelName(
    providerId: providerId,
    storedModelName: storedModelName,
    deepThink: deepThink,
  );
}

/// 把宿主传参 + 本机存储现读值解析成最终按钮名输入（原站口径）：
/// - 深度思考：存储 linverse.deepThink=='1' 即开（原站只认存储），
///   宿主显式传 true 也算开（助手开关尚未写存储时的兜底）。
/// - 模型名：存储 aiModelsByProfile 里的原值优先（原站 getAiModel）；
///   存储没记录时才用宿主传的 [DiagnosisAskModel.storedModelName]，
///   但 custom 传进来的若是供应商类名（与本机 customName 相同，
///   如「智谱」/「自定义」——模型菜单 custom 行没存模型名时主名
///   显示类名），那不是模型名，丢弃走 glm-4v-flash 兜底
///   （Diagnosis.tsx:156-160 明说不能用类名）。
DiagnosisAskModel resolveDiagnosisAskModel(
  DiagnosisAskModel host, {
  required bool storedDeepThink,
  String? rawStoredModelName,
  String? customName,
}) {
  final raw = rawStoredModelName?.trim();
  var stored = (raw != null && raw.isNotEmpty) ? raw : host.storedModelName;
  // 供应商类名全集（api.ts deriveCustomName 的全部输出 + 用户自设名）：
  // 存储没记录时宿主传来这些，只可能是菜单类名，不是模型名。
  const classNames = {
    '智谱',
    '本地',
    '硅基流动',
    'DeepSeek',
    'OpenAI',
    'Gemini',
    '自定义',
  };
  if (host.providerId == 'custom' &&
      (raw == null || raw.isEmpty) &&
      stored != null &&
      (classNames.contains(stored.trim()) ||
          (customName != null && stored.trim() == customName.trim()))) {
    stored = null;
  }
  return DiagnosisAskModel(
    providerId: host.providerId,
    storedModelName: stored,
    deepThink: host.deepThink || storedDeepThink,
  );
}

/// 原站 AI_MODEL_PREFILLS（api.ts:659-664）：没存过模型名时的建议值。
const _modelPrefills = <String, String>{
  'deepseek': 'deepseek-flash',
  'gemini': 'gemini-2.0-flash',
  'openai': 'gpt-4o-mini',
  'custom': '',
};

/// 模型名娘家（api.ts:684-689 MODEL_FAMILY）：某供应商名下存了
/// 别家的模型名是串过去的脏数据，原站读到当没存过、自愈回建议值；
/// custom 接口地址随便填，不校验。
String? _modelFamily(String name) {
  final lower = name.toLowerCase();
  if (lower.startsWith('glm-')) return 'custom';
  if (lower.startsWith('deepseek-')) return 'deepseek';
  if (lower.startsWith('gemini-')) return 'gemini';
  if (RegExp(r'^(gpt-|chatgpt-|o1|o3|o4)(-|$)').hasMatch(lower)) {
    return 'openai';
  }
  return null;
}

/// 原站 getAiModel + effectiveModelName：真正拿去问的模型名。
String _effectiveModelName(
  String providerId,
  String? storedModelName,
  bool deepThink,
) {
  var base = storedModelName?.trim() ?? '';
  if (base.isNotEmpty && providerId != 'custom') {
    final family = _modelFamily(base);
    if (family != null && family != providerId) base = '';
  }
  if (base.isEmpty) base = _modelPrefills[providerId] ?? '';
  if (!deepThink || base.isEmpty) return base;
  if (providerId == 'openai' && !RegExp(r'^(o1|o3|o4)(-|$)').hasMatch(base)) {
    return 'o3';
  }
  if (providerId == 'gemini' && !RegExp(r'gemini-(2\.5|3)').hasMatch(base)) {
    return 'gemini-2.5-flash';
  }
  return base;
}

/// 「让 X 讲讲」按钮名（Diagnosis.tsx:156-165 逐行对照）。
String diagnosisAskModelName({
  required String providerId,
  String? storedModelName,
  bool deepThink = false,
}) {
  if (providerId == 'gpt') return 'GPT';
  if (providerId == 'builtin' || providerId == 'zhipu') return '智谱';
  final effective = _effectiveModelName(providerId, storedModelName, deepThink);
  if (effective.isNotEmpty) return effective;
  if (providerId == 'custom') return 'glm-4v-flash';
  return const {
        'deepseek': 'DeepSeek',
        'gemini': 'Gemini',
        'openai': 'OpenAI',
      }[providerId] ??
      'AI';
}

/// 点击「让 X 讲讲」预填的完整问题（Diagnosis.tsx:128-132 askGpt）：
/// 带教材书名/页码（页码待核时只带书名），不只传知识点名。
String diagnosisExplainQuestion(DiagWeakPoint weakPoint) {
  final where = weakPoint.page != null
      ? '（《${weakPoint.book}》第${weakPoint.page}页）'
      : '（《${weakPoint.book}》）';
  return '请按教材讲解知识点：${weakPoint.name}$where。'
      '我刚做查漏补缺题没答对，请讲清概念、易错点，'
      '再出一道类似的练习题让我试试。';
}

/// 预填进助手输入框时的草稿合并（Assistant.tsx:526）：
/// 输入框已有草稿（trim 后非空）时追加在草稿后、空两行分隔，
/// 草稿原文不改；没有草稿就直接填问题。只预填、不自动发送，
/// 发送与否由用户在助手页确认。
String appendDiagnosisExplainDraft(String draft, String question) =>
    draft.trim().isNotEmpty ? '$draft\n\n$question' : question;
