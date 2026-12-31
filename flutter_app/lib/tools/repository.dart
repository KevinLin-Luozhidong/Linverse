import 'dart:convert';

import '../api/http_api_client.dart';
import '../auth/repository.dart' show ProfileSessionStore;
import '../platform/image_attachment.dart';
import '../platform/local_storage.dart';
import '../profile/settings_local.dart';

enum Book {
  mistakes('错题本', '错题'),
  notes('笔记本', '笔记');

  const Book(this.title, this.item);
  final String title;
  final String item;
}

sealed class Entry {
  const Entry({this.id, this.updatedAt});
  final String? id;
  final DateTime? updatedAt;
}

final class Mistake extends Entry {
  const Mistake({
    super.id,
    super.updatedAt,
    required this.subject,
    required this.question,
    required this.answer,
    required this.reason,
    this.mastered = false,
    this.image,
    this.answerImage,
    this.imageUrl,
    this.answerImageUrl,
  });
  final String subject, question, answer, reason;
  final bool mastered;
  final ImageAttachment? image;

  /// 答案图（原站 Mistakes.tsx 的 answerImageUrl），可选。
  final ImageAttachment? answerImage;

  /// 服务端已存图片地址（原站 questionImageUrl/answerImageUrl）；
  /// 本地新选图走 [image]/[answerImage]，保存时上传换 url。
  final String? imageUrl;
  final String? answerImageUrl;

  Mistake toggleMastery() => Mistake(
    id: id,
    updatedAt: updatedAt,
    subject: subject,
    question: question,
    answer: answer,
    reason: reason,
    mastered: !mastered,
    image: image,
    answerImage: answerImage,
    imageUrl: imageUrl,
    answerImageUrl: answerImageUrl,
  );
}

final class Note extends Entry {
  const Note({
    super.id,
    super.updatedAt,
    required this.title,
    required this.body,
    this.tags = const [],
    this.pinned = false,
    this.archived = false,
    this.color,
    this.images = const [],
    this.imageUrls = const [],
  });
  final String title, body;
  final List<String> tags;
  final bool pinned, archived;

  /// 背景色（原站 Notes.tsx 的 color，如 '#ffffff'），空表示用卡片底色。
  final String? color;

  /// 插图（原站 Notes.tsx 的 images）。
  final List<ImageAttachment> images;

  /// 服务端已存插图地址；本地新选图走 [images]，保存时上传换 url。
  final List<String> imageUrls;

  Note flags({bool? pinned, bool? archived}) => Note(
    id: id,
    updatedAt: updatedAt,
    title: title,
    body: body,
    tags: tags,
    pinned: pinned ?? this.pinned,
    archived: archived ?? this.archived,
    color: color,
    images: images,
    imageUrls: imageUrls,
  );
}

class ToolsUnavailable implements Exception {
  const ToolsUnavailable();
}

abstract interface class ToolsRepository {
  Future<List<Mistake>> mistakes();
  Future<List<Note>> notes({
    String q = '',
    String tag = '',
    bool archived = false,
  });
  Future<void> save(Entry entry);
  Future<void> delete(Book book, String id);
}

/// 选图即上传 + OCR 识别（原站 uploadImage/ocr）：单独成接口，
/// 不实现它的仓储编辑器走本地图保存时上传、OCR 走原站无 Key 提示，
/// 不假成功；真实仓储 HttpToolsRepository 实现。
abstract interface class ToolsImageService {
  /// 裁剪完立刻上传换服务端 url（原站 onCropDone）。
  Future<String> uploadEntryImage(ImageAttachment image);

  /// 识别题目图文字（原站 ocr：带当前供应商/模型名/AI Key）。
  /// 没配 Key 抛 [ToolsOcrNoKey]；后端 error/空文本抛
  /// [ToolsOcrFailure] 带原站文案；成功返回识别原文（未 cleanLatex）。
  Future<String> ocrQuestionImage(String imageUrl);
}

class ToolsOcrNoKey implements Exception {
  const ToolsOcrNoKey();
}

class ToolsOcrFailure implements Exception {
  const ToolsOcrFailure(this.message);
  final String message;
}

class UnavailableToolsRepository implements ToolsRepository {
  const UnavailableToolsRepository();
  @override
  Future<List<Mistake>> mistakes() async => throw const ToolsUnavailable();
  @override
  Future<List<Note>> notes({
    String q = '',
    String tag = '',
    bool archived = false,
  }) async => throw const ToolsUnavailable();
  @override
  Future<void> save(Entry entry) async => throw const ToolsUnavailable();
  @override
  Future<void> delete(Book book, String id) async =>
      throw const ToolsUnavailable();
}

/// 真实工具仓储：错题/笔记接口逐项对齐原站 api.ts
/// （listMistakes/createMistake/updateMistake/deleteMistake、
/// listNotes/createNote/updateNote/deleteNote + normNote）。
/// 图片：服务端存 url，本地新选图先 POST /api/upload 换 url 再保存；
/// 已存 url 原样回传，不丢图。未登录如实 ToolsUnavailable（原站空态）。
class HttpToolsRepository implements ToolsRepository, ToolsImageService {
  HttpToolsRepository(this.client, {required this.sessionStore});

  final HttpApiClient client;
  final ProfileSessionStore sessionStore;

  Future<String> _id() async =>
      (await sessionStore.read())?.profileId ??
      (throw const ToolsUnavailable());

