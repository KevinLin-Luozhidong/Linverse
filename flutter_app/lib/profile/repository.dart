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
    implements ProfileRepository, ProfileStatsRepository, SettingsRepository {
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

  // ---- 设置（原站 Settings.tsx / api.ts 对应接口）----

  /// 错误口径与原站 req 一致：后端 message 优先，没有就用 error code；
  /// 断网报原站文案。code 一并带出，供所有者密码报错翻译。
  Future<T> _settings<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on HttpApiError catch (error) {
      throw SettingsFailure(
        error.message?.trim().isNotEmpty == true
            ? error.message!.trim()
            : error.code,
        code: error.code,
      );
    } on ApiError catch (error) {
      throw SettingsFailure(
        error.code == 'network_error'
            ? '连不上后端服务，确认后端已启动'
            : error.displayMessage,
        code: error.code,
      );
    }
  }

  AccountProfile _accountProfile(Object? data) {
    if (data is Map && data['id'] != null && data['name'] is String) {
      return AccountProfile(
        id: '${data['id']}',
        name: data['name'] as String,
        avatarUrl: data['avatar_url'] is String
            ? data['avatar_url'] as String
            : null,
      );
    }
    throw const SettingsFailure('请求失败');
  }

  Future<AccountProfile> _signInProfile(String path, {Object? body}) =>
      _settings(() async {
        final data = await client.post(path, body: body);
        final profile = _accountProfile(data);
        if (data case {'authToken': final String token} when token.isNotEmpty) {
          await sessionStore.write(profile.id, token);
          return profile;
        }
        throw const SettingsFailure('请求失败');
      });

  @override
  Future<String?> currentProfileId() async =>
      (await sessionStore.read())?.profileId;

  @override
  Future<List<AccountProfile>> fetchProfiles() => _settings(() async {
    final data = await client.get('/profiles');
    if (data is! List) throw const SettingsFailure('请求失败');
    return [for (final item in data) _accountProfile(item)];
  });

  @override
  Future<AccountProfile> createProfile(String name) =>
      _signInProfile('/profiles', body: {'name': name});

  @override
  Future<AccountProfile> restoreProfile(String id, String password) =>
      _signInProfile('/profiles/login', body: {'id': id, 'password': password});

  @override
  Future<AccountProfile> renameProfile(
    String id,
    String name, {
    String? token,
  }) async {
    // 原站 putAsProfile 带目标账号自己的凭证改名；本机 client 的请求头
    // 只认当前会话，改非当前账号时临时切过去、改完切回（finally 必恢复）。
    final session = await sessionStore.read();
    final switchBack =
        session != null &&
        session.profileId != id &&
        token != null &&
        token.isNotEmpty;
    if (switchBack) await sessionStore.write(id, token);
    try {
      return await _settings(() async {
        final data = await client.put('/profiles/$id', body: {'name': name});
        return _accountProfile(data);
      });
    } finally {
      if (switchBack) {
        await sessionStore.write(session.profileId, session.token);
      }
    }
  }

  @override
  Future<void> switchProfile(String id, String token) =>
      sessionStore.write(id, token);

  @override
  Future<void> clearSession() => sessionStore.clear();

  @override
  Future<BackendSettings> loadSettings(String profileId) => _settings(() async {
    final data = await client.get(
      '/settings?profileId=${Uri.encodeQueryComponent(profileId)}',
    );
    if (data is! Map) throw const SettingsFailure('请求失败');
    String? text(String key) =>
        data[key] is String ? data[key] as String : null;
    return BackendSettings(
      fontSize: text('fontSize'),
      theme: text('theme'),
      aiProvider: text('aiProvider'),
      aiModel: text('aiModel'),
      aiEndpoint: text('aiEndpoint'),
    );
  });

  @override
  Future<void> saveSettings(String profileId, Map<String, Object?> patch) =>
      _settings(() async {
        await client.put('/settings', body: {'profileId': profileId, ...patch});
      });

  @override
  Future<List<String>> listModels({
    required String provider,
    required String profileId,
    required String aiKey,
  }) => _settings(() async {
    // 原站 listModels 超时 20 秒，让后端的人话超时错误先回来。
    final data = await client.request(
      '/models',
      method: 'POST',
      body: {
        'model': provider,
        'profileId': profileId,
        if (aiKey.isNotEmpty) 'aiKey': aiKey,
      },
      timeout: const Duration(seconds: 20),
    );
    if (data case {'models': final List models}) {
      return models.whereType<String>().toList();
    }
    return const [];
  });

  @override
  Future<bool> sitePasswordSet() => _settings(() async {
    final data = await client.get('/site/status');
    if (data case {'passwordSet': final bool value}) return value;
    throw const SettingsFailure('请求失败');
  });

  @override
  Future<void> setSitePassword(String password, {String? dangerPassword}) =>
      _settings(() async {
        await client.post(
          '/site/password',
          body: {'password': password, 'dangerPassword': dangerPassword},
        );
      });

  @override
  Future<bool> dangerPasswordSet() => _settings(() async {
    final data = await client.get('/site/danger-status');
    if (data case {'dangerSet': final bool value}) return value;
    throw const SettingsFailure('请求失败');
  });

  @override
  Future<void> setDangerPassword(String password, {String? oldPassword}) =>
      _settings(() async {
        await client.post(
          '/site/danger-password',
          body: {'password': password, 'oldPassword': oldPassword},
        );
      });

  @override
  Future<String> verifyOwner(String password) => _settings(() async {
    final data = await client.post(
      '/site/owner-verify',
      body: {'password': password},
    );
    if (data case {'token': final String token} when token.isNotEmpty) {
      return token;
    }
    throw const SettingsFailure('请求失败');
  });

  @override
  Future<bool> signupAllowed() => _settings(() async {
    final data = await client.get('/site/signup-status');
    if (data case {'allow': final bool value}) return value;
    throw const SettingsFailure('请求失败');
  });

  @override
  Future<bool> setSignupAllowed(bool allow, String dangerPassword) =>
      _settings(() async {
        final data = await client.post(
          '/site/signup-allow',
          body: {'allow': allow, 'dangerPassword': dangerPassword},
        );
        if (data case {'allow': final bool value}) return value;
        throw const SettingsFailure('请求失败');
      });

  @override
  Future<bool> accountPasswordSet(String id) => _settings(() async {
    final data = await client.get('/profiles/$id/password-status');
    if (data case {'passwordSet': final bool value}) return value;
    throw const SettingsFailure('请求失败');
  });

  @override
  Future<bool> setAccountPassword(
    String id,
    String password, {
    String? currentPassword,
  }) => _settings(() async {
    final data = await client.post(
      '/profiles/$id/set-password',
      body: {'password': password, 'currentPassword': currentPassword},
    );
    if (data case {'passwordSet': final bool value}) return value;
    throw const SettingsFailure('请求失败');
  });

  @override
  Future<void> wipeAll(String dangerPassword) => _settings(() async {
    await client.post(
      '/site/reset',
      body: {'confirm': 'RESET', 'danger': dangerPassword},
    );
  });

  @override
  Future<String> uploadImage(
    List<int> bytes, {
    required String filename,
    required String mimeType,
  }) => _settings(
    () => client.uploadImage(bytes, filename: filename, mimeType: mimeType),
  );

  @override
  Future<AccountProfile> setAvatar(String id, String avatarUrl) =>
      _settings(() async {
        final data = await client.put(
          '/profiles/$id/avatar',
          body: {'avatarUrl': avatarUrl},
        );
        return _accountProfile(data);
      });
}

