import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../briefing/briefing_page.dart';
import '../briefing/repository.dart';
import '../platform/image_attachment.dart';
import '../platform/native_text_field.dart';
import '../pdf/pdf_page.dart';
import '../platform/platform_adapter.dart';
import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/glass_input.dart';
import '../theme/glow_follow.dart';
import '../theme/tokens.dart';
import 'answer_card.dart';
import 'controller.dart';
import 'image_crop.dart';
import 'library_pane.dart';
import 'model_menu.dart';
import 'models.dart';
import 'repository.dart';
import 'symbol_keyboard.dart';

class AssistantPage extends StatefulWidget {
  const AssistantPage({
    super.key,
    this.repository = const UnavailableAssistantRepository(),
    this.briefingRepository = const UnavailableBriefingRepository(),
    this.platform = const PlatformAdapter(),
    this.model,
    this.active = true,
    this.explanationTopic,
    this.initialItem,
    this.unmasteredCount = 0,
    this.onQuiz,
    this.unmasteredLoader,
    this.quizLoader,
    this.bottomNavigationBar,
    this.viewportWidth,
  });

  final AssistantRepository repository;
  final BriefingRepository briefingRepository;
  final PlatformAdapter platform;
  final ValueNotifier<ModelOption>? model;
  final bool active;
  final String? explanationTopic;
  final LibraryItem? initialItem;
  final int unmasteredCount;
  final VoidCallback? onQuiz;

  /// 生产接线（原站 getStats/listMistakes）：空会话时刷新未掌握数，
  /// 点错题条取最多 5 道未掌握拼出题问题；返回 null=没有未掌握。
  final Future<int> Function()? unmasteredLoader;
  final Future<String?> Function()? quizLoader;
  final Widget? bottomNavigationBar;

  /// 视口宽（shell 传入，与 shell 桌面断点同一数据源）：断点按
  /// 视口判而非本页剩余宽；独立使用时不传、退回自身约束宽。
  final double? viewportWidth;

