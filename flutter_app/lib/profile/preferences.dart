import 'package:flutter/material.dart';

/// 字号三档快捷与原站 styles.css --fss 一致：小 0.875 / 标准 1 / 大 1.125。
/// 滑杆可在 [minFontScale]–[maxFontScale] 间连续调节，三档只是快捷点。
enum FontSize {
  small('小', 0.875),
  standard('标准', 1.0),
  large('大', 1.125);

  const FontSize(this.label, this.scale);
  final String label;
  final double scale;

  /// 原站设置值 small/medium/large 互转。
  static FontSize fromSetting(String? value) => switch (value) {
    'small' => FontSize.small,
    'large' => FontSize.large,
    _ => FontSize.standard,
  };

  String get settingValue => switch (this) {
    FontSize.small => 'small',
    FontSize.standard => 'medium',
    FontSize.large => 'large',
  };
}

/// 滑杆连续字号范围：0.85–1.3。
const minFontScale = 0.85;
const maxFontScale = 1.3;

double clampFontScale(double scale) =>
    scale.isFinite ? scale.clamp(minFontScale, maxFontScale) : 1.0;

/// 设置值 → 连续 scale：旧三档 small/medium/large 照旧，
/// 滑杆值存数字字符串（如 '1.20'，后端 fontSize 是 TEXT 原样存）。
/// 认不出的值回标准 1。
double fontScaleFromSetting(String? value) => switch (value) {
  'small' => FontSize.small.scale,
  'large' => FontSize.large.scale,
  'medium' || null || '' => FontSize.standard.scale,
  _ => clampFontScale(double.tryParse(value) ?? 1.0),
};

/// 连续 scale → 设置值：正好落在三档上就存旧档名（与原站互通），
/// 其余存三位小数数字字符串。
String fontScaleSettingValue(double scale) {
  final v = clampFontScale(scale);
  for (final preset in FontSize.values) {
    if ((v - preset.scale).abs() < 0.0005) return preset.settingValue;
  }
  return v.toStringAsFixed(3);
}

/// scale 对应的三档（正好命中才有，滑杆中间值返回 null 不高亮任何一档）。
FontSize? fontSizePresetOf(double scale) {
  for (final preset in FontSize.values) {
    if ((scale - preset.scale).abs() < 0.0005) return preset;
  }
  return null;
}

/// 菜单行/滑杆旁的显示文案：三档显档名，中间值显百分比。
String fontScaleLabel(double scale) =>
    fontSizePresetOf(scale)?.label ?? '${(scale * 100).round()}%';

class ProfilePreferences extends ChangeNotifier {
  void Function(String pid, String endpoint)? onModelSaved;
  String? forcedTheme;
  int appearanceRevision = 0;

  void applyAppearance(String fontSize, String theme) {
    appearanceRevision++;
    setMode(switch (forcedTheme ?? theme) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    });
    setFontScale(fontScaleFromSetting(fontSize));
  }

  ThemeMode _mode = ThemeMode.system;
  double _fontScale = FontSize.standard.scale;
  bool _notifications = false;

  ThemeMode get mode => _mode;

  /// 连续字号 scale（滑杆值），全站 textScaler 直接用它，实时生效。
  double get fontScale => _fontScale;

  /// 最近的三档（旧调用兼容；精确档位判断用 [fontSizePresetOf]）。
  FontSize get size => FontSize.values.reduce(
    (a, b) =>
        (a.scale - _fontScale).abs() <= (b.scale - _fontScale).abs() ? a : b,
  );
  bool get notifications => _notifications;

  /// 外观三档：跟随系统就是 ThemeMode.system，系统深浅变化时
  /// MaterialApp 自动跟随（原站 data-theme 不设时跟随系统同理）。
  void setMode(ThemeMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    notifyListeners();
  }

  void setDark(bool dark) => setMode(dark ? ThemeMode.dark : ThemeMode.light);

  void setSize(FontSize size) => setFontScale(size.scale);

  /// 滑杆连续调节：夹到 0.85–1.3，变了就通知全站重排。
  void setFontScale(double scale) {
    final v = clampFontScale(scale);
    if ((_fontScale - v).abs() < 0.0005) return;
    _fontScale = v;
    notifyListeners();
  }

  void setNotifications(bool enabled) {
    _notifications = enabled;
    notifyListeners();
  }
}
