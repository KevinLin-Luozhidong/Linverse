import 'package:flutter/material.dart';

import '../assistant/image_crop.dart';
import '../platform/image_attachment.dart';
import '../platform/platform_adapter.dart';
import '../theme/tokens.dart';
import 'repository.dart';

class EntryEditor extends StatefulWidget {
  const EntryEditor({
    super.key,
    required this.book,
    required this.entry,
    required this.repository,
    required this.platform,
  });
  final Book book;
  final Entry? entry;
  final ToolsRepository repository;
  final PlatformAdapter platform;

  @override
  State<EntryEditor> createState() => _EntryEditorState();
}

class _EntryEditorState extends State<EntryEditor> {
  final form = GlobalKey<FormState>();
  late final mistake = widget.entry is Mistake ? widget.entry as Mistake : null;
  late final note = widget.entry is Note ? widget.entry as Note : null;
  late bool mastered = mistake?.mastered ?? false;
  late ImageAttachment? image = mistake?.image;
  bool busy = false;
  String? error;
  String subject = '', question = '', answer = '', reason = '';
  String title = '', body = '', tags = '';

  Future<void> pick() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final file = await widget.platform.pickFile();
      if (!mounted || file == null) return;
      final original = ImageAttachment.fromFile(file);
      final result = await Navigator.push<ImageAttachment>(
        context,
        MaterialPageRoute(builder: (_) => ImageCropPage(image: original)),
      );
      if (result != null) image = result;
    } on ImageProblem catch (problem) {
      error = problem.message;
    } on UnsupportedError {
      error = '当前平台尚未接入选图。';
    } catch (_) {
      error = '没能读取图片，请重新选择。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> save() async {
    if (busy) return;
    final route = ModalRoute.of(context)!;
    if (!route.isCurrent || !form.currentState!.validate()) return;
    form.currentState!.save();
    final entry = widget.book == Book.mistakes
        ? Mistake(
            id: mistake?.id,
            subject: subject,
            question: question,
            answer: answer,
            reason: reason,
            mastered: mastered,
            image: image,
          )
        : Note(
            id: note?.id,
            title: title,
            body: body,
            pinned: note?.pinned ?? false,
            archived: note?.archived ?? false,
            tags: tags
                .split(RegExp(r'[,，]'))
                .map((tag) => tag.trim())
                .where((tag) => tag.isNotEmpty)
                .toSet()
                .toList(),
          );
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.repository.save(entry);
      if (!mounted || !route.isActive) return;
      if (route.isCurrent) {
        Navigator.pop(context, true);
      } else {
        Navigator.of(context).removeRoute(route, true);
      }
    } catch (problem) {
      if (mounted) {
        setState(() {
          error = problem is ToolsUnavailable ? '学习工具服务尚未接入' : '保存失败，请重试';
          busy = false;
        });
      }
    }
  }

  Widget field(
    String label,
    String? initial,
    ValueChanged<String> assign, {
    int lines = 1,
    bool optional = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextFormField(
      enabled: !busy,
      initialValue: initial,
      minLines: lines,
      maxLines: lines == 1 ? 1 : null,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      validator: (value) =>
          !optional && (value ?? '').trim().isEmpty ? '请填写$label' : null,
      onSaved: (value) => assign(value!.trim()),
    ),
  );

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !busy,
    child: Scaffold(
      appBar: AppBar(
        title: Text('${widget.entry == null ? '新建' : '编辑'}${widget.book.item}'),
        actions: [
          TextButton(onPressed: busy ? null : save, child: const Text('保存')),
        ],
      ),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Tokens.tabletMax),
            child: Column(
              children: [
                if (busy) const LinearProgressIndicator(),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Form(
                      key: form,
                      child: Column(
                        children: [
                          if (widget.book == Book.mistakes) ...[
                            field(
                              '科目',
                              mistake?.subject,
                              (value) => subject = value,
                            ),
                            field(
                              '题目',
                              mistake?.question,
                              (value) => question = value,
                              lines: 3,
                            ),
                            field(
                              '答案',
                              mistake?.answer,
                              (value) => answer = value,
                              lines: 2,
                            ),
                            field(
                              '原因',
                              mistake?.reason,
                              (value) => reason = value,
                              lines: 2,
                            ),
                            SwitchListTile(
                              title: const Text('已掌握'),
                              value: mastered,
                              onChanged: busy
                                  ? null
                                  : (value) => setState(() => mastered = value),
                            ),
                            Wrap(
                              spacing: 12,
                              runSpacing: 8,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: busy ? null : pick,
                                  icon: const Icon(Icons.image_outlined),
                                  label: Text(image == null ? '添加图片' : '更换图片'),
                                ),
                                if (image case final attachment?) ...[
                                  Image.memory(
                                    attachment.preview ?? attachment.bytes,
                                    width: 64,
                                    height: 64,
                                  ),
                                  IconButton(
                                    tooltip: '移除图片',
                                    onPressed: busy
                                        ? null
                                        : () => setState(() => image = null),
                                    icon: const Icon(Icons.close),
                                  ),
                                ],
                              ],
                            ),
                          ] else ...[
                            field('标题', note?.title, (value) => title = value),
                            field(
                              '内容',
                              note?.body,
                              (value) => body = value,
                              lines: 6,
                            ),
                            field(
                              '标签（选填，逗号分隔）',
                              note?.tags.join('，'),
                              (value) => tags = value,
                              optional: true,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