  @override
  State<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends State<AssistantPage> {
  final scaffold = GlobalKey<ScaffoldState>();
  final input = TextEditingController();
  final localModel = ValueNotifier(builtInModels.options.first);
  final scroll = ScrollController(keepScrollOffset: false);
  late AssistantController chat;
  late Future<List<ModelOption>> personal;

  Future<List<ModelOption>> _loadPersonal() async {
    try {
      return await widget.repository.myModels();
    } catch (_) {
      return const <ModelOption>[];
    }
  }
  bool sidebar = true;
  bool symbols = false;
  bool scrollScheduled = false;
  AssistantTurn? lastTurn;
  ImageAttachment? attachment;
  bool picking = false;
  // 原站 builtinLoaded/builtinAvailable/gptAvailable（Assistant.tsx
  // 569-605）：null=还没查到；查失败也算 loaded（显未填 Key 胶囊），
  // 3 秒/8 秒各补查一次。
  ModelAvailability? availability;
  bool availabilityLoaded = false;
  Timer? availabilityTimer;
  int availabilityGeneration = 0;
  OverlayEntry? toastEntry;
  Timer? toastTimer;
  int? loadedUnmastered;
  bool quizBusy = false;
  int draftId = 0;

  void clearDraft() {
    draftId++;
    picking = false;
    attachment = null;
    input.clear();
  }

  // 原站 Toast（styles.css .toast）：底部深色药丸 2 秒消失，
  // 图片/错题/会话失败都走它，不在输入区常驻红字。
  void toast(String message) {
    if (!mounted || message.isEmpty) return;
    toastTimer?.cancel();
    toastEntry?.remove();
    final entry = OverlayEntry(
      builder: (context) => Positioned(
        left: 0,
        right: 0,
        bottom: Tokens.tabHeight + 28,
        child: Center(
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
    );
    toastEntry = entry;
    Overlay.of(context).insert(entry);
    toastTimer = Timer(const Duration(seconds: 2), () {
      entry.remove();
      if (toastEntry == entry) toastEntry = null;
    });
  }

  Future<void> pick() async {
    // 原站 cam-btn 只在 uploading 时禁用（Assistant.tsx:1494），
    // 发送/切换中照样能选图。
    if (picking) {
      return;
    }
    FocusScope.of(context).unfocus();
    blurNativeInputs('assistant');
    final current = draftId;
    setState(() => picking = true);
    String? problem;
    try {
      final file = await widget.platform.pickFile();
      if (!mounted || current != draftId || file == null) {
        return;
      }
      final image = ImageAttachment.fromFile(file);
      final result = await cropAttachment(context, image);
      if (mounted && current == draftId && result != null) {
        attachment = result;
      }
    } on ImageProblem catch (error) {
      problem = error.message;
    } on UnsupportedError {
      problem = '当前平台尚未接入拍照或选图。';
    } catch (_) {
      problem = '没能读取图片，请重新选择。';
    } finally {
      if (mounted && current == draftId) {
        setState(() {
          picking = false;
        });
        // 原站 onPickImage 失败走 toast（Assistant.tsx:879-906）。
        if (problem != null) toast(problem);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    final topic = widget.explanationTopic;
    // 查漏补缺传来的是原站 askGpt 完整问题，原样预填；裸知识点才加前缀。
    if (topic != null) {
      input.text = topic.startsWith('请按教材讲解知识点：') ? topic : '请讲讲$topic';
    }
    connect();
    refreshUnmastered();
    if (widget.initialItem case final item?) {
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        try {
          await chat.open(item);
        } catch (_) {
          // 原站 openConv 失败 toast 加载失败（Assistant.tsx:771）。
          if (mounted) toast('加载失败');
        }
      });
    }
  }

  void connect() {
    chat = AssistantController(
      widget.repository,
      selection: widget.model ?? localModel,
      onToast: toast,
      onRestore: (question, image) {
        if (question != null && input.text.isEmpty) {
          input.value = TextEditingValue(
            text: question,
            selection: TextSelection.collapsed(offset: question.length),
          );
        }
        attachment ??= image;
      },
    )..addListener(changed);
    chat.streamRevision.addListener(followStream);
    personal = _loadPersonal();
    availability = null;
    availabilityLoaded = false;
    loadAvailability(0);
  }

  // 原站 refreshBuiltin + 失败重试（Assistant.tsx:578-605）：
  // 成功不重试，失败 3 秒、再 5 秒各补一次。
  void loadAvailability(int attempt) {
    availabilityTimer?.cancel();
    final generation = ++availabilityGeneration;
    final repo = widget.repository;
    Future.sync(repo.availability).then(
      (value) {
        if (!mounted || generation != availabilityGeneration) return;
        chat.webSearchAvailable = value.searchAvailable;
        setState(() {
          availability = value;
          availabilityLoaded = true;
        });
      },
      onError: (_) {
        if (!mounted || generation != availabilityGeneration) return;
        chat.webSearchAvailable = false;
        setState(() => availabilityLoaded = true);
        if (attempt < 2) {
          availabilityTimer?.cancel();
          availabilityTimer = Timer(
            Duration(seconds: attempt == 0 ? 3 : 5),
            () {
              if (mounted && repo == widget.repository) {
                loadAvailability(attempt + 1);
              }
            },
          );
        }
      },
    );
  }

  @override
  void didUpdateWidget(AssistantPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      chat.dispose();
      clearDraft();
      connect();
    } else if (widget.active && !oldWidget.active) {
      personal = _loadPersonal();
      loadAvailability(0);
    }
  }

  @override
  void dispose() {
    availabilityTimer?.cancel();
    toastTimer?.cancel();
    try {
      toastEntry?.remove();
    } catch (_) {}
    chat.dispose();
    input.dispose();
    localModel.dispose();
    scroll.dispose();
    super.dispose();
  }

  void changed() {
    final next = chat.turns.lastOrNull;
    followStream();
    setState(() => lastTurn = next);
    if (chat.turns.isEmpty) refreshUnmastered();
  }

  void followStream() {
    final next = chat.turns.lastOrNull;
    final following = scroll.hasClients && scroll.position.extentAfter < 64;
    if (!scrollScheduled && (lastTurn != next || following)) {
      scrollScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        scrollScheduled = false;
        if (mounted && scroll.hasClients) {
          scroll.jumpTo(scroll.position.maxScrollExtent);
        }
      });
    }
  }

  void refreshUnmastered() {
    final loader = widget.unmasteredLoader;
    if (loader == null) return;
    loader().then((count) {
      if (mounted) setState(() => loadedUnmastered = count < 0 ? 0 : count);
    }, onError: (_) {});
  }

