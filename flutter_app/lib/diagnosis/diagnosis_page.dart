import 'package:flutter/material.dart';

import '../formula/formula.dart';
import '../theme/tokens.dart';
import 'repository.dart';

class DiagnosisPage extends StatefulWidget {
  const DiagnosisPage({
    super.key,
    this.repository = const UnavailableDiagnosisRepository(),
    required this.modelName,
    required this.onExplain,
  });

  final DiagnosisRepository repository;
  final String modelName;
  final ValueChanged<String> onExplain;

  @override
  State<DiagnosisPage> createState() => _DiagnosisPageState();
}

class _DiagnosisPageState extends State<DiagnosisPage> {
  List<String> subjects = const [];
  String? subject;
  DiagnosisPaper? paper;
  String? error;
  bool loading = false;
  int index = 0;
  int? selected;
  final mistakes = <String, int>{};

  bool get finished => index == DiagnosisPaper.count;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load([String? choice]) async {
    if (loading) return;
    setState(() {
      subject = choice;
      loading = true;
      error = null;
    });
    try {
      if (choice == null) {
        subjects = await widget.repository.subjects();
      } else {
        final result = await widget.repository.load(choice);
        if (!result.valid) throw const FormatException();
        paper = result;
      }
    } on DiagnosisUnavailable {
      error = '查漏补缺服务尚未接入';
    } catch (_) {
      error = '加载失败，请重试';
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> confirmExit() async {
    final leave = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('放弃本次答题？'),
        content: const Text('退出后不会保留作答进度。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('继续答题'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认放弃'),
          ),
        ],
      ),
    );
    if (mounted && leave == true) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final active = paper != null && !finished;
    return PopScope<void>(
      canPop: !active,
      onPopInvokedWithResult: (popped, result) {
        if (!popped && active) confirmExit();
      },
      child: Scaffold(
        appBar: AppBar(leading: const BackButton(), title: const Text('查漏补缺')),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Tokens.tabletMax),
              child: loading
                  ? const Center(child: CircularProgressIndicator())
                  : SingleChildScrollView(
                      key: ValueKey((subject, index)),
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        spacing: 12,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: content(Theme.of(context)),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> content(ThemeData theme) {
    final exam = paper;
    final heading = theme.textTheme.titleLarge;
    if (error != null) {
      return [
        Text(error!, textAlign: TextAlign.center),
        FilledButton(onPressed: () => load(subject), child: const Text('重试')),
        if (subject != null)
          TextButton(
            onPressed: () => setState(() {
              subject = null;
              error = null;
            }),
            child: const Text('重新选科'),
          ),
      ];
    }
    if (exam == null) {
      return [
        Text('选择学科', style: heading),
        Text(
          subjects.isEmpty
              ? '暂无可选学科'
              : '完成 ${DiagnosisPaper.count} 道单选题，找出需要复习的知识点。',
        ),
        for (final name in subjects)
          OutlinedButton(onPressed: () => load(name), child: Text(name)),
      ];
    }
    final total = exam.questions.length;
    final credit = Text(
      'CC BY-NC 4.0 · ${exam.attribution}',
      style: theme.textTheme.bodySmall,
    );
    if (finished) {
      final correct =
          total - mistakes.values.fold(0, (sum, count) => sum + count);
      return [
        Text('$subject · 答对 $correct / $total 题', style: heading),
        Text('薄弱知识点', style: theme.textTheme.titleMedium),
        if (mistakes.isEmpty) const Text('全部答对，本次未发现薄弱点。'),
        for (final entry in mistakes.entries) ...[
          Text('${entry.key} · 错 ${entry.value} 题'),
          OutlinedButton(
            onPressed: () => widget.onExplain(entry.key),
            child: Text('让${widget.modelName}讲讲'),
          ),
        ],
        credit,
        FilledButton(
          onPressed: () => Navigator.maybePop(context),
          child: const Text('返回学习工具'),
        ),
      ];
    }
    final question = exam.questions[index];
    final answered = selected != null;
    return [
      Text('$subject · 第 ${index + 1} / $total 题'),
      LinearProgressIndicator(value: (index + (answered ? 1 : 0)) / total),
      AnswerBody(question.prompt, style: heading),
      for (final (number, option) in question.options.indexed)
        Card(
          margin: EdgeInsets.zero,
          child: ListTile(
            title: AnswerBody(option),
            selected: selected == number,
            trailing: answered && number == question.correctIndex
                ? Icon(Icons.check_circle, color: theme.colorScheme.primary)
                : selected == number
                ? Icon(Icons.cancel, color: theme.colorScheme.error)
                : null,
            onTap: answered
                ? null
                : () {
                    if (selected != null) return;
                    setState(() {
                      selected = number;
                      if (number != question.correctIndex) {
                        mistakes.update(
                          question.topic,
                          (count) => count + 1,
                          ifAbsent: () => 1,
                        );
                      }
                    });
                  },
          ),
        ),
      if (answered) ...[
        Text(selected == question.correctIndex ? '回答正确' : '回答错误，正确选项已标出'),
        FilledButton(
          onPressed: () {
            if (selected == null) return;
            setState(() {
              index++;
              selected = null;
            });
          },
          child: Text(index == total - 1 ? '查看结果' : '下一题'),
        ),
      ],
      credit,
    ];
  }
}
