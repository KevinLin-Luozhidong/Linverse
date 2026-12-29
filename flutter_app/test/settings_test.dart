import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/api/http_api_client.dart';
import 'package:linverse_app/assistant/models.dart';
import 'package:linverse_app/auth/repository.dart' as auth;
import 'package:linverse_app/platform/image_attachment.dart';
import 'package:linverse_app/platform/local_storage.dart';
import 'package:linverse_app/platform/platform_adapter.dart';
import 'package:linverse_app/profile/preferences.dart';
import 'package:linverse_app/profile/profile_page.dart'
    show
        ProfileAccountState,
        ProfileBadge,
        ProfilePage,
        ProfileStats,
        ProfileStatsRepository;
import 'package:linverse_app/profile/repository.dart';
import 'package:linverse_app/profile/settings_local.dart';

class FakePlatform implements PlatformAdapter {
  PickedFile? file;

  @override
  Future<PickedFile?> pickFile() async => file;

  @override
  Future<void> copyText(String text) async {}

  @override
  Future<void> shareText(String text) async {}

  @override
  Future<void> openExternal(Uri uri) async {}
}

/// 内存后端：字段与错误文案照原站后端契约。
class FakeSettingsRepository
    implements ProfileRepository, ProfileStatsRepository, SettingsRepository {
  String? pid = '1';
  final accounts = <String, AccountProfile>{
    '1': const AccountProfile(id: '1', name: '小林'),
    '2': const AccountProfile(id: '2', name: '小红'),
  };
  final passwords = <String, String>{'2': 'password123'};
  final settings = <String, BackendSettings>{
    '1': const BackendSettings(
      aiProvider: 'custom',
      aiEndpoint: 'https://open.bigmodel.cn/api/paas/v4/chat/completions',
      aiModel: 'glm-4v-flash',
    ),
    '2': const BackendSettings(aiProvider: 'deepseek'),
  };
  bool sitePw = true;
  bool danger = true;
  bool signup = true;
  String dangerPw = 'ownerpass123';
  int nextId = 3;
  List<int>? uploadedBytes;
  String? uploadedMime;
  String? uploadedName;
  String? avatarUrl;

  @override
  Future<Profile> load() async => Profile(
    nickname: accounts[pid]?.name ?? '我',
    username: pid ?? '',
    email: '',
    report: const LearningReport(
      weeklyQuestions: 0,
      accuracyPercent: null,
      weakTopics: [],
    ),
    favorites: const <AssistantFavorite>[],
  );

  @override
  Future<ProfileStats> loadStats() async => const ProfileStats(
    streakDays: 3,
    mistakeCount: 20,
    masteredMistakeCount: 12,
    noteCount: 6,
    wordCount: 25,
    checkinDays: 9,
  );

  @override
  Future<List<ProfileBadge>> loadBadges() async => const [];

  @override
  Future<ProfileAccountState> loadAccountState() async => ProfileAccountState(
    id: pid,
    avatarUrl: avatarUrl,
    passwordSet: pid != null && passwords.containsKey(pid),
  );

  @override
  Future<void> checkin() async {}

  @override
  Future<String?> currentProfileId() async => pid;

  @override
  Future<List<AccountProfile>> fetchProfiles() async {
    final current = accounts[pid];
    if (current == null) throw const SettingsFailure('请先验证账号');
    return [current];
  }

  @override
  Future<AccountProfile> createProfile(String name) async {
    if (!signup) throw const SettingsFailure('站长暂未开放新账号注册');
    final id = '${nextId++}';
    final created = AccountProfile(id: id, name: name);
    accounts[id] = created;
    pid = id;
    return created;
  }

  @override
  Future<AccountProfile> restoreProfile(String id, String password) async {
    if (passwords[id] != password || !accounts.containsKey(id)) {
      throw const SettingsFailure('账号 ID 或密码不正确', code: 'login_failed');
    }
    pid = id;
    return accounts[id]!;
  }

  @override
  Future<AccountProfile> renameProfile(
    String id,
    String name, {
    String? token,
  }) async {
    final old = accounts[id]!;
    final updated = AccountProfile(
      id: id,
      name: name,
      avatarUrl: old.avatarUrl,
    );
    accounts[id] = updated;
    return updated;
  }

  @override
  Future<void> switchProfile(String id, String token) async {
    pid = id;
  }

  @override
  Future<void> clearSession() async {
    pid = null;
  }

  @override
  Future<BackendSettings> loadSettings(String profileId) async =>
      settings[profileId] ?? const BackendSettings();

  @override
  Future<void> saveSettings(
    String profileId,
    Map<String, Object?> patch,
  ) async {
    final old = settings[profileId] ?? const BackendSettings();
    settings[profileId] = BackendSettings(
      fontSize: patch['fontSize'] as String? ?? old.fontSize,
      theme: patch['theme'] as String? ?? old.theme,
      aiProvider: patch['aiProvider'] as String? ?? old.aiProvider,
      aiModel: patch['aiModel'] as String? ?? old.aiModel,
      aiEndpoint: patch['aiEndpoint'] as String? ?? old.aiEndpoint,
    );
  }

  @override
  Future<List<String>> listModels({
    required String provider,
    required String profileId,
    required String aiKey,
  }) async => const ['glm-4-plus', 'glm-4-air'];

  @override
  Future<bool> sitePasswordSet() async => sitePw;

  @override
  Future<void> setSitePassword(
    String password, {
    String? dangerPassword,
  }) async {
    if (sitePw && dangerPassword != dangerPw) {
      throw const SettingsFailure('所有者密码不对：只有本人能改访问密码');
    }
    sitePw = true;
  }

  @override
  Future<bool> dangerPasswordSet() async => danger;

  @override
  Future<void> setDangerPassword(String password, {String? oldPassword}) async {
    if (danger && oldPassword != dangerPw) {
      throw const SettingsFailure('旧的所有者密码不对');
    }
    danger = true;
    dangerPw = password;
  }

  @override
  Future<String> verifyOwner(String password) async {
    if (password != dangerPw) {
      throw const SettingsFailure('所有者密码不正确', code: 'owner_password_invalid');
    }
    return 'owner-token';
  }

  @override
  Future<bool> signupAllowed() async => signup;

  @override
  Future<bool> setSignupAllowed(bool allow, String dangerPassword) async {
    if (dangerPassword != dangerPw) {
      throw const SettingsFailure('所有者密码不对：只有本人能改这个开关');
    }
    signup = allow;
    return allow;
  }

  @override
  Future<bool> accountPasswordSet(String id) async => passwords.containsKey(id);

  @override
  Future<bool> setAccountPassword(
    String id,
    String password, {
    String? currentPassword,
  }) async {
    if (passwords.containsKey(id) && currentPassword != passwords[id]) {
      throw const SettingsFailure('当前密码不对');
    }
    if (password.isEmpty) {
      passwords.remove(id);
    } else {
      passwords[id] = password;
    }
    return passwords.containsKey(id);
  }

  @override
  Future<void> wipeAll(String dangerPassword) async {
    if (dangerPassword != dangerPw) {
      throw const SettingsFailure('所有者密码不对：只有本人能清空数据');
    }
    accounts.clear();
    passwords.clear();
  }

  @override
  Future<String> uploadImage(
    List<int> bytes, {
    required String filename,
    required String mimeType,
  }) async {
    uploadedBytes = bytes;
    uploadedName = filename;
    uploadedMime = mimeType;
    return 'https://example.com/avatar.png';
  }

  @override
  Future<AccountProfile> setAvatar(String id, String url) async {
    avatarUrl = url;
    final old = accounts[id]!;
    final updated = AccountProfile(id: id, name: old.name, avatarUrl: url);
    accounts[id] = updated;
    return updated;
  }
}

