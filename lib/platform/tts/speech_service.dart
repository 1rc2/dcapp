import 'package:flutter_tts/flutter_tts.dart';

/// 发音配置：来自设置页（开关 / 语速 / 口音），由调用方在每次开局前注入。
///
/// 之所以不在 Service 构造时注入：设置是异步读库的，而 Provider 是同步的，
/// 让调用方 apply 一次比把整条链路改成异步更省事。
class SpeechConfig {
  const SpeechConfig({
    this.enabled = true,
    this.rate = 0.45,
    this.locale = 'en-US',
  });

  final bool enabled;

  /// flutter_tts 的语速：Android 0.0~1.0 映射到系统 0.5x~2.0x，0.45 接近日常语速。
  final double rate;

  /// 首选口音，设备没装时自动回退到其它英文语音。
  final String locale;
}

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
  /// 注入最新设置；下次 [probe] 会重新探测（设置里换口音后必须重探）。
  Future<void> apply(SpeechConfig config);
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

  SpeechConfig _config = const SpeechConfig();
  SpeechCapability? _cached;

  @override
  Future<void> apply(SpeechConfig config) async {
    _config = config;
    // 语速/口音变了必须重探，否则沿用上一次缓存的结果。
    _cached = null;
  }

  @override
  Future<SpeechCapability> probe() async {
    final cached = _cached;
    if (cached != null) return cached;

    if (!_config.enabled) {
      _cached = const SpeechCapability(
        available: false,
        reason: '发音已在设置里关闭',
      );
      return _cached!;
    }

    try {
      String? matched;
      for (final locale in _candidates()) {
        final dynamic available = await _tts.isLanguageAvailable(locale);
        if (_isAvailable(available)) {
          matched = locale;
          break;
        }
      }
      if (matched == null) {
        _cached = SpeechCapability(
          available: false,
          reason: '系统未安装英文语音包（${_candidates().join(' / ')}）',
        );
        return _cached!;
      }

      await _tts.setLanguage(matched);
      await _tts.setSpeechRate(_config.rate);
      await _tts.setPitch(1.0);
      await _tts.awaitSpeakCompletion(true);

      String? voiceName;
      final dynamic voices = await _tts.getVoices;
      if (voices is List) {
        for (final voice in voices) {
          if (voice is Map &&
              '${voice['locale']}'.replaceAll('_', '-') == matched) {
            voiceName = voice['name']?.toString();
            break;
          }
        }
      }

      _cached = SpeechCapability(
        available: true,
        locale: matched,
        voiceName: voiceName,
      );
      return _cached!;
    } on Object catch (error) {
      _cached = SpeechCapability(available: false, reason: '系统语音引擎不可用：$error');
      return _cached!;
    }
  }

  /// iOS 返回 bool；Android 返回 TextToSpeech 的状态码（-2 不支持 / -1 缺数据 / 0、1、2 可用）。
  /// 只判断 `== true` 会让 Android 永远探测失败。
  static bool _isAvailable(Object? value) {
    if (value is bool) return value;
    if (value is int) return value >= 0;
    return false;
  }

  /// 首选口音 → 另一门英文口音 → 泛英文，保证「只装了 en-GB」的机器也能出声。
  List<String> _candidates() {
    final result = <String>[];
    void add(String locale) {
      if (locale.isNotEmpty && !result.contains(locale)) result.add(locale);
    }

    add(_config.locale);
    add(preferredLocale);
    add('en-US');
    add('en-GB');
    add('en');
    return result;
  }

  @override
  Future<void> speak(String word) async {
    if (!_config.enabled) return;
    try {
      await _tts.stop();
      await _tts.speak(word);
    } on Object {
      // 语音引擎异常不能把刷题带崩：标记不可用，后续题按无语音处理。
      _cached = SpeechCapability(
        available: false,
        reason: '系统语音引擎播放失败，已临时关闭发音',
      );
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _tts.stop();
    } on Object {
      // 停止失败无副作用，忽略。
    }
  }

  @override
  Future<void> dispose() => _tts.stop();

  void invalidate() => _cached = null;
}
