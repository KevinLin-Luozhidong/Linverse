import '../platform/image_attachment.dart';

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
  });
  final String subject, question, answer, reason;
  final bool mastered;
  final ImageAttachment? image;

  /// 答案图（原站 Mistakes.tsx 的 answerImageUrl），可选。
  final ImageAttachment? answerImage;

  Mistake toggleMastery() => Mistake(
    id: id,
    subject: subject,
    question: question,
    answer: answer,
    reason: reason,
    mastered: !mastered,
    image: image,
    answerImage: answerImage,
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
  });
  final String title, body;
  final List<String> tags;
  final bool pinned, archived;

  /// 背景色（原站 Notes.tsx 的 color，如 '#ffffff'），空表示用卡片底色。
  final String? color;

  /// 插图（原站 Notes.tsx 的 images）。
  final List<ImageAttachment> images;

  Note flags({bool? pinned, bool? archived}) => Note(
    id: id,
    title: title,
    body: body,
    tags: tags,
    pinned: pinned ?? this.pinned,
    archived: archived ?? this.archived,
    color: color,
    images: images,
  );
}

class ToolsUnavailable implements Exception {
  const ToolsUnavailable();
}

abstract interface class ToolsRepository {
  Future<List<Mistake>> mistakes();
  Future<List<Note>> notes();
  Future<void> save(Entry entry);
  Future<void> delete(Book book, String id);
}

class UnavailableToolsRepository implements ToolsRepository {
  const UnavailableToolsRepository();
  @override
  Future<List<Mistake>> mistakes() async => throw const ToolsUnavailable();
  @override
  Future<List<Note>> notes() async => throw const ToolsUnavailable();
  @override
  Future<void> save(Entry entry) async => throw const ToolsUnavailable();
  @override
  Future<void> delete(Book book, String id) async =>
      throw const ToolsUnavailable();
}
