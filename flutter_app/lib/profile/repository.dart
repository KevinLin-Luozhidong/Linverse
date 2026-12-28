import '../assistant/models.dart';

class LearningReport {
  const LearningReport({
    required this.weeklyQuestions,
    required this.accuracyPercent,
    required this.weakTopics,
    this.dailyQuestions = const [],
  });

  final int weeklyQuestions;
  final int? accuracyPercent;
  final List<String> weakTopics;
  final List<int> dailyQuestions;
}

class Profile {
  const Profile({
    required this.nickname,
    required this.username,
    required this.email,
    required this.report,
    required this.favorites,
  });

  final String nickname;
  final String username;
  final String email;
  final LearningReport report;
  final List<AssistantFavorite> favorites;
}

abstract interface class ProfileRepository {
  Future<Profile> load();
}

class ProfileUnavailable implements Exception {}

class UnavailableProfileRepository implements ProfileRepository {
  const UnavailableProfileRepository();

  @override
  Future<Profile> load() async => throw ProfileUnavailable();
}
