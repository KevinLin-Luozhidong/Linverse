import 'dart:async';

import 'package:flutter/material.dart';

import '../api/api_client.dart' show ApiError;
import '../assistant/image_crop.dart';
import '../assistant/symbol_keyboard.dart';
import '../platform/image_attachment.dart';
import '../platform/native_text_field.dart';
import '../platform/platform_adapter.dart';
import '../theme/glass.dart';
import '../theme/tokens.dart';
import 'math_text.dart' show cleanLatex;
import 'repository.dart';
import 'tools_home.dart';

/// 打开新建/编辑 Sheet（原站 .sheet：遮罩 rgba(10,18,32,.45)、
/// sheetUp .32s translateY(60px)+opacity .6、max-height 88dvh）。
Future<void> showEntryEditor(
  BuildContext context, {
  required Book book,
  Entry? entry,
  required ToolsRepository repository,
  required PlatformAdapter platform,
  required void Function(String toast) onChanged,
}) => showGeneralDialog<void>(
  context: context,
  barrierDismissible: true,
  barrierLabel: '遮罩',
  barrierColor: const Color.fromRGBO(10, 18, 32, .45),
  transitionDuration: const Duration(milliseconds: 250),
  transitionBuilder: (context, animation, _, child) =>
      FadeTransition(opacity: animation, child: child),
  pageBuilder: (context, _, _) => EntryEditor(
    book: book,
    entry: entry,
    repository: repository,
    platform: platform,
    onChanged: onChanged,
  ),
);

const _subjects = ['语文', '数学', '英语', '物理', '化学', '生物', '历史', '地理', '政治'];
const _noteColors = [
  '#ffffff',
  '#e8f1fd',
  '#e6f9ed',
  '#fff7e0',
  '#fde8f0',
  '#efe8fd',
];

Color parseHexColor(String hex) =>
    Color(0xff000000 | int.parse(hex.substring(1), radix: 16));

/// 新建/编辑表单（Mistakes.tsx / Notes.tsx 的 Sheet 内容逐项抄）。
class EntryEditor extends StatefulWidget {
  const EntryEditor({
    super.key,
    required this.book,
    required this.entry,
    required this.repository,
    required this.platform,
    this.onChanged,
  });
  final Book book;
  final Entry? entry;
  final ToolsRepository repository;
  final PlatformAdapter platform;

  /// 保存/删除成功后回调（原站 reload + Toast「已保存」/「已删除」）。
  final void Function(String toast)? onChanged;

  @override
  State<EntryEditor> createState() => _EntryEditorState();
}

class _EntryEditorState extends State<EntryEditor> {
  Mistake? get mistake =>
      widget.entry is Mistake ? widget.entry as Mistake : null;
  Note? get note => widget.entry is Note ? widget.entry as Note : null;
  bool get isMistakes => widget.book == Book.mistakes;
  bool get isNew => widget.entry == null;

  late String subject = mistake?.subject ?? '数学';
  late bool mastered = mistake?.mastered ?? false;
  late ImageAttachment? questionImage = mistake?.image;
  late ImageAttachment? answerImage = mistake?.answerImage;
  late List<ImageAttachment> noteImages = [...?note?.images];
  late String? questionImageUrl = mistake?.imageUrl;
  late String? answerImageUrl = mistake?.answerImageUrl;
  late List<String> noteImageUrls = [...?note?.imageUrls];
  late String color = note?.color ?? '#ffffff';
  late bool pinned = note?.pinned ?? false;
  late bool archived = note?.archived ?? false;

  late final question = TextEditingController(text: mistake?.question ?? '');
  late final answer = TextEditingController(text: mistake?.answer ?? '');
  late final reason = TextEditingController(text: mistake?.reason ?? '');
  late final title = TextEditingController(text: note?.title ?? '');
  late final content = TextEditingController(text: note?.body ?? '');
  late final tags = TextEditingController(text: note?.tags.join(' ') ?? '');

  bool saving = false;
  bool deleting = false;
  // 正在上传的目标集合 'q'/'a'/'note'：原站只禁用正在上传的那个
  // 按钮（uploading === 'q'），另一张图照样能选能传。
  final uploading = <String>{};
  bool ocrBusy = false;
  bool mathOpen = false;
  late TextEditingController mathTarget = isMistakes ? question : content;
  String delId = '';
  String? toast;
  Timer? toastTimer;

  bool _nativeMathFocused() {
    if (!usesNativeInputs) return false;
    if (!isMistakes) return nativeInputFocused('entry_editor', 'content');
    if (mathTarget == question) {
      return nativeInputFocused('entry_editor', 'question');
    }
    return nativeInputFocused(
      'entry_editor',
      mathTarget == answer ? 'answer' : 'reason',
    );
  }

