import 'dart:async';

import 'package:flutter/foundation.dart';

import '../platform/image_attachment.dart';
import '../platform/local_storage.dart';
import 'models.dart';
import 'repository.dart';

enum ReplyState { streaming, typing, complete, stopped, failed }

class AssistantTurn {
  AssistantTurn._start(AssistantRequest request)
    : _request = request,
      preview = request.attachment?.preview,
      state = ReplyState.streaming;
  AssistantTurn._complete(AssistantMessage this.message)
    : preview = null,
      state = ReplyState.complete;

  AssistantRequest? _request;
  AssistantRequest? get request => _request;
  final Uint8List? preview;
  AssistantMessage? message;
  ReplyState state;
  String? error;

  /// 流式状态文案（原站 streamStatus，Assistant.tsx:666/998/1451）：
  /// 发送即「正在思考…」，SSE status 事件逐条覆盖，done 后改由
  /// message.thinkText 显示完成标注。
  String streamStatus = '正在思考…';
  bool get awaitingImage =>
      request?.attachment != null && _partial.isEmpty && message == null;
  final _partial = StringBuffer();

  String get question => message?.question ?? request!.question;
  String get modelName => message?.modelName ?? request!.model.name;

  /// 打字机中只露已打出的部分（原站 TypeMsg text.slice(0, n)）；
  /// 全文在 message.answer，复制/分享/存错题仍用全文。
  int _typed = 0;
  String get answer {
    final full = message?.answer ?? _partial.toString();
    return state == ReplyState.typing
        ? full.substring(0, _typed.clamp(0, full.length))
        : full;
  }
}

class AssistantController extends ChangeNotifier {
  AssistantController(this.repository, {this.selection, LocalStorage? storage})
    : _storage = storage ?? createLocalStorage() {
    // 原站 Assistant.tsx:558/561/617 挂载现读三开关。
    _deepThinking = _storage.read('linverse.deepThink') == '1';
    _webSearch = _storage.read('linverse.webSearch') == '1';
    _useKb = _storage.read('linverse.useKb') != '0';
  }

  final AssistantRepository repository;
  final LocalStorage _storage;
  final turns = <AssistantTurn>[];
  final ValueNotifier<ModelOption>? selection;
  ModelOption _model = builtInModels.options.first;
  ModelOption get model => selection?.value ?? _model;
  set model(ModelOption value) {
    _model = value;
    selection?.value = value;
  }

  // 三开关写回本机存储（原站 Assistant.tsx:1259/1269/1276），
  // 查漏页现读 linverse.deepThink，两页开关状态一致。
  bool _deepThinking = false;
  bool get deepThinking => _deepThinking;
  set deepThinking(bool value) {
    _deepThinking = value;
    _storage.write('linverse.deepThink', value ? '1' : '0');
  }

  bool _webSearch = false;

  /// 原站 webSearchAvailable（Assistant.tsx:605）：开关开着但不可用
  /// 时发送不带联网搜索（:978 webSearch && webSearchAvailable）。
  bool webSearchAvailable = true;
  bool get webSearch => _webSearch;
  set webSearch(bool value) {
    _webSearch = value;
    _storage.write('linverse.webSearch', value ? '1' : '0');
  }

  bool _useKb = true; // 查课本，原站默认开
  bool get useKb => _useKb;
  set useKb(bool value) {
    _useKb = value;
    _storage.write('linverse.useKb', value ? '1' : '0');
  }

  String? conversationId;
  String? favoriteId;
  int libraryRevision = 0;
  bool _switching = false;
  bool _disposed = false;
  StreamSubscription<AssistantEvent>? _subscription;
  AssistantTurn? _active;

  bool get streaming => _active != null;
  bool get switching => _switching;

  void send(
    String question, {
    String? directAnswerTo,
    ImageAttachment? attachment,
  }) {
    if (streaming || switching || question.trim().isEmpty) {
      return;
    }
    _start(
      AssistantRequest(
        question: question,
        conversationId: conversationId,
        model: model,
        deepThinking: deepThinking,
        webSearch: webSearch && webSearchAvailable,
        useKb: useKb,
        directAnswerTo: directAnswerTo,
        attachment: attachment,
      ),
    );
  }

  void retry(AssistantTurn turn) {
    if (streaming ||
        switching ||
        turns.lastOrNull != turn ||
        (turn.state != ReplyState.failed && turn.state != ReplyState.stopped)) {
      return;
    }
    turns.removeLast();
    _start(turn.request!);
  }

