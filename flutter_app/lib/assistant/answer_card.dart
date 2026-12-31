import 'dart:async';

import 'package:flutter/material.dart';

import '../formula/formula.dart';
import '../pdf/pdf_page.dart';
import '../platform/platform_adapter.dart';
import '../theme/glass.dart';
import '../theme/press_scale.dart';
import '../theme/tokens.dart';
import 'controller.dart';
import 'image_crop.dart';
import 'models.dart';
import 'physics_diagram.dart';
import 'physics_parser.dart';
import 'source_refs.dart';

// 原站对照：frontend/src/pages/Assistant.tsx AnswerCard（约 353–449 行）
// + frontend/src/styles.css .answer/.ans-refs/.ans-ref/.ans-ref-detail/
// .ans-actions/.cap-btn/.type-tools/.toast。数值逐项抄原站，深浅走
// Tokens.palette；原站没有的元素（模型名标题行、已核验、重试行等）不加。

const _ease = Cubic(0.32, 0.72, 0, 1);

/// 全站统一学科顺序：语文、数学、英语、物理、化学、生物（其后历史、地理、政治）。
const _subjects = ['语文', '数学', '英语', '物理', '化学', '生物', '历史', '地理', '政治'];

/// 原站 SUBJECT_ALIASES：书名别称思想政治／道德与法治 → 政治。
const _subjectAliases = <(String, String)>[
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

/// 原站 inferMistakeSubject：全部已核验引用的书名只认出一种科目才作默认，
/// 无引用、无法识别或多科冲突时返回 null（显示「请选择科目」）。
String? _inferSubject(List<VerifiedCitation> citations) {
  final found = <String>{};
  for (final citation in citations) {
    for (final (alias, subject) in _subjectAliases) {
      if (citation.book.contains(alias)) {
        found.add(subject);
        break;
      }
    }
  }
  return found.length == 1 ? found.single : null;
}

/// 无 PDF 引用详情（原站 refDetail）：结构化字段原样带入，
/// 缺失字段不补造。
typedef _RefDetail = KbCitation;

class AnswerCard extends StatefulWidget {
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
  State<AnswerCard> createState() => _AnswerCardState();
}

class _AnswerCardState extends State<AnswerCard> {
  _RefDetail? _detail;
  bool _candidatesOpen = false;

  OverlayEntry? _toastEntry;
  Timer? _toastTimer;

  /// 原站 Toast：fixed 底部深色药丸，2 秒消失（styles.css .toast）。
  void _toast(String message) {
    if (!mounted || message.isEmpty) return;
    _toastTimer?.cancel();
    _toastEntry?.remove();
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        left: 0,
        right: 0,
        bottom: Tokens.tabHeight + 28,
        child: Center(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: 1),
            duration: const Duration(milliseconds: 250),
            curve: _ease,
            builder: (_, value, child) => Opacity(
              opacity: value,
              child: Transform.translate(
                offset: Offset(0, 10 * (1 - value)),
                child: child,
              ),
            ),
            child: Container(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * .9,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              decoration: BoxDecoration(
                color: const Color.fromRGBO(15, 27, 45, .92),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14, color: Colors.white),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    _toastEntry = entry;
    Overlay.of(context).insert(entry);
    _toastTimer = Timer(const Duration(seconds: 2), () {
      entry.remove();
      if (_toastEntry == entry) _toastEntry = null;
    });
  }

  @override
  void dispose() {
    _toastTimer?.cancel();
    try {
      _toastEntry?.remove();
    } catch (_) {
      // Overlay 已先卸载时忽略，toast 本就随页面消失。
    }
    super.dispose();
  }

  void _openCitation(KbCitation citation) {
    final pdf = citation.pdf;
    if (pdf != null) {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PdfPage(
            title: citation.book,
            book: pdf,
            // 原站 openRef：书页>0 跳 page_start+off，前言跳第 1 页；
            // bookPage/lastBookPage 传查看器做双口径页码。
            initialPage: citation.page > 0 ? pdf.pdfPage(citation.page) : 1,
            bookPage: citation.page,
            lastBookPage: citation.lastBookPage,
          ),
        ),
      );
      return;
    }
    // 无 PDF：就地展开引用详情，不弹 AlertDialog（原站 refDetail）。
    setState(() => _detail = citation);
  }

  Future<void> _openSource(WebSource source) async {
    final uri = Uri.tryParse(source.url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      _toast('无法打开原文');
      return;
    }
    try {
      // platform_web 用 window.open(_blank, noopener,noreferrer)，即新标签。
      await widget.platform.openExternal(uri);
    } catch (_) {
      _toast('无法打开原文');
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.turn.state != ReplyState.streaming) return _buildCard(context);
    return ListenableBuilder(
      listenable: widget.chat.streamRevision,
      builder: (context, child) => _buildCard(context),
    );
  }

  Widget _buildCard(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final palette = Tokens.palette(context);
    final turn = widget.turn;
    final message = turn.message;
    final streaming = turn.state == ReplyState.streaming;
    final typing = turn.state == ReplyState.typing;
    // 信息来源拆分只在输出完成时（原站 !typing 才 splitWebSources）；
    // 打字机/流式中正文原样，完成后剥掉来源尾段单独成块。
    final split = (!streaming && !typing && message != null)
        ? splitWebSources(message.answer)
        : null;
    final shownAnswer = split?.body ?? turn.answer;
    // 原站信息来源只从正文末尾拆（Assistant.tsx:294-296）；仓储
    // 已拆过则 message.sources 有值，历史消息没拆时用这里拆的，
    // 不能把正文剥掉却把来源丢了。
    final webSources = (message?.sources.isNotEmpty ?? false)
        ? message!.sources
        : (split?.sources ?? const <WebSource>[]);
    // 相关知识点行从正文拆出单独渲染（原站 splitKnowledge +
    // .ans-know，Assistant.tsx:158-170/354）；流式/打字机中同样拆。
    final (:body, :know) = splitKnowledge(shownAnswer);
    final renderedBody = replaceSourceIds(body, message?.inlineRefs);
    // .ans-think 文案（Assistant.tsx:358/1451/1466-1470）：流式中
    // 显示 streamStatus 并带转圈；打字机中为空（TypeMsg 传 ""）；
    // 完成后显示已联网搜索/已查课本/备用模型回答/耗时拼接。
    final thinkText = streaming
        ? (turn.awaitingImage ? '' : turn.streamStatus)
        : (!typing ? message?.thinkText ?? '' : '');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        if (turn.question.isNotEmpty || turn.preview != null || message?.imageUrl != null)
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
                if (message?.imageUrl case final url?)
                  Container(
                    constraints: const BoxConstraints(maxHeight: 420),
                    margin: const EdgeInsets.only(bottom: 8),
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(10)),
                    foregroundDecoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: theme.brightness == Brightness.dark
                          ? const Color(0x1affffff) : const Color(0x1a000000)),
                    ),
                    child: Image.network(url, fit: BoxFit.contain, semanticLabel: '题目图片',
                        errorBuilder: (_, _, _) => const Text('题目图片')),
                  ),
                if (turn.question.isNotEmpty)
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
        // 原站 .m-card 是错题卡；回答随聊天长列表滚动，不逐条模糊。
        if (message?.userOnly != true)
        GlassSurface(
          tier: GlassTier.g2Pseudo,
          margin: EdgeInsets.zero,
          borderRadius: BorderRadius.circular(Tokens.radius),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: [
                for (final part in splitPhysicsDiagrams(
                  renderedBody,
                  streaming: streaming || typing,
                ))
                  if (part.diagram case final diagram?)
                    PhysicsDiagram(diagram)
                  else
                    AnswerBody(
                      part.text,
                      style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
                    ),
                if (streaming || typing)
                  const Align(alignment: Alignment.centerLeft, child: _Caret()),
                if (know.isNotEmpty) _KnowRow(know),
                if (thinkText.isNotEmpty)
                  _ThinkRow(thinkText, spinning: streaming),
                if (message != null && !typing) ...[
                  // 参考课本：一个块多行（原站 .ans-refs），不逐条单独盒。
                  if (message.citations.isNotEmpty)
                    _FadeUp(
                      child: _RefsBlock(
                        title: '参考课本',
                        icon: Icons.menu_book_outlined,
                        children: [
                          for (final citation in message.citations)
                            _RefRow(
                              book: citation.book,
                              loc: citation.loc,
                              noPdf: citation.pdf == null,
                              onTap: () => _openCitation(citation),
                            ),
                        ],
                      ),
                    ),
                  // 未核验候选：原站门控——无已核验引用且
                  // citationStatus=unverified 才折叠展示（Assistant.tsx:377）。
                  if (message.citations.isEmpty &&
                      message.citationStatus == 'unverified' &&
                      message.candidates.isNotEmpty)
                    _FadeUp(
                      child: _RefsBlock(
                        title: '检索候选材料（未确认引用）',
                        icon: Icons.menu_book_outlined,
                        titleExpanded: _candidatesOpen,
                        onTitleTap: () =>
                            setState(() => _candidatesOpen = !_candidatesOpen),
                        children: [
                          if (_candidatesOpen)
                            for (final candidate in message.candidates)
                              _RefRow(
                                book: candidate.book,
                                loc: candidate.loc,
                                noPdf: candidate.pdf == null,
                                onTap: () => _openCitation(candidate),
                              ),
                        ],
                      ),
                    ),
                  if (_detail case final detail?)
                    _FadeUp(
                      child: _RefDetailBlock(
                        detail: detail,
                        onClose: () => setState(() => _detail = null),
                      ),
                    ),
                  // 信息来源：和参考课本同一个块样式，行显示 URL 可点新标签。
                  if (webSources.isNotEmpty)
                    _FadeUp(
                      child: _RefsBlock(
                        title: '信息来源',
                        icon: Icons.search,
                        children: [
                          for (final source in webSources)
                            _RefRow(
                              url: source.url.isNotEmpty
                                  ? source.url
                                  : source.title,
                              onTap: () => _openSource(source),
                            ),
                        ],
                      ),
                    ),
                  _FadeUp(
                    child: _Actions(
                      chat: widget.chat,
                      message: message,
                      platform: widget.platform,
                      onToast: _toast,
                    ),
                  ),
                ] else if (typing) ...[
                  // 直接回答只在打字机中出现（原站 TypeMsg showSkip）；
                  // 点击跳过打字机显全文，引用/操作栏随之出现。
                  Align(
                    alignment: Alignment.centerLeft,
                    child: _CapButton(
                      label: '直接回答',
                      onTap: () => widget.chat.skipTyping(turn),
                    ),
                  ),
                ] else if (streaming) ...[
                  // 流式状态在上方 .ans-think 行（streamStatus）；
                  // 图片未传完时原站还没占回答位，这里保留上传提示。
                  // 流式中原站 showSkip=false，无直接回答按钮。
                  if (turn.awaitingImage)
                    Text('图片上传中…', style: TextStyle(color: palette.ink3)),
                ] else if (turn.error != null ||
                    turn.state == ReplyState.stopped)
                  // 错误态按原站：报错作为回答正文常驻显示，无重试行。
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      turn.error ?? '已停止接收回答。',
                      style: TextStyle(color: palette.ink, height: 1.6),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 原站 .fade-in：0.25s fadeUp（opacity + translateY 4px→0）。
class _FadeUp extends StatelessWidget {
  const _FadeUp({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: const Duration(milliseconds: 250),
    curve: _ease,
    builder: (_, value, child) => Opacity(
      opacity: value,
      child: Transform.translate(
        offset: Offset(0, 4 * (1 - value)),
        child: child,
      ),
    ),
    child: child,
  );
}

/// 原站 .ans-refs：padding12、border line、radius12、bg card、gap8；
/// 标题 .ans-refs-title：12px/700/ink3、图标 13、gap5、margin-bottom2。
class _RefsBlock extends StatelessWidget {
  const _RefsBlock({
    required this.title,
    required this.icon,
    required this.children,
    this.onTitleTap,
    this.titleExpanded,
  });

  final String title;
  final IconData icon;
  final List<Widget> children;
  final VoidCallback? onTitleTap;
  final bool? titleExpanded;

  @override
  Widget build(BuildContext context) {
    final palette = Tokens.palette(context);
    final titleRow = Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        spacing: 5,
        children: [
          Icon(icon, size: 13, color: palette.ink3),
          Flexible(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: palette.ink3,
              ),
            ),
          ),
        ],
      ),
    );
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.card,
        border: Border.all(color: palette.line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          if (onTitleTap != null)
            Semantics(
              button: true,
              expanded: titleExpanded,
              child: InkWell(
                onTap: onTitleTap,
                borderRadius: BorderRadius.circular(10),
                hoverColor: palette.blueSoft,
                splashColor: palette.blueSoft,
                highlightColor: palette.blueSoft,
                child: titleRow,
              ),
            )
          else
            titleRow,
          ...children,
        ],
      ),
    );
  }
}