/// 设置接口失败：message 是给用户看的后端原文，code 供页面分流翻译
/// （原站 Error & { code } 同款）。
class SettingsFailure implements Exception {
  const SettingsFailure(this.message, {this.code = ''});

  final String message;
  final String code;

  @override
  String toString() => message;
}

class AccountProfile {
  const AccountProfile({required this.id, required this.name, this.avatarUrl});

  final String id;
  final String name;
  final String? avatarUrl;
}

/// 后端 settings 表一行（原站 Settings 接口字段）。
class BackendSettings {
  const BackendSettings({
    this.fontSize,
    this.theme,
    this.aiProvider,
    this.aiModel,
    this.aiEndpoint,
  });

  final String? fontSize;
  final String? theme;
  final String? aiProvider;
  final String? aiModel;
  final String? aiEndpoint;
}

/// 设置页数据面：原站 Settings.tsx 用到的全部接口。
/// 页面只在 repository 实现本接口时接入；未实现时按原站失败态呈现。
abstract interface class SettingsRepository {
  Future<String?> currentProfileId();

  /// GET /profiles：后端只回当前已认证账号，页面与本机索引合并。
  Future<List<AccountProfile>> fetchProfiles();

  /// POST /profiles {name}：建号并把新凭证写入会话（原站 createProfile）。
  Future<AccountProfile> createProfile(String name);

  /// POST /profiles/login {id,password}：恢复账号并写入新凭证。
  Future<AccountProfile> restoreProfile(String id, String password);

  /// PUT /profiles/:id {name}；改非当前账号须带该账号本机凭证 [token]。
  Future<AccountProfile> renameProfile(String id, String name, {String? token});

  /// 切换当前账号：把该账号本机凭证写入会话。
  Future<void> switchProfile(String id, String token);

  Future<void> clearSession();

  Future<BackendSettings> loadSettings(String profileId);

  /// PUT /settings：patch 只带要改的字段（fontSize/theme/aiProvider/
  /// aiModel/aiEndpoint），与原站 saveSettings 同口径。
  Future<void> saveSettings(String profileId, Map<String, Object?> patch);

  /// POST /models {model, profileId, aiKey}。
  Future<List<String>> listModels({
    required String provider,
    required String profileId,
    required String aiKey,
  });

  Future<bool> sitePasswordSet();
  Future<void> setSitePassword(String password, {String? dangerPassword});
  Future<bool> dangerPasswordSet();
  Future<void> setDangerPassword(String password, {String? oldPassword});

  /// POST /site/owner-verify：返回 30 分钟所有者会话 token。
  Future<String> verifyOwner(String password);

  Future<bool> signupAllowed();
  Future<bool> setSignupAllowed(bool allow, String dangerPassword);

  Future<bool> accountPasswordSet(String id);

  /// POST /profiles/:id/set-password；password 传空 = 清除。
  Future<bool> setAccountPassword(
    String id,
    String password, {
    String? currentPassword,
  });

  /// POST /site/reset {confirm:'RESET', danger}：清空所有数据。
  Future<void> wipeAll(String dangerPassword);

  /// POST /api/upload（multipart 字段 file）：返回图片 url。
  Future<String> uploadImage(
    List<int> bytes, {
    required String filename,
    required String mimeType,
  });

  /// PUT /profiles/:id/avatar {avatarUrl}。
  Future<AccountProfile> setAvatar(String id, String avatarUrl);
}
