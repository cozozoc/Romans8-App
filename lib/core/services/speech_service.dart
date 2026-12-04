import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'windows_whisper_service.dart';

class SpeechService {
  final SpeechToText _stt = SpeechToText();
  final WindowsWhisperService _winWhisper = WindowsWhisperService();
  bool _initialized = false;
  bool _available = false;
  String _liveAccumulated = '';

  bool get _useWindowsWhisper => !kIsWeb && Platform.isWindows;

  /// True on Windows (records locally and transcribes via on-device whisper.cpp on stop).
  bool get isBatchWhisper => _useWindowsWhisper;

  bool get isListening =>
      _useWindowsWhisper ? _winWhisper.isRecording : _stt.isListening;

  Future<bool> ensureInitialized() async {
    if (_useWindowsWhisper) return true;
    if (_initialized) return _available;
    try {
      _available = await _stt.initialize(
        onError: (_) {},
        onStatus: (_) {},
      );
    } catch (_) {
      _available = false;
    }
    _initialized = true;
    return _available;
  }

  Future<bool> startListening({
    required void Function(String text, bool isFinal) onResult,
    void Function(double? progress, String status)? onStatus,
    String localeId = 'ko_KR',
  }) async {
    _liveAccumulated = '';
    if (_useWindowsWhisper) {
      return _winWhisper.startRecording(onStatus: onStatus);
    }
    final ok = await ensureInitialized();
    if (!ok) {
      onStatus?.call(null, '이 기기에서 음성 인식을 초기화할 수 없습니다.');
      return false;
    }
    await _stt.listen(
      listenOptions: SpeechListenOptions(
        localeId: localeId,
        listenMode: ListenMode.dictation,
        partialResults: true,
        cancelOnError: false,
      ),
      onResult: (res) {
        _liveAccumulated = res.recognizedWords;
        onResult(res.recognizedWords, res.finalResult);
      },
    );
    return true;
  }

  Future<String> stopAndTranscribe({
    String? promptHint,
    void Function(double? progress, String status)? onStatus,
  }) async {
    if (_useWindowsWhisper) {
      return _winWhisper.stopAndTranscribe(
        promptHint: promptHint,
        onStatus: onStatus,
      );
    }
    try {
      if (_stt.isListening) {
        await _stt.stop();
      }
    } catch (_) {}
    return _liveAccumulated;
  }

  Future<void> stop() async {
    if (_useWindowsWhisper) {
      await _winWhisper.cancel();
      return;
    }
    try {
      if (_stt.isListening) {
        await _stt.stop();
      }
    } catch (_) {}
  }

  Future<void> cancel() async {
    if (_useWindowsWhisper) {
      await _winWhisper.cancel();
      return;
    }
    try {
      if (_stt.isListening) {
        await _stt.cancel();
      }
    } catch (_) {}
  }

  void dispose() {
    _winWhisper.dispose();
  }
}