/// 原站 .ans-ref：min-height44、padding10×12、radius10、gap10、
/// hover/active blue-soft；书名 15px/600/1.35/ink（最多两行），
/// 位置 12px/1.4/ink3，暂无 PDF 角标 11px/ink3/line 边/radius6，
/// chev 18px、opacity .8。信息来源行显示 .ans-ref-url（13px/1.5/blue-deep）。
class _RefRow extends StatelessWidget {
  const _RefRow({
    this.book,
    this.loc,
    this.url,
    this.noPdf = false,
    this.onTap,
  });

  final String? book;
  final String? loc;
  final String? url;
  final bool noPdf;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = Tokens.palette(context);
    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        hoverColor: palette.blueSoft,
        splashColor: palette.blueSoft,
        highlightColor: palette.blueSoft,
        child: Container(
          constraints: const BoxConstraints(minHeight: 44),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            spacing: 10,
            children: [
              Expanded(
                child: url != null
                    ? Text(
                        url!,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.5,
                          color: palette.blueDeep,
                        ),
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 4,
                        children: [
                          Text(
                            book ?? '',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w700,
                              height: 1.35,
                              color: palette.ink,
                            ),
                          ),
                          Text(
                            loc ?? '',
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.4,
                              color: palette.ink3,
                            ),
                          ),
                        ],
                      ),
              ),
              if (noPdf)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    border: Border.all(color: palette.line),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '暂无 PDF',
                    style: TextStyle(fontSize: 11, color: palette.ink3),
                  ),
                ),
              Icon(
                Icons.chevron_right,
                size: 18,
                color: palette.ink3.withValues(alpha: .8),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 原站 .ans-ref-detail：padding12、border line、radius12、bg card、
/// 13px/1.6/ink3；头行标题 700/ink + .mini-btn 关闭，
/// note「该书暂无原书 PDF」ink，行 gap2，只写实际携带字段。
class _RefDetailBlock extends StatelessWidget {
  const _RefDetailBlock({required this.detail, required this.onClose});

  final _RefDetail detail;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final palette = Tokens.palette(context);
    final style = TextStyle(fontSize: 13, height: 1.6, color: palette.ink3);
    // 旧构造 excerpt 位置串兼容：结构化章节/节为空时才拆 excerpt。
    var chapter = detail.chapter.trim();
    var section = detail.section.trim();
    if (chapter.isEmpty && section.isEmpty && detail.excerpt.isNotEmpty) {
      final parts = [
        for (final part in detail.excerpt.split('·'))
          if (part.trim().isNotEmpty &&
              !(part.trim().replaceAll(' ', '').startsWith('第') &&
                  part.trim().endsWith('页')))
            part.trim(),
      ];
      if (parts.isNotEmpty) chapter = parts.first;
      if (parts.length > 1) section = parts.skip(1).join(' · ');
    }
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.card,
        border: Border.all(color: palette.line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  '引用详情',
                  style: style.copyWith(
                    fontWeight: FontWeight.w700,
                    color: palette.ink,
                  ),
                ),
                PressScale(
                  scale: .94,
                  child: Material(
                    color: palette.card,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                      side: BorderSide(color: palette.line),
                    ),
                    child: InkWell(
                      onTap: onClose,
                      borderRadius: BorderRadius.circular(14),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        child: Text(
                          '关闭',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: palette.blueDeep,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              '该书暂无原书 PDF',
              style: style.copyWith(color: palette.ink),
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: [
              Text('书名：${detail.book}', style: style),
              if (chapter.isNotEmpty) Text('章节：$chapter', style: style),
              if (section.isNotEmpty) Text('节：$section', style: style),
              Text('页码：${detail.pageText}', style: style),
            ],
          ),
        ],
      ),
    );
  }
}