  static String _str(Object? v) => v is String ? v : '';
  static String? _strOrNull(Object? v) =>
      v is String && v.isNotEmpty ? v : null;
  static bool _bool(Object? v) => v == true || v == 1;
  static DateTime? _date(Object? v) =>
      v is String ? DateTime.tryParse(v) : null;
  static List<String> _strList(Object? v) {
    final raw = switch (v) {
      List() => v,
      String() => () {
        try {
          final parsed = jsonDecode(v);
          return parsed is List ? parsed : const [];
        } on FormatException {
          return const [];
        }
      }(),
      _ => const [],
    };
    return raw.whereType<String>().toList();
  }

  Mistake _mistake(Map<dynamic, dynamic> m) => Mistake(
    id: m['id']?.toString(),
    updatedAt: _date(m['createdAt'] ?? m['created_at']),
    subject: _str(m['subject']),
    question: _str(m['questionText']),
    answer: _str(m['answerText']),
    reason: _str(m['reason']),
    mastered: _bool(m['mastered']),
    imageUrl: _strOrNull(m['questionImageUrl']),
    answerImageUrl: _strOrNull(m['answerImageUrl']),
  );

  Note _note(Map<dynamic, dynamic> n) => Note(
    id: n['id']?.toString(),
    updatedAt: _date(n['createdAt'] ?? n['created_at'] ?? n['updated_at']),
    title: _str(n['title']),
    body: _str(n['content']),
    tags: _strList(n['tags']),
    pinned: _bool(n['pinned']),
    archived: _bool(n['archived']),
    color: _strOrNull(n['color']),
    imageUrls: _strList(n['images']),
  );

  @override
  Future<List<Mistake>> mistakes() async {
    final data = await client.get(
      '/mistakes?profileId=${Uri.encodeQueryComponent(await _id())}',
    );
    if (data is! List) throw const ToolsUnavailable();
    return [
      for (final m in data)
        if (m is Map) _mistake(m),
    ];
  }

  @override
  Future<List<Note>> notes({
    String q = '',
    String tag = '',
    bool archived = false,
  }) async {
    final id = Uri.encodeQueryComponent(await _id());
    final data = await client.get(
      '/notes?profileId=$id&q=${Uri.encodeQueryComponent(q)}'
      '&tag=${Uri.encodeQueryComponent(tag)}&archived=${archived ? '1' : ''}',
    );
    if (data is! List) throw const ToolsUnavailable();
    return [
      for (final n in data)
        if (n is Map) _note(n),
    ];
  }

  Future<String?> _upload(ImageAttachment? image, String? existing) async {
    if (image == null) return existing;
    return client.uploadImage(
      image.bytes, // 原图上传，preview 是 112px 缩略图不能存服务端
      filename: image.name,
      mimeType: image.mimeType,
    );
  }

  @override
  Future<void> save(Entry entry) async {
    final profileId = await _id();
    switch (entry) {
      case final Mistake m:
        final body = {
          'profileId': profileId,
          'subject': m.subject,
          'questionText': m.question,
          'questionImageUrl': await _upload(m.image, m.imageUrl),
          'answerText': m.answer,
          'answerImageUrl': await _upload(m.answerImage, m.answerImageUrl),
          'reason': m.reason,
          'mastered': m.mastered,
        };
        if (m.id == null) {
          await client.post('/mistakes', body: body);
        } else {
          await client.put(
            '/mistakes/${Uri.encodeComponent(m.id!)}?profileId=${Uri.encodeQueryComponent(profileId)}',
            body: body,
          );
        }
      case final Note n:
        final urls = [...n.imageUrls];
        for (final image in n.images) {
          urls.add((await _upload(image, null))!);
        }
        final body = {
          'profileId': profileId,
          'title': n.title,
          'content': n.body,
          'images': urls,
          'tags': n.tags,
          'color': n.color,
          'pinned': n.pinned,
          'archived': n.archived,
        };
        if (n.id == null) {
          await client.post('/notes', body: body);
        } else {
          await client.put(
            '/notes/${Uri.encodeComponent(n.id!)}?profileId=${Uri.encodeQueryComponent(profileId)}',
            body: body,
          );
        }
    }
  }

  @override
  Future<void> delete(Book book, String id) async {
    final profileId = Uri.encodeQueryComponent(await _id());
    final path = book == Book.mistakes ? '/mistakes' : '/notes';
    await client.delete(
      '$path/${Uri.encodeComponent(id)}?profileId=$profileId',
    );
  }

  @override
  Future<String> uploadEntryImage(ImageAttachment image) => client.uploadImage(
    image.bytes, // 原图上传，preview 是 112px 缩略图不能存服务端
    filename: image.name,
    mimeType: image.mimeType,
  );

  @override
  Future<String> ocrQuestionImage(String imageUrl) async {
    final profileId = await _id();
    // 原站 ocr()：自动带上本地 AI Key 和当前供应商，没配 Key 不调接口
    final local = SettingsLocal(createLocalStorage());
    final model = local.currentModel(profileId);
    final aiKey = local.aiKey(model, profileId);
    if (aiKey.isEmpty) throw const ToolsOcrNoKey();
    final modelName = local.effectiveModelName(model, profileId, false);
    final data = await client.post(
      '/ocr',
      body: {
        'imageUrl': imageUrl,
        'model': model,
        if (modelName.isNotEmpty) 'modelName': modelName,
        'aiKey': aiKey,
        'profileId': profileId, // custom 模型时后端用它取 endpoint
      },
    );
    // 后端无 Key 或识别失败会带 error 字段；空文本也不报「识别完成」
    final error = data is Map ? _strOrNull(data['error']) : null;
    final text = data is Map ? _str(data['text']) : '';
    if (error != null) throw ToolsOcrFailure(error);
    if (text.trim().isEmpty) {
      throw const ToolsOcrFailure('没识别出文字，换张更清晰的图试试');
    }
    return text;
  }
}
