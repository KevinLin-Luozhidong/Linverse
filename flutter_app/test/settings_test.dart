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
import 'package:linverse_app/platform/native_text_field.dart';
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
  final settings = <String, BackendSettings>{
    '1': const BackendSettings(
      aiProvider: 'custom',
      aiEndpoint: 'https://open.bigmodel.cn/api/paas/v4/chat/completions',
      aiModel: 'glm-4v-flash',
    ),
    '2': const BackendSettings(aiProvider: 'deepseek'),
  };
  bool danger = true;
  bool signup = true;
  String dangerPw = 'ownerpass123';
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
  Future<ProfileAccountState> loadAccountState() async =>
      ProfileAccountState(id: pid, avatarUrl: avatarUrl);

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
  Future<AccountProfile> renameProfile(String id, String name) async {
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
  Future<void> wipeAll(String dangerPassword) async {
    if (dangerPassword != dangerPw) {
      throw const SettingsFailure('所有者密码不对：只有本人能清空数据');
    }
    accounts.clear();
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

/// 正常邮箱账号假后端：账号安全区用。
class FakeAuth extends auth.UnavailableAuthRepository {
  auth.Account? current = (
    email: 'student@example.org',
    username: 'student',
    nickname: 'Learner',
  );
  auth.ChangePassword? changedPassword;
  bool? logoutAll;

  @override
  Future<auth.Account?> currentAccount() async => current;

  @override
  Future<auth.AuthResult> changePassword(auth.ChangePassword request) async {
    changedPassword = request;
    return (message: '密码已修改', requiresLogin: false);
  }

  @override
  Future<auth.AuthResult> logout({required bool allDevices}) async {
    logoutAll = allDevices;
    current = null;
    return (message: '已退出', requiresLogin: true);
  }
}

InMemoryLocalStorage seededStorage([Map<String, String> extra = const {}]) {
  return InMemoryLocalStorage({
    'linverse.profileId': '1',
    'linverse.profileToken.1': 'token-1',
    ...extra,
  });
}

extension on WidgetTester {
  void expectSettingsInputs(
    String group,
    List<(String, String, String, bool)> expected,
  ) {
    final inputs = widgetList<NativeTextInput>(find.byType(NativeTextInput));
    expect(
      inputs.map(
        (input) =>
            (input.fieldKey, input.label, input.autocomplete, input.obscure),
      ),
      expected,
    );
    for (final input in inputs) {
      expect(input.group, group);
      expect(input.style?.fontSize, 16);
      expect(
        input.contentPadding,
        const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
      );
      expect(input.glassBorderRadius, BorderRadius.circular(12));
      if (input.fieldKey == 'endpoint') {
        expect(input.nativeType, 'url');
        expect(input.inputMode, 'url');
      }
    }
  }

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

  Future<void> enterKey(String key, String value) async {
    final field = find.descendant(
      of: find.byKey(ValueKey(key)),
      matching: find.byType(TextField),
    );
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
    auth.AuthRepository? authRepository,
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
            authRepository: authRepository,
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
  group('字体大小连续 scale（滑杆 0.85–1.3 + 三档快捷）', () {
    test('旧三档与数字字符串互转，越界夹取、坏值回标准', () {
      expect(fontScaleFromSetting('small'), 0.875);
      expect(fontScaleFromSetting('medium'), 1.0);
      expect(fontScaleFromSetting('large'), 1.125);
      expect(fontScaleFromSetting('1.20'), closeTo(1.2, 0.0001));
      expect(fontScaleFromSetting('2'), maxFontScale);
      expect(fontScaleFromSetting('0.5'), minFontScale);
      expect(fontScaleFromSetting('junk'), 1.0);
      expect(fontScaleFromSetting(null), 1.0);
      // 正好落在三档存旧档名，中间值存数字字符串且能读回
      expect(fontScaleSettingValue(0.875), 'small');
      expect(fontScaleSettingValue(1.0), 'medium');
      expect(fontScaleSettingValue(1.125), 'large');
      expect(
        fontScaleFromSetting(fontScaleSettingValue(1.234)),
        closeTo(1.234, 0.0001),
      );
      expect(fontScaleLabel(1.125), '大');
      expect(fontScaleLabel(1.2), '120%');
      expect(fontSizePresetOf(1.2), isNull);
    });

    test('preferences 连续 scale 夹取并通知，三档快捷同步', () {
      final prefs = ProfilePreferences();
      var notified = 0;
      prefs.addListener(() => notified++);
      prefs.setFontScale(1.2);
      expect(prefs.fontScale, 1.2);
      prefs.setFontScale(9);
      expect(prefs.fontScale, maxFontScale);
      prefs.setSize(FontSize.small);
      expect(prefs.fontScale, 0.875);
      expect(prefs.size, FontSize.small);
      expect(notified, 3);
    });
  });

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
      expect(SettingsLocal.deriveCustomName('https://example.com/v1'), '');
      expect(SettingsLocal.deriveCustomName(), '');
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

    test('旧全局单 Key 按旧模型归位，旧表一次性迁移给当时账号', () {
      final storage = InMemoryLocalStorage({
        'linverse.profileId': '1',
        'linverse.aiKey': 'legacy-key',
        'linverse.model': 'custom',
      });
      final local = SettingsLocal(storage);
      expect(local.legacyKeyMap(), {'custom': 'legacy-key'});
      expect(storage.read('linverse.aiKey'), isNull);
      expect(local.aiKey('custom', '1'), 'legacy-key'); // adoptLegacyOnce 一次性迁移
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

    test('缓存统计清理', () {
      final storage = seededStorage({
        'linverse.deepThink': '1',
        'big': 'x' * 200000,
      });
      final local = SettingsLocal(storage);
      expect(local.cacheMB(), '0.2');
      local.clearCache('1');
      expect(storage.read('linverse.deepThink'), isNull);
    });
  });

  group('HttpProfileRepository 设置接口', () {
    test('改显示名带当前会话头，错误带后端原文与 code', () async {
      final store = auth.InMemoryProfileSessionStore();
      await store.write('1', 'token-1');
      final requests = <(String, String, Map<String, String>)>[];
      final transport = _FakeTransport((method, uri, headers, body) {
        requests.add((method, uri.path, headers));
        if (uri.path.endsWith('/profiles/1')) {
          return (200, jsonEncode({'id': 1, 'name': '新名字'}));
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
      final renamed = await repo.renameProfile('1', '新名字');
      expect(renamed.name, '新名字');
      expect(requests.single.$3['x-profile-id'], '1');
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

  testWidgets('设置菜单真实状态 + 个人资料保存', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage({'big': 'x' * 200000});
    await tester.openSettings(repo, storage);
    for (final text in ['小林', '智谱', '账号安全', '缓存 0.2 MB']) {
      expect(find.text(text), findsWidgets, reason: text);
    }
    await tester.tapText('个人资料');
    expect(find.text('账号设置'), findsNothing);
    tester.expectSettingsInputs('profile', [
      ('display-name', '显示名', 'nickname', false),
    ]);
    await tester.enterText(find.byType(TextField).last, '小林同学');
    await tester.settle();
    await tester.tapText('保存');
    expect(find.text('已保存'), findsOneWidget);
    expect(repo.accounts['1']!.name, '小林同学');
    await tester.back();
    expect(find.text('小林同学'), findsWidgets);
  });

  testWidgets('设置里没有多账号/恢复账号旧入口', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage();
    await tester.openSettings(repo, storage);
    expect(find.text('多账号'), findsNothing);
    expect(find.text('在新设备恢复账号'), findsNothing);
    expect(find.text('验证并恢复'), findsNothing);
    expect(find.text('密码'), findsNothing);
    // 设置按逻辑重排，管理员单独入口在最底，不在账号安全里
    final labels = ['个人资料', '账号安全', 'AI 接口', '外观', '字体大小', '存储空间', '关于', '管理员'];
    final ys = [
      for (final l in labels) tester.getTopLeft(find.text(l).first).dy,
    ];
    expect(ys, orderedEquals([...ys]..sort()));
    await tester.tapText('账号安全');
    expect(find.text('我的账号密码'), findsNothing);
    expect(find.text('设置账号密码'), findsNothing);
    // 子页盖在菜单上，菜单的管理员入口还在树里；账号安全页内不能再有第二个
    expect(find.text('管理员'), findsOneWidget);
    expect(find.text('验证并显示管理员菜单'), findsNothing);
    expect(find.text('清空所有数据'), findsNothing);
  });

  testWidgets('删除当前自定义预设不回写已删除项，保留其他项', (tester) async {
    final storage = seededStorage();
    final local = SettingsLocal(storage);
    local.saveCustomPresets('1', const [
      CustomPreset(id: 'one', name: '第一项'),
      CustomPreset(id: 'two', name: '第二项'),
    ], 'one');
    await tester.openSettings(FakeSettingsRepository(), storage);
    await tester.tapText('AI 接口');
    await tester.tapText('删除当前');
    expect(local.activeCustomPresetId('1'), isEmpty);
    expect(local.customPresets('1').map((item) => item.id), ['two']);
    expect(find.text('删除当前'), findsNothing);
    expect(find.text('第二项'), findsOneWidget);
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
    tester.expectSettingsInputs('profile', [
      ('model-name', '模型名（可改）', 'off', false),
      ('custom-name', '名称', 'off', false),
      ('endpoint', '接口地址', 'url', false),
      ('api-key', 'Key', 'off', true),
    ]);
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

  testWidgets('设置子页保留滑动，160ms 内进入、140ms 内退出', (tester) async {
    await tester.openSettings(FakeSettingsRepository(), seededStorage());
    await tester.tap(find.text('外观'));
    await tester.pump();
    final option = find.text('浅色');
    final start = tester.getTopLeft(option).dx;
    await tester.pump(const Duration(milliseconds: 60));
    final entering = tester.getTopLeft(option).dx;
    await tester.pump(const Duration(milliseconds: 100));
    final settled = tester.getTopLeft(option).dx;
    expect(entering, inExclusiveRange(settled, start));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(option).dx, settled);

    await tester.tap(find.bySemanticsLabel('返回'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.getTopLeft(option).dx, inExclusiveRange(settled, start));
    await tester.pump(const Duration(milliseconds: 90));
    await tester.pump();
    expect(option, findsNothing);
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
    expect(prefs.fontScale, 0.875);
    // 点三档滑杆同步跳到档位
    var slider = tester.widget<Slider>(
      find.byKey(const ValueKey('font-scale-slider')),
    );
    expect(slider.value, 0.875);
    expect(slider.min, minFontScale);
    expect(slider.max, maxFontScale);
    await tester.pump(const Duration(milliseconds: 400));
    expect(repo.settings['1']!.fontSize, 'small');
    // 拖滑杆：连续 scale 实时生效，松手防抖持久化为数字字符串
    await tester.drag(
      find.byKey(const ValueKey('font-scale-slider')),
      const Offset(140, 0),
    );
    await tester.settle();
    expect(prefs.fontScale, greaterThan(0.875));
    expect(prefs.fontScale, lessThanOrEqualTo(maxFontScale));
    slider = tester.widget<Slider>(
      find.byKey(const ValueKey('font-scale-slider')),
    );
    expect(slider.value, closeTo(prefs.fontScale, 0.001));
    expect(find.text(fontScaleLabel(prefs.fontScale)), findsWidgets);
    await tester.pump(const Duration(milliseconds: 400));
    expect(
      fontScaleFromSetting(repo.settings['1']!.fontSize),
      closeTo(prefs.fontScale, 0.001),
    );
    // 再点大档：滑杆与 scale 一起跳到 1.125 并存旧档名
    await tester.tapText('大');
    expect(prefs.fontScale, 1.125);
    slider = tester.widget<Slider>(
      find.byKey(const ValueKey('font-scale-slider')),
    );
    expect(slider.value, 1.125);
    await tester.pump(const Duration(milliseconds: 400));
    expect(repo.settings['1']!.fontSize, 'large');
    await tester.back();
    expect(find.text('跟随系统'), findsWidgets);
    expect(find.text('大'), findsWidgets);
  });

  testWidgets('后端存的连续字号重进页面恢复（菜单百分比+滑杆位置）', (tester) async {
    final repo = FakeSettingsRepository();
    repo.settings['1'] = const BackendSettings(
      fontSize: '1.200',
      aiProvider: 'custom',
    );
    final prefs = ProfilePreferences();
    await tester.openSettings(repo, seededStorage(), prefs: prefs);
    expect(prefs.fontScale, closeTo(1.2, 0.001));
    expect(find.text('120%'), findsWidgets);
    await tester.tapText('字体大小');
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('font-scale-slider')),
    );
    expect(slider.value, closeTo(1.2, 0.001));
  });

  testWidgets('存储真实缓存/清理（危险清空已移管理员区）', (tester) async {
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
    expect(find.text('清空所有数据'), findsNothing);
  });

  testWidgets('账号安全普通区：邮箱/用户名/改密码/换绑入口/退出登录', (tester) async {
    final repo = FakeSettingsRepository();
    final fakeAuth = FakeAuth();
    await tester.openSettings(repo, seededStorage(), authRepository: fakeAuth);
    // 菜单行直接显示当前邮箱
    expect(find.text('student@example.org'), findsWidgets);
    await tester.tapText('账号安全');
    for (final text in [
      '邮箱',
      'student@example.org',
      '用户名',
      'student',
      '修改密码',
      '修改用户名',
      '换绑邮箱',
      '退出登录',
    ]) {
      expect(find.text(text), findsWidgets, reason: text);
    }
    // 子页盖在菜单上，菜单的管理员入口还在树里；账号安全页内不能再有第二个
    expect(find.text('管理员'), findsOneWidget);
    // 改密码走 auth account_page 同一套表单
    await tester.tapText('修改密码');
    expect(find.byType(NativeTextInput), findsNothing);
    expect(find.byType(TextFormField), findsNWidgets(3));
    await tester.enterHint('原密码', 'oldpass123');
    await tester.enterHint('新密码', 'newpass123');
    await tester.enterHint('确认密码', 'newpass123');
    await tester.tapText('保存修改');
    expect(find.text('密码已修改'), findsOneWidget);
    expect(fakeAuth.changedPassword?.password, 'oldpass123');
    expect(fakeAuth.changedPassword?.newPassword, 'newpass123');
    expect(find.text('换绑邮箱'), findsWidgets);
    // 退出登录要确认，退出后回未登录态
    await tester.tapText('退出登录');
    expect(find.text('确认退出登录？'), findsOneWidget);
    await tester.tapText('确认退出');
    expect(find.text('已退出'), findsOneWidget);
    expect(find.text('请登录后管理账号。'), findsOneWidget);
    expect(fakeAuth.logoutAll, isFalse);
  });

  testWidgets('管理员先验证才显示菜单：锁定/改所有者密码/注册开关/危险清空，无访问密码设置', (tester) async {
    final repo = FakeSettingsRepository();
    final storage = seededStorage({
      'linverse.accountId': 'Alice_1',
      'linverse.accountToken.Alice_1': 'account-token',
    });
    await tester.openSettings(repo, storage);
    await tester.tapText('管理员');
    // 单独入口点进来未验证只有验证入口
    expect(find.text('验证并显示管理员菜单'), findsOneWidget);
    tester.expectSettingsInputs('profile-admin', [
      ('owner-verify-password', '所有者密码', 'current-password', true),
    ]);
    for (final text in ['修改所有者密码', '关闭新账号注册', '清空所有数据']) {
      expect(find.text(text), findsNothing, reason: text);
    }
    // 错密码进不去
    await tester.enterKey('admin-verify-pw', 'wrongpass');
    await tester.tapText('验证并显示管理员菜单');
    expect(find.text('所有者密码不对，请再试一次'), findsWidgets);
    expect(find.text('修改访问密码'), findsNothing);
    // 对密码才显示菜单
    await tester.enterKey('admin-verify-pw', 'ownerpass123');
    await tester.tapText('验证并显示管理员菜单');
    expect(find.text('所有者验证通过，管理权限 30 分钟有效'), findsOneWidget);
    expect(storage.read('linverse.ownerToken'), 'owner-token');
    tester.expectSettingsInputs('profile-admin', [
      ('owner-old-password', '旧的所有者密码', 'current-password', true),
      ('owner-new-password', '新的所有者密码（至少 8 位）', 'new-password', true),
      ('owner-signup-password', '所有者密码', 'current-password', true),
      ('owner-wipe-password', '所有者密码', 'current-password', true),
    ]);
    for (final text in ['修改所有者密码', '关闭新账号注册', '清空所有数据']) {
      expect(find.text(text), findsWidgets, reason: text);
    }
    // 手动锁定后菜单立刻收起，重新验证才回来
    await tester.tapText('锁定');
    expect(find.text('验证并显示管理员菜单'), findsOneWidget);
    expect(find.text('修改访问密码'), findsNothing);
    await tester.enterKey('admin-verify-pw', 'ownerpass123');
    await tester.tapText('验证并显示管理员菜单');
    expect(find.text('修改所有者密码'), findsWidgets);
    // 改所有者密码：旧密码错行内报错；改对后自动锁定，要用新密码验证
    await tester.enterKey('admin-owner-old-pw', 'wrongpass');
    await tester.enterKey('admin-owner-new-pw', 'newownerpass1');
    await tester.tapText('修改所有者密码');
    expect(find.text('所有者密码不对，请再试一次'), findsWidgets);
    await tester.enterKey('admin-owner-old-pw', 'ownerpass123');
    await tester.tapText('修改所有者密码');
    expect(find.text('所有者密码已修改'), findsOneWidget);
    expect(repo.dangerPw, 'newownerpass1');
    expect(find.text('验证并显示管理员菜单'), findsOneWidget);
    expect(find.text('修改访问密码'), findsNothing);
    await tester.enterKey('admin-verify-pw', 'newownerpass1');
    await tester.tapText('验证并显示管理员菜单');
    // 注册开关
    await tester.enterKey('admin-signup-pw', 'newownerpass1');
    await tester.tapText('关闭新账号注册');
    expect(find.text('已关闭新账号注册'), findsOneWidget);
    expect(repo.signup, isFalse);
    // 危险清空：错密码报后端原文，对密码清空回个人中心未登录态
    await tester.enterKey('admin-wipe-pw', 'wrongpass');
    await tester.tapText('清空所有数据');
    await tester.tapText('再点一次确认清空');
    expect(find.text('所有者密码不对：只有本人能清空数据'), findsOneWidget);
    await tester.enterKey('admin-wipe-pw', 'newownerpass1');
    await tester.tapText('清空所有数据');
    await tester.tapText('再点一次确认清空');
    expect(find.text('已清空，重新开始'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1000));
    await tester.settle();
    expect(find.text('个人中心'), findsWidgets);
    expect(storage.read('linverse.profileId'), isNull);
    expect(storage.read('linverse.accountId'), isNull);
    expect(storage.read('linverse.accountToken.Alice_1'), isNull);
    expect(storage.read('linverse.profileIndex'), isNull);
  });

  testWidgets('管理员首次设置：直接设所有者密码，设完验证进入', (tester) async {
    final repo = FakeSettingsRepository()..danger = false;
    await tester.openSettings(repo, seededStorage());
    await tester.tapText('管理员');
    // 还没有所有者密码可验证，只给首次设置，不给菜单
    expect(find.text('验证并显示管理员菜单'), findsNothing);
    expect(find.text('设置访问密码'), findsNothing);
    expect(find.text('设置所有者密码'), findsOneWidget);
    expect(find.text('清空所有数据'), findsNothing);
    tester.expectSettingsInputs('profile-admin', [
      ('owner-new-password', '所有者密码（至少 8 位）', 'new-password', true),
    ]);
    await tester.enterKey('admin-owner-new-pw', 'ownerpass123');
    await tester.tapText('设置所有者密码');
    expect(find.textContaining('所有者密码已设置'), findsOneWidget);
    // 设完不直接进菜单，用刚设的密码验证
    expect(find.text('验证并显示管理员菜单'), findsOneWidget);
    expect(find.text('清空所有数据'), findsNothing);
    await tester.enterKey('admin-verify-pw', 'ownerpass123');
    await tester.tapText('验证并显示管理员菜单');
    expect(find.text('清空所有数据'), findsWidgets);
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