/// 原站 .ans-know（styles.css:432-437）：margin-top14（卡片列
/// spacing12 + 此处 2）、14px/ink2、flex wrap gap6；
/// b「相关知识点：」700/ink2，知识点 .k 蓝深 600、顿号分隔。
class _KnowRow extends StatelessWidget {
  const _KnowRow(this.know);

  final List<String> know;

  @override
  Widget build(BuildContext context) {
    final palette = Tokens.palette(context);
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            '相关知识点：',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: palette.ink2,
            ),
          ),
          for (var i = 0; i < know.length; i++)
            Text(
              i < know.length - 1 ? '${know[i]}、' : know[i],
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: palette.blueDeep,
              ),
            ),
        ],
      ),
    );
  }
}

/// 原站 .ans-think（styles.css:452）：margin-top10（卡片列
/// spacing12 近似）、12px/600/blue-deep；流式中带 .think-spin
/// 转圈（13×13、border2 blue-soft2、顶边 blue、spin .8s linear、
/// 文案前 6px，styles.css:454-456）。
class _ThinkRow extends StatelessWidget {
  const _ThinkRow(this.text, {required this.spinning});

  final String text;
  final bool spinning;

  @override
  Widget build(BuildContext context) {
    final palette = Tokens.palette(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (spinning) ...[
          const Padding(padding: EdgeInsets.only(top: 1), child: _ThinkSpin()),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: palette.blueDeep,
            ),
          ),
        ),
      ],
    );
  }
}

