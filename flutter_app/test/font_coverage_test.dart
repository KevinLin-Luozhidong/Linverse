import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/theme/app_theme.dart';
import 'package:linverse_app/theme/deferred_fonts.dart';

class _FailingBundle extends CachingAssetBundle {
  final requests = <String>[];

  @override
  Future<ByteData> load(String key) async {
    requests.add(key);
    throw StateError('offline');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const families = <String, List<String>>{
    'NotoSansSC': [
      'assets/fonts/NotoSansSC-UI-Regular.woff2',
      'assets/fonts/NotoSansSC-UI-Bold.woff2',
    ],
    'NotoSansSCFull': [
      'assets/fonts/NotoSansSC-Regular.woff2',
      'assets/fonts/NotoSansSC-Bold.woff2',
    ],
    'NotoSansIPA': [
      'assets/fonts/NotoSansIPA-Regular.woff2',
      'assets/fonts/NotoSansIPA-Bold.woff2',
    ],
    'LinverseSymbols': [
      'assets/fonts/LinverseSymbols-Regular.woff2',
      'assets/fonts/LinverseSymbols-Bold.woff2',
    ],
  };

  test('首屏字体清单只包含 UI 两字重和 SDK 字体', () async {
    final manifest =
        jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
    final bundled = [
      for (final family in manifest)
        for (final font in family['fonts'])
          if ((font['asset'] as String).startsWith('assets/fonts/'))
            (family['family'], font['asset'], font['weight'] ?? 400),
    ];
    expect(bundled, [
      ('NotoSansSC', families['NotoSansSC']!.first, 400),
      ('NotoSansSC', families['NotoSansSC']!.last, 700),
    ]);
  });

  test('四套字体文件存在且体积合理（单字重 <2.5MB）', () {
    for (final entry in families.entries) {
      for (final asset in entry.value) {
        final file = File(asset);
        expect(file.existsSync(), isTrue, reason: '$asset 不存在');
        final size = file.lengthSync();
        expect(size, greaterThan(1024), reason: '$asset 疑似空文件');
        expect(size, lessThan(2500000), reason: '$asset 超过 2.5MB 上限');
      }
    }
  });

  test('四套字体都能通过 FontLoader 加载', () async {
    for (final entry in families.entries) {
      final loader = FontLoader(entry.key);
      for (final asset in entry.value) {
        loader.addFont(rootBundle.load(asset));
      }
      await loader.load();
    }
  });

  test('后台并发调用只读一次，双字重均失败也不抛出异常', () async {
    final bundle = _FailingBundle();
    final fonts = DeferredFonts(bundle: bundle);
    expect(bundle.requests, isEmpty);
    await Future.wait([fonts.load(), fonts.load()]);
    await fonts.load();
    expect(
      bundle.requests,
      unorderedEquals([
        ...families['NotoSansSCFull']!,
        ...families['NotoSansIPA']!,
        ...families['LinverseSymbols']!,
      ]),
    );
  });

  test('主题字体与缺字回退链齐全', () {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      expect(theme.textTheme.bodyMedium?.fontFamily, 'NotoSansSC');
      expect(theme.textTheme.bodyMedium?.fontFamilyFallback, [
        'NotoSansSCFull',
        'NotoSansIPA',
        'LinverseSymbols',
        'Roboto',
      ]);
    }
  });
}
