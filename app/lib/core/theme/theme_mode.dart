import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 外观：跟随系统 / 浅色 / 深色，记在本机。默认跟随系统。
class ThemeModeNotifier extends Notifier<ThemeMode> {
  static const _key = 'theme_mode';
  bool _picked = false;

  @override
  ThemeMode build() {
    _load();
    return ThemeMode.system;
  }

  Future<void> _load() async {
    try {
      final name = (await SharedPreferences.getInstance()).getString(_key);
      final saved = ThemeMode.values.where((m) => m.name == name).firstOrNull;
      // 读取期间用户已经点了别的，就以用户点的为准
      if (saved != null && !_picked && ref.mounted) state = saved;
    } catch (_) {}
  }

  Future<void> set(ThemeMode mode) async {
    _picked = true;
    state = mode;
    try {
      await (await SharedPreferences.getInstance()).setString(_key, mode.name);
    } catch (_) {}
  }
}

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(ThemeModeNotifier.new);
