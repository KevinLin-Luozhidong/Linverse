class DiagnosisQuestion {
  const DiagnosisQuestion({
    required this.prompt,
    required this.options,
    required this.correctIndex,
    required this.topic,
  });

  final String prompt;
  final List<String> options;
  final int correctIndex;
  final String topic;

  bool get valid =>
      prompt.trim().isNotEmpty &&
      topic.trim().isNotEmpty &&
      options.length >= 2 &&
      options.every((option) => option.trim().isNotEmpty) &&
      correctIndex >= 0 &&
      correctIndex < options.length;
}

class DiagnosisPaper {
  const DiagnosisPaper(this.questions, {required this.attribution});

  static const count = 12;
  final List<DiagnosisQuestion> questions;
  final String attribution;

  bool get valid =>
      attribution.trim().isNotEmpty &&
      questions.length == count &&
      questions.every((question) => question.valid);
}

abstract interface class DiagnosisRepository {
  Future<List<String>> subjects();
  Future<DiagnosisPaper> load(String subject);
}

class DiagnosisUnavailable implements Exception {}

class UnavailableDiagnosisRepository implements DiagnosisRepository {
  const UnavailableDiagnosisRepository();

  @override
  Future<List<String>> subjects() async => throw DiagnosisUnavailable();

  @override
  Future<DiagnosisPaper> load(String subject) async =>
      throw DiagnosisUnavailable();
}
