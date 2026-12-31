import 'package:flutter/foundation.dart';

import '../profile/settings_local.dart';
import 'models.dart';

class AccountModel extends ValueNotifier<ModelOption> {
  AccountModel(this.local) : super(builtInModels.options.first);

  final SettingsLocal local;
  String? profileId;
  int revision = 0;

  void choose(ModelOption option) {
    revision++;
    final pid = profileId;
    if (pid != null) {
      local.setCurrentModel(option.id == 'zhipu' ? 'builtin' : option.id, pid, manual: true);
    }
    value = option;
  }

  void restore(String? pid, [String endpoint = '']) {
    profileId = pid;
    final id = pid == null ? 'gpt' : local.currentModel(pid);
    final hint = switch (id) {
      'custom' => local.customName(endpoint),
      'openai' => 'OpenAI',
      'gemini' => 'Gemini',
      'deepseek' => 'DeepSeek',
      _ => null,
    };
    if (hint == null) {
      value = builtInModels.options[id == 'builtin' || id == 'zhipu' ? 1 : 0];
    } else {
      final name = local.aiModel(id, pid);
      value = (id: id, name: name.isEmpty ? hint : name, hint: hint);
    }
  }
}
