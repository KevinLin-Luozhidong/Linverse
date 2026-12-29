import '../api/api_client.dart';
import '../api/http_api_client.dart';
import '../assistant/models.dart';
import '../auth/repository.dart' show ProfileSessionStore;
import 'profile_page.dart';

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

/// 与 HttpAuthRepository 共用 client 和 sessionStore；client.headersProvider
/// 必须通过 profileAuthHeaders 读取同一 store，不能缓存首次登录的请求头。
class HttpProfileRepository
    implements ProfileRepository, ProfileStatsRepository {
  HttpProfileRepository(this.client, {required this.sessionStore});

  final HttpApiClient client;
  final ProfileSessionStore sessionStore;

  Future<String> _id() async =>
      (await sessionStore.read())?.profileId ?? (throw ProfileUnavailable());

  Future<Map<String, dynamic>> _profile() async {
    final id = await _id();
    final data = await client.get('/profiles');
    if (data case [final Map<String, dynamic> first, ...]
        when '${first['id']}' == id) {
      return first;
    }
    throw ProfileUnavailable();
  }

  @override
  Future<Profile> load() async {
    final profile = await _profile();
    if (profile['name'] is! String) throw ProfileUnavailable();
    return Profile(
      nickname: profile['name'],
      username: profile['id'].toString(),
      email: '', // 旧账号无邮箱。
      // 无周题量、正确率、薄弱点来源；页面统计走 loadStats。
      report: const LearningReport(
        weeklyQuestions: 0,
        accuracyPercent: null,
        weakTopics: [],
      ),
      favorites: const [], // 收藏走助手线 conversations。
    );
  }

  @override
  Future<ProfileStats> loadStats() async {
    final data = await client.get('/stats?profileId=${await _id()}');
    if (data is! Map) throw ProfileUnavailable();
    int count(String key) {
      final value = data[key];
      return value is num && value.isFinite ? value.toInt() : 0;
    }

    final dates = data['recentCheckins'];
    return ProfileStats(
      streakDays: count('streakDays'),
      checkinDays: count('checkinDays'),
      mistakeCount: count('mistakeCount'),
      masteredMistakeCount: count('masteredMistakeCount'),
      noteCount: count('noteCount'),
      wordCount: count('wordCount'),
      recentCheckins: dates is List
          ? dates.whereType<String>().toList()
          : const [],
    );
  }

  @override
  Future<List<ProfileBadge>> loadBadges() async {
    final data = await client.get('/badges?profileId=${await _id()}');
    if (data is! List) throw ProfileUnavailable();
    return [
      for (final badge in data)
        if (badge case {'id': final String id, 'unlocked': final bool unlocked})
          ProfileBadge(id, unlocked),
    ];
  }

  @override
  Future<ProfileAccountState> loadAccountState() async {
    final profile = await _profile();
    final id = profile['id'].toString();
    bool? passwordSet;
    try {
      final status = await client.get('/profiles/$id/password-status');
      if (status case {'passwordSet': final bool value}) passwordSet = value;
    } on ApiError {
      // 仅隐藏密码提示，不丢弃已取到的头像和 ID。
    }
    return ProfileAccountState(
      id: id,
      avatarUrl: profile['avatar_url'],
      passwordSet: passwordSet,
    );
  }

  @override
  Future<void> checkin() async {
    await client.post('/checkin', body: {'profileId': await _id()});
  }
}
