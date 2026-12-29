import 'pronunciation.dart';

/// 原生端：暂无 TTS/音频插件（pubspec 无对应依赖，登记 P1）。
/// speechAvailable=false，页面只在有 audioUrl 时才显示 ▶；
/// play 无可用通道时抛错而不是假装播了。
class _StubPlayer implements PronunciationPlayer {
  const _StubPlayer();

  @override
  bool get speechAvailable => false;

  @override
  Future<void> play({required String word, String audioUrl = ''}) async {
    throw UnsupportedError('pronunciation unavailable on this platform');
  }
}

PronunciationPlayer createPlayer() => const _StubPlayer();
