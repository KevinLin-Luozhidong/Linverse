import 'package:flutter/material.dart';

import '../formula/formula.dart';
import '../pdf/pdf_page.dart';
import '../platform/platform_adapter.dart';
import '../theme/tokens.dart';
import 'controller.dart';
import 'image_crop.dart';
import 'models.dart';
import 'physics_diagram.dart';
import 'physics_parser.dart';

class AnswerCard extends StatelessWidget {
  const AnswerCard({
    super.key,
    required this.turn,
    required this.chat,
    required this.platform,
  });

  final AssistantTurn turn;
  final AssistantController chat;
  final PlatformAdapter platform;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final message = turn.message;
    final answer = turn.answer;
    final retryable =
        !chat.streaming && !chat.switching && chat.turns.last == turn;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(left: 40),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: colors.primary,
              borderRadius: BorderRadius.circular(Tokens.radius)
                  .copyWith(bottomRight: const Radius.circular(4)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (turn.preview case final image?)
                  ImageThumbnail(image: image),
                Text(
                  turn.question,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: colors.onPrimary,
                  ),
                ),
              ],
            ),
          ),
        ),
        Card(
          margin: EdgeInsets.zero,
          elevation: 0,
          color: theme.brightness == Brightness.light
              ? Colors.white
              : colors.surfaceContainer,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Tokens.radius),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                Row(
                  spacing: 8,
                  children: [
                    Icon(Icons.auto_awesome, size: 18, color: colors.primary),
                    Expanded(
                      child: Text(
                        turn.modelName,
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                  ],
                ),
                for (final part in splitPhysicsDiagrams(
                  answer,
                  streaming: turn.state == ReplyState.streaming,
                ))
                  if (part.diagram case final diagram?)
                    PhysicsDiagram(diagram)
                  else
                    AnswerBody(
                      part.text,
                      style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
                    ),
                if (message != null) ...[
                  for (final citation in message.citations)
                    _Reference(
                      title: '参考课本',
                      icon: Icons.menu_book_rounded,
                      verified: true,
                      onTap: () => _openCitation(context, citation),
                      children: [
                        Text(
                          '${citation.book} · 第 ${citation.page} 页',
                          style: theme.textTheme.titleSmall,
                        ),
                        Text(citation.excerpt),
                      ],
                    ),
                  if (message.candidates.isNotEmpty)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text('未确认候选（${message.candidates.length}）'),
                      subtitle: const Text('尚未核验，不作为课本引用'),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      expandedAlignment: Alignment.centerLeft,
                      children: [
                        for (final candidate in message.candidates) ...[
                          Text(
                            candidate.title,
                            style: theme.textTheme.titleSmall,
                          ),
                          Text(candidate.excerpt),
                          const SizedBox(height: 8),
                        ],
                      ],
                    ),
                  if (message.sources.isNotEmpty)
                    _Reference(
                      title: '信息来源',
                      icon: Icons.public,
                      children: [
                        for (final source in message.sources) ...[
                          Text(source.title, style: theme.textTheme.titleSmall),
                          Text(source.url, style: theme.textTheme.bodySmall),
                        ],
                      ],
                    ),
                  const Divider(height: 1),
                  _Actions(chat: chat, message: message, platform: platform),
                ] else if (turn.state == ReplyState.streaming)
                  Text(
                    turn.awaitingImage ? '图片上传中…' : '正在回答…',
                    style: TextStyle(color: colors.onSurfaceVariant),
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          liveRegion: true,
                          child: Text(
                            turn.awaitingImage && turn.error != null
                                ? '图片发送失败，已保留。${turn.error}'
                                : turn.error ?? '已停止接收回答。',
                            style: TextStyle(
                              color: turn.error == null
                                  ? colors.onSurfaceVariant
                                  : colors.error,
                            ),
                          ),
                        ),
                      ),
                      if (retryable)
                        TextButton.icon(
                          icon: const Icon(Icons.refresh),
                          label: const Text('重试'),
                          onPressed: () => chat.retry(turn),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

void _openCitation(BuildContext context, VerifiedCitation citation) {
  final pdf = citation.pdf;
  if (pdf != null) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PdfPage(
          title: citation.book,
          book: pdf,
          initialPage: pdf.pdfPage(citation.page),
        ),
      ),
    );
    return;
  }
  showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('引用详情'),
      scrollable: true,
      content: SelectableText(
        '${citation.book} · 第 ${citation.page} 页\n\n${citation.excerpt}\n\n暂无可查看的 PDF。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    ),
  );
}

class _Reference extends StatelessWidget {
  const _Reference({
    required this.title,
    required this.icon,
    required this.children,
    this.verified = false,
    this.onTap,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;
  final bool verified;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: colors.primary.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            Row(
              spacing: 6,
              children: [
                Icon(icon, size: 18, color: colors.primary),
                Text(
                  title,
                  style: TextStyle(
                    color: colors.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (verified) ...[
                  const Spacer(),
                  const Text('已核验'),
                  const Icon(Icons.chevron_right),
                ],
              ],
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _Actions extends StatefulWidget {
  const _Actions({
    required this.chat,
    required this.message,
    required this.platform,
  });

  final AssistantController chat;
  final AssistantMessage message;
  final PlatformAdapter platform;

  @override
  State<_Actions> createState() => _ActionsState();
}

class _ActionsState extends State<_Actions> {
  bool busy = false;
  String? notice;

  Future<void> run(
    String label,
    Future<void> Function() action,
    String success,
  ) async {
    setState(() => busy = true);
    String text;
    try {
      await action();
      text = success;
    } on UnsupportedError {
      text = '$label功能尚未接入。';
    } on AssistantFailure catch (failure) {
      text = failure.message;
    } catch (_) {
      text = '$label没成功，请稍后重试。';
    }
    if (mounted) {
      setState(() {
        busy = false;
        notice = text;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final chat = widget.chat;
    final message = widget.message;
    final platform = widget.platform;
    Widget button(IconData icon, String label, VoidCallback? action) =>
        TextButton.icon(
          icon: Icon(icon, size: 18),
          label: Text(label),
          onPressed: busy || chat.switching ? null : action,
        );

    return Wrap(
      children: [
        if (notice != null)
          SizedBox(
            width: double.infinity,
            child: Semantics(liveRegion: true, child: Text(notice!)),
          ),
        button(
          Icons.copy_rounded,
          '复制',
          () => run('复制', () => platform.copyText(message.answer), '已复制。'),
        ),
        button(
          Icons.ios_share,
          '分享',
          () => run('分享', () => platform.shareText(message.answer), '已打开分享。'),
        ),
        button(
          Icons.bookmark_outline,
          '收藏',
          () => run('收藏', () => chat.favorite(message), '已收藏。'),
        ),
        button(
          Icons.edit_note,
          '存错题',
          () => run(
            '存错题',
            () => chat.repository.saveMistake(chat.conversationId!, message.id),
            '已存入错题。',
          ),
        ),
        button(
          Icons.bolt_outlined,
          '直接回答',
          chat.streaming
              ? null
              : () => chat.send(message.question, directAnswerTo: message.id),
        ),
      ],
    );
  }
}
