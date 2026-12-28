import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../formula/formula.dart';
import '../theme/press_scale.dart';
import '../theme/tokens.dart';
import 'repository.dart';

/// 查漏补缺：逐项对照原站 frontend/src/pages/Diagnosis.tsx 与 styles.css
/// .diag-*（2223-2348）。选学科 → 12 题整卷作答 → 提交判分 → 薄弱点。
///
/// 现 repository 只提供学科名与选择题（无书目/知识点数/历史/教材页码），
/// 缺数据的原站区块（上次记录、范围 chips、学科 meta、薄弱点教材信息）
/// 不编造、不渲染，登记在返工清单 P1；未接入走原站空态 E-24。
class DiagnosisPage extends StatefulWidget {
  const DiagnosisPage({
    super.key,
    this.repository = const UnavailableDiagnosisRepository(),
    required this.modelName,
    required this.onExplain,
  });

  final DiagnosisRepository repository;

  /// 「让 X 讲讲」的 X：每次 build 现读，模型切换后跟着变，不写死。
  final String modelName;
  final ValueChanged<String> onExplain;

  @override
  State<DiagnosisPage> createState() => _DiagnosisPageState();
}

enum _Phase { pick, quiz, result }

const _ease = Cubic(0.32, 0.72, 0, 1); // --ease