InMemoryLocalStorage seededStorage([Map<String, String> extra = const {}]) {
  return InMemoryLocalStorage({
    'linverse.profileId': '1',
    'linverse.profileToken.1': 'token-1',
    'linverse.profileToken.2': 'token-2',
    'linverse.profileIndex': jsonEncode([
      {'id': '1', 'name': '小林'},
      {'id': '2', 'name': '小红'},
    ]),
    ...extra,
  });
}

extension on WidgetTester {
  Future<void> settle() async {
    await pump();
    await pump(const Duration(milliseconds: 100));
    await pump(const Duration(milliseconds: 450));
  }

  Future<void> tapText(String text) async {
    final target = find.text(text).last;
    await ensureVisible(target);
    await settle();
    await tap(target);
    await settle();
  }

  Future<void> enterHint(String hint, String value) async {
    final field = find.widgetWithText(TextField, hint).last;
    await ensureVisible(field);
    await settle();
    await enterText(field, value);
    await settle();
  }

  Future<void> openSettings(
    FakeSettingsRepository repo,
    InMemoryLocalStorage storage, {
    ProfilePreferences? prefs,
    FakePlatform? platform,
  }) async {
    await binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => binding.setSurfaceSize(null));
    await pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfilePage(
            repository: repo,
            desktop: false,
            preferences: prefs ?? ProfilePreferences(),
            platform: platform ?? FakePlatform(),
            localStorage: storage,
          ),
        ),
      ),
    );
    await settle();
    await tapText('设置');
  }

  Future<void> back() async {
    await tap(find.bySemanticsLabel('返回'));
    await settle();
  }
}