  @override
  void dispose() {
    toastTimer?.cancel();
    for (final c in [question, answer, reason, title, content, tags]) {
      c.dispose();
    }
    super.dispose();
  }

  void showToast(String message) {
    toastTimer?.cancel();
    setState(() => toast = message);
    toastTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => toast = null);
    });
  }

  /// 原站失败 toast：后端 message 优先，没有才用兜底文案。
  String _errText(Object e, String fallback) =>
      e is ApiError ? e.displayMessage : fallback;

  ToolsImageService? get _imageService => widget.repository is ToolsImageService
      ? widget.repository as ToolsImageService
      : null;

  Future<void> pickImage(String target) async {
    if (uploading.contains(target)) return;
    try {
      final file = await widget.platform.pickFile();
      if (!mounted || file == null) return;
      final original = ImageAttachment.fromFile(file);
      // 原站选图后先裁剪再上传
      final cropped = await cropAttachment(context, original);
      if (!mounted || cropped == null) return;
      final service = _imageService;
      if (service == null) {
        // 仓储无上传服务：本地图留到保存时上传（旧路径）
        setState(() {
          switch (target) {
            case 'q':
              questionImage = cropped;
            case 'a':
              answerImage = cropped;
            default:
              noteImages = [...noteImages, cropped];
          }
        });
        if (isMistakes) showToast('图片已添加，填完信息点保存');
        return;
      }
      // 原站 onCropDone：裁剪完立刻上传，成功把 url 填进表单
      setState(() => uploading.add(target));
      try {
        final url = await service.uploadEntryImage(cropped);
        if (!mounted) return;
        setState(() {
          switch (target) {
            case 'q':
              questionImage = null;
              questionImageUrl = url;
            case 'a':
              answerImage = null;
              answerImageUrl = url;
            default:
              noteImageUrls = [...noteImageUrls, url];
          }
        });
        if (isMistakes) showToast('图片已添加，填完信息点保存');
      } catch (e) {
        if (mounted) showToast(_errText(e, '上传失败'));
      } finally {
        if (mounted) setState(() => uploading.remove(target));
      }
    } on ImageProblem catch (problem) {
      if (mounted) showToast(problem.message);
    } catch (e) {
      if (mounted) showToast(_errText(e, '上传失败'));
    }
  }

  /// OCR 识别题目图文字，自动填入题目输入框（原站 doOcr）。
  Future<void> doOcr() async {
    final url = questionImageUrl;
    if (url == null || ocrBusy) return;
    final service = _imageService;
    if (service == null) {
      showToast('先去个人中心-设置里填写 AI Key');
      return;
    }
    setState(() => ocrBusy = true);
    try {
      final text = await service.ocrQuestionImage(url);
      if (!mounted) return;
      final cleaned = cleanLatex(text);
      question.text = question.text.isEmpty
          ? cleaned
          : '${question.text}\n$cleaned';
      showToast('识别完成');
    } on ToolsOcrNoKey {
      // 没配 Key 直接明说，不调接口也不装作「识别完成」
      if (mounted) showToast('先去个人中心-设置里填写 AI Key');
    } on ToolsOcrFailure catch (e) {
      if (mounted) showToast(e.message);
    } catch (e) {
      if (mounted) showToast(_errText(e, '识别失败'));
    } finally {
      if (mounted) setState(() => ocrBusy = false);
    }
  }

  Future<void> save() async {
    if (saving) return;
    final Entry entry;
    if (isMistakes) {
      if (question.text.trim().isEmpty &&
          questionImage == null &&
          questionImageUrl == null) {
        showToast('题目文字和图片至少填一项');
        return;
      }
      entry = Mistake(
        id: mistake?.id,
        subject: subject,
        question: question.text,
        answer: answer.text,
        reason: reason.text,
        mastered: mastered,
        image: questionImage,
        answerImage: answerImage,
        imageUrl: questionImage == null ? questionImageUrl : null,
        answerImageUrl: answerImage == null ? answerImageUrl : null,
      );
    } else {
      if (title.text.trim().isEmpty && content.text.trim().isEmpty) {
        showToast('标题和内容至少填一项');
        return;
      }
      entry = Note(
        id: note?.id,
        title: title.text,
        body: content.text,
        tags: tags.text
            .split(RegExp(r'[\s,，]+'))
            .map((t) => t.trim())
            .where((t) => t.isNotEmpty)
            .toList(),
        pinned: pinned,
        archived: archived,
        color: color,
        images: noteImages,
        imageUrls: noteImageUrls,
      );
    }
    setState(() => saving = true);
    try {
      await widget.repository.save(entry);
      widget.onChanged?.call('已保存');
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      } else if (mounted) {
        setState(() => saving = false);
      }
    } catch (e) {
      if (mounted) {
        setState(() => saving = false);
        showToast(_errText(e, '保存失败'));
      }
    }
  }

  Future<void> remove() async {
    final id = note?.id;
    if (id == null || deleting) return;
    setState(() => deleting = true);
    try {
      await widget.repository.delete(Book.notes, id);
      widget.onChanged?.call('已删除');
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          deleting = false;
          delId = '';
        });
        showToast(_errText(e, '删除失败'));
      }
    }
  }

  // ---- 原站小部件 ----

  Widget fieldLabel(String text) {
    final colors = Tokens.palette(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w700,
          color: colors.ink2,
        ),
      ),
    );
  }

  Widget field({String? label, required Widget child}) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [if (label != null) fieldLabel(label), child],
    ),
  );

  InputDecoration inputDecoration({String? hint}) {
    final colors = Tokens.palette(context);
    OutlineInputBorder border(Color color) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: color, width: 1.5),
    );
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(fontSize: 16, color: colors.ink3),
      filled: false,
      isDense: true,
      border: border(Colors.transparent),
      enabledBorder: border(Colors.transparent),
      focusedBorder: border(Colors.transparent),
    );
  }

  TextStyle get inputStyle =>
      TextStyle(fontSize: 16, color: Tokens.palette(context).ink, height: 1.4);

  Widget textInput(
    TextEditingController controller, {
    required String fieldKey,
    required String label,
    String? hint,
    int minLines = 1,
    VoidCallback? onFocus,
  }) => NativeTextInput(
    group: 'entry_editor',
    fieldKey: fieldKey,
    label: label,
    hint: hint,
    controller: controller,
    keepFocus: true,
    autocomplete: 'off',
    minLines: minLines,
    maxLines: minLines == 1 ? 1 : null,
    style: inputStyle,
    contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
    glassBorderRadius: BorderRadius.circular(12),
    decoration: inputDecoration(hint: hint),
    onFocusChange: (focused) {
      if (focused && onFocus != null) setState(onFocus);
    },
  );

  /// .upload-btn：84x84 虚线框、图标 22 + 11 字
  Widget uploadButton({
    required LineIconName icon,
    required String label,
    required String target,
  }) {
    final colors = Tokens.palette(context);
    final busy = uploading.contains(target);
    return Pressable(
      scale: .94,
      onTap: busy ? null : () => pickImage(target),
      child: CustomPaint(
        painter: _DashedBorderPainter(colors.line),
        child: SizedBox(
          width: 84,
          height: 84,
          child: Center(
            child: busy
                ? const ToolsSpin(size: 20, strokeWidth: 2.5)
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      LineIcon(icon, size: 22, color: colors.ink3),
                      const SizedBox(height: 4),
                      Text(
                        label,
                        style: TextStyle(fontSize: 11, color: colors.ink3),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  /// .img-thumb：84x84 r10 + 右上角 22 圆 ×
  Widget imageThumb(ImageAttachment image, VoidCallback onRemove) => _thumb(
    Image.memory(
      image.preview ?? image.bytes,
      width: 84,
      height: 84,
      fit: BoxFit.cover,
    ),
    onRemove,
  );

  /// 服务端已存图片（url）同样可看可删，删掉保存后不再回传。
  Widget urlThumb(String url, VoidCallback onRemove) => _thumb(
    Image.network(
      url,
      width: 84,
      height: 84,
      fit: BoxFit.cover,
      errorBuilder: (_, _, _) => const SizedBox(width: 84, height: 84),
    ),
    onRemove,
  );

  Widget _thumb(Widget child, VoidCallback onRemove) {
    final colors = Tokens.palette(context);
    return SizedBox(
      width: 84,
      height: 84,
      child: Stack(
        children: [
          ClipRRect(borderRadius: BorderRadius.circular(10), child: child),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: colors.line),
              ),
            ),
          ),
          Positioned(
            top: 2,
            right: 2,
            child: Pressable(
              scale: .9,
              onTap: onRemove,
              semanticLabel: '移除图片',
              child: Container(
                width: 22,
                height: 22,
                decoration: const BoxDecoration(
                  color: Color.fromRGBO(0, 0, 0, .55),
                  shape: BoxShape.circle,
                ),
                child: const Center(
                  child: Text(
                    '×',
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white,
                      height: 1,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// .mini-btn
  Widget miniButton(String label, VoidCallback? onTap, {Color? color}) {
    final colors = Tokens.palette(context);
    return Pressable(
      scale: .94,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: colors.card,
          border: Border.all(color: colors.edge),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: color ?? colors.blueDeep,
            height: 1.2,
          ),
        ),
      ),
    );
  }

  /// ∑ 数学符号盘开关（.math-toggle 全宽版 h40 r12）
  Widget mathToggle({double marginBottom = 10}) {
    final colors = Tokens.palette(context);
    return Padding(
      padding: EdgeInsets.only(bottom: marginBottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Pressable(
            scale: .88,
            onTap: () => setState(() => mathOpen = !mathOpen),
            child: Container(
              height: 40,
              decoration: BoxDecoration(
                color: mathOpen ? colors.blueSoft : colors.card,
                border: Border.all(color: colors.line, width: 1.5),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Center(
                child: Text(
                  '∑ 数学符号盘',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                    color: colors.blue,
                  ),
                ),
              ),
            ),
          ),
          if (mathOpen)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: SymbolKeyboard(
                input: mathTarget,
                isNativeFocused: _nativeMathFocused,
                close: () => setState(() => mathOpen = false),
              ),
            ),
        ],
      ),
    );
  }

  /// .set-row：padding 14/16，标签 15/600 + mini-chip
  Widget setRow(
    String label,
    String chipLabel,
    bool active,
    VoidCallback onTap,
  ) {
    final colors = Tokens.palette(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: colors.ink,
            ),
          ),
          const SizedBox(width: 12),
          MiniChip(label: chipLabel, active: active, onTap: onTap),
        ],
      ),
    );
  }

  /// .btn
  Widget primaryButton(String label, VoidCallback? onTap) {
    final colors = Tokens.palette(context);
    return Pressable(
      scale: .96,
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? .5 : 1,
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
          decoration: BoxDecoration(
            color: colors.blue,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: Colors.white,
              height: 1.4,
            ),
          ),
        ),
      ),
    );
  }

  Widget mistakeForm() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      field(
        label: '科目',
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in _subjects)
              MiniChip(
                label: s,
                active: subject == s,
                onTap: () => setState(() => subject = s),
              ),
          ],
        ),
      ),
      field(
        label: '题目原图（保留原图展示）',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (questionImage != null)
                    imageThumb(
                      questionImage!,
                      () => setState(() => questionImage = null),
                    )
                  else if (questionImageUrl != null)
                    urlThumb(
                      questionImageUrl!,
                      () => setState(() => questionImageUrl = null),
                    ),
                  uploadButton(
                    icon: LineIconName.camera,
                    label: '拍照/上传',
                    target: 'q',
                  ),
                ],
              ),
            ),
            // 原站有题目图（questionImageUrl）即显；本地图未上传时
            // 仓储无服务走无 Key 提示，有服务选图即上传换 url。
            if (questionImageUrl != null || questionImage != null)
              miniButton(ocrBusy ? '识别中…' : '识别文字填入下方', ocrBusy ? null : doOcr),
          ],
        ),
      ),
      mathToggle(),
      field(
        label: '题目（可选）',
        child: textInput(
          question,
          fieldKey: 'question',
          label: '题目',
          hint: '手打或点上方识别文字自动填入',
          minLines: 3,
          onFocus: () => mathTarget = question,
        ),
      ),
      field(
        label: '答案图（可选）',
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (answerImage != null)
                imageThumb(
                  answerImage!,
                  () => setState(() => answerImage = null),
                )
              else if (answerImageUrl != null)
                urlThumb(
                  answerImageUrl!,
                  () => setState(() => answerImageUrl = null),
                ),
              uploadButton(icon: LineIconName.image, label: '配图', target: 'a'),
            ],
          ),
        ),
      ),
      field(
        label: '正确答案（可选）',
        child: textInput(
          answer,
          fieldKey: 'answer',
          label: '正确答案',
          minLines: 2,
          onFocus: () => mathTarget = answer,
        ),
      ),
      field(
        label: '错因（可选）',
        child: textInput(
          reason,
          fieldKey: 'reason',
          label: '错因',
          hint: '比如概念混淆、审题失误，多行详细记录',
          minLines: 2,
          onFocus: () => mathTarget = reason,
        ),
      ),
      setRow(
        '已掌握',
        mastered ? '✓ 已掌握' : '未掌握',
        mastered,
        () => setState(() => mastered = !mastered),
      ),
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: primaryButton(saving ? '保存中…' : '保存', saving ? null : save),
      ),
    ],
  );

  Widget noteForm() {
    final colors = Tokens.palette(context);
    Widget rowButton(
      String label,
      VoidCallback onTap, {
      required Color bg,
      required Color fg,
      Color? border,
    }) => Expanded(
      child: Pressable(
        scale: .96,
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
          decoration: BoxDecoration(
            color: bg,
            border: border == null
                ? null
                : Border.all(color: border, width: 1.5),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: fg,
              height: 1.4,
            ),
          ),
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        field(
          child: textInput(title, fieldKey: 'title', label: '标题', hint: '标题'),
        ),
        field(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              mathToggle(marginBottom: 8),
              textInput(
                content,
                fieldKey: 'content',
                label: '知识点',
                hint: '写下知识点…',
                minLines: 5,
                onFocus: () => mathTarget = content,
              ),
            ],
          ),
        ),
        field(
          label: '插图',
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (var i = 0; i < noteImageUrls.length; i++)
                  urlThumb(
                    noteImageUrls[i],
                    () => setState(
                      () => noteImageUrls = [...noteImageUrls]..removeAt(i),
                    ),
                  ),
                for (var i = 0; i < noteImages.length; i++)
                  imageThumb(
                    noteImages[i],
                    () => setState(
                      () => noteImages = [...noteImages]..removeAt(i),
                    ),
                  ),
                uploadButton(
                  icon: LineIconName.image,
                  label: '添加',
                  target: 'note',
                ),
              ],
            ),
          ),
        ),
        field(
          label: '标签（空格分隔）',
          child: textInput(
            tags,
            fieldKey: 'tags',
            label: '标签',
            hint: '比如 物理 力学',
          ),
        ),
        field(
          label: '背景颜色',
          child: Padding(
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 10),
            child: Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final c in _noteColors)
                  Pressable(
                    scale: .9,
                    semanticLabel: '选择颜色',
                    onTap: () => setState(() => color = c),
                    child: AnimatedScale(
                      scale: color == c ? 1.12 : 1,
                      duration: const Duration(milliseconds: 150),
                      curve: toolsEase,
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: parseHexColor(c),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: color == c
                                ? colors.blue
                                : Colors.transparent,
                            width: 2,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        setRow(
          '置顶',
          pinned ? '✓ 已置顶' : '未置顶',
          pinned,
          () => setState(() => pinned = !pinned),
        ),
        if (!isNew)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              children: [
                rowButton(
                  archived ? '移出归档' : '归档',
                  () => setState(() => archived = !archived),
                  bg: colors.blueSoft,
                  fg: colors.blueDeep,
                ),
                const SizedBox(width: 10),
                if (delId == note!.id)
                  rowButton('确认删除', remove, bg: Tokens.red, fg: Colors.white)
                else
                  rowButton(
                    '删除',
                    () => setState(() => delId = note!.id!),
                    bg: Colors.transparent,
                    fg: Tokens.red,
                    border: Tokens.red,
                  ),
              ],
            ),
          ),
        primaryButton(saving ? '保存中…' : '保存', saving ? null : save),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Tokens.palette(context);
    final size = MediaQuery.sizeOf(context);
    final maxWidth = size.width >= 1024
        ? 640.0
        : size.width >= 768
        ? 720.0
        : 480.0;
    final titleText = isMistakes
        ? (isNew ? '新建错题' : '编辑错题')
        : (isNew ? '新建笔记' : '编辑笔记');
    return Material(
      type: MaterialType.transparency,
      child: Stack(
        children: [
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxWidth,
                  maxHeight: size.height * .88,
                ),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 0, end: 1),
                  duration: const Duration(milliseconds: 320),
                  curve: toolsEase,
                  builder: (context, t, child) => Opacity(
                    opacity: .6 + .4 * t,
                    child: Transform.translate(
                      offset: Offset(0, 60 * (1 - t)),
                      child: child,
                    ),
                  ),
                  child: GlassSurface(
                    tier: GlassTier.g3,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(22),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                titleText,
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w700,
                                  color: colors.ink,
                                ),
                              ),
                              ToolsIconButton(
                                icon: LineIconName.x,
                                label: '关闭',
                                onTap: () => Navigator.pop(context),
                              ),
                            ],
                          ),
                        ),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(16, 6, 16, 20),
                            child: isMistakes ? mistakeForm() : noteForm(),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          ToolsToast(message: toast),
        ],
      ),
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(10)),
      );
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        canvas.drawPath(metric.extractPath(distance, distance + 5), paint);
        distance += 9;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter old) => old.color != color;
}
