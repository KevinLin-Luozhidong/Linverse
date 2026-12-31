/// 查漏补缺数据模型：逐项对照原站 frontend/src/api.ts 的 Diag* 类型
/// （968-997）与 Diagnosis.tsx 的用法。字段名与原站接口一致，
/// 接入真实接口时按同名 JSON 映射即可，不在页面里编造计数/历史。
library;

import 'dart:async';
import 'dart:convert';

import 'fetch_stub.dart'
    if (dart.library.js_interop) 'fetch_web.dart'
    as diag_fetch;

/// DiagBookStat：某学科一本书的知识点数与题数。
class DiagBookStat {
  const DiagBookStat({
    required this.book,
    required this.points,
    required this.questions,
  });

  final String book;
  final int points;
  final int questions;
}

/// DiagSubject：学科 + 其下各书统计。卡片 meta 与范围 chips 都从 books 汇总。
class DiagSubject {
  const DiagSubject({required this.subject, required this.books});

  final String subject;
  final List<DiagBookStat> books;

  int get totalPoints => books.fold(0, (n, b) => n + b.points);
  int get totalQuestions => books.fold(0, (n, b) => n + b.questions);
}

/// DiagHistoryItem：上次记录条用 history[0]。
class DiagHistoryItem {
  const DiagHistoryItem({
    required this.id,
    required this.subject,
    required this.book,
    required this.total,
    required this.correct,
    required this.weakPointNames,
    required this.createdAt,
  });

  final int id;
  final String subject;
  final String? book;
  final int total;
  final int correct;
  final List<String> weakPointNames;
  final DateTime createdAt;
}

class DiagChoice {
  const DiagChoice({required this.key, required this.text});

  final String key;
  final String text;
}

enum DiagQuestionType { choice, numeric }

/// DiagQuestion：choice 带 choices，numeric 为填空（choices 为 null）。
class DiagnosisQuestion {
  const DiagnosisQuestion({
    required this.questionId,
    required this.pointId,
    required this.pointName,
    required this.type,
    required this.prompt,
    this.choices,
  });

  final String questionId;
  final String pointId;
  final String pointName;
  final DiagQuestionType type;
  final String prompt;
  final List<DiagChoice>? choices;

  bool get valid =>
      questionId.trim().isNotEmpty &&
      pointName.trim().isNotEmpty &&
      prompt.trim().isNotEmpty &&
      (type == DiagQuestionType.numeric ||
          (choices != null &&
              choices!.length >= 2 &&
              choices!.every(
                (c) => c.key.trim().isNotEmpty && c.text.trim().isNotEmpty,
              )));
}

/// DiagQuiz：一次抽题的整卷。book 为 null = 全科。
class DiagnosisPaper {
  const DiagnosisPaper({
    required this.subject,
    required this.book,
    required this.questions,
  });

  static const targetCount = 12;
  final String subject;
  final String? book;
  final List<DiagnosisQuestion> questions;

  bool get valid =>
      subject.trim().isNotEmpty &&
      questions.isNotEmpty &&
      questions.map((item) => item.questionId).toSet().length ==
          questions.length &&
      questions.every((question) => question.valid);
}

/// 提交的一道答案（原站 answers: {questionId, answer}[]）。
class DiagAnswer {
  const DiagAnswer({required this.questionId, required this.answer});

  final String questionId;
  final String answer;
}

/// DiagResultItem：逐题判分结果。
class DiagResultItem {
  const DiagResultItem({
    required this.questionId,
    required this.correct,
    required this.correctAnswer,
    required this.explanation,
    required this.pointId,
    required this.pointName,
  });

  final String questionId;
  final bool correct;
  final String correctAnswer;
  final String explanation;
  final String pointId;
  final String pointName;
}

/// DiagPrerequisite：薄弱点的先修知识点。
class DiagPrerequisite {
  const DiagPrerequisite({
    required this.pointId,
    required this.name,
    required this.book,
    required this.page,
  });

  final String pointId;
  final String name;
  final String book;
  final int? page;
}

/// DiagWeakPoint：薄弱知识点，指回教材书/章节/页。
class DiagWeakPoint {
  const DiagWeakPoint({
    required this.pointId,
    required this.name,
    required this.book,
    required this.chapter,
    required this.page,
    required this.prerequisites,
  });

  final String pointId;
  final String name;
  final String book;
  final String chapter;
  final int? page;
  final List<DiagPrerequisite> prerequisites;
}

