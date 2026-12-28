import 'package:flutter/material.dart';

import '../briefing/briefing_page.dart';
import '../briefing/repository.dart';
import '../platform/image_attachment.dart';
import '../platform/platform_adapter.dart';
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
    this.bottomNavigationBar,
  });

  final AssistantRepository repository;
  final BriefingRepository briefingRepository;
  final PlatformAdapter platform;
  final Widget? navigationRail;
  final ValueNotifier<ModelOption>? model;
  final String? explanationTopic;
  final Widget? bottomNavigationBar;

  @override
  State<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends State<AssistantPage> {
  final scaffold = GlobalKey<ScaffoldState>();
  final input = TextEditingController();
  final scroll = ScrollController(keepScrollOffset: false);
  late AssistantController chat;
  late Future<List<ModelOption>> personal;
  bool sidebar = true;
  bool symbols = false;
  bool scrollScheduled = false;
  AssistantTurn? lastTurn;
  ImageAttachment? attachment;
  String? imageError;
  bool picking = false;
  int draftId = 0;

  void clearDraft() {
    draftId++;
    picking = false;
    attachment = null;
    imageError = null;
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
    if (topic != null) input.text = '请讲讲$topic';
    connect();
  }

  void connect() {
    chat = AssistantController(widget.repository, selection: widget.model)
      ..addListener(changed);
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
  }

  void send() {
    if (picking ||
        input.text.trim().isEmpty ||
        chat.switching ||
        chat.streaming) {
      return;
    }
    chat.send(input.text, attachment: attachment);
    setState(() => symbols = false);
    clearDraft();
    FocusScope.of(context).unfocus();
  }

  Widget conversation(
    bool desktop,
    AsyncSnapshot<List<ModelOption>> models,
    double height,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Row(
            children: [
              IconButton(
                tooltip: desktop && sidebar ? '收起会话栏' : '打开会话栏',
                onPressed: () {
                  FocusScope.of(context).unfocus();
                  if (desktop) {
                    setState(() => sidebar = !sidebar);
                  } else {
                    scaffold.currentState!.openDrawer();
                  }
                },
                icon: const Icon(Icons.menu),
              ),
              Expanded(
                child: Center(
                  child: ModelMenu(chat: chat, personal: models),
                ),
              ),
              const SizedBox(width: 48),
            ],
          ),
        ),
        BriefingPage.strip(repository: widget.briefingRepository),
        if (chat.switching) const LinearProgressIndicator(),
        if (chat.favoriteId != null)
          Text(
            '来自收藏 · 继续提问将发送到原会话',
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
        Expanded(
          child: chat.turns.isEmpty
              ? _Welcome(
                  desktop: desktop,
                  unavailable: models.error == AssistantFailure.unavailable,
                  suggest: (question) => input.value = TextEditingValue(
                    text: question,
                    selection: TextSelection.collapsed(offset: question.length),
                  ),
                )
              : ListView.separated(
                  controller: scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.all(16),
                  itemCount: chat.turns.length,
                  separatorBuilder: (context, index) =>
                      const SizedBox(height: 24),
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
        ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: (height - 112).clamp(0, height),
          ),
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
      ],
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: layout);

  Widget layout(BuildContext context, BoxConstraints constraints) {
    final desktop = constraints.maxWidth >= Tokens.desktop;
    final colors = Theme.of(context).colorScheme;
    final pane = LibraryPane(
      chat: chat,
      onOpened: () => setState(clearDraft),
      onClose: desktop ? null : () => scaffold.currentState!.closeDrawer(),
    );
    return Scaffold(
      key: scaffold,
      drawer: desktop ? null : Drawer(child: SafeArea(child: pane)),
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
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      colors.primary.withValues(alpha: 0.06),
                      colors.surface,
                    ],
                  ),
                ),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 840),
                    child: FutureBuilder(
                      key: ObjectKey(chat),
                      future: personal,
                      builder: (context, models) => LayoutBuilder(
                        builder: (context, bounds) =>
                            conversation(desktop, models, bounds.maxHeight),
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
}

class _Welcome extends StatelessWidget {
  const _Welcome({
    required this.desktop,
    required this.unavailable,
    required this.suggest,
  });

  final bool desktop;
  final bool unavailable;
  final ValueChanged<String> suggest;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          spacing: 16,
          children: [
            ExcludeSemantics(
              child: CircleAvatar(
                radius: desktop ? 56 : 40,
                backgroundColor: colors.primary.withValues(alpha: 0.1),
                child: Icon(
                  Icons.auto_stories_rounded,
                  color: colors.primary,
                  size: desktop ? 56 : 40,
                ),
              ),
            ),
            Text(
              '今天想学点什么？',
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            Text(
              unavailable
                  ? AssistantFailure.unavailable.message
                  : '从一个问题开始，或试试这些例子。',
              style: TextStyle(color: colors.onSurfaceVariant),
            ),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final question in const ['怎样理解惯性？', '讲讲勾股定理', '帮我制定复习计划'])
                  ActionChip(
                    label: Text(question),
                    onPressed: () => suggest(question),
                  ),
              ],
            ),
          ],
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
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 16),
      elevation: 0,
      color: theme.brightness == Brightness.light
          ? Colors.white
          : colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: colors.outlineVariant),
        borderRadius: BorderRadius.circular(Tokens.radius),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (imageError case final error?)
              Semantics(
                liveRegion: true,
                child: Text(error, style: TextStyle(color: colors.error)),
              ),
            if (attachment case final image?)
              Row(
                spacing: 8,
                children: [
                  if (image.preview case final preview?)
                    ImageThumbnail(image: preview),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          image.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(image.crop == null ? '原图' : '原图 + 选区（未裁剪）'),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: '移除图片',
                    onPressed: remove,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            TextField(
              controller: input,
              readOnly: symbols,
              showCursor: symbols ? true : null,
              onTap: symbols ? toggle : null,
              minLines: 1,
              maxLines: symbols ? 2 : 4,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              decoration: const InputDecoration(
                hintText: '输入你的问题…',
                border: InputBorder.none,
              ),
            ),
            Row(
              children: [
                IconButton(
                  tooltip: '拍照或选图',
                  onPressed: pick,
                  icon: const Icon(Icons.photo_camera_outlined),
                ),
                IconButton(
                  tooltip: '符号键盘',
                  onPressed: toggle,
                  isSelected: symbols,
                  icon: const Icon(Icons.functions),
                ),
                Expanded(
                  child: Text(
                    '单图 ≤ 5 MB',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (chat.streaming)
                  IconButton.filled(
                    tooltip: '停止',
                    onPressed: chat.stop,
                    icon: const Icon(Icons.stop_rounded),
                  )
                else
                  ValueListenableBuilder(
                    valueListenable: input,
                    builder: (context, value, child) => IconButton.filled(
                      tooltip: '发送',
                      onPressed: chat.switching || value.text.trim().isEmpty
                          ? null
                          : send,
                      icon: const Icon(Icons.arrow_upward),
                    ),
                  ),
              ],
            ),
            if (symbols) SymbolKeyboard(input: input, close: toggle),
          ],
        ),
      ),
    );
  }
}