  void _start(AssistantRequest request) {
    final turn = AssistantTurn._start(request);
    turns.add(turn);
    _active = turn;

    void fail(Object error) {
      if (_active != turn) {
        return;
      }
      turn.error = AssistantFailure.describe(error);
      _finish(ReplyState.failed);
    }

    void receive(AssistantEvent event) {
      if (_active != turn) {
        return;
      }
      switch (event) {
        case AssistantToken():
          turn._partial.write(event.text);
          notifyListeners();
        case AssistantReset():
          turn._partial.clear();
          notifyListeners();
        case AssistantStatus():
          turn.streamStatus = event.text;
          notifyListeners();
        case AssistantError():
          fail(event.failure);
        case AssistantDone():
          final answer = event.text ?? turn.answer;
          if (answer.trim().isEmpty ||
              event.messageId.trim().isEmpty ||
              event.conversationId.trim().isEmpty ||
              (request.conversationId != null &&
                  request.conversationId != event.conversationId)) {
            fail(AssistantFailure.interrupted);
            return;
          }
          conversationId = event.conversationId;
          turn.message = AssistantMessage(
            id: event.messageId,
            question: request.question,
            modelName: request.model.name,
            answer: answer,
            citations: event.citations,
            candidates: event.candidates,
            sources: event.sources,
            citationStatus: event.citationStatus,
            thinkSeconds: event.thinkSeconds,
            // 原站落消息时 deepThink 取发送时的开关值
            // （Assistant.tsx:1020/1055），不是 done 字段。
            deepThink: request.deepThinking,
            webSearched: event.webSearched,
            kbUsed: event.kbUsed,
            fallback: event.fallback,
          );
          turn._partial.clear();
          turn._request = null;
          libraryRevision++;
          if (event.typewriter) {
            // 整段回落回答走打字机（原站 TypeMsg 6 字/28ms）；
            // 流式回答直接 complete，无打字机、无直接回答。
            _finish(ReplyState.typing);
            _startTyping(turn);
          } else {
            _finish(ReplyState.complete);
          }
      }
    }

    try {
      _subscription = repository
          .ask(request)
          .listen(
            receive,
            onError: fail,
            onDone: () => fail(AssistantFailure.interrupted),
          );
      notifyListeners();
    } catch (error) {
      fail(error);
    }
  }

  void _cancel() {
    _active = null;
    _subscription?.cancel().ignore();
    _subscription = null;
  }

  void _finish(ReplyState state) {
    _active!.state = state;
    _cancel();
    notifyListeners();
  }

  final _typingTimers = <AssistantTurn, Timer>{};

  void _startTyping(AssistantTurn turn) {
    _typingTimers[turn]?.cancel();
    _typingTimers[turn] = Timer.periodic(const Duration(milliseconds: 28), (
      timer,
    ) {
      if (_disposed || turn.state != ReplyState.typing) {
        timer.cancel();
        _typingTimers.remove(turn);
        return;
      }
      turn._typed += 6;
      if (turn._typed >= (turn.message?.answer.length ?? 0)) {
        skipTyping(turn);
      } else {
        notifyListeners();
      }
    });
  }

  /// 直接回答：跳过打字机显全文（原站 onSkip setN(text.length)）。
  void skipTyping(AssistantTurn turn) {
    if (turn.state != ReplyState.typing) return;
    _typingTimers.remove(turn)?.cancel();
    turn._typed = turn.message?.answer.length ?? 0;
    turn.state = ReplyState.complete;
    notifyListeners();
  }

  void _cancelTyping() {
    for (final timer in _typingTimers.values) {
      timer.cancel();
    }
    _typingTimers.clear();
    for (final turn in turns) {
      if (turn.state == ReplyState.typing) {
        turn._typed = turn.message?.answer.length ?? 0;
        turn.state = ReplyState.complete;
      }
    }
  }

  void stop() {
    if (streaming) {
      _finish(ReplyState.stopped);
    }
  }

  Future<void> _exclusive(Future<void> Function() action) async {
    if (_disposed || switching) {
      return;
    }
    _switching = true;
    notifyListeners();
    try {
      await action();
    } finally {
      _switching = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<void> open(LibraryItem? item) => _exclusive(() async {
    final (id, history) = switch (item) {
      null => (
        (await repository.createConversation()).id,
        <AssistantMessage>[],
      ),
      ConversationSummary() => (item.id, await repository.messages(item.id)),
      AssistantFavorite() => (item.conversationId, [item.message]),
    };
    if (!_disposed) {
      _cancel();
      _cancelTyping();
      conversationId = id;
      favoriteId = item is AssistantFavorite ? item.id : null;
      turns
        ..clear()
        ..addAll(history.map(AssistantTurn._complete));
      if (item == null) {
        libraryRevision++;
      }
    }
  });

  Future<void> delete(Set<String> ids, {required bool favorites}) => _exclusive(
    () async {
      if (favorites) {
        await repository.deleteFavorites(ids);
      } else {
        await repository.deleteConversations(ids);
      }
      if (!_disposed && ids.contains(favorites ? favoriteId : conversationId)) {
        _cancel();
        _cancelTyping();
        conversationId = favoriteId = null;
        turns.clear();
      }
    },
  );

  Future<void> favorite(AssistantMessage message) async {
    await repository.favorite(conversationId!, message.id);
    if (!_disposed) {
      libraryRevision++;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _cancel();
    _cancelTyping();
    super.dispose();
  }
}