/// .think-spin 转圈：定时步进角度（不用无限 AnimationController，
/// 免得页面永不 settle）；.8s 一圈 linear。
class _ThinkSpin extends StatefulWidget {
  const _ThinkSpin();

  @override
  State<_ThinkSpin> createState() => _ThinkSpinState();
}

class _ThinkSpinState extends State<_ThinkSpin> {
  Timer? _timer;
  double _turns = 0;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (mounted) setState(() => _turns += 50 / 800);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = Tokens.palette(context);
    return Transform.rotate(
      angle: _turns * 6.283185307179586,
      child: CustomPaint(
        size: const Size.square(13),
        painter: _SpinPainter(palette.blueSoft2, palette.blue),
      ),
    );
  }
}

class _SpinPainter extends CustomPainter {
  const _SpinPainter(this.ring, this.top);

  final Color ring;
  final Color top;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = ring;
    canvas.drawArc(rect.deflate(1), 0, 6.283185307179586, false, paint);
    // border-top-color：顶部四分之一弧
    paint.color = top;
    canvas.drawArc(
      rect.deflate(1),
      -2.356194490192345,
      1.5707963267948966,
      false,
      paint,
    );
  }

  @override
  bool shouldRepaint(_SpinPainter old) => old.ring != ring || old.top != top;
}

