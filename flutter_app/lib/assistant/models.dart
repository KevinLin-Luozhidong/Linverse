import '../pdf/pdf_source.dart';
import '../platform/image_attachment.dart';

sealed class LibraryItem {
  const LibraryItem(this.id, this.title);

  final String id;
  final String title;
}

class ConversationSummary extends LibraryItem {
  const ConversationSummary(super.id, super.title, {this.starred = false});

  final bool starred;
}

class AssistantFavorite extends LibraryItem {
  const AssistantFavorite(
    super.id,
    super.title, {
    required this.conversationId,
    required this.message,
  });

  final String conversationId;
  final AssistantMessage message;
}

class VerifiedCitation {
  const VerifiedCitation({
    required this.book,
    required this.page,
    required this.excerpt,
    this.pdf,
  });

  final String book;
  final int page;
  final String excerpt;
  final PdfBook? pdf;
}

typedef UnverifiedCandidate = ({String title, String excerpt});
typedef WebSource = ({String title, String url});

/// name=菜单主名（有效模型名，如 deepseek-flash），hint=右侧小字
/// （供应商名/不用填 Key），照原站 renderModelRow。
typedef ModelOption = ({String id, String name, String? hint});
typedef ModelGroup = ({String label, List<ModelOption> options});

const ModelGroup builtInModels = (
  label: '内置模型',
  options: [
    (id: 'gpt', name: 'GPT', hint: '不用填 Key · 默认'),
    (id: 'zhipu', name: '智谱', hint: '不用填 Key'),
  ],
);

class AssistantMessage {
  const AssistantMessage({
    required this.id,
    required this.question,
    required this.answer,
    required this.modelName,
    this.citations = const [],
    this.candidates = const [],
    this.sources = const [],
  });

  final String id;
  final String question;
  final String answer;
  final String modelName;
  final List<VerifiedCitation> citations;
  final List<UnverifiedCandidate> candidates;
  final List<WebSource> sources;
}

class AssistantRequest {
  const AssistantRequest({
    required this.question,
    required this.model,
    this.conversationId,
    this.deepThinking = false,
    this.webSearch = false,
    this.useKb = true,
    this.directAnswerTo,
    this.attachment,
  });

  final String question;
  final ModelOption model;
  final String? conversationId;
  final bool deepThinking;
  final bool webSearch;
  final bool useKb;
  final String? directAnswerTo;
  final ImageAttachment? attachment;
}

enum AssistantFailure implements Exception {
  unavailable('AI 助手服务尚未接入。'),
  interrupted('回答中断了，请重试。'),
  failed('暂时没能完成，请稍后重试。');

  const AssistantFailure(this.message);
  final String message;

  static String describe(Object error) =>
      error is AssistantFailure ? error.message : failed.message;
}

sealed class AssistantEvent {
  const AssistantEvent();
}

class AssistantToken extends AssistantEvent {
  const AssistantToken(this.text);
  final String text;
}

class AssistantDone extends AssistantEvent {
  const AssistantDone({
    required this.conversationId,
    required this.messageId,
    this.text,
    this.citations = const [],
    this.candidates = const [],
    this.sources = const [],
  });

  final String conversationId;
  final String messageId;
  final String? text;
  final List<VerifiedCitation> citations;
  final List<UnverifiedCandidate> candidates;
  final List<WebSource> sources;
}

class AssistantError extends AssistantEvent {
  const AssistantError(this.failure);
  final AssistantFailure failure;
}
