import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'pronunciation.dart';

/// Web 端与原站同款：audioUrl 用 Audio 元素播；否则
/// speechSynthesis + SpeechSynthesisUtterance(word, lang=en-US)。
class _WebPlayer implements PronunciationPlayer {
  const _WebPlayer();

  @override
  bool get speechAvailable {
    try {
      // 个别浏览器无 speechSynthesis 时取属性会抛/为空，按原站
      // `window.speechSynthesis` 真值判断。
      web.window.speechSynthesis;
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> play({required String word, String audioUrl = ''}) async {
    if (audioUrl.isNotEmpty) {
      final audio = web.HTMLAudioElement()..src = audioUrl;
      await audio.play().toDart;
      return;
    }
    final utterance = web.SpeechSynthesisUtterance(word)..lang = 'en-US';
    web.window.speechSynthesis.speak(utterance);
  }
}

PronunciationPlayer createPlayer() => const _WebPlayer();
