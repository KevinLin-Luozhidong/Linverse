import 'pronunciation_stub.dart'
    if (dart.library.js_interop) 'pronunciation_web.dart'
    as platform;

/// 播放发音（原站 Dictionary.tsx 音标行 ▶）：
/// 有 audioUrl 走音频文件；没有走 speechSynthesis 朗读单词（en-US）。
/// 原站出现条件：音标行内、且（audioUrl 非空 或 浏览器支持
/// speechSynthesis）才显示 ▶，两者都没有就不显示，绝不留死按钮。
abstract interface class PronunciationPlayer {
  /// 平台是否支持 speechSynthesis 朗读（Web 且浏览器提供时为真；
  /// 原生端暂无 TTS 插件，为假——此时只有 audioUrl 才出现 ▶）。
  bool get speechAvailable;

  /// 真播放：audioUrl 非空播音频，否则朗读 [word]。
  /// 播放失败抛错，调用方按原站口径处理（原站无失败提示，静默）。
  Future<void> play({required String word, String audioUrl = ''});
}

PronunciationPlayer createPronunciationPlayer() => platform.createPlayer();
