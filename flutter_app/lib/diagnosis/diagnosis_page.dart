import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../formula/formula.dart';
import '../platform/local_storage.dart';
import '../platform/native_text_field.dart';
import '../profile/settings_local.dart';
import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import '../tools/tools_home.dart' show ToolPanelIn, ToolsWorkspaceBar;
import 'explain.dart';
import 'repository.dart';
import 'textbook.dart';

export 'explain.dart';
export 'textbook.dart';

/// 「让 X 讲讲」点击回调：参数是预填的完整问题
/// （[diagnosisExplainQuestion]，原站 askGpt 长句，含教材页码）。
///
/// 宿主行为契约（原站 App.tsx:47-50 + Assistant.tsx:525-529）：
/// 切到 AI 助手并把问题预填进输入框——已有草稿时用
/// [appendDiagnosisExplainDraft] 追加在草稿后、不覆盖；
/// 不自动发送，用户确认再发；每次点击都要重新预填
/// （原站 nonce 递增，同一问题连点也追加一次）；
/// 诊断页状态保留（原站 tab 常驻挂载、display 显隐，
/// 切回来结果页还在），宿主不要 pop/替换掉诊断页。
typedef DiagnosisExplainCallback = void Function(String question);

/// 「看教材第 n 页」/先修链接点击回调：参数已按原站口径算好
/// 浮层标题与 PDF 页码（[DiagnosisTextbookRequest.overlayTitle] /
/// [DiagnosisTextbookRequest.pdfPage]），宿主据此 push PDF 浮层
/// （标题原样用 overlayTitle，initialPage 用 pdfPage，
/// bookPage/lastBookPage/offset 一并传给查看器），
/// 不要再自己拼标题或加偏移。关闭浮层回诊断结果页，
/// 诊断状态不丢（原站 pdfView 只是本页覆盖层）。
typedef DiagnosisOpenTextbookCallback = void Function(
  DiagnosisTextbookRequest request,
);

/// 查漏补缺：逐项对照原站 frontend/src/pages/Diagnosis.tsx 与 styles.css
/// .diag-*（2223-2348）。选学科 → 12 题整卷作答 → 提交判分 → 薄弱点。
///
/// repository 数据模型已与原站 Diag* 对齐（subjects/books、history、
/// start 按书、submit 判分、weakPoints 教材信息）；无数据不编造，
/// 未接入走原站空态 E-24。
///
/// 「看教材第 n 页」/先修链接按原站出现条件渲染（页码非空且该书
/// 在 KB_PDF 白名单里，见 textbook.dart），与宿主有没有注入
/// [DiagnosisPage.onOpenTextbook] 无关；点击把算好的
/// [DiagnosisTextbookRequest] 交给宿主开 PDF 浮层，宿主必须接线，
/// 未接线时按钮在但点不动（不许再靠不渲染掩盖未接线）。
class DiagnosisPage extends StatefulWidget {
  const DiagnosisPage({
    super.key,
    this.repository = const UnavailableDiagnosisRepository(),
    this.askModel,
    this.modelName,
    this.localStorage,
    required this.onExplain,
    this.onOpenTextbook,
  });

  final DiagnosisRepository repository;

  /// 「让 X 讲讲」的当前模型（供应商必填；存的模型名/深度思考
  /// 本页每次 build 现读本机存储，见 [localStorage]，宿主传的值
  /// 只作存储无记录时的兜底）。按钮名按原站口径实时算，
  /// 本页 State（答题/结果）不因重建丢失。
  final DiagnosisAskModel? askModel;

  /// 本机键值存储；为空时用平台实现（Web 与原站共用 localStorage）。
  /// 深度思考读 linverse.deepThink、模型名读 aiModelsByProfile 原值，
  /// 与原站 Diagnosis.tsx 每次渲染现读 localStorage 同口径。
  final LocalStorage? localStorage;

  /// 旧接线兼容：宿主直接传算好的按钮名。传了 [askModel] 时
  /// 以 askModel 为准；宿主改传 askModel 后此字段可删。
  /// 两者都没传时按原站最终兜底显示「AI」。
  final String? modelName;

  /// 「让 X 讲讲」点击：见 [DiagnosisExplainCallback] 契约
  /// （切助手追加草稿、不自动发、诊断状态保留）。
  final DiagnosisExplainCallback onExplain;

  /// 「看教材第 n 页」/先修链接点击：见
  /// [DiagnosisOpenTextbookCallback] 契约（宿主开 PDF 浮层）。
  final DiagnosisOpenTextbookCallback? onOpenTextbook;

  /// 「让 X 讲讲」按钮里的 X（只按宿主传参算，不读存储；
  /// 页面实际显示走 State 现读存储后的解析值，见 _askModelName）。
  String get askModelName {
    final ask = askModel;
    if (ask != null) return ask.displayName;
    final name = modelName?.trim() ?? '';
    return name.isNotEmpty ? name : 'AI';
  }

  @override
  State<DiagnosisPage> createState() => _DiagnosisPageState();
}

enum _Phase { pick, quiz, result }

const _ease = Cubic(0.32, 0.72, 0, 1); // --ease

/// SUBJECT_COLORS（Diagnosis.tsx:19-27），135deg 渐变。
const _subjectGradients = <String, List<Color>>{
  '语文': [Color(0xfff43f5e), Color(0xfffb7185)],
  '数学': [Color(0xff3b82f6), Color(0xff60a5fa)],
  '英语': [Color(0xff8b5cf6), Color(0xffa78bfa)],
  '物理': [Color(0xff06b6d4), Color(0xff22d3ee)],
  '化学': [Color(0xff22c55e), Color(0xff4ade80)],
  '生物': [Color(0xfff59e0b), Color(0xfffbbf24)],
};
const _rose = [Color(0xfff43f5e), Color(0xfffb7185)];