/// DiagSubmitResult：判分总结果。
class DiagSubmitResult {
  const DiagSubmitResult({
    required this.total,
    required this.correct,
    required this.results,
    required this.weakPoints,
  });

  final int total;
  final int correct;
  final List<DiagResultItem> results;
  final List<DiagWeakPoint> weakPoints;
}

abstract interface class DiagnosisRepository {
  /// GET /diagnosis/subjects
  Future<List<DiagSubject>> subjects();

  /// GET /diagnosis/history（原站失败静默，不挡选科）
  Future<List<DiagHistoryItem>> history();

  /// POST /diagnosis/start {subject, book?}；book 为 null = 全科
  Future<DiagnosisPaper> start(String subject, String? book);

  /// POST /diagnosis/submit {subject, book?, answers}
  Future<DiagSubmitResult> submit(
    String subject,
    String? book,
    List<DiagAnswer> answers,
  );
}

class DiagnosisUnavailable implements Exception {}

class UnavailableDiagnosisRepository implements DiagnosisRepository {
  const UnavailableDiagnosisRepository();

  @override
  Future<List<DiagSubject>> subjects() async => throw DiagnosisUnavailable();

  @override
  Future<List<DiagHistoryItem>> history() async => throw DiagnosisUnavailable();

  @override
  Future<DiagnosisPaper> start(String subject, String? book) async =>
      throw DiagnosisUnavailable();

  @override
  Future<DiagSubmitResult> submit(
    String subject,
    String? book,
    List<DiagAnswer> answers,
  ) async => throw DiagnosisUnavailable();
}

/// 真实接口错误：[message] 为原站 req() 同款可展示文案，
/// [code] 保留后端 error code（如 need_site_password），
/// [status] 为 HTTP 状态码（网络层失败时为 null）。
class DiagnosisApiException implements Exception {
  const DiagnosisApiException(this.message, {this.code, this.status});

  final String message;
  final String? code;
  final int? status;

  @override
  String toString() => message;
}

/// 传输层签名与 lib/api/api_client.dart 的 ApiClient.request 一致
/// （path 形如 '/diagnosis/subjects'，返回已解码 JSON），
/// A 线统一 HTTP 层落地后可直接把 apiClient.request 传进来，
/// diagnosis 自带 fetch 随之退役。账号 profile 头、站点密码
/// Cookie 都归传输层管，这里不读不存任何凭证。
typedef DiagnosisTransport = Future<Object?> Function(
  String path, {
  required String method,
  Object? body,
});

/// 真实 HTTP 仓储：逐项对齐原站 api.ts 的 diagSubjects / diagStart /
/// diagSubmit / diagHistory 与 backend/src/routes/diagnosis.js。
/// 不注入 [transport] 时走 diagnosis 自带最小 fetch（Web 同源
/// Cookie，见 fetch_web.dart）；[baseUrl] 约定与原站 VITE_API_URL
/// 及 ApiConfig.API_BASE_URL 相同：为空走同源相对路径，
/// 非空为站点根（请求拼 `$baseUrl/api<path>`）。
class HttpDiagnosisRepository implements DiagnosisRepository {
  const HttpDiagnosisRepository({
    this.baseUrl = const String.fromEnvironment('API_BASE_URL'),
    this.transport,
    this.timeout = const Duration(seconds: 20),
  });

  final String baseUrl;
  final DiagnosisTransport? transport;

  /// 原站 req() 默认 20 秒超时，防界面一直转圈。
  final Duration timeout;

  @override
  Future<List<DiagSubject>> subjects() async {
    final json = await _request('/diagnosis/subjects', method: 'GET');
    return [
      for (final item in _list(json, 'subjects'))
        DiagSubject(
          subject: _string(_map(item, 'subject'), 'subject'),
          books: [
            for (final book in _list(_map(item, 'subject')['books'], 'books'))
              DiagBookStat(
                book: _string(_map(book, 'book'), 'book'),
                points: _int(_map(book, 'book'), 'points'),
                questions: _int(_map(book, 'book'), 'questions'),
              ),
          ],
        ),
    ];
  }

