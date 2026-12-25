import 'dart:typed_data';

class WhisperDiagnostics {
  final bool hasExecutable;
  final bool hasModel;
  final String? executablePath;
  final String? modelPath;

  const WhisperDiagnostics({
    required this.hasExecutable,
    required this.hasModel,
    this.executablePath,
    this.modelPath,
  });

  bool get isReady => hasExecutable && hasModel;
}

class WindowsWhisperService {
  static const String modelUrl = '';
  static const String modelFileName = 'ggml-base.bin';
  static const int minValidModelBytes = 100 * 1024 * 1024;
  static const String defaultDomainPrompt = '성경 말씀 암송.';

  bool get isRecording => false;
  bool get isPaused => false;

  static bool isWavSilent(
    Uint8List bytes, {
    double rmsThreshold = 0.004,
  }) =>
      true;

  Future<WhisperDiagnostics> getDiagnostics() async {
    return const WhisperDiagnostics(
      hasExecutable: false,
      hasModel: false,
    );
  }

  Future<bool> isModelReady() async => false;

  Future<void> ensureModelDownloaded({
    void Function(double progress, String status)? onStatus,
  }) async {}

  Future<bool> startRecording({
    void Function(double? progress, String status)? onStatus,
  }) async {
    onStatus?.call(null, '웹 환경에서는 브라우저 기본 음성 인식을 사용합니다.');
    return false;
  }

  Future<void> pauseRecording() async {}

  Future<void> resumeRecording() async {}

  Future<String> stopAndTranscribe({
    void Function(double? progress, String status)? onStatus,
  }) async =>
      '';

  Future<void> cancel() async {}

  void dispose() {}
}