LinearGradient _grad135(List<Color> colors) => LinearGradient(
  begin: const Alignment(-0.7071, -0.7071),
  end: const Alignment(0.7071, 0.7071),
  colors: colors,
);

class _DiagnosisPageState extends State<DiagnosisPage> {
  _Phase phase = _Phase.pick;
  List<DiagSubject> subjects = const [];
  List<DiagHistoryItem> history = const [];
  String selSubject = '';
  String? selBook; // null = 全科
  bool loading = true;
  String? loadError;
  bool unavailable = false;
  DiagnosisPaper? paper;
  Map<String, String> answers = {};
  Map<String, String> submittedAnswers = {};
  DiagSubmitResult? result;
  bool busy = false;
  String? toast;
  int _loadToken = 0;
  Timer? _toastTimer;
  final _scroll = ScrollController();
  SettingsLocal get _local =>
      SettingsLocal(widget.localStorage ?? createLocalStorage());

  /// 「让 X 讲讲」按钮名：每次 build 现读本机存储解析
  /// （原站 Diagnosis.tsx:151-165 现读 linverse.deepThink +
  /// getAiModel；custom 类名传参丢弃走 glm-4v-flash 兜底）。
  String get _askModelName {
    final ask = widget.askModel;
    if (ask == null) return widget.askModelName;
    return resolveDiagnosisAskModel(
      ask,
      storedDeepThink: _local.deepThink,
      rawStoredModelName: _rawStoredModelName(ask.providerId),
      customName: _local.customName(),
    ).displayName;
  }

  /// aiModelsByProfile 里该供应商的模型名原值（没记录回 null；
  /// 不走 SettingsLocal.aiModel 的建议值填充，解析层统一处理）。
  String? _rawStoredModelName(String providerId) {
    try {
      final pid = _local.profileId;
      if (pid == null) return null;
      final decoded = jsonDecode(
        _local.storage.read('linverse.aiModelsByProfile') ?? '{}',
      );
      final mine = decoded is Map ? decoded[pid] : null;
      final value = mine is Map ? mine[providerId] : null;
      return value is String && value.trim().isNotEmpty ? value : null;
    } catch (_) {
      return null;
    }
  }

  int get answeredCount =>
      paper?.questions
          .where((q) => (answers[q.questionId] ?? '').trim().isNotEmpty)
          .length ??
      0;

  DiagSubject? get cur {
    for (final s in subjects) {
      if (s.subject == selSubject) return s;
    }
    return null;
  }

  int get _targetCount {
    final subject = cur;
    if (subject == null) return DiagnosisPaper.targetCount;
    final book = subject.books
        .where((item) => item.book == selBook)
        .firstOrNull;
    return math.min(
      DiagnosisPaper.targetCount,
      math.min(
        book?.points ?? subject.totalPoints,
        book?.questions ?? subject.totalQuestions,
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadPick();
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  static String _message(Object e, String fallback) {
    try {
      final m = (e as dynamic).message;
      if (m is String && m.trim().isNotEmpty) return m;
    } catch (_) {}
    return fallback;
  }

  Future<void> _loadPick() async {
    final token = ++_loadToken;
    setState(() {
      loading = true;
      loadError = null;
      unavailable = false;
    });
    // 原站 diagHistory 独立拉取、失败静默（.catch(() => {}))，不挡选科。
    widget.repository
        .history()
        .then((h) {
          if (mounted && token == _loadToken) setState(() => history = h);
        })
        .catchError((_) {});
    try {
      final r = await widget.repository.subjects();
      if (!mounted || token != _loadToken) return;
      setState(() {
        subjects = r;
        if (!r.any((s) => s.subject == selSubject)) {
          selSubject = r.firstOrNull?.subject ?? '';
          selBook = null;
        }
        loading = false;
      });
    } on DiagnosisUnavailable {
      if (!mounted || token != _loadToken) return;
      // 未接入用原站空态（E-24 题库还没入库），不自创「尚未接入」文案。
      setState(() {
        subjects = const [];
        unavailable = true;
        loading = false;
      });
    } catch (e) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        loadError = _message(e, '加载失败');
        loading = false;
      });
    }
  }