/// SUBJECT_COLORS（Diagnosis.tsx:19-27），135deg 渐变。
const _subjectGradients = <String, List<Color>>{
  '数学': [Color(0xff3b82f6), Color(0xff60a5fa)],
  '语文': [Color(0xfff43f5e), Color(0xfffb7185)],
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
  List<String> subjects = const [];
  String selSubject = '';
  bool loading = true;
  String? loadError;
  bool unavailable = false;
  DiagnosisPaper? paper;
  Map<int, int> answers = {};
  Map<int, int> submittedAnswers = {};
  bool busy = false;
  String? toast;
  int _loadToken = 0;
  Timer? _toastTimer;
  final _scroll = ScrollController();

  int get answeredCount => answers.length;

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
    try {
      final r = await widget.repository.subjects();
      if (!mounted || token != _loadToken) return;
      setState(() {
        subjects = r;
        if (!r.contains(selSubject)) selSubject = r.firstOrNull ?? '';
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
      final q = await widget.repository.load(selSubject);
      if (!q.valid) throw const FormatException('抽题失败，请重试');
      if (!mounted) return;
      setState(() {
        paper = q;
        answers = {};
        submittedAnswers = {};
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

  void _submit() {
    if (paper == null || busy) return;
    setState(() {
      submittedAnswers = {...answers};
      phase = _Phase.result;
    });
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
    });
    _loadPick();
    _scrollToTop();
  }

  Future<void> _confirmLeave() async {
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
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: colors.card,
              borderRadius: BorderRadius.circular(Tokens.radiusSm),
              boxShadow: const [
                BoxShadow(
                  color: Color.fromRGBO(15, 23, 42, .3),
                  offset: Offset(0, 18),
                  blurRadius: 50,
                ),
              ],
            ),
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
    if (mounted && leave == true) _leaveQuiz();
  }

  /// 原站 handleBack：答题中已答>0 先确认；结果页回选学科；选学科回学习工具。
  void _handleBack() {
    if (busy) return;
    switch (phase) {
      case _Phase.quiz:
        if (answeredCount > 0) {
          _confirmLeave();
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
    return PopScope<void>(
      canPop: phase == _Phase.pick && !busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _handleBack();
      },
      child: Scaffold(
        body: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(color: colors.bg),
            for (final (index, layer)
                in Tokens.glowLayers.indexed.toList().reversed)
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: layer.center,
                    radius: layer.radius,
                    colors: [
                      colors.glows[index],
                      colors.glows[index].withValues(alpha: 0),
                    ],
                    stops: [0, layer.stop],
                  ),
                ),
              ),
            SafeArea(
              child: SingleChildScrollView(
                controller: _scroll,
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 760),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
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

  Widget _head(GlassPalette colors) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Row(
      spacing: 12,
      children: [
        Semantics(
          button: true,
          label: '返回',
          child: GestureDetector(
            onTap: busy ? null : _handleBack,
            child: Opacity(
              opacity: busy ? .5 : 1,
              child: Container(
                constraints: const BoxConstraints(minHeight: 44),
                padding: const EdgeInsets.fromLTRB(6, 8, 12, 8),
                decoration: BoxDecoration(
                  color: colors.card,
                  border: Border.all(color: colors.line),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 2,
                  children: [
                    _Icon(_IconKind.back, size: 20, color: colors.ink),
                    Text(
                      '返回',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: colors.ink,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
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
                  '12 道题摸清薄弱点，错题直接指回教材哪一页',
                  style: TextStyle(fontSize: 13, color: colors.ink2),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  List<Widget> _pick(GlassPalette colors) {
    if (loading) return [const _Spin()];
    if (loadError != null) {
      return [
        _Empty(
          colors: colors,
          text: '题库加载失败：$loadError',
          action: _Btn(label: '重试', onTap: _loadPick),
        ),
      ];
    }
    if (subjects.isEmpty) {
      return [_Empty(colors: colors, text: '题库还没入库，稍后再来')];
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
    return [
      Column(spacing: 12, children: rows),
      Padding(
        padding: const EdgeInsets.only(top: 20),
        child: _Btn(
          label: busy ? '抽题中…' : '开始查漏补缺（$selSubject · 全科，12 题）',
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 18),
          onTap: busy || selSubject.isEmpty ? null : _start,
        ),
      ),
    ];
  }

  Widget _subjectCard(GlassPalette colors, String subject) {
    final active = subject == selSubject;
    return PressScale(
      scale: .97,
      child: Semantics(
        button: true,
        selected: active,
        label: subject,
        child: GestureDetector(
          onTap: () => setState(() => selSubject = subject),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 150),
            curve: _ease,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: active ? _blueSoft(colors) : colors.card,
              border: Border.all(
                color: active ? colors.blue : colors.line,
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
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _quiz(GlassPalette colors) {
    final exam = paper!;
    final total = exam.questions.length;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          spacing: 12,
          children: [
            Expanded(
              child: Text(
                '$selSubject · 全科',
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
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Column(
                spacing: 8,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (j, option) in q.options.indexed)
                    _choice(colors, i, j, option),
                ],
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
                label: answeredCount < total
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
  }) => Container(
    margin: const EdgeInsets.only(bottom: 12),
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: colors.card,
      border: Border.all(color: colors.line),
      borderRadius: BorderRadius.circular(Tokens.radiusSm),
    ),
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
                  q.topic,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: colors.ink,
                  ),
                ),
              ),
              verdict ??
                  Text(
                    '选择题',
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
  );

  Widget _choice(GlassPalette colors, int question, int option, String text) {
    final active = answers[question] == option;
    return Semantics(
      button: true,
      selected: active,
      child: GestureDetector(
        onTap: busy ? null : () => setState(() => answers[question] = option),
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
                  String.fromCharCode(65 + option),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: active ? Colors.white : colors.blueDeep,
                  ),
                ),
              ),
              Expanded(
                child: AnswerBody(
                  text,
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

  List<Widget> _result(GlassPalette colors) {
    final exam = paper!;
    final total = exam.questions.length;
    bool correct(int i) =>
        submittedAnswers[i] == exam.questions[i].correctIndex;
    final correctCount = [
      for (var i = 0; i < total; i++)
        if (correct(i)) i,
    ].length;
    final weak = <String>[];
    for (var i = 0; i < total; i++) {
      final topic = exam.questions[i].topic;
      if (!correct(i) && !weak.contains(topic)) weak.add(topic);
    }
    final reviewStyle = TextStyle(fontSize: 14, height: 1.7, color: colors.ink);
    return [
      Container(
        margin: const EdgeInsets.only(bottom: 18),
        padding: const EdgeInsets.symmetric(vertical: 22, horizontal: 18),
        decoration: BoxDecoration(
          gradient: _grad135(
            _subjectGradients[selSubject] ?? _subjectGradients['数学']!,
          ),
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
        ),
        child: Row(
          spacing: 18,
          children: [
            Text.rich(
              TextSpan(
                text: '$correctCount',
                style: const TextStyle(
                  fontSize: 52,
                  fontWeight: FontWeight.w800,
                  height: 1,
                  color: Colors.white,
                ),
                children: [
                  TextSpan(
                    text: '/$total',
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
                '$selSubject · 全科查漏补缺完成'
                '${weak.isEmpty ? '，全对，这一块很扎实' : '，${weak.length} 个知识点要补'}',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  height: 1.6,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
      ),
      if (weak.isNotEmpty) ...[
        _section(colors, '薄弱知识点（先补这些）', top: 2),
        for (final topic in weak)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 16),
            decoration: BoxDecoration(
              color: colors.card,
              border: Border.all(color: colors.line),
              borderRadius: BorderRadius.circular(Tokens.radiusSm),
            ),
            foregroundDecoration: const BoxDecoration(
              border: Border(left: BorderSide(color: Tokens.red, width: 5)),
              borderRadius: BorderRadius.all(Radius.circular(Tokens.radiusSm)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  topic,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    color: colors.ink,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: _MiniBtn(
                    colors: colors,
                    label: '让 ${widget.modelName} 讲讲',
                    onTap: () => widget.onExplain(topic),
                  ),
                ),
              ],
            ),
          ),
      ],
      _section(colors, '逐题结果', top: weak.isEmpty ? 2 : 10),
      for (final (i, q) in exam.questions.indexed)
        _questionCard(
          colors,
          i,
          q,
          leftBar: correct(i) ? Tokens.green : Tokens.red,
          verdict: Text(
            correct(i) ? '答对' : '答错',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: correct(i) ? Tokens.green : Tokens.red,
            ),
          ),
          extra: [
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('你的答案：', style: reviewStyle),
                  if (submittedAnswers[i] == null)
                    Text('（没答）', style: reviewStyle)
                  else
                    AnswerBody(
                      q.options[submittedAnswers[i]!],
                      style: reviewStyle,
                    ),
                  if (!correct(i)) ...[
                    Text('　正确答案：', style: reviewStyle),
                    AnswerBody(q.options[q.correctIndex], style: reviewStyle),
                  ],
                ],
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
                  fontWeight: FontWeight.w600,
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
  });

  final GlassPalette colors;
  final String label;
  final VoidCallback onTap;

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
            border: Border.all(color: colors.line),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 5,
            children: [
              _Icon(_IconKind.sparkle, size: 14, color: colors.blueDeep),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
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

enum _IconKind { back, target, sparkle }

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
