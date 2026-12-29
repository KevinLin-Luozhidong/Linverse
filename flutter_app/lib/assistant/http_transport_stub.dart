import 'repository.dart';

AssistantHttpTransport createAssistantHttpTransport() =>
    (_) => throw UnsupportedError('当前平台没有可用的流式 HTTP 传输');