  void _showToast(String msg) {
    _toastTimer?.cancel();
    setState(() => toast = msg);
    _toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => toast = null);
    });
  }

  Future<void> _start() async {
    if (selSubject.isEmpty || busy) return;
    setState(() => busy = true);
    try {
      final q = await widget.repository.start(selSubject, selBook);
      if (!q.valid) throw const FormatException('抽题失败，请重试');
      if (!mounted) return;
      setState(() {
        paper = q;
        answers = {};
        submittedAnswers = {};
        result = null;
        phase = _Phase.quiz;
        busy = false;
      });
      _scrollToTop();
    } catch (e) {
      if (!mounted) return;
      setState(() => busy = false);
      _showToast(
        e is DiagnosisUnavailable ? '抽题失败，请重试' : _message(e, '抽题失败，请重试'),
      );
    }
  }

  Future<void> _submit() async {
    final quiz = paper;
    if (quiz == null || busy) return;
    // 提交快照：结果页按实际判分的那份答案回显（原站 submittedAnswers）。
    final snapshot = {...answers};
    setState(() {
      submittedAnswers = snapshot;
      busy = true;
    });
    try {
      final r = await widget.repository.submit(quiz.subject, quiz.book, [
        for (final q in quiz.questions)
          DiagAnswer(
            questionId: q.questionId,
            answer: snapshot[q.questionId] ?? '',
          ),
      ]);
      if (!mounted) return;
      setState(() {
        result = r;
        phase = _Phase.result;
        busy = false;
      });
      _scrollToTop();
      widget.repository
          .history()
          .then((h) {
            if (mounted) setState(() => history = h);
          })
          .catchError((_) {});
    } catch (e) {
      if (!mounted) return;
      setState(() => busy = false);
      _showToast(
        e is DiagnosisUnavailable ? '提交失败，请重试' : _message(e, '提交失败，请重试'),
      );
    }
  }

  void _scrollToTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  void _leaveQuiz() {
    setState(() {
      phase = _Phase.pick;
      paper = null;
      answers = {};
      submittedAnswers = {};
      result = null;
    });
    _loadPick();
    _scrollToTop();
  }

  /// 放弃确认弹窗；返回 true = 确认放弃本轮。
  Future<bool> _confirmLeave() async {
    final colors = Tokens.palette(context);
    final leave = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      barrierColor: const Color.fromRGBO(15, 23, 42, .45),
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: GlassSurface(
            tier: GlassTier.g3,
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '这轮还没提交',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    color: colors.ink,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 16),
                  child: Text(
                    '返回会放弃已经答的 $answeredCount 道题，确定吗？',
                    style: TextStyle(
                      fontSize: 16,
                      height: 1.6,
                      color: colors.ink2,
                    ),
                  ),
                ),
                Row(
                  spacing: 10,
                  children: [
                    Expanded(
                      child: _Btn(
                        label: '继续答题',
                        ghost: true,
                        padding: const EdgeInsets.symmetric(
                          vertical: 12,
                          horizontal: 10,
                        ),
                        onTap: () => Navigator.pop(context, false),
                      ),
                    ),
                    Expanded(
                      child: _Btn(
                        label: '放弃返回',
                        padding: const EdgeInsets.symmetric(
                          vertical: 12,
                          horizontal: 10,
                        ),
                        onTap: () => Navigator.pop(context, true),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return mounted && leave == true;
  }

  /// 切换栏切到其他工具前：答题中已答>0 同返回一样先确认放弃，
  /// 不许点 chip 绕过确认丢进度；判分中不许切。
  Future<bool> _confirmSwitch(String id) async {
    if (busy) return false;
    if (phase == _Phase.quiz && answeredCount > 0) {
      return _confirmLeave();
    }
    return true;
  }

  /// 原站 handleBack：答题中已答>0 先确认；结果页回选学科；选学科回学习工具。
  /// 切换栏返回钮与系统返回共用此逻辑，与其他工具返回落点一致。
  void _handleBack() {
    if (busy) return;
    switch (phase) {
      case _Phase.quiz:
        if (answeredCount > 0) {
          _confirmLeave().then((leave) {
            if (leave && mounted) _leaveQuiz();
          });
        } else {
          _leaveQuiz();
        }
      case _Phase.result:
        setState(() => phase = _Phase.pick);
        _loadPick();
        _scrollToTop();
      case _Phase.pick:
        Navigator.maybePop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final active = TickerMode.of(context);
    return PopScope<void>(
      canPop: !active || phase == _Phase.pick && !busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && active) _handleBack();
      },
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            const GlassBackground(),
            SafeArea(
              bottom: false,
              child: Column(
                children: [
                  // 与错题/笔记/词典/知识库同一顶部切换栏，查漏 chip 高亮；
                  // 返回走阶段感知逻辑，切换答题中先确认放弃。
                  ToolsWorkspaceBar(
                    active: 'diagnosis',
                    onBack: _handleBack,
                    onBeforeSwitch: _confirmSwitch,
                  ),
                  Expanded(
                    child: ToolPanelIn(
                      child: SingleChildScrollView(
                        controller: _scroll,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 760),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(
                                16,
                                12,
                                16,
                                32,
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  _head(colors),
                                  ...switch (phase) {
                                    _Phase.pick => _pick(colors),
                                    _Phase.quiz => _quiz(colors),
                                    _Phase.result => _result(colors),
                                  },
                                  Padding(
                                    padding: const EdgeInsets.only(top: 28),
                                    child: Text(
                                      '知识点与题目来源：xiaoyang111222/cn-math-taxonomy（CC BY-NC 4.0）',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.ink3,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (toast != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: Tokens.tabHeight + 28,
                child: Center(
                  child: TweenAnimationBuilder<double>(
                    key: ValueKey(toast),
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 250),
                    curve: _ease,
                    builder: (_, t, child) => Opacity(
                      opacity: t,
                      child: Transform.translate(
                        offset: Offset(0, 10 * (1 - t)),
                        child: child,
                      ),
                    ),
                    child: Container(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width * .9,
                      ),
                      padding: const EdgeInsets.symmetric(
                        vertical: 10,
                        horizontal: 18,
                      ),
                      decoration: BoxDecoration(
                        color: const Color.fromRGBO(15, 27, 45, .92),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        toast!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 页头只留图标+标题；返回统一走顶部切换栏（与其他工具一致）。
  Widget _head(GlassPalette colors) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: GlassBar(
      child: Row(
        spacing: 12,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              gradient: _grad135(_rose),
              borderRadius: BorderRadius.circular(14),
            ),
            alignment: Alignment.center,
            child: const _Icon(_IconKind.target, size: 22, color: Colors.white),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '查漏补缺',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: colors.ink,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    '${paper?.questions.length ?? _targetCount} 道题摸清薄弱点，错题直接指回教材哪一页',
                    style: TextStyle(fontSize: 13, color: colors.ink2),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  /// .diag-last：上次记录条（pick 态顶部，加载/失败时原站也照样显示）。
  Widget? _lastBar(GlassPalette colors) {
    final last = history.firstOrNull;
    if (last == null) return null;
    final weak = last.weakPointNames;
    final t = last.createdAt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final text =
        '上次查漏补缺：${last.subject}${last.book != null ? ' · ${last.book}' : ''}，'
        '答对 ${last.correct}/${last.total}'
        '${weak.isNotEmpty ? '，薄弱：${weak.take(3).join('、')}${weak.length > 3 ? ' 等 ${weak.length} 个' : ''}' : ''}'
        '（${t.month}/${t.day} ${two(t.hour)}:${two(t.minute)}）';
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      decoration: BoxDecoration(
        color: _blueSoft(colors),
        border: Border.all(color: colors.line),
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: _Icon(_IconKind.clock, size: 15, color: colors.ink2),
          ),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 13, height: 1.6, color: colors.ink2),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _pick(GlassPalette colors) {
    final lastBar = _lastBar(colors);
    if (loading) return [?lastBar, const _Spin()];
    if (loadError != null) {
      return [
        ?lastBar,
        _Empty(
          colors: colors,
          text: '题库加载失败：$loadError',
          action: _Btn(label: '重试', onTap: _loadPick),
        ),
      ];
    }
    if (subjects.isEmpty) {
      return [?lastBar, _Empty(colors: colors, text: '题库还没入库，稍后再来')];
    }
    final cols = MediaQuery.sizeOf(context).width >= 720 ? 3 : 2;
    final rows = <Widget>[];
    for (var i = 0; i < subjects.length; i += cols) {
      final chunk = subjects.sublist(i, math.min(i + cols, subjects.length));
      rows.add(
        IntrinsicHeight(
          child: Row(
            spacing: 12,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final s in chunk) Expanded(child: _subjectCard(colors, s)),
              for (var j = chunk.length; j < cols; j++)
                const Expanded(child: SizedBox()),
            ],
          ),
        ),
      );
    }
    final current = cur;
    return [
      ?lastBar,
      Column(spacing: 12, children: rows),
      if (current != null)
        Padding(
          padding: const EdgeInsets.only(top: 18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  '范围',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: colors.ink,
                  ),
                ),
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _BookChip(
                    colors: colors,
                    label:
                        '全科（${current.totalPoints} 点 / ${current.totalQuestions} 题）',
                    active: selBook == null,
                    onTap: () => setState(() => selBook = null),
                  ),
                  for (final b in current.books)
                    _BookChip(
                      colors: colors,
                      label:
                          '${b.book.replaceFirst(RegExp(r'^人教A?版高中'), '')}（${b.points} 点）',
                      active: selBook == b.book,
                      onTap: () => setState(() => selBook = b.book),
                    ),
                ],
              ),
            ],
          ),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 20),
        child: _Btn(
          label: busy
              ? '抽题中…'
              : '开始查漏补缺（$selSubject${selBook != null ? ' · 按书' : ' · 全科'}，$_targetCount 题）',
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 18),
          onTap: busy || selSubject.isEmpty ? null : _start,
        ),
      ),
    ];
  }

  Widget _subjectCard(GlassPalette colors, DiagSubject info) {
    final subject = info.subject;
    final active = subject == selSubject;
    return PressScale(
      scale: .97,
      child: Semantics(
        button: true,
        selected: active,
        label: subject,
        child: GestureDetector(
          onTap: () => setState(() {
            selSubject = subject;
            selBook = null;
          }),
          child: GlassSurface(
            tier: GlassTier.g2,
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
            border: const Border(),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              curve: _ease,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: active ? _blueSoft(colors) : Colors.transparent,
                border: Border.all(
                  color: active ? colors.blue : colors.edge,
                  width: 2,
                ),
                borderRadius: BorderRadius.circular(Tokens.radiusSm),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 4,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    margin: const EdgeInsets.only(bottom: 4),
                    decoration: BoxDecoration(
                      gradient: _grad135(
                        _subjectGradients[subject] ?? _subjectGradients['数学']!,
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      subject.characters.first,
                      style: const TextStyle(
                        fontSize: 19,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  Text(
                    subject,
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: colors.ink,
                    ),
                  ),
                  Text(
                    '${info.totalPoints} 个知识点 · ${info.totalQuestions} 道题',
                    style: TextStyle(fontSize: 12, color: colors.ink2),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _quiz(GlassPalette colors) {
    final exam = paper!;
    final total = exam.questions.length;
    var answerIndex = 0;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          spacing: 12,
          children: [
            Expanded(
              child: Text(
                '${exam.subject}${exam.book != null ? ' · ${exam.book}' : ' · 全科'}',
                style: TextStyle(fontSize: 13, color: colors.ink2),
              ),
            ),
            Text(
              '已答 $answeredCount/$total',
              style: TextStyle(fontSize: 13, color: colors.ink2),
            ),
          ],
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: LayoutBuilder(
          builder: (_, box) => Container(
            height: 8,
            decoration: BoxDecoration(
              color: _blueSoft(colors),
              borderRadius: BorderRadius.circular(99),
            ),
            alignment: Alignment.centerLeft,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 250),
              curve: _ease,
              width: box.maxWidth * answeredCount / total,
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: _rose),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
        ),
      ),
      for (final (i, q) in exam.questions.indexed)
        _questionCard(
          colors,
          i,
          q,
          extra: [
            if (q.type == DiagQuestionType.choice && q.choices != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Column(
                  spacing: 8,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [for (final c in q.choices!) _choice(colors, q, c)],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _NumericInput(
                  fieldKey: answerIndex++ == 0 ? 'answer' : 'answer-$i',
                  colors: colors,
                  enabled: !busy,
                  initial: answers[q.questionId] ?? '',
                  onChanged: (v) => setState(() => answers[q.questionId] = v),
                ),
              ),
          ],
        ),
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          spacing: 10,
          children: [
            Expanded(
              child: _Btn(
                label: '放弃重选',
                ghost: true,
                padding: const EdgeInsets.symmetric(
                  vertical: 14,
                  horizontal: 18,
                ),
                onTap: busy ? null : _handleBack,
              ),
            ),
            Expanded(
              child: _Btn(
                label: busy
                    ? '判分中…'
                    : answeredCount < total
                    ? '提交（还有 ${total - answeredCount} 题没答）'
                    : '提交判分',
                padding: const EdgeInsets.symmetric(
                  vertical: 14,
                  horizontal: 18,
                ),
                onTap: busy ? null : _submit,
              ),
            ),
          ],
        ),
      ),
    ];
  }

  Widget _questionCard(
    GlassPalette colors,
    int i,
    DiagnosisQuestion q, {
    Widget? verdict,
    List<Widget> extra = const [],
    Color? leftBar,
  }) => GlassSurface(
    tier: GlassTier.g2Pseudo,
    borderRadius: BorderRadius.circular(Tokens.radiusSm),
    margin: const EdgeInsets.only(bottom: 12),
    child: Container(
      padding: const EdgeInsets.all(16) + const EdgeInsets.all(1),
      foregroundDecoration: leftBar == null
          ? null
          : BoxDecoration(
              border: Border(left: BorderSide(color: leftBar, width: 5)),
              borderRadius: BorderRadius.circular(Tokens.radiusSm),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              spacing: 8,
              children: [
                Container(
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    gradient: _grad135(_rose),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '${i + 1}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    q.pointName,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: colors.ink,
                    ),
                  ),
                ),
                verdict ??
                    Text(
                      q.type == DiagQuestionType.choice ? '选择题' : '填空题',
                      style: TextStyle(fontSize: 12, color: colors.ink3),
                    ),
              ],
            ),
          ),
          AnswerBody(
            q.prompt,
            style: TextStyle(fontSize: 15, height: 1.75, color: colors.ink),
          ),
          ...extra,
        ],
      ),
    ),
  );

  Widget _choice(GlassPalette colors, DiagnosisQuestion q, DiagChoice c) {
    final active = answers[q.questionId] == c.key;
    return Semantics(
      button: true,
      selected: active,
      child: GestureDetector(
        onTap: busy
            ? null
            : () => setState(() => answers[q.questionId] = c.key),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          curve: _ease,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: active ? _blueSoft(colors) : colors.bg,
            border: Border.all(
              color: active ? colors.blue : colors.line,
              width: 2,
            ),
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
          ),
          child: Row(
            spacing: 10,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                curve: _ease,
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  color: active ? colors.blue : _blueSoft2(colors),
                  shape: BoxShape.circle,
                ),
                alignment: Alignment.center,
                child: Text(
                  c.key,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: active ? Colors.white : colors.blueDeep,
                  ),
                ),
              ),
              Expanded(
                child: AnswerBody(
                  c.text,
                  style: TextStyle(
                    fontSize: 15,
                    height: 1.6,
                    color: colors.ink,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _askExplain(DiagWeakPoint w) {
    // 原站 askGpt 预填长句（含教材页码），不只传知识点名。
    // 本页不改任何状态：切助手/追加草稿/不自动发归宿主，
    // 诊断结果原样保留，切回来还在（见回调契约）。
    widget.onExplain(diagnosisExplainQuestion(w));
  }

  void _openTextbook(String book, int page) {
    // 出现条件已保证该书在 KB_PDF 白名单里，请求必非空；
    // 标题/PDF 页码在请求里算好，宿主原样开浮层。
    final request = diagnosisTextbookRequest(book, page);
    if (request != null) widget.onOpenTextbook?.call(request);
  }

  Widget _weakCard(GlassPalette colors, DiagWeakPoint w) {
    final metaStyle = TextStyle(fontSize: 13, height: 1.6, color: colors.ink2);
    return GlassSurface(
      tier: GlassTier.g2Pseudo,
      borderRadius: BorderRadius.circular(Tokens.radiusSm),
      margin: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding:
            const EdgeInsets.symmetric(vertical: 14, horizontal: 16) +
            const EdgeInsets.all(1),
        foregroundDecoration: const BoxDecoration(
          border: Border(left: BorderSide(color: Tokens.red, width: 5)),
          borderRadius: BorderRadius.all(Radius.circular(Tokens.radiusSm)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              w.name,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: colors.ink,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                '《${w.book}》${w.chapter.isNotEmpty ? ' · ${w.chapter}' : ''}'
                '${w.page != null ? ' · 第 ${w.page} 页' : ' · 页码待核'}',
                style: metaStyle,
              ),
            ),
            if (w.prerequisites.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('先修也要看看：', style: metaStyle),
                    for (final (pi, pre) in w.prerequisites.indexed) ...[
                      if (pi > 0) Text('、', style: metaStyle),
                      // 原站先修链接条件（Diagnosis.tsx:324）：
                      // 有页码且该书有原书 PDF 才成链接，否则纯文本。
                      if (pre.page != null && diagnosisHasTextbookPdf(pre.book))
                        Semantics(
                          button: true,
                          label:
                              '${pre.name}${pre.book != w.book ? '（《${pre.book}》第 ${pre.page} 页）' : '（第 ${pre.page} 页）'}',
                          child: GestureDetector(
                            onTap: () => _openTextbook(pre.book, pre.page!),
                            child: Text(
                              '${pre.name}${pre.book != w.book ? '（《${pre.book}》第 ${pre.page} 页）' : '（第 ${pre.page} 页）'}',
                              style: metaStyle.copyWith(
                                color: colors.blueDeep,
                                decoration: TextDecoration.underline,
                                decorationColor: colors.blueDeep,
                              ),
                            ),
                          ),
                        )
                      else
                        Text(
                          '${pre.name}${pre.page != null ? (pre.book != w.book ? '（《${pre.book}》第 ${pre.page} 页）' : '（第 ${pre.page} 页）') : (pre.book != w.book ? '（《${pre.book}》）' : '')}',
                          style: metaStyle,
                        ),
                    ],
                  ],
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  // 原站看教材条件（Diagnosis.tsx:337）：
                  // 有页码且该书有原书 PDF 才显，无 PDF 不显。
                  if (w.page != null && diagnosisHasTextbookPdf(w.book))
                    _MiniBtn(
                      colors: colors,
                      icon: _IconKind.book,
                      label: '看教材第 ${w.page} 页',
                      onTap: () => _openTextbook(w.book, w.page!),
                    ),
                  _MiniBtn(
                    colors: colors,
                    label: '让 $_askModelName 讲讲',
                    onTap: () => _askExplain(w),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _result(GlassPalette colors) {
    final exam = paper!;
    final res = result!;
    final reviewStyle = TextStyle(fontSize: 14, height: 1.7, color: colors.ink);
    String choiceText(DiagnosisQuestion q, String key) {
      if (q.type == DiagQuestionType.choice && q.choices != null) {
        for (final c in q.choices!) {
          if (c.key == key) return c.text;
        }
      }
      return key;
    }

    return [
      Container(
        margin: const EdgeInsets.only(bottom: 18),
        padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 18),
        decoration: BoxDecoration(
          gradient: _grad135(
            _subjectGradients[exam.subject] ?? _subjectGradients['数学']!,
          ),
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
        ),
        child: Row(
          spacing: 18,
          children: [
            Text.rich(
              TextSpan(
                text: '${res.correct}',
                style: const TextStyle(
                  fontSize: 52,
                  fontWeight: FontWeight.w800,
                  height: 1,
                  color: Colors.white,
                ),
                children: [
                  TextSpan(
                    text: '/${res.total}',
                    style: TextStyle(
                      fontSize: 24,
                      color: Colors.white.withValues(alpha: .75),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Text(
                '${exam.subject}${exam.book != null ? ' · ${exam.book}' : ' · 全科'}查漏补缺完成'
                '${res.weakPoints.isEmpty ? '，全对，这一块很扎实' : '，${res.weakPoints.length} 个知识点要补'}',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  height: 1.6,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
      if (res.weakPoints.isNotEmpty) ...[
        _section(colors, '薄弱知识点（先补这些）', top: 2),
        for (final w in res.weakPoints) _weakCard(colors, w),
      ],
      _section(colors, '逐题结果', top: res.weakPoints.isEmpty ? 2 : 10),
      for (final (i, q) in exam.questions.indexed)
        if (res.results.where((x) => x.questionId == q.questionId).firstOrNull
            case final r?)
          _questionCard(
            colors,
            i,
            q,
            leftBar: r.correct ? Tokens.green : Tokens.red,
            verdict: Text(
              r.correct ? '答对' : '答错',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: r.correct ? Tokens.green : Tokens.red,
              ),
            ),
            extra: [
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('你的答案：', style: reviewStyle),
                    if ((submittedAnswers[q.questionId] ?? '').isEmpty)
                      Text('（没答）', style: reviewStyle)
                    else
                      AnswerBody(
                        choiceText(q, submittedAnswers[q.questionId]!),
                        style: reviewStyle,
                      ),
                    if (!r.correct) ...[
                      Text('　正确答案：', style: reviewStyle),
                      AnswerBody(
                        choiceText(q, r.correctAnswer),
                        style: reviewStyle,
                      ),
                    ],
                  ],
                ),
              ),
              if (r.explanation.isNotEmpty)
                Container(
                  margin: const EdgeInsets.only(top: 10),
                  padding: const EdgeInsets.symmetric(
                    vertical: 10,
                    horizontal: 12,
                  ),
                  decoration: BoxDecoration(
                    color: _blueSoft(colors),
                    borderRadius: BorderRadius.circular(Tokens.radiusSm),
                  ),
                  child: AnswerBody(
                    r.explanation,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.75,
                      color: colors.ink,
                    ),
                  ),
                ),
            ],
          ),
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          spacing: 10,
          children: [
            Expanded(
              child: _Btn(
                label: '换个学科',
                ghost: true,
                padding: const EdgeInsets.symmetric(
                  vertical: 14,
                  horizontal: 18,
                ),
                onTap: () {
                  setState(() => phase = _Phase.pick);
                  _loadPick();
                  _scrollToTop();
                },
              ),
            ),
            Expanded(
              child: _Btn(
                label: busy ? '抽题中…' : '再来一组',
                padding: const EdgeInsets.symmetric(
                  vertical: 14,
                  horizontal: 18,
                ),
                onTap: busy ? null : _start,
              ),
            ),
          ],
        ),
      ),
    ];
  }

  Widget _section(GlassPalette colors, String text, {required double top}) =>
      Padding(
        padding: EdgeInsets.only(top: top, bottom: 10),
        child: Text(
          text,
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w800,
            color: colors.ink,
          ),
        ),
      );

  Color _blueSoft(GlassPalette colors) =>
      colors.blue.withValues(alpha: colors == Tokens.dark ? .14 : .12);
  Color _blueSoft2(GlassPalette colors) =>
      colors.blue.withValues(alpha: colors == Tokens.dark ? .26 : .20);
}

/// .mini-chip（范围）：border1.5 line、card 底、ink2、r18、
/// padding 7/14/7/12、13px/600；active 蓝边+blue-deep+blue-soft；按下 .94。
class _BookChip extends StatelessWidget {
  const _BookChip({
    required this.colors,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final GlassPalette colors;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return PressScale(
      scale: .94,
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 200),
            curve: _ease,
            padding: const EdgeInsets.fromLTRB(12, 7, 14, 7),
            decoration: BoxDecoration(
              color: active
                  ? colors.blue.withValues(alpha: dark ? .14 : .12)
                  : colors.card,
              border: Border.all(
                color: active ? colors.blue : colors.edge,
                width: 1.5,
              ),
              borderRadius: BorderRadius.circular(18),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: active ? colors.blueDeep : colors.ink2,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// .input.diag-numeric：border1.5 line、r12、card 底、padding 11/13、
/// 16px；focus 蓝边。占位「输入答案（如 3、0.5、1/2）」。
class _NumericInput extends StatefulWidget {
  const _NumericInput({
    required this.fieldKey,
    required this.colors,
    required this.enabled,
    required this.initial,
    required this.onChanged,
  });

  final String fieldKey;
  final GlassPalette colors;
  final bool enabled;
  final String initial;
  final ValueChanged<String> onChanged;

  @override
  State<_NumericInput> createState() => _NumericInputState();
}

class _NumericInputState extends State<_NumericInput> {
  late final _controller = TextEditingController(text: widget.initial);
  bool _focused = false;

  void _onFocusChange(bool focused) => setState(() => _focused = focused);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    const hint = '输入答案（如 3、0.5、1/2）';
    const padding = EdgeInsets.symmetric(vertical: 11, horizontal: 13);
    final style = TextStyle(fontSize: 16, color: colors.ink);
    final decoration = InputDecoration(
      isDense: true,
      border: InputBorder.none,
      contentPadding: padding,
      hintText: hint,
      hintStyle: TextStyle(fontSize: 16, color: colors.ink3),
    );
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      curve: _ease,
      decoration: glassInputDecoration(
        context,
        focused: _focused,
        borderRadius: BorderRadius.circular(Tokens.radiusSm),
      ),
      padding: EdgeInsets.all(_focused ? 0 : .5),
      child: Stack(
        children: [
          if (usesNativeInputs)
            NativeTextInput(
              group: 'diagnosis',
              fieldKey: widget.fieldKey,
              label: '输入答案',
              hint: hint,
              controller: _controller,
              enabled: widget.enabled,
              autocomplete: 'off',
              inputMode: 'text',
              enterKeyHint: 'done',
              autocorrect: false,
              spellcheck: false,
              style: style,
              contentPadding: padding,
              decoration: decoration,
              onFocusChange: _onFocusChange,
              onChanged: widget.onChanged,
              onSubmitted: (_) => blurNativeInputs('diagnosis'),
            )
          else
            Focus(
              canRequestFocus: false,
              onFocusChange: _onFocusChange,
              child: TextField(
                controller: _controller,
                enabled: widget.enabled,
                autocorrect: false,
                enableSuggestions: false,
                style: style,
                decoration: decoration,
                onChanged: widget.onChanged,
              ),
            ),
          const Positioned(top: 0, left: 0, right: 0, child: GlassInputInset()),
        ],
      ),
    );
  }
}

/// .btn / .btn-ghost：r12、16px/600、按下 scale(.96)、禁用 opacity .5。
class _Btn extends StatelessWidget {
  const _Btn({
    required this.label,
    required this.onTap,
    this.ghost = false,
    this.padding = const EdgeInsets.symmetric(vertical: 11, horizontal: 18),
  });

  final String label;
  final VoidCallback? onTap;
  final bool ghost;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return PressScale(
      scale: .96,
      child: Semantics(
        button: true,
        enabled: onTap != null,
        label: label,
        child: GestureDetector(
          onTap: onTap,
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 200),
            curve: _ease,
            opacity: onTap == null ? .5 : 1,
            child: Container(
              padding: padding,
              decoration: BoxDecoration(
                color: ghost
                    ? colors.blue.withValues(alpha: dark ? .14 : .12)
                    : colors.blue,
                borderRadius: BorderRadius.circular(Tokens.radiusSm),
              ),
              alignment: Alignment.center,
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: ghost ? colors.blueDeep : Colors.white,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// .mini-btn：1px line、card 底、blue-deep、12px/600、r14、padding 6/12、
/// 按下 scale(.94)；.diag-weak-actions 内图标 14 + gap 5。
class _MiniBtn extends StatelessWidget {
  const _MiniBtn({
    required this.colors,
    required this.label,
    required this.onTap,
    this.icon = _IconKind.sparkle,
  });

  final GlassPalette colors;
  final String label;
  final VoidCallback onTap;
  final _IconKind icon;

  @override
  Widget build(BuildContext context) => PressScale(
    scale: .94,
    child: Semantics(
      button: true,
      label: label,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
          decoration: BoxDecoration(
            color: colors.card,
            border: Border.all(color: colors.edge),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              _Icon(icon, size: 14, color: colors.blueDeep),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: colors.blueDeep,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// .empty：padding 56/24、64 圆 blue-soft、sparkle 30 blue、14px ink3。
class _Empty extends StatelessWidget {
  const _Empty({required this.colors, required this.text, this.action});

  final GlassPalette colors;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 56, horizontal: 24),
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: colors.blue.withValues(alpha: dark ? .14 : .12),
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: _Icon(_IconKind.sparkle, size: 30, color: colors.blue),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: colors.ink3),
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

/// .spin：26 圆、3px blue-soft2 边、顶 blue、0.8s linear。
class _Spin extends StatefulWidget {
  const _Spin();

  @override
  State<_Spin> createState() => _SpinState();
}

class _SpinState extends State<_Spin> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 800),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Center(
      child: RotationTransition(
        turns: _controller,
        child: CustomPaint(
          size: const Size(26, 26),
          painter: _SpinPainter(
            track: colors.blue.withValues(alpha: dark ? .26 : .20),
            head: colors.blue,
          ),
        ),
      ),
    );
  }
}

class _SpinPainter extends CustomPainter {
  const _SpinPainter({required this.track, required this.head});

  final Color track;
  final Color head;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    canvas.drawCircle(rect.center, size.width / 2 - 1.5, paint..color = track);
    canvas.drawArc(
      rect.deflate(1.5),
      -math.pi / 2,
      math.pi / 2,
      false,
      paint..color = head,
    );
  }

  @override
  bool shouldRepaint(_SpinPainter old) =>
      old.track != track || old.head != head;
}

enum _IconKind { back, target, sparkle, clock, book }

/// components.tsx 线条图标（24 视图、描边 2px 不随尺寸缩放、圆头圆角）。
class _Icon extends StatelessWidget {
  const _Icon(this.kind, {required this.size, required this.color});

  final _IconKind kind;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: Size(size, size), painter: _IconPainter(kind, color));
}

class _IconPainter extends CustomPainter {
  const _IconPainter(this.kind, this.color);

  final _IconKind kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 24;
    Offset p(double x, double y) => Offset(x * s, y * s);
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..color = color;
    switch (kind) {
      case _IconKind.back: // M14.5 5.5 8 12l6.5 6.5
        canvas.drawPath(
          Path()
            ..moveTo(p(14.5, 5.5).dx, p(14.5, 5.5).dy)
            ..lineTo(p(8, 12).dx, p(8, 12).dy)
            ..lineTo(p(14.5, 18.5).dx, p(14.5, 18.5).dy),
          stroke,
        );
      case _IconKind.target: // r8.5 / r5 描边 + r1.5 实心
        canvas.drawCircle(p(12, 12), 8.5 * s, stroke);
        canvas.drawCircle(p(12, 12), 5 * s, stroke);
        canvas.drawCircle(p(12, 12), 1.5 * s, Paint()..color = color);
      case _IconKind.clock: // circle r8.5 + M12 7.5V12l3 2
        canvas.drawCircle(p(12, 12), 8.5 * s, stroke);
        canvas.drawPath(
          Path()
            ..moveTo(p(12, 7.5).dx, p(12, 7.5).dy)
            ..lineTo(p(12, 12).dx, p(12, 12).dy)
            ..lineTo(p(15, 14).dx, p(15, 14).dy),
          stroke,
        );
      case _IconKind.book: // M5 5.5A1.5 1.5 0 0 1 6.5 4H19v15H6.5A1.5 1.5 0 0 0 5 20.5V5.5Z + M5 18.5A1.5 1.5 0 0 1 6.5 17H19
        canvas.drawPath(
          Path()
            ..moveTo(p(5, 5.5).dx, p(5, 5.5).dy)
            ..arcToPoint(p(6.5, 4), radius: Radius.circular(1.5 * s))
            ..lineTo(p(19, 4).dx, p(19, 4).dy)
            ..lineTo(p(19, 19).dx, p(19, 19).dy)
            ..lineTo(p(6.5, 19).dx, p(6.5, 19).dy)
            ..arcToPoint(p(5, 20.5), radius: Radius.circular(1.5 * s))
            ..close(),
          stroke,
        );
        canvas.drawPath(
          Path()
            ..moveTo(p(5, 18.5).dx, p(5, 18.5).dy)
            ..arcToPoint(p(6.5, 17), radius: Radius.circular(1.5 * s))
            ..lineTo(p(19, 17).dx, p(19, 17).dy),
          stroke,
        );
      case _IconKind.sparkle:
        for (final (a, b) in [
          ((12.0, 3.0), (12.0, 7.0)),
          ((12.0, 17.0), (12.0, 21.0)),
          ((3.0, 12.0), (7.0, 12.0)),
          ((17.0, 12.0), (21.0, 12.0)),
          ((6.0, 6.0), (8.5, 8.5)),
          ((15.5, 15.5), (18.0, 18.0)),
          ((18.0, 6.0), (15.5, 8.5)),
          ((8.5, 15.5), (6.0, 18.0)),
        ]) {
          canvas.drawLine(p(a.$1, a.$2), p(b.$1, b.$2), stroke);
        }
    }
  }

  @override
  bool shouldRepaint(_IconPainter old) =>
      old.kind != kind || old.color != color;
}