  @override
  Future<List<DiagHistoryItem>> history() async {
    final json = await _request('/diagnosis/history', method: 'GET');
    return [
      for (final item in _list(json, 'history'))
        DiagHistoryItem(
          id: _int(_map(item, 'history'), 'id'),
          subject: _string(_map(item, 'history'), 'subject'),
          book: _nullableString(_map(item, 'history'), 'book'),
          total: _int(_map(item, 'history'), 'total'),
          correct: _int(_map(item, 'history'), 'correct'),
          weakPointNames: [
            for (final name in _list(
              _map(item, 'history')['weakPointNames'],
              'weakPointNames',
            ))
              _stringValue(name, 'weakPointNames'),
          ],
          createdAt: _dateTime(_map(item, 'history'), 'createdAt'),
        ),
    ];
  }

  @override
  Future<DiagnosisPaper> start(String subject, String? book) async {
    // 原站 {subject, book: book || undefined}：全科时不带 book 字段。
    final json = await _request(
      '/diagnosis/start',
      method: 'POST',
      body: {
        'subject': subject,
        if (book != null && book.isNotEmpty) 'book': book,
      },
    );
    final quiz = _map(json, 'quiz');
    return DiagnosisPaper(
      subject: _string(quiz, 'subject'),
      book: _nullableString(quiz, 'book'),
      questions: [
        for (final item in _list(quiz['questions'], 'questions'))
          _question(_map(item, 'question')),
      ],
    );
  }

  @override
  Future<DiagSubmitResult> submit(
    String subject,
    String? book,
    List<DiagAnswer> answers,
  ) async {
    final json = await _request(
      '/diagnosis/submit',
      method: 'POST',
      body: {
        'subject': subject,
        if (book != null && book.isNotEmpty) 'book': book,
        'answers': [
          for (final answer in answers)
            {'questionId': answer.questionId, 'answer': answer.answer},
        ],
      },
    );
    final result = _map(json, 'submitResult');
    return DiagSubmitResult(
      total: _int(result, 'total'),
      correct: _int(result, 'correct'),
      results: [
        for (final item in _list(result['results'], 'results'))
          DiagResultItem(
            questionId: _id(_map(item, 'result'), 'questionId'),
            correct: _bool(_map(item, 'result'), 'correct'),
            correctAnswer: _id(_map(item, 'result'), 'correctAnswer'),
            explanation: _string(_map(item, 'result'), 'explanation'),
            pointId: _id(_map(item, 'result'), 'pointId'),
            pointName: _string(_map(item, 'result'), 'pointName'),
          ),
      ],
      weakPoints: [
        for (final item in _list(result['weakPoints'], 'weakPoints'))
          DiagWeakPoint(
            pointId: _id(_map(item, 'weakPoint'), 'pointId'),
            name: _string(_map(item, 'weakPoint'), 'name'),
            book: _string(_map(item, 'weakPoint'), 'book'),
            chapter: _string(_map(item, 'weakPoint'), 'chapter'),
            page: _nullableInt(_map(item, 'weakPoint'), 'page'),
            prerequisites: [
              for (final pre in _list(
                _map(item, 'weakPoint')['prerequisites'],
                'prerequisites',
              ))
                DiagPrerequisite(
                  pointId: _id(_map(pre, 'prerequisite'), 'pointId'),
                  name: _string(_map(pre, 'prerequisite'), 'name'),
                  book: _string(_map(pre, 'prerequisite'), 'book'),
                  page: _nullableInt(_map(pre, 'prerequisite'), 'page'),
                ),
            ],
          ),
      ],
    );
  }

  DiagnosisQuestion _question(Map<String, Object?> json) {
    final type = switch (json['type']) {
      'choice' => DiagQuestionType.choice,
      'numeric' => DiagQuestionType.numeric,
      _ => throw const DiagnosisApiException('请求失败'),
    };
    final choices = json['choices'];
    return DiagnosisQuestion(
      questionId: _id(json, 'questionId'),
      pointId: _id(json, 'pointId'),
      pointName: _string(json, 'pointName'),
      type: type,
      prompt: _string(json, 'prompt'),
      choices: choices == null
          ? null
          : [
              for (final choice in _list(choices, 'choices'))
                DiagChoice(
                  key: _string(_map(choice, 'choice'), 'key'),
                  text: _string(_map(choice, 'choice'), 'text'),
                ),
            ],
    );
  }