/// 原站 .caret（styles.css:502-503）：2px 宽、1.1em 高、blue，
/// blink .9s steps(2) infinite（50% 处 opacity 0，即半周期亮
/// 半周期灭）。定时切换而非无限动画控制器，免得页面永不 settle。
class _Caret extends StatefulWidget {
  const _Caret();

  @override
  State<_Caret> createState() => _CaretState();
}

class _CaretState extends State<_Caret> {
  Timer? _timer;
  bool _visible = true;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 450), (_) {
      if (mounted) setState(() => _visible = !_visible);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final fontSize = Theme.of(context).textTheme.bodyLarge?.fontSize ?? 16;
    return Opacity(
      opacity: _visible ? 1 : 0,
      child: Container(
        width: 2,
        height: fontSize * 1.1,
        color: Tokens.palette(context).blue,
      ),
    );
  }
}

/// 原站 .cap-btn：gap6、border1.5、bg card、ink2、13px/600、
/// padding 8px 16px 8px 14px、radius18、图标14、按下 scale .93；
/// .liked 橙字橙边。
class _CapButton extends StatelessWidget {
  const _CapButton({
    required this.label,
    this.icon,
    this.liked = false,
    this.onTap,
  });

  final String label;
  final IconData? icon;
  final bool liked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = Tokens.palette(context);
    final color = liked ? Tokens.orange : palette.ink2;
    final button = Material(
      color: palette.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          width: 1.5,
          color: liked ? Tokens.orange : palette.edge,
        ),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 16, 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              if (icon != null) Icon(icon, size: 14, color: color),
              Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      enabled: onTap != null,
      child: onTap == null
          ? Opacity(opacity: .5, child: button)
          : PressScale(scale: .93, child: button),
    );
  }
}

