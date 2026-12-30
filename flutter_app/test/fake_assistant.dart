import 'dart:async';

import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/assistant/repository.dart';
import 'package:linverse_app/platform/platform_adapter.dart';

const history = AssistantMessage(
  id: 'old',
  question: '历史问题',
  answer: '历史回答',
  modelName: '智谱',
);

class FakeAssistant extends UnavailableAssistantRepository {
  final requests = <AssistantRequest>[];
  final streams = <StreamController<AssistantEvent>>[];
  final sessions = <ConversationSummary>[];
  final bookmarks = <AssistantFavorite>[];
  final deletions = <Set<String>>[];
  final removedFavorites = <Set<String>>[];
  (String, String)? saved;
  (String, String)? mistake;
  bool reject = false;
  int cancellations = 0;
  Future<void>? deletionDelay;
  Future<void>? cancellationDelay;

  void check() {
    if (reject) {
      throw StateError('internal errors must stay private');
    }
  }

  @override
  Future<List<ModelOption>> myModels() async => const [
    (id: 'mine', name: '自选模型', hint: null),
  ];

  /// 自选模型是用户已填 Key 的个人模型：availability 必须如实报
  /// keyedModels 含 mine。原站 onBuiltin=!getAiKey(model)
  /// （Assistant.tsx:1139），没填 Key 的个人模型选了仍走内置、
  /// 提示行照显；假数据不报 Key 会让提示行与场景自相矛盾。
  @override
  Future<ModelAvailability> availability() async => (
    builtinAvailable: true,
    builtinLabel: '智谱',
    gptAvailable: true,
    searchAvailable: true,
    keyedModels: const <String>{'mine'},
  );

  @override
  Future<List<ConversationSummary>> conversations() async => List.of(sessions);

  @override
  Future<List<AssistantFavorite>> favorites() async => List.of(bookmarks);

  @override
  Future<ConversationSummary> createConversation() async {
    check();
    const created = ConversationSummary('new', '新的提问');
    sessions.insert(0, created);
    return created;
  }

  @override
  Future<List<AssistantMessage>> messages(String conversationId) async {
    check();
    return const [history];
  }

  @override
  Future<void> setStarred(String conversationId, bool starred) async {
    check();
    final index = sessions.indexWhere((item) => item.id == conversationId);
    sessions[index] = ConversationSummary(
      conversationId,
      sessions[index].title,
      starred: starred,
    );
  }

  @override
  Future<void> deleteConversations(Set<String> ids) async {
    await deletionDelay;
    check();
    deletions.add(ids);
    sessions.removeWhere((item) => ids.contains(item.id));
  }

  @override
  Future<void> deleteFavorites(Set<String> ids) async {
    check();
    removedFavorites.add(ids);
    bookmarks.removeWhere((item) => ids.contains(item.id));
  }

  @override
  Future<void> favorite(String conversationId, String messageId) async {
    check();
    saved = (conversationId, messageId);
    bookmarks.add(
      AssistantFavorite(
        'saved',
        '收藏的回答',
        conversationId: conversationId,
        message: history,
      ),
    );
  }

  @override
  Future<void> saveMistake(
    String conversationId,
    String messageId, {
    String? subject,
  }) async {
    check();
    mistake = (conversationId, messageId);
  }

  @override
  Stream<AssistantEvent> ask(AssistantRequest request) {
    check();
    requests.add(request);
    final stream = StreamController<AssistantEvent>(
      sync: true,
      onCancel: () {
        cancellations++;
        return cancellationDelay;
      },
    );
    streams.add(stream);
    return stream.stream;
  }

  void dispose() {
    for (final stream in streams) {
      stream.close();
    }
  }
}

class FakePlatform extends PlaceholderAdapter {
  String? copied;
  String? shared;

  @override
  Future<void> copyText(String text) async => copied = text;

  @override
  Future<void> shareText(String text) async => shared = text;
}