  Future<Object?> _request(
    String path, {
    required String method,
    Object? body,
  }) async {
    try {
      final send = transport ?? _fetch;
      return await send(path, method: method, body: body).timeout(timeout);
    } on DiagnosisApiException {
      rethrow;
    } on TimeoutException {
      // 原站文案：超时与断网分开提示。
      throw const DiagnosisApiException('请求超时了，网络有点慢，重试一次试试');
    } catch (e) {
      // 注入的统一 HTTP 层已格式化好的错误原样透传文案/code/status
      // （need_site_password 等靠 code 分流）；其余按原站网络层文案。
      final detail = _errorDetail(e);
      throw DiagnosisApiException(
        detail.message ?? '连不上后端服务，确认后端已启动',
        code: detail.code,
        status: detail.status,
      );
    }
  }

  /// 自带 fetch：拼 `$baseUrl/api<path>`，错误映射对齐原站 req()。
  Future<Object?> _fetch(
    String path, {
    required String method,
    Object? body,
  }) async {
    final root = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final response = await diag_fetch.diagnosisFetch(
      '$root/api$path',
      method: method,
      jsonBody: body == null ? null : jsonEncode(body),
      timeout: timeout,
    );
    if (response.status == 204) return const <String, Object?>{};
    Object? decoded;
    try {
      decoded = response.body.isEmpty ? null : jsonDecode(response.body);
    } on FormatException {
      decoded = null;
    }
    if (response.status < 200 || response.status >= 300) {
      // 原站：msg = body.message || body.error，code = body.error。
      var message = '请求失败';
      String? code;
      if (decoded is Map && decoded['error'] is String) {
        code = decoded['error'] as String;
        message = decoded['message'] is String
            ? decoded['message'] as String
            : code;
      }
      throw DiagnosisApiException(message, code: code, status: response.status);
    }
    if (decoded == null) {
      throw DiagnosisApiException('请求失败', status: response.status);
    }
    return decoded;
  }

  /// 从注入层异常提取文案/code/status，各字段独立安全读取：
  /// 只有 displayMessage 没有 message 时也不能被吞成断网。
  /// 程序错误（StateError 等 Error）与解析错误不透传内部文案。
  static ({String? message, String? code, int? status}) _errorDetail(
    Object error,
  ) {
    if (error is Error || error is FormatException) {
      return (message: null, code: null, status: null);
    }
    final dynamic e = error;
    String? readText(Object? Function() get) {
      try {
        final value = get();
        if (value is String && value.trim().isNotEmpty) return value;
      } catch (_) {}
      return null;
    }

    int? status;
    for (final read in [() => e.status, () => e.statusCode]) {
      try {
        final value = read();
        if (value is num) {
          status = value.toInt();
          break;
        }
      } catch (_) {}
    }
    return (
      message: readText(() => e.message) ?? readText(() => e.displayMessage),
      code: readText(() => e.code),
      status: status,
    );
  }

  // ---- JSON 字段读取：类型不对就抛错，绝不编造/兜底假数据 ----

  static Map<String, Object?> _map(Object? value, String field) {
    if (value is Map) {
      return value.map((key, v) => MapEntry(key.toString(), v));
    }
    throw const DiagnosisApiException('请求失败');
  }

  static List<Object?> _list(Object? value, String field) {
    if (value is List) return value;
    throw const DiagnosisApiException('请求失败');
  }

  static String _string(Map<String, Object?> json, String field) =>
      _stringValue(json[field], field);

  static String _stringValue(Object? value, String field) {
    if (value is String) return value;
    throw const DiagnosisApiException('请求失败');
  }

  /// id/答案类字段后端存文本，但容忍数字形态（原样转字符串不改值）。
  static String _id(Map<String, Object?> json, String field) {
    final value = json[field];
    if (value is String) return value;
    if (value is num) return value.toString();
    throw const DiagnosisApiException('请求失败');
  }

  static String? _nullableString(Map<String, Object?> json, String field) {
    final value = json[field];
    if (value == null) return null;
    if (value is String) return value.isEmpty ? null : value;
    throw const DiagnosisApiException('请求失败');
  }

  static int _int(Map<String, Object?> json, String field) {
    final value = _nullableInt(json, field);
    if (value != null) return value;
    throw const DiagnosisApiException('请求失败');
  }

  static int? _nullableInt(Map<String, Object?> json, String field) {
    final value = json[field];
    if (value == null) return null;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  static bool _bool(Map<String, Object?> json, String field) {
    final value = json[field];
    if (value is bool) return value;
    throw const DiagnosisApiException('请求失败');
  }

  static DateTime _dateTime(Map<String, Object?> json, String field) {
    final value = json[field];
    if (value is String) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed;
    }
    throw const DiagnosisApiException('请求失败');
  }
}