/// 原站 .ans-actions：复制 / 分享 / 存入错题本 / 科目 select / 收藏，
/// flex gap10 wrap。toast 文案逐字照原站。
class _Actions extends StatefulWidget {
  const _Actions({
    required this.chat,
    required this.message,
    required this.platform,
    required this.onToast,
  });

  final AssistantController chat;
  final AssistantMessage message;
  final PlatformAdapter platform;
  final ValueChanged<String> onToast;

  @override
  State<_Actions> createState() => _ActionsState();
}

class _ActionsState extends State<_Actions> {
  bool _saving = false;
  bool _favBusy = false;
  bool _fav = false;
  bool _favTouched = false;
  String? _manualSubject;

  String get _subject =>
      _manualSubject ?? _inferSubject(widget.message.citations) ?? '请选择科目';

  @override
  void initState() {
    super.initState();
    // 从收藏打开的回答本就是已收藏；其余按原站 isFav 指纹查收藏列表。
    _fav = widget.chat.favoriteId != null;
    _checkFav();
  }

  String _fingerprint(String question, String answer) =>
      '$question@@${answer.length > 64 ? answer.substring(0, 64) : answer}';

  Future<void> _checkFav() async {
    try {
      final favs = await widget.chat.repository.favorites();
      final fp = _fingerprint(widget.message.question, widget.message.answer);
      final matched = favs.any(
        (fav) => _fingerprint(fav.message.question, fav.message.answer) == fp,
      );
      if (mounted && !_favTouched && matched != _fav) {
        setState(() => _fav = matched);
      }
    } catch (_) {
      // 查不到收藏状态不挡回答展示，保持未收藏态。
    }
  }

  Future<void> _copy() async {
    try {
      await widget.platform.copyText(widget.message.answer);
      if (mounted) widget.onToast('已复制');
    } catch (_) {
      if (mounted) widget.onToast('复制失败');
    }
  }

  Future<void> _share() async {
    try {
      await widget.platform.shareText(widget.message.answer);
      // 原站系统分享成功不提示。
    } catch (error) {
      // 用户取消（Web AbortError）不提示（原站 share catch 静默）；
      // 其余失败含 Web 无 navigator.share（TypeError）与原生
      // UnsupportedError，退回复制（原站 navigator.share 不存在分支）。
      if ('$error'.contains('AbortError')) return;
      try {
        await widget.platform.copyText(widget.message.answer);
        if (mounted) widget.onToast('已复制，去别处粘贴分享');
      } catch (_) {
        if (mounted) widget.onToast('分享失败');
      }
    }
  }

