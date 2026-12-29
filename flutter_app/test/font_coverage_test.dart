import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:linverse_app/theme/app_theme.dart';

/// 字体缺字回归（P1）：三套内置子集必须存在、可加载，且主题回退链齐全。
/// 字符级覆盖（lib 文案+GB2312 一级二级+IPA 全集+符号，缺字数=0）
/// 由 assets/fonts/build_subset.py --verify-only 核对 cmap，Dart 侧无法解析 woff2。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const families = <String, List<String>>{
    'NotoSansSC': [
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

  test('三套字体子集文件存在且体积合理（单字重 <2.5MB）', () {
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

  test('三套字体都能通过 FontLoader 加载', () async {
    for (final entry in families.entries) {
      final loader = FontLoader(entry.key);
      for (final asset in entry.value) {
        loader.addFont(rootBundle.load(asset));
      }
      await loader.load();
    }
  });

  test('主题字体与缺字回退链齐全', () {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      expect(theme.textTheme.bodyMedium?.fontFamily, 'NotoSansSC');
      expect(
        theme.textTheme.bodyMedium?.fontFamilyFallback,
        containsAllInOrder(['NotoSansIPA', 'LinverseSymbols', 'Roboto']),
      );
    }
  });
}
