import 'package:flutter/material.dart';

import 'platform/platform.dart';

/// Choices remembered on this device.
class AppSettings extends ChangeNotifier {
  ThemeMode theme = ThemeMode.values.byName(readSetting('theme') ?? 'dark');
  bool wideSidebar = readSetting('sidebar') != 'narrow';
  bool copilotOpen = readSetting('copilot') != 'closed';
  bool engineer = readSetting('style') == 'engineer';

  void setTheme(ThemeMode v) {
    theme = v;
    _save('theme', v.name);
  }

  void toggleSidebar() {
    wideSidebar = !wideSidebar;
    _save('sidebar', wideSidebar ? 'wide' : 'narrow');
  }

  void toggleCopilot() {
    copilotOpen = !copilotOpen;
    _save('copilot', copilotOpen ? 'open' : 'closed');
  }

  void setEngineer(bool v) {
    engineer = v;
    _save('style', v ? 'engineer' : 'simple');
  }

  void _save(String key, String value) {
    writeSetting(key, value);
    notifyListeners();
  }
}