  Future<void> _saveMistake() async {
    if (_saving) return;
    // 未确认科目时不静默归科：先请用户选科目（原站 saveToMistakes）。
    if (_subject == '请选择科目') {
      widget.onToast('请先选择科目');
      return;
    }
    setState(() => _saving = true);
    try {
      final conversationId = widget.chat.conversationId;
      if (conversationId == null) throw AssistantFailure.failed;
      // 科目 select 当前值（手选优先、推断作默认）真正传入仓储。
      await widget.chat.repository.saveMistake(
        conversationId,
        widget.message.id,
        subject: _subject,
      );
      if (mounted) widget.onToast('已存入错题本');
    } on AssistantFailure catch (failure) {
      if (mounted) widget.onToast(failure.message);
    } catch (_) {
      if (mounted) widget.onToast('存入失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _favToggle() async {
    if (_favBusy) return;
    _favTouched = true;
    setState(() => _favBusy = true);
    try {
      if (!_fav) {
        await widget.chat.favorite(widget.message);
        if (mounted) {
          setState(() => _fav = true);
          widget.onToast('已收藏');
        }
      } else {
        // repository 无 toggle 接口：按指纹找到收藏 id 后 deleteFavorites。
        final favs = await widget.chat.repository.favorites();
        final fp = _fingerprint(widget.message.question, widget.message.answer);
        final ids = {
          for (final fav in favs)
            if (_fingerprint(fav.message.question, fav.message.answer) == fp)
              fav.id,
        };
        if (ids.isNotEmpty) {
          await widget.chat.repository.deleteFavorites(ids);
          widget.chat.libraryRevision++;
        }
        if (mounted) {
          setState(() => _fav = false);
          widget.onToast('已取消收藏');
        }
      }
    } on AssistantFailure catch (failure) {
      if (mounted) widget.onToast(failure.message);
    } catch (_) {
      if (mounted) widget.onToast('收藏失败');
    } finally {
      if (mounted) setState(() => _favBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = Tokens.palette(context);
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _CapButton(icon: Icons.copy_outlined, label: '复制', onTap: _copy),
        _CapButton(icon: Icons.ios_share, label: '分享', onTap: _share),
        Tooltip(
          // 原站 title={`科目：${mistakeSubject}`}（Assistant.tsx:431）。
          message: '科目：$_subject',
          child: _CapButton(
            icon: Icons.note_alt_outlined,
            label: _saving ? '存入中…' : '存入错题本',
            onTap: _saving ? null : _saveMistake,
          ),
        ),
        // 原站 select 内联样式：12px、border bd、radius6、padding2×4、bg/ink。
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          decoration: BoxDecoration(
            color: palette.bg,
            border: Border.all(color: palette.line),
            borderRadius: BorderRadius.circular(6),
          ),
          child: DropdownButton<String>(
            value: _subject,
            isDense: true,
            underline: const SizedBox.shrink(),
            borderRadius: BorderRadius.circular(6),
            dropdownColor: palette.solid,
            icon: Icon(Icons.arrow_drop_down, size: 16, color: palette.ink2),
            // DropdownButton 不合并 DefaultTextStyle，style 须自带
            // 字体与回退链，否则科目中文 tofu（截图实测）。
            style: TextStyle(
              fontFamily: 'NotoSansSC',
              fontFamilyFallback: const [
                'NotoSansIPA',
                'LinverseSymbols',
                'Roboto',
              ],
              fontSize: 12,
              color: palette.ink,
            ),
            items: [
              for (final subject in ['请选择科目', ..._subjects])
                DropdownMenuItem(value: subject, child: Text(subject)),
            ],
            onChanged: _saving
                ? null
                : (value) => setState(
                    () => _manualSubject = value == '请选择科目' ? null : value,
                  ),
          ),
        ),
        _CapButton(
          icon: Icons.favorite_border,
          label: _fav ? '已收藏' : '收藏',
          liked: _fav,
          onTap: _favBusy ? null : _favToggle,
        ),
      ],
    );
  }
}
