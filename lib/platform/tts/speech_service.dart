import 'package:flutter_tts/flutter_tts.dart';

class SpeechCapability {
  const SpeechCapability({
    required this.available,
    this.locale,
    this.voiceName,
    this.reason,
  });

  final bool available;
  final String? locale;
  final String? voiceName;
  final String? reason;

  static const unavailable = SpeechCapability(available: false);
}

abstract interface class SpeechService {
  Future<SpeechCapability> probe();
  Future<void> speak(String word);
  Future<void> stop();
  Future<void> dispose();
}

/// 基于系统 TTS（Android TextToSpeech / iOS AVSpeechSynthesizer）的发音实现。
///
/// MVP 选它的理由：
///   * 零音频资源，安装包不膨胀；10000 词若打包 mp3 约 100~200MB，不可接受；
///   * 不需要联网、不涉及第三方词典音频版权；
///   * 与「离线优先」定位一致（iOS 英文语音通常离线可用）。
///
/// 代价是设备差异：部分国产 ROM 未预装英文语音包。因此必须 probe，
/// 失败时由题型策略降级，而不是让听力题卡死或误判用户答错。
class FlutterSpeechService implements SpeechService {
  FlutterSpeechService({FlutterTts? tts, this.preferredLocale = 'en-US'})
      : _tts = tts ?? FlutterTts();

  final FlutterTts _tts;
  final String preferredLocale;

  SpeechCapability? _cached;

  @override
  Future<SpeechCapability> probe() async {
    final cached = _cached;
    if (cached != null) return cached;

    try {
      final dynamic available = await _tts.isLanguageAvailable(preferredLocale);
      final ok = available == true || available == 1;
      if (!ok) {
        _cached = SpeechCapability(
          available: false,
          reason: '系统未安装 $preferredLocale 英文语音包',
        );
        return _cached!;
      }

      await _tts.setLanguage(preferredLocale);
      await _tts.setSpeechRate(0.45);
      await _tts.setPitch(1.0);
      await _tts.awaitSpeakCompletion(true);

      String? voiceName;
      final dynamic voices = await _tts.getVoices;
      if (voices is List) {
        for (final voice in voices) {
          if (voice is Map && '${voice['locale']}'.replaceAll('_', '-') == preferredLocale) {
            voiceName = voice['name']?.toString();
            break;
          }
        }
      }

      _cached = SpeechCapability(
        available: true,
        locale: preferredLocale,
        voiceName: voiceName,
      );
      return _cached!;
    } on Object catch (error) {
      _cached = SpeechCapability(available: false, reason: '系统语音引擎不可用：$error');
      return _cached!;
    }
  }

  @override
  Future<void> speak(String word) async {
    await _tts.stop();
    await _tts.speak(word);
  }

  @override
  Future<void> stop() => _tts.stop();

  @override
  Future<void> dispose() => _tts.stop();

  void invalidate() => _cached = null;
}
