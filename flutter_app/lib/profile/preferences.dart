import 'package:flutter/material.dart';

/// 字号档与原站 styles.css --fss 一致：小 0.875 / 标准 1 / 大 1.125。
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

class ProfilePreferences extends ChangeNotifier {
  ThemeMode _mode = ThemeMode.system;
  FontSize _size = FontSize.standard;
  bool _notifications = false;

  ThemeMode get mode => _mode;
  FontSize get size => _size;
  bool get notifications => _notifications;

  /// 外观三档：跟随系统就是 ThemeMode.system，系统深浅变化时
  /// MaterialApp 自动跟随（原站 data-theme 不设时跟随系统同理）。
  void setMode(ThemeMode mode) {
    if (_mode == mode) return;
    _mode = mode;
    notifyListeners();
  }

  void setDark(bool dark) => setMode(dark ? ThemeMode.dark : ThemeMode.light);

  void setSize(FontSize size) {
    if (_size == size) return;
    _size = size;
    notifyListeners();
  }

  void setNotifications(bool enabled) {
    _notifications = enabled;
    notifyListeners();
  }
}
