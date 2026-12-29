import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/assistant/local_store_memory.dart'
    as assistant_store;
import 'package:linverse_app/auth/session_store_memory.dart' as session_store;
import 'package:linverse_app/auth/site_gate_cache_memory.dart' as gate_cache;
import 'package:linverse_app/kb/recent_store_stub.dart' as recent_store;
import 'package:linverse_app/platform/local_storage_file.dart';

/// 原生端文件持久化：写→新实例读回（模拟关应用重开）、损坏容错、
/// 各适配层（会话/收藏/最近阅读/站点门）同表同键、目录候选逻辑。
void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('linverse-persist-test-');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('FileLocalStorage', () {
    test('写后新实例读回，删后新实例也删掉', () {
      final first = FileLocalStorage(dir);
      first.write('linverse.customName', '小助手');
      first.write('linverse.profileId', '42');
      first.write('linverse.gone', 'x');
      first.remove('linverse.gone');

      final second = FileLocalStorage(dir);
      expect(second.read('linverse.customName'), '小助手');
      expect(second.read('linverse.profileId'), '42');
      expect(second.read('linverse.gone'), isNull);
      expect(
        second.keys,
        containsAll(['linverse.customName', 'linverse.profileId']),
      );
    });

    test('落盘是 JSON 文件且不留临时文件', () {
      final store = FileLocalStorage(dir);
      store.write('linverse.model', 'gpt');
      final file = File(store.filePath);
      expect(file.existsSync(), isTrue);
      expect(jsonDecode(file.readAsStringSync()), {'linverse.model': 'gpt'});
      final leftovers = dir
          .listSync()
          .where((e) => e.path.contains('.tmp.'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('损坏文件容错为空、坏文件留底、之后能正常写读', () {
      final file = File('${dir.path}/linverse-local-storage.json');
      file.writeAsStringSync('{"linverse.profileId": "42", 坏掉');

      final store = FileLocalStorage(dir);
      expect(store.read('linverse.profileId'), isNull);
      expect(store.keys, isEmpty);
      final quarantined = dir
          .listSync()
          .where((e) => e.path.contains('.corrupt-'))
          .toList();
      expect(quarantined, hasLength(1));

      store.write('linverse.profileId', '7');
      expect(FileLocalStorage(dir).read('linverse.profileId'), '7');
    });

    test('非 Map JSON 与非字符串值容错', () {
      final file = File('${dir.path}/linverse-local-storage.json');
      file.writeAsStringSync('["不是", "map"]');
      expect(FileLocalStorage(dir).keys, isEmpty);

      file.writeAsStringSync(
        jsonEncode({'linverse.ok': 'v', 'linverse.num': 3}),
      );
      final store = FileLocalStorage(dir);
      expect(store.read('linverse.ok'), 'v');
      expect(store.read('linverse.num'), isNull);
    });

    test('两个实例交替写不互相冲掉键', () {
      final a = FileLocalStorage(dir);
      final b = FileLocalStorage(dir);
      a.write('linverse.a', '1');
      b.write('linverse.b', '2');
      final fresh = FileLocalStorage(dir);
      expect(fresh.read('linverse.a'), '1');
      expect(fresh.read('linverse.b'), '2');
      // a 的读也能看到 b 后写的值（签名变化触发重读）。
      expect(a.read('linverse.b'), '2');
    });
  });

  group('适配层共用同一文件存储', () {
    test('会话写后新实例读回；只记 ID 没凭证的状态保留；clear 清干净', () async {
      final first = session_store.createStore(FileLocalStorage(dir));
      await first.write('42', 'tok-42');
      await first.writeProfileToken('43', 'tok-43');

      final second = session_store.createStore(FileLocalStorage(dir));
      final session = await second.read();
      expect(session?.profileId, '42');
      expect(session?.token, 'tok-42');
      expect(await second.profileToken('43'), 'tok-43');

      // 原站「记得 ID 没凭证」触发态：清凭证不清 ID，read 为 null
      // 但 rememberedProfileId 还在。
      await second.writeProfileToken('42', '');
      final third = session_store.createStore(FileLocalStorage(dir));
      expect(await third.read(), isNull);
      expect(await third.rememberedProfileId(), '42');

      await third.write('42', 'tok-new');
      await third.clear();
      final fourth = session_store.createStore(FileLocalStorage(dir));
      expect(await fourth.read(), isNull);
      expect(await fourth.rememberedProfileId(), isNull);
      expect(await fourth.profileToken('43'), 'tok-43');
    });

    test('收藏/最近阅读/站点门写后新实例读回，键名与原站一致', () async {
      final storage = FileLocalStorage(dir);
      await assistant_store
          .createStore(storage)
          .write('linverse.favs.42', '[{"id":1}]');
      await recent_store.createStore(storage).save(['数学', '物理']);
      await gate_cache.createSiteGateCache(storage).writePasswordSet(true);

      final fresh = FileLocalStorage(dir);
      expect(
        await assistant_store.createStore(fresh).read('linverse.favs.42'),
        '[{"id":1}]',
      );
      expect(await recent_store.createStore(fresh).load(), ['数学', '物理']);
      expect(
        await gate_cache.createSiteGateCache(fresh).readPasswordSet(),
        isTrue,
      );
      // 底层键名逐字核对（与原站 localStorage 同名）。
      expect(fresh.read('linverse.kb.recent'), '["数学","物理"]');
      expect(fresh.read('linverse.sitePwSet'), '1');
    });

    test('站点门没记过返回 null，记过没设密码返回 false', () async {
      final cache = gate_cache.createSiteGateCache(FileLocalStorage(dir));
      expect(await cache.readPasswordSet(), isNull);
      await cache.writePasswordSet(false);
      final fresh = gate_cache.createSiteGateCache(FileLocalStorage(dir));
      expect(await fresh.readPasswordSet(), isFalse);
    });
  });

  group('目录候选', () {
    test('Android 无可靠 HOME 时落 systemTemp（cache）', () {
      expect(
        localStorageDirectoryCandidates(
          environment: const {},
          operatingSystem: 'android',
          systemTempPath: '/data/user/0/app/cache',
        ),
        ['/data/user/0/app/cache/linverse'],
      );
      expect(
        localStorageDirectoryCandidates(
          environment: const {'HOME': '/'},
          operatingSystem: 'android',
          systemTempPath: '/data/user/0/app/cache',
        ),
        ['/data/user/0/app/cache/linverse'],
      );
    });

    test('Android HOME 指向应用数据目录时优先用它', () {
      expect(
        localStorageDirectoryCandidates(
          environment: const {'HOME': '/data/user/0/com.example.app'},
          operatingSystem: 'android',
          systemTempPath: '/data/user/0/com.example.app/cache',
        ).first,
        '/data/user/0/com.example.app/linverse',
      );
    });

    test('iOS/macOS 用 HOME 下 Application Support', () {
      for (final os in ['ios', 'macos']) {
        expect(
          localStorageDirectoryCandidates(
            environment: const {'HOME': '/var/mobile/Containers/Data/App'},
            operatingSystem: os,
            systemTempPath: '/tmp',
          ).first,
          '/var/mobile/Containers/Data/App/Library/Application Support/Linverse',
        );
      }
    });

    test('Linux 用 XDG、Windows 用 APPDATA、覆盖变量最优先', () {
      expect(
        localStorageDirectoryCandidates(
          environment: const {
            'XDG_DATA_HOME': '/home/u/.data',
            'HOME': '/home/u',
          },
          operatingSystem: 'linux',
          systemTempPath: '/tmp',
        ).first,
        '/home/u/.data/linverse',
      );
      expect(
        localStorageDirectoryCandidates(
          environment: const {'APPDATA': r'C:\Users\u\AppData\Roaming'},
          operatingSystem: 'windows',
          systemTempPath: r'C:\Temp',
        ).first,
        r'C:\Users\u\AppData\Roaming\Linverse',
      );
      expect(
        localStorageDirectoryCandidates(
          environment: const {
            'LINVERSE_DATA_DIR': '/custom',
            'HOME': '/home/u',
          },
          operatingSystem: 'linux',
          systemTempPath: '/tmp',
        ).first,
        '/custom',
      );
    });

    test('resolve 探活：不可写候选跳过，落到可写目录', () {
      // /proc 下建不了目录，探活应跳过覆盖候选、落到 systemTemp。
      final resolved = resolveLocalStorageDirectory(
        environment: const {'LINVERSE_DATA_DIR': '/proc/linverse-nope'},
        operatingSystem: 'linux',
        systemTempPath: dir.path,
      );
      expect(resolved.path, '${dir.path}/linverse');
      expect(resolved.existsSync(), isTrue);
    });
  });
}
