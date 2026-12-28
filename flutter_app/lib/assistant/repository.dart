import 'models.dart';

abstract interface class AssistantRepository {
  Future<List<ModelOption>> myModels();
  Future<List<ConversationSummary>> conversations();
  Future<List<AssistantFavorite>> favorites();
  Future<ConversationSummary> createConversation();
  Future<List<AssistantMessage>> messages(String conversationId);
  Future<void> setStarred(String conversationId, bool starred);
  Future<void> deleteConversations(Set<String> ids);
  Future<void> deleteFavorites(Set<String> ids);
  Future<void> favorite(String conversationId, String messageId);
  Future<void> saveMistake(String conversationId, String messageId);
  Stream<AssistantEvent> ask(AssistantRequest request);
}

class UnavailableAssistantRepository implements AssistantRepository {
  const UnavailableAssistantRepository();

  Future<Never> _fail() async => throw AssistantFailure.unavailable;

  @override
  Future<List<ModelOption>> myModels() => _fail();
  @override
  Future<List<ConversationSummary>> conversations() => _fail();
  @override
  Future<List<AssistantFavorite>> favorites() => _fail();
  @override
  Future<ConversationSummary> createConversation() => _fail();
  @override
  Future<List<AssistantMessage>> messages(String conversationId) => _fail();
  @override
  Future<void> setStarred(String conversationId, bool starred) => _fail();
  @override
  Future<void> deleteConversations(Set<String> ids) => _fail();
  @override
  Future<void> deleteFavorites(Set<String> ids) => _fail();
  @override
  Future<void> favorite(String conversationId, String messageId) => _fail();
  @override
  Future<void> saveMistake(String conversationId, String messageId) => _fail();
  @override
  Stream<AssistantEvent> ask(AssistantRequest request) =>
      Stream.value(const AssistantError(AssistantFailure.unavailable));
}