  Future<void> startQuiz() async {
    final loader = widget.quizLoader;
    if (loader == null || quizBusy || chat.streaming || chat.switching) {
      return;
    }
    setState(() => quizBusy = true);
    try {
      final question = await loader();
      if (!mounted) return;
      if (question == null) {
        setState(() => loadedUnmastered = 0);
        toast('没有未掌握的错题了');
        return;
      }
      setState(() => symbols = false);
      clearDraft();
      chat.send(question);
    } catch (_) {
      toast('取错题失败');
    } finally {
      if (mounted) setState(() => quizBusy = false);
    }
  }

  void send() {
    if (picking ||
        (input.text.trim().isEmpty && attachment == null) ||
        chat.switching ||
        chat.streaming) {
      return;
    }
    final question = input.text.trim().isEmpty
        ? '请讲讲这张图里的题目'
        : input.text.trim();
    final image = attachment;
    setState(() => symbols = false);
    clearDraft();
    chat.send(question, attachment: image);
    FocusScope.of(context).unfocus();
    blurNativeInputs('assistant');
  }

  Widget conversation(bool desktop, AsyncSnapshot<List<ModelOption>> models) {
    final colors = Tokens.palette(context);
    return Column(
      children: [
        GlassBar(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Row(
              spacing: 10,
              children: [
                IconButton(
                  style: IconButton.styleFrom(
                    fixedSize: const Size.square(40),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  tooltip: desktop && sidebar ? '收起会话栏' : '打开会话栏',
                  onPressed: () {
                    FocusScope.of(context).unfocus();
                    blurNativeInputs('assistant');
                    if (desktop) {
                      setState(() => sidebar = !sidebar);
                    } else {
                      scaffold.currentState!.openDrawer();
                    }
                  },
                  icon: Icon(Icons.menu, size: 22, color: colors.ink),
                ),
                Flexible(
                  child: ValueListenableBuilder(
                    valueListenable: chat.selection!,
                    builder: (context, model, child) => ModelMenu(
                      active: widget.active,
                      onOpen: () {
                        final refreshed = _loadPersonal();
                        setState(() {
                          personal = refreshed;
                        });
                        if (!(availability?.builtinAvailable ?? false) ||
                            availability!.builtinLabel.isEmpty) {
                          loadAvailability(0);
                        }
                      },
                      chat: chat,
                      personal: models,
                      availability: availability,
                    ),
                  ),
                ),
                // 原站 statusCap（Assistant.tsx:1180-1182）：当前模型
                // 没填 Key 且内置没配好才显「未填 Key」橙胶囊。
                ValueListenableBuilder(
                  valueListenable: chat.selection!,
                  builder: (context, model, child) {
                    final show =
                        availabilityLoaded &&
                        !(availability?.builtinAvailable ?? false) &&
                        !(availability?.keyedModels.contains(model.id) ??
                            false);
                    if (!show) return const SizedBox.shrink();
                    return Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: const Color.fromRGBO(245, 158, 11, .16),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Text(
                        '未填 Key',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: Tokens.orange,
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        ValueListenableBuilder(
          valueListenable: chat.selection!,
          builder: (context, model, child) {
            // 原站提示行（Assistant.tsx:1285-1295）：GPT 可用且选
            // GPT 显 GPT 行；否则当前模型没填 Key 且内置可用显
            // 「当前用内置{label}回答」——选自填模型没填 Key 也显，
            // 因为实际走内置。
            final avail = availability;
            final String? hint;
            if (model.id == 'gpt' && (avail?.gptAvailable ?? false)) {
              hint = '当前用 GPT 回答，不用填 Key';
            } else if (availabilityLoaded &&
                (avail?.builtinAvailable ?? false) &&
                (avail?.builtinLabel.isNotEmpty ?? false) &&
                !(avail?.keyedModels.contains(model.id) ?? false)) {
              hint = '当前用内置${avail!.builtinLabel}回答，不用填 Key';
            } else {
              hint = null;
            }
            if (hint == null) return const SizedBox.shrink();
            return Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: Text(
                  hint,
                  style: TextStyle(fontSize: 12, color: colors.ink2),
                ),
              ),
            );
          },
        ),
        BriefingPage.strip(repository: widget.briefingRepository),
        Expanded(child: LayoutBuilder(builder: chatBody)),
      ],
    );
  }

  Widget chatBody(BuildContext context, BoxConstraints bounds) {
    return Column(
      children: [
        Expanded(
          child: chat.turns.isEmpty
              ? _Welcome(
                  unmasteredCount: loadedUnmastered ?? widget.unmasteredCount,
                  onQuiz: chat.switching || chat.streaming || quizBusy
                      ? null
                      : widget.quizLoader != null
                      ? startQuiz
                      : widget.onQuiz,
                  suggest: (question) {
                    // 原站 send 忙时直接 return、不动输入框
                    // （Assistant.tsx:933）；先挡住免得草稿被快捷卡覆盖。
                    if (chat.streaming || chat.switching || picking) return;
                    input.value = TextEditingValue(
                      text: question,
                      selection: TextSelection.collapsed(
                        offset: question.length,
                      ),
                    );
                    send();
                  },
                )
              : ListView.separated(
                  controller: scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
                  itemCount: chat.turns.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(height: 18),
                  itemBuilder: (context, index) {
                    final turn = chat.turns[index];
                    return AnswerCard(
                      key: ObjectKey(turn),
                      turn: turn,
                      chat: chat,
                      platform: widget.platform,
                    );
                  },
                ),
        ),
        GlassBar(
          topBorder: true,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: bounds.maxHeight),
            child: SingleChildScrollView(
              primary: false,
              child: _Composer(
                chat: chat,
                input: input,
                send: picking ? null : send,
                pick: picking ? null : pick,
                picking: picking,
                attachment: attachment,
                remove: () => setState(() => attachment = null),
                symbols: symbols,
                // 原站符号盘开时输入框仍可编辑、插入光标处
                // （MathKeyboard pointerdown 不丢焦点），不开盘就收键盘。
                toggle: () => setState(() => symbols = !symbols),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: layout);

  Widget layout(BuildContext context, BoxConstraints constraints) {
    // 断点按视口宽（原站 CSS 媒体查询口径），不按本页剩余宽：
    // shell 边栏在页外占 240，1024–1263 宽若按剩余宽判会误入
    // 手机抽屉模式、会话栏消失，切换时整页布局跳变撕裂。
    final viewportWidth = widget.viewportWidth ?? constraints.maxWidth;
    final desktop = viewportWidth >= Tokens.desktop;
    final pane = LibraryPane(
      chat: chat,
      onToast: toast,
      onClose: desktop ? null : () => scaffold.currentState!.closeDrawer(),
    );
    return Scaffold(
      key: scaffold,
      // 透明底：背景光晕只由 shell 一层 GlassBackground 提供
      // （原站 body::before 全屏一层）。旧版不透明底 + 页内再叠
      // 一层光晕，切页时整宽渐变+玻璃 blur 同帧重栅格易撕裂，
      // 且光晕位置与工具/个人页不一致。
      backgroundColor: Colors.transparent,
      drawer: desktop
          ? null
          : Drawer(
              width: 300,
              shape: const RoundedRectangleBorder(),
              backgroundColor: Colors.transparent,
              child: SafeArea(child: pane),
            ),
      bottomNavigationBar: widget.bottomNavigationBar,
      body: SafeArea(
        child: Row(
          children: [
            if (desktop && sidebar) ...[
              // 会话栏 G3 大面积 blur 与会话列重绘隔离：栏内
              // hover/滚动不连带顶栏/输入栏玻璃重栅格，反之亦然。
              RepaintBoundary(child: SizedBox(width: 288, child: pane)),
              const VerticalDivider(width: 1),
            ],
            Expanded(
              child: RepaintBoundary(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 840),
                    child: FutureBuilder(
                      key: ObjectKey(chat),
                      future: personal,
                      builder: (context, models) =>
                          conversation(desktop, models),
                    ),
                  ),
                ),
              ),
            ),
            // 原站 1440px 右侧引用栏（Assistant.tsx:1184-1194,
            // 1559-1578）：最近一条带核验引用回答的参考课本，
            // 无引用整栏不渲染；无 PDF 行禁用标暂无 PDF。
            // 1440/18vw 同为视口口径（styles.css 媒体查询）。
            if (viewportWidth >= 1440) ...[
              if (refRailRefs() case final refs when refs.isNotEmpty)
                SizedBox(
                  width: (viewportWidth * .18).clamp(240.0, 280.0),
                  child: _RefRail(refs: refs),
                ),
            ],
          ],
        ),
      ),
    );
  }

  List<KbCitation> refRailRefs() {
    for (final turn in chat.turns.reversed) {
      final citations = turn.message?.citations ?? const <KbCitation>[];
      if (citations.isEmpty) continue;
      final seen = <String>{};
      return [
        for (final c in citations)
          if (seen.add(
            '${c.book}|${c.chapter}|${c.section}|${c.page}|${c.effectivePageEnd}',
          ))
            c,
      ];
    }
    return const [];
  }
}

/// 原站 .ref-rail（styles.css:1985-1998）：宽 clamp(240,18vw,280)、
/// 左边线、padding16/12、标题 13/800 ink2、行 padding10、
/// 无 PDF 禁用 opacity.75。
class _RefRail extends StatelessWidget {
  const _RefRail({required this.refs});

  final List<KbCitation> refs;

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Container(
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: colors.line)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 4,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 10),
              child: Row(
                spacing: 6,
                children: [
                  Icon(Icons.menu_book_outlined, size: 14, color: colors.ink2),
                  Text(
                    '参考课本',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                      color: colors.ink2,
                    ),
                  ),
                ],
              ),
            ),
            for (final ref in refs)
              Opacity(
                opacity: ref.pdf == null ? .75 : 1,
                child: InkWell(
                  onTap: ref.pdf == null
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => PdfPage(
                              title: ref.book,
                              book: ref.pdf!,
                              initialPage: ref.page > 0
                                  ? ref.pdf!.pdfPage(ref.page)
                                  : 1,
                              bookPage: ref.page,
                              lastBookPage: ref.lastBookPage,
                            ),
                          ),
                        ),
                  borderRadius: BorderRadius.circular(10),
                  hoverColor: colors.blueSoft,
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(
                      spacing: 10,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: 4,
                            children: [
                              Text(
                                ref.book,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w700,
                                  height: 1.35,
                                  color: colors.ink,
                                ),
                              ),
                              Text(
                                ref.loc,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.4,
                                  color: colors.ink3,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (ref.pdf == null)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              border: Border.all(color: colors.line),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              '暂无 PDF',
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.ink3,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Sparkle extends CustomPainter {
  const _Sparkle();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    canvas.translate(12, 12);
    final stroke = Paint()
      ..color = Colors.white
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (var quarter = 0; quarter < 4; quarter++) {
      canvas.drawLine(const Offset(0, -9), const Offset(0, -5), stroke);
      canvas.drawLine(const Offset(-6, -6), const Offset(-3.5, -3.5), stroke);
      canvas.rotate(math.pi / 2);
    }
  }

  @override
  bool shouldRepaint(_Sparkle oldDelegate) => false;
}

class _Welcome extends StatelessWidget {
  const _Welcome({
    required this.suggest,
    required this.unmasteredCount,
    required this.onQuiz,
  });

  final ValueChanged<String> suggest;
  final int unmasteredCount;
  final VoidCallback? onQuiz;

  static const cards = [
    (
      label: '集合的定义是什么',
      question: '集合的定义是什么',
      icon: Icons.menu_book_outlined,
      gradient: [Color(0xff38bdf8), Color(0xff2563eb)],
    ),
    (
      label: '牛顿第一定律是什么',
      question: '牛顿第一定律是什么',
      icon: Icons.adjust,
      gradient: [Color(0xffa78bfa), Color(0xff7c3aed)],
    ),
    (
      label: 'demand 的音标',
      question: 'demand 的音标是什么',
      icon: Icons.book_outlined,
      gradient: [Color(0xfffbbf24), Color(0xfff97316)],
    ),
    (
      label: '《阿房宫赋》讲了什么',
      question: '《阿房宫赋》讲了什么',
      icon: Icons.note_alt_outlined,
      gradient: [Color(0xff34d399), Color(0xff059669)],
    ),
  ];

  Widget card(GlassPalette colors, int index) {
    final item = cards[index];
    final radius = BorderRadius.circular(Tokens.radius);
    return Expanded(
      child: PressScale(
        scale: .97,
        child: GlowFollow(
          borderRadius: radius,
          child: Container(
            decoration: BoxDecoration(
              color: colors.card,
              borderRadius: radius,
              border: Border.all(color: colors.line),
              boxShadow: const [
                BoxShadow(
                  offset: Offset(0, 4),
                  blurRadius: 14,
                  color: Color.fromRGBO(31, 64, 140, .08),
                ),
              ],
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: radius,
                onTap: () => suggest(item.question),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
                  child: Row(
                    spacing: 10,
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(10),
                          gradient: Tokens.gradient140(item.gradient),
                        ),
                        child: Icon(item.icon, size: 16, color: Colors.white),
                      ),
                      Expanded(
                        child: Text(
                          item.label,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colors.ink,
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            children: [
              Container(
                width: 88,
                height: 88,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: Tokens.gradient140(const [
                    Color(0xff38bdf8),
                    Color(0xff3b82f6),
                    Color(0xff8b5cf6),
                    Color(0xffd946ef),
                  ], orb: true),
                  boxShadow: const [
                    BoxShadow(
                      offset: Offset(0, 12),
                      blurRadius: 30,
                      color: Color.fromRGBO(99, 102, 241, .35),
                    ),
                  ],
                ),
                foregroundDecoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    center: Alignment(-.36, -.48),
                    radius: .422,
                    colors: [
                      Color.fromRGBO(255, 255, 255, .85),
                      Color(0x00ffffff),
                    ],
                  ),
                ),
                child: const CustomPaint(
                  size: Size.square(34),
                  painter: _Sparkle(),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                '随时问问题',
                style: TextStyle(
                  color: colors.ink,
                  fontSize: 21,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '打字问或拍照问，我会按考试的规矩一步步讲',
                textAlign: TextAlign.center,
                style: TextStyle(color: colors.ink2, fontSize: 14, height: 1.7),
              ),
              const SizedBox(height: 22),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  spacing: 10,
                  children: [
                    for (var index = 0; index < cards.length; index += 2)
                      IntrinsicHeight(
                        child: Row(
                          spacing: 10,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            card(colors, index),
                            card(colors, index + 1),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              if (unmasteredCount > 0) ...[
                const SizedBox(height: 18),
                Opacity(
                  opacity: onQuiz == null ? .6 : 1,
                  child: Material(
                    color: const Color.fromRGBO(37, 99, 235, .08),
                    borderRadius: BorderRadius.circular(Tokens.radius),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: onQuiz,
                      child: Container(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(Tokens.radius),
                          border: Border.all(
                            color: const Color.fromRGBO(37, 99, 235, .25),
                          ),
                        ),
                        padding: const EdgeInsets.fromLTRB(12, 12, 14, 12),
                        child: Row(
                          spacing: 8,
                          children: [
                            Icon(Icons.adjust, size: 16, color: colors.blue),
                            Expanded(
                              child: Text(
                                '你有 $unmasteredCount 道未掌握错题，要让 AI 出题考你吗？',
                                style: TextStyle(
                                  color: colors.blue,
                                  fontSize: 14,
                                  height: 1.6,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.chat,
    required this.input,
    required this.send,
    required this.pick,
    required this.picking,
    required this.attachment,
    required this.remove,
    required this.symbols,
    required this.toggle,
  });

  final AssistantController chat;
  final TextEditingController input;
  final VoidCallback? send;
  final VoidCallback? pick;
  final bool picking;
  final ImageAttachment? attachment;
  final VoidCallback remove;
  final bool symbols;
  final VoidCallback toggle;

  bool get _nativeFocused => nativeInputFocused('assistant', 'question');

  Widget _composerBox({
    required BorderRadius glassBorderRadius,
    required Widget Function(ValueChanged<bool>?) builder,
  }) {
    if (!usesNativeInputs) {
      return GlassInput(borderRadius: glassBorderRadius, child: builder(null));
    }
    return StatefulBuilder(
      builder: (context, setState) => DecoratedBox(
        decoration: glassInputDecoration(
          context,
          focused: _nativeFocused,
          borderRadius: glassBorderRadius,
        ),
        child: Stack(
          children: [
            builder((_) => setState(() {})),
            Positioned.fill(
              child: ClipRRect(
                borderRadius: glassBorderRadius,
                child: const Align(
                  alignment: Alignment.topCenter,
                  child: SizedBox(
                    width: double.infinity,
                    child: GlassInputInset(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final round = IconButton.styleFrom(
      fixedSize: const Size.square(40),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: EdgeInsets.zero,
      backgroundColor: colors.blue,
      disabledBackgroundColor: colors.blue,
      foregroundColor: Colors.white,
      disabledForegroundColor: Colors.white,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (attachment case final image?)
            Align(
              alignment: Alignment.centerLeft,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  if (image.preview case final preview?)
                    ImageThumbnail(image: preview)
                  else
                    const Icon(Icons.image_outlined, size: 56),
                  Positioned(
                    top: -8,
                    right: -8,
                    child: IconButton(
                      tooltip: '移除图片',
                      onPressed: remove,
                      icon: const Icon(Icons.close, size: 16),
                      style: IconButton.styleFrom(
                        fixedSize: const Size.square(24),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: EdgeInsets.zero,
                        backgroundColor: colors.card,
                        side: BorderSide(color: colors.line),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (symbols)
            SymbolKeyboard(
              input: input,
              close: toggle,
              isNativeFocused: () => _nativeFocused,
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: 10,
            children: [
              DecoratedBox(
                decoration: const BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      offset: Offset(0, 4),
                      blurRadius: 14,
                      color: Color.fromRGBO(59, 130, 246, .35),
                    ),
                  ],
                ),
                child: IconButton(
                  tooltip: '拍照或选图',
                  onPressed: pick,
                  style: round.copyWith(
                    fixedSize: const WidgetStatePropertyAll(Size.square(48)),
                  ),
                  // 原站 uploading 时 cam-btn 内 Spin（Assistant.tsx:1496）。
                  icon: picking
                      ? const SizedBox.square(
                          dimension: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.photo_camera_outlined, size: 24),
                ),
              ),
              Expanded(
                child: _composerBox(
                  glassBorderRadius: BorderRadius.circular(26),
                  builder: (onFocusChange) => Padding(
                    padding: const EdgeInsets.all(1.5),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 5, 5, 5),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        spacing: 6,
                        children: [
                          IconButton(
                            tooltip: '符号键盘',
                            onPressed: toggle,
                            isSelected: symbols,
                            style: IconButton.styleFrom(
                              fixedSize: const Size.square(40),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: EdgeInsets.zero,
                              // 原站 .math-toggle.on blue-soft 底
                              // （styles.css:567）。
                              backgroundColor: symbols
                                  ? colors.blueSoft
                                  : colors.card,
                              side: BorderSide(width: 1.5, color: colors.edge),
                            ),
                            icon: Text(
                              '∑',
                              style: TextStyle(
                                color: colors.blue,
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Focus(
                              onKeyEvent: (node, event) {
                                if (event is KeyDownEvent &&
                                    (event.logicalKey ==
                                            LogicalKeyboardKey.enter ||
                                        event.logicalKey ==
                                            LogicalKeyboardKey.numpadEnter) &&
                                    !HardwareKeyboard.instance.isShiftPressed) {
                                  send?.call();
                                  return KeyEventResult.handled;
                                }
                                return KeyEventResult.ignored;
                              },
                              // 原站 sending 时输入框 opacity.6
                              // （Assistant.tsx:1518）。
                              child: Opacity(
                                opacity: chat.streaming ? .6 : 1,
                                child: NativeTextInput(
                                  group: 'assistant',
                                  fieldKey: 'question',
                                  label: '随时问问题',
                                  hint: '随时问问题',
                                  controller: input,
                                  onFocusChange: onFocusChange,
                                  keepFocus: true,
                                  submitOnEnter: true,
                                  onSubmitted: (_) => send?.call(),
                                  opacity: chat.streaming ? .6 : 1,
                                  readOnly: chat.streaming || chat.switching,
                                  minLines: 1,
                                  maxLines: 4,
                                  style: TextStyle(
                                    fontSize: 16,
                                    height: 1.25,
                                    color: colors.ink,
                                  ),
                                  keyboardType: TextInputType.multiline,
                                  textInputAction: TextInputAction.newline,
                                  contentPadding: const EdgeInsets.symmetric(
                                    vertical: 10,
                                  ),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    hintText: '随时问问题',
                                    hintStyle: TextStyle(color: colors.ink3),
                                    border: InputBorder.none,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          ValueListenableBuilder(
                            valueListenable: input,
                            builder: (context, value, child) {
                              final action =
                                  chat.streaming ||
                                      chat.switching ||
                                      (value.text.trim().isEmpty &&
                                          attachment == null)
                                  ? null
                                  : send;
                              return Opacity(
                                opacity: action == null ? .35 : 1,
                                child: IconButton(
                                  style: round,
                                  tooltip: '发送',
                                  onPressed: action,
                                  icon: const Icon(
                                    Icons.send_outlined,
                                    size: 18,
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
