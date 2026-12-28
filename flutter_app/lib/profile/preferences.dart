import 'package:flutter/material.dart';

enum FontSize {
  standard('标准', 1.0),
  large('大', 1.15),
  extraLarge('特大', 1.3);

  const FontSize(this.label, this.scale);
  final String label;
  final double scale;
}

class ProfilePreferences extends ChangeNotifier {
  ThemeMode _mode = ThemeMode.system;
  FontSize _size = FontSize.standard;
  bool _notifications = false;

  ThemeMode get mode => _mode;
  FontSize get size => _size;
  bool get notifications => _notifications;

  void setDark(bool dark) {
    _mode = dark ? ThemeMode.dark : ThemeMode.light;
    notifyListeners();
  }

  void setSize(FontSize size) {
    _size = size;
    notifyListeners();
  }

  void setNotifications(bool enabled) {
    _notifications = enabled;
    notifyListeners();
  }
}