void main() {
  group('SettingsLocal（原站 api.ts 本机逻辑）', () {
    test('custom 名称按接口地址推断', () {
      expect(
        SettingsLocal.deriveCustomName('https://open.bigmodel.cn/x'),
        '智谱',
      );
      expect(SettingsLocal.deriveCustomName('http://localhost:11434/v1'), '本地');
      expect(
        SettingsLocal.deriveCustomName('https://api.siliconflow.cn/v1'),
        '硅基流动',
      );
      expect(
        SettingsLocal.deriveCustomName('https://api.deepseek.com/v1'),
        'DeepSeek',
      );
      expect(
        SettingsLocal.deriveCustomName('https://api.openai.com/v1'),
        'OpenAI',
      );
      expect(
        SettingsLocal.deriveCustomName(
          'https://generativelanguage.googleapis.com/v1',
        ),
        'Gemini',
      );
      expect(SettingsLocal.deriveCustomName('https://example.com/v1'), '自定义');
      expect(SettingsLocal.deriveCustomName(), '自定义');
    });

    test('Key/模型名按账号隔离，串供应商脏数据自愈', () {
      final local = SettingsLocal(InMemoryLocalStorage());
      local.setAiKey('key-a', 'custom', '1');
      expect(local.aiKey('custom', '1'), 'key-a');
      expect(local.aiKey('custom', '2'), '');
      local.setAiModel('glm-4v-flash', 'deepseek', '1');
      expect(local.aiModel('deepseek', '1'), 'deepseek-flash');
      expect(local.aiModel('custom', '1'), '');
      local.setAiModel('glm-4v-flash', 'custom', '1');
      expect(local.aiModel('custom', '1'), 'glm-4v-flash');
      expect(local.aiModel('openai', '1'), 'gpt-4o-mini');
    });

    test('旧全局单 Key 按旧模型归位，旧表一次性认领给当时账号', () {
      final storage = InMemoryLocalStorage({
        'linverse.profileId': '1',
        'linverse.aiKey': 'legacy-key',
        'linverse.model': 'custom',
      });
      final local = SettingsLocal(storage);
      expect(local.legacyKeyMap(), {'custom': 'legacy-key'});
      expect(storage.read('linverse.aiKey'), isNull);
      expect(local.aiKey('custom', '1'), 'legacy-key'); // adoptLegacyOnce 一次性认领
    });

    test('seedCustomModel 按账号+地址播种，身份不变不动', () {
      final local = SettingsLocal(InMemoryLocalStorage());
      local.seedCustomModel('1', 'glm-4v-flash', 'https://bigmodel.cn/v1');
      expect(local.aiModel('custom', '1'), 'glm-4v-flash');
      local.setAiModel('my-model', 'custom', '1');
      local.seedCustomModel('1', 'glm-4v-flash', 'https://bigmodel.cn/v1');
      expect(local.aiModel('custom', '1'), 'my-model');
      local.seedCustomModel('2', 'llama3', 'http://localhost:11434/v1');
      expect(local.aiModel('custom', '2'), 'llama3');
    });

    test('深度思考有效模型名', () {
      final local = SettingsLocal(InMemoryLocalStorage());
      expect(local.effectiveModelName('openai', '1', true), 'o3');
      expect(local.effectiveModelName('gemini', '1', true), 'gemini-2.5-flash');
      expect(local.effectiveModelName('openai', '1', false), 'gpt-4o-mini');
      local.setAiModel('o3-mini', 'openai', '1');
      expect(local.effectiveModelName('openai', '1', true), 'o3-mini');
    });

    test('账号索引合并/移除与缓存统计清理', () {
      final storage = seededStorage({
        'linverse.deepThink': '1',
        'big': 'x' * 200000,
      });
      final local = SettingsLocal(storage);
      expect(local.cachedProfiles().length, 2);
      expect(local.cacheMB(), '0.2');
      local.clearCache('1');
      expect(storage.read('linverse.deepThink'), isNull);
      local.removeProfileFromDevice('2');
      expect(local.cachedProfiles().map((p) => p.id), ['1']);
      expect(local.profileToken('2'), '');
    });
  });

  group('HttpProfileRepository 设置接口', () {
    test('改非当前账号临时切会话并切回，错误带后端原文与 code', () async {
      final store = auth.InMemoryProfileSessionStore();
      await store.write('1', 'token-1');
      final requests = <(String, String, Map<String, String>)>[];
      final transport = _FakeTransport((method, uri, headers, body) {
        requests.add((method, uri.path, headers));
        if (uri.path.endsWith('/profiles/2')) {
          return (200, jsonEncode({'id': 2, 'name': '新名字'}));
        }
        return (
          401,
          jsonEncode({
            'error': 'owner_password_invalid',
            'message': '所有者密码不正确',
          }),
        );
      });
      final client = HttpApiClient(
        transport: transport,
        headersProvider: () => auth.profileAuthHeaders(store),
      );
      final repo = HttpProfileRepository(client, sessionStore: store);
      final renamed = await repo.renameProfile('2', '新名字', token: 'token-2');
      expect(renamed.name, '新名字');
      expect(requests.single.$3['x-profile-id'], '2');
      expect((await store.read())?.profileId, '1');
      await expectLater(
        repo.verifyOwner('wrong'),
        throwsA(
          isA<SettingsFailure>()
              .having((e) => e.message, 'message', '所有者密码不正确')
              .having((e) => e.code, 'code', 'owner_password_invalid'),
        ),
      );
    });
  });

  testWidgets('设置菜单真实状态 + 个人资料保存 + 无自创账号设置行', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage({'big': 'x' * 200000});
    await tester.openSettings(repo, storage);
    for (final text in ['小林', '智谱', '共 2 个', '已设置', '缓存 0.2 MB']) {
      expect(find.text(text), findsWidgets, reason: text);
    }
    await tester.tapText('个人资料');
    expect(find.text('账号设置'), findsNothing);
    await tester.enterText(find.byType(TextField).last, '小林同学');
    await tester.settle();
    await tester.tapText('保存');
    expect(find.text('已保存'), findsOneWidget);
    expect(repo.accounts['1']!.name, '小林同学');
    await tester.back();
    expect(find.text('小林同学'), findsWidgets);
  });

  testWidgets('多账号切换/改名/移除/添加/恢复', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage();
    await tester.openSettings(repo, storage);
    await tester.tapText('多账号');
    expect(find.text('小林（当前）'), findsOneWidget);
    // 点名字切换到小红
    await tester.tapText('小红');
    expect(repo.pid, '2');
    expect(find.text('小红（当前）'), findsOneWidget);
    // 改名当前账号
    await tester.tap(find.text('改名').last);
    await tester.settle();
    await tester.enterText(find.byType(TextField).first, '小红同学');
    await tester.tapText('确定');
    expect(find.text('已保存'), findsOneWidget);
    expect(repo.accounts['2']!.name, '小红同学');
    // 移除小林（非当前）
    await tester.tap(find.text('从本设备移除').first);
    await tester.settle();
    await tester.tapText('确认移除');
    expect(find.text('小林'), findsNothing);
    expect(storage.read('linverse.profileToken.1'), isNull);
    // 只剩一个时移除被拦截
    await tester.tap(find.text('从本设备移除').last);
    await tester.settle();
    await tester.tapText('确认移除');
    expect(find.text('至少保留一个账号'), findsOneWidget);
    // 添加新账号并自动切换
    await tester.enterHint('新账号名字', '小明');
    await tester.tapText('添加');
    expect(repo.pid, '3');
    expect(find.text('小明（当前）'), findsOneWidget);
    // 恢复：错密码报后端原文，对密码恢复成功
    await tester.enterHint('账号 ID', '2');
    await tester.enterHint('账号密码', 'wrongpass');
    await tester.tapText('验证并恢复');
    expect(find.text('账号 ID 或密码不正确'), findsOneWidget);
    expect(repo.pid, '3');
    await tester.enterHint('账号密码', 'password123');
    await tester.tapText('验证并恢复');
    expect(find.text('账号恢复成功'), findsOneWidget);
    expect(repo.pid, '2');
  });

  testWidgets('AI 接口供应商/Key/模型列表/custom 推断/旧 Key 采用/深度提示', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage({
      'linverse.deepThink': '1',
      'linverse.aiKeys': jsonEncode({'gemini': 'legacy-gemini-key'}),
      'linverse.profileScopedAdopted': '1',
    });
    await tester.openSettings(repo, storage);
    await tester.tapText('AI 接口');
    // custom 栏：智谱 + 后端播种模型名
    expect(find.text('智谱'), findsWidgets);
    expect(find.text('glm-4v-flash'), findsWidgets);
    // 旧 Key 待迁移按钮
    expect(find.textContaining('旧版全局 Key 待迁移'), findsOneWidget);
    await tester.tapText('采用Gemini旧 Key');
    expect(find.text('已采用旧 Gemini Key'), findsOneWidget);
    expect(find.textContaining('已保存的 Key：'), findsOneWidget);
    // 填 Key 保存：本机按账号存 + 后端 patch
    await tester.enterHint('粘贴你的 API Key', 'sk-custom');
    await tester.tapText('保存');
    expect(find.text('已保存'), findsOneWidget);
    final local = SettingsLocal(storage);
    expect(local.aiKey('custom', '1'), 'sk-custom');
    expect(repo.settings['1']!.aiProvider, 'custom');
    // 拉模型列表：当前模型名不在列表也放第一行，点选立刻存
    await tester.tapText('选择模型');
    expect(find.text('glm-4v-flash ✓'), findsOneWidget);
    await tester.tapText('glm-4-plus');
    expect(local.aiModel('custom', '1'), 'glm-4-plus');
    // 改接口地址自动推断名称（名字没改过时）
    await tester.enterHint(
      'https://…/v1/chat/completions',
      'https://api.siliconflow.cn/v1/chat/completions',
    );
    expect(find.text('硅基流动'), findsWidgets);
    // 切 OpenAI：深度思考提示实际模型 o3；切回 custom Key 还在
    await tester.tapText('OpenAI');
    expect(find.text('深度思考已开，聊天时实际用的是 o3'), findsOneWidget);
    await tester.tapText('硅基流动');
    final keyField = tester.widget<TextField>(
      find.widgetWithText(TextField, '粘贴你的 API Key').last,
    );
    expect(keyField.controller!.text, 'sk-custom');
  });

  testWidgets('外观跟随系统真生效 + 字体小档 + 保存持久化', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage();
    final prefs = ProfilePreferences();
    await tester.openSettings(repo, storage, prefs: prefs);
    await tester.tapText('外观');
    await tester.tapText('深色');
    expect(prefs.mode, ThemeMode.dark);
    await tester.tapText('跟随系统');
    expect(prefs.mode, ThemeMode.system);
    await tester.pump(const Duration(milliseconds: 400));
    expect(repo.settings['1']!.theme, 'system');
    await tester.back();
    await tester.tapText('字体大小');
    await tester.tapText('小');
    expect(prefs.size, FontSize.small);
    expect(prefs.size.scale, 0.875);
    await tester.pump(const Duration(milliseconds: 400));
    expect(repo.settings['1']!.fontSize, 'small');
    await tester.back();
    expect(find.text('跟随系统'), findsWidgets);
    expect(find.text('小'), findsWidgets);
  });

  testWidgets('存储真实缓存/清理 + 危险区清空', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage({
      'linverse.deepThink': '1',
      'big': 'x' * 200000,
    });
    await tester.openSettings(repo, storage);
    await tester.tapText('存储空间');
    expect(find.text('0.2 MB'), findsOneWidget);
    await tester.tapText('清理缓存');
    await tester.tapText('再点一次确认清理');
    expect(find.text('已清理'), findsOneWidget);
    expect(storage.read('linverse.deepThink'), isNull);
    // 清空：错密码报后端原文
    await tester.enterHint('输入所有者密码', 'wrongpass');
    await tester.tapText('清空所有数据');
    await tester.tapText('再点一次确认清空');
    expect(find.text('所有者密码不对：只有本人能清空数据'), findsOneWidget);
    // 对密码清空成功，回到个人中心未登录态
    await tester.enterHint('输入所有者密码', 'ownerpass123');
    await tester.tapText('清空所有数据');
    await tester.tapText('再点一次确认清空');
    expect(find.text('已清空，重新开始'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.settle();
    expect(find.text('个人中心'), findsWidgets);
    expect(storage.read('linverse.profileId'), isNull);
    expect(storage.read('linverse.profileIndex'), isNull);
  });

  testWidgets('密码整套：账号密码/所有者/验证/注册开关/访问密码', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage();
    await tester.openSettings(repo, storage);
    await tester.tapText('密码');
    // 账号密码：当前账号未设 → 设置 → 再清除
    await tester.enterHint('定一个密码', 'mypassword1');
    await tester.tapText('设置账号密码');
    expect(find.text('账号密码已设置，换设备时用账号 ID 加密码就能登录'), findsOneWidget);
    expect(repo.passwords['1'], 'mypassword1');
    await tester.enterHint('输入当前密码', 'mypassword1');
    await tester.tapText('清除账号密码');
    expect(find.text('账号密码已清除'), findsOneWidget);
    expect(repo.passwords.containsKey('1'), isFalse);
    // 所有者密码：旧密码错行内报错，对则修改成功
    await tester.enterHint('输入旧密码', 'wrongpass');
    await tester.enterHint('输入新密码', 'newownerpass1');
    await tester.tapText('修改所有者密码');
    expect(find.text('所有者密码不对，请再试一次'), findsWidgets);
    await tester.enterHint('输入旧密码', 'ownerpass123');
    await tester.tapText('修改所有者密码');
    expect(find.text('所有者密码已修改'), findsOneWidget);
    expect(repo.dangerPw, 'newownerpass1');
    // 验证所有者身份（三个同 hint 字段依次是验证/注册开关/访问密码）
    final verifyField = find.widgetWithText(TextField, '输入所有者密码').at(0);
    await tester.ensureVisible(verifyField);
    await tester.enterText(verifyField, 'newownerpass1');
    await tester.settle();
    await tester.tapText('验证所有者身份（30 分钟）');
    expect(find.text('所有者验证通过，管理权限 30 分钟有效'), findsOneWidget);
    expect(storage.read('linverse.ownerToken'), 'owner-token');
    // 注册开关
    final signupField = find.widgetWithText(TextField, '输入所有者密码').at(1);
    await tester.ensureVisible(signupField);
    await tester.enterText(signupField, 'newownerpass1');
    await tester.settle();
    await tester.tapText('关闭新账号注册');
    expect(find.text('已关闭新账号注册，新设备打不开了'), findsOneWidget);
    expect(repo.signup, isFalse);
    // 修改访问密码
    await tester.enterHint('输入新访问密码', 'newsitepass1');
    final siteField = find.widgetWithText(TextField, '输入所有者密码').last;
    await tester.ensureVisible(siteField);
    await tester.enterText(siteField, 'newownerpass1');
    await tester.settle();
    await tester.tapText('修改访问密码');
    expect(find.text('访问密码已修改，记得告诉朋友新密码'), findsOneWidget);
  });

  testWidgets('头像选图裁剪上传刷新 + 失败 toast', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage();
    final platform = FakePlatform();
    // 生成 120x120 PNG 原图（引擎编码走真实异步）
    final bytes = await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 120, 120),
        Paint()..color = Colors.blue,
      );
      final picture = recorder.endRecording();
      final image = await picture.toImage(120, 120);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return Uint8List.sublistView(data!);
    });
    platform.file = (name: 'avatar.png', bytes: bytes!);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfilePage(
            repository: repo,
            desktop: false,
            preferences: ProfilePreferences(),
            platform: platform,
            localStorage: storage,
          ),
        ),
      ),
    );
    await tester.settle();
    // 点头像首字（更换头像按钮）
    await tester.tap(find.text('小'));
    // 解码是引擎真实异步：真实等待与 pump 交替直到图片出现
    for (var i = 0; i < 20 && find.byType(RawImage).evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    await tester.settle();
    expect(find.text('裁剪图片'), findsOneWidget);
    expect(find.text('在图上拖一下，框出要保留的部分'), findsOneWidget);
    // 没画框时确认裁剪禁用
    final confirm = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确认裁剪'),
    );
    expect(confirm.onPressed, isNull);
    // 拖框选区后确认裁剪
    final stage = find.byType(RawImage);
    final center = tester.getCenter(stage);
    await tester.dragFrom(
      center - const Offset(60, 60),
      const Offset(120, 120),
    );
    await tester.settle();
    expect(find.text('拖动框可移动，在空白处重画'), findsOneWidget);
    await tester.tapText('确认裁剪');
    // 裁剪 JPEG 编码走 compute 后台 isolate：真实等待与 pump 交替直到 toast 出现
    for (var i = 0; i < 20 && find.text('头像已更换').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    await tester.settle();
    expect(find.text('头像已更换'), findsOneWidget);
    // 原站 Cropper 输出 JPEG 0.92（avatar.jpg），不是 PNG
    expect(repo.uploadedMime, 'image/jpeg');
    expect(repo.uploadedName, 'avatar.jpg');
    expect(repo.uploadedBytes!.take(2), [0xFF, 0xD8]); // JPEG SOI 魔数
    expect(repo.avatarUrl, 'https://example.com/avatar.png');
    expect(storage.read('linverse.cache.1.avatar'), repo.avatarUrl);
  });
}

class _FakeTransport implements HttpTransport {
  _FakeTransport(this.handler);

  final (int, String) Function(
    String method,
    Uri uri,
    Map<String, String> headers,
    String? body,
  )
  handler;

  @override
  Future<HttpTransportResponse> send({
    required String method,
    required Uri uri,
    Map<String, String> headers = const {},
    String? body,
    List<int>? bodyBytes,
  }) async {
    final (status, text) = handler(method, uri, headers, body);
    return (
      statusCode: status,
      body: text,
      bytes: Uint8List.fromList(utf8.encode(text)),
      headers: const <String, String>{},
    );
  }
}
