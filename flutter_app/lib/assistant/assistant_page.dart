import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../briefing/briefing_page.dart';
import '../briefing/repository.dart';
import '../platform/image_attachment.dart';
import '../platform/platform_adapter.dart';
import '../theme/press_scale.dart';
import '../theme/glass.dart';
import '../theme/glass_input.dart';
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
    this.navigationRail,
    this.model,
    this.explanationTopic,
    this.initialItem,
    this.unmasteredCount = 0,
    this.onQuiz,
    this.unmasteredLoader,
    this.quizLoader,
    this.bottomNavigationBar,
  });

  final AssistantRepository repository;
  final BriefingRepository briefingRepository;
  final PlatformAdapter platform;
  final Widget? navigationRail;
  final ValueNotifier<ModelOption>? model;
  final String? explanationTopic;
  final LibraryItem? initialItem;
  final int unmasteredCount;
  final VoidCallback? onQuiz;

  /// 生产接线（原站 getStats/listMistakes）：空会话时刷新未掌握数，
  /// 点错题条取最多 5 道未掌握拼出题问题；返回 null=没有未掌握。
  final Future<int> Function()? unmasteredLoader;
  final Future<String?> Function()? quizLoader;
  final Widget? bottomNavigationBar;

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
  bool sidebar = true;
  bool symbols = false;
  bool scrollScheduled = false;
  AssistantTurn? lastTurn;
  ImageAttachment? attachment;
  String? imageError;
  bool historyFailed = false;
  bool picking = false;
  int? loadedUnmastered;
  bool quizBusy = false;
  int draftId = 0;

  void clearDraft() {
    draftId++;
    picking = false;
    attachment = null;
    imageError = null;
    historyFailed = false;
    input.clear();
  }

  Future<void> pick() async {
    if (picking || chat.streaming || chat.switching) {
      return;
    }
    FocusScope.of(context).unfocus();
    final current = draftId;
    setState(() => picking = true);
    String? problem;
    try {
      final file = await widget.platform.pickFile();
      if (!mounted || current != draftId || file == null) {
        return;
      }
      final image = ImageAttachment.fromFile(file);
      final result = await Navigator.push<ImageAttachment>(
        context,
        MaterialPageRoute(builder: (_) => ImageCropPage(image: image)),
      );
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
          imageError = problem;
        });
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
          if (mounted) setState(() => historyFailed = true);
        }
      });
    }
  }

  void connect() {
    chat = AssistantController(
      widget.repository,
      selection: widget.model ?? localModel,
    )..addListener(changed);
    personal = Future.sync(widget.repository.myModels);
  }

  @override
  void didUpdateWidget(AssistantPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.repository != widget.repository) {
      chat.dispose();
      clearDraft();
      connect();
    }
  }

  @override
  void dispose() {
    chat.dispose();
    input.dispose();
    localModel.dispose();
    scroll.dispose();
    super.dispose();
  }

  void changed() {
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
    setState(() => lastTurn = next);
    if (chat.turns.isEmpty) refreshUnmastered();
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
        return;
      }
      chat.send(question);
      setState(() => symbols = false);
      clearDraft();
    } catch (_) {
      // 原站 toast「取错题失败」；新站无 toast 体系，静默不编自创文案。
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
    chat.send(
      input.text.trim().isEmpty ? '请讲讲这张图里的题目' : input.text,
      attachment: attachment,
    );
    setState(() => symbols = false);
    clearDraft();
    FocusScope.of(context).unfocus();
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
                    builder: (context, model, child) =>
                        ModelMenu(chat: chat, personal: models),
                  ),
                ),
              ],
            ),
          ),
        ),
        ValueListenableBuilder(
          valueListenable: chat.selection!,
          builder: (context, model, child) {
            if (!builtInModels.options.any((option) => option.id == model.id)) {
              return const SizedBox.shrink();
            }
            return Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: Text(
                  model.id == 'gpt'
                      ? '当前用 GPT 回答，不用填 Key'
                      : '当前用内置${model.name}回答，不用填 Key',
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
                    // 快捷卡走普通发送链路；忙时保留草稿，服务不可用时由消息展示重试。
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
                pick: picking || chat.streaming || chat.switching ? null : pick,
                attachment: attachment,
                imageError: imageError,
                remove: () => setState(() => attachment = null),
                symbols: symbols,
                toggle: () {
                  if (!symbols) {
                    FocusScope.of(context).unfocus();
                  }
                  setState(() => symbols = !symbols);
                },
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
    final desktop = constraints.maxWidth >= Tokens.desktop;
    final pane = LibraryPane(
      chat: chat,
      onOpened: () => setState(clearDraft),
      onClose: desktop ? null : () => scaffold.currentState!.closeDrawer(),
    );
    return Scaffold(
      key: scaffold,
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
            if (widget.navigationRail != null) widget.navigationRail!,
            if (desktop && sidebar) ...[
              SizedBox(width: 288, child: pane),
              const VerticalDivider(width: 1),
            ],
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const GlassBackground(),
                  Center(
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
                ],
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
                          fontWeight: FontWeight.w600,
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
    required this.attachment,
    required this.imageError,
    required this.remove,
    required this.symbols,
    required this.toggle,
  });

  final AssistantController chat;
  final TextEditingController input;
  final VoidCallback? send;
  final VoidCallback? pick;
  final ImageAttachment? attachment;
  final String? imageError;
  final VoidCallback remove;
  final bool symbols;
  final VoidCallback toggle;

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
          if (imageError case final error?)
            Semantics(
              liveRegion: true,
              child: Text(error, style: const TextStyle(color: Tokens.red)),
            ),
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
          if (symbols) SymbolKeyboard(input: input, close: toggle),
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
                  icon: const Icon(Icons.photo_camera_outlined, size: 24),
                ),
              ),
              Expanded(
                child: GlassInput(
                  borderRadius: BorderRadius.circular(26),
                  child: Padding(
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
                              backgroundColor: colors.card,
                              side: BorderSide(width: 1.5, color: colors.edge),
                            ),
                            icon: Text(
                              '∑',
                              style: TextStyle(
                                color: colors.blue,
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Expanded(
                            child: Focus(
                              onKeyEvent: (node, event) {
                                if (event is KeyDownEvent &&
                                    event.logicalKey ==
                                        LogicalKeyboardKey.enter &&
                                    !HardwareKeyboard.instance.isShiftPressed &&
                                    send != null &&
                                    (input.text.trim().isNotEmpty ||
                                        attachment != null)) {
                                  send!();
                                  return KeyEventResult.handled;
                                }
                                return KeyEventResult.ignored;
                              },
                              child: TextField(
                                controller: input,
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
                                decoration: InputDecoration(
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(
                                    vertical: 10,
                                  ),
                                  hintText: '随时问问题',
                                  hintStyle: TextStyle(color: colors.ink3),
                                  border: InputBorder.none,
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
