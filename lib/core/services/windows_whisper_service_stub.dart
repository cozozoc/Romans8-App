import 'dart:typed_data';
import '../models/bible_book.dart';

class WhisperModelSpec {
  final WhisperModelTier tier;
  final String fileName;
  final String url;
  final int minValidBytes;
  final int approxBytes;
  final String label;
  final String description;

  const WhisperModelSpec({
    required this.tier,
    required this.fileName,
    required this.url,
    required this.minValidBytes,
    required this.approxBytes,
    required this.label,
    required this.description,
  });
}

class WhisperDiagnostics {
  final bool hasExecutable;
  final bool hasModel;
  final String? executablePath;
  final String? modelPath;
  final WhisperModelTier tier;

  const WhisperDiagnostics({
    required this.hasExecutable,
    required this.hasModel,
    this.executablePath,
    this.modelPath,
    this.tier = WhisperModelTier.balanced,
  });

  bool get isReady => hasExecutable && hasModel;
}

class WindowsWhisperService {
  static const String modelUrl = '';
  static const String modelFileName = 'ggml-small-q5_1.bin';
  static const int minValidModelBytes = 160 * 1024 * 1024;
  static const String defaultDomainPrompt = '개역개정 성경 본문을 또박또박 낭독합니다.';

  static WhisperModelSpec specFor(WhisperModelTier tier) => WhisperModelSpec(
        tier: tier,
        fileName: modelFileName,
        url: modelUrl,
        minValidBytes: minValidModelBytes,
        approxBytes: 190085487,
        label: '추천 (small)',
        description: '웹 환경에서는 브라우저 기본 음성 인식을 사용합니다.',
      );

  bool get isRecording => false;
  bool get isPaused => false;

  static bool isWavSilent(
    Uint8List bytes, {
    double rmsThreshold = 0.004,
  }) =>
      true;

  static Uint8List normalizeAndPadWav(
    Uint8List bytes, {
    double targetPeak = 0.85,
    double maxGain = 8.0,
    double minPeak = 0.005,
    int leadPadMs = 100,
    int trailPadMs = 400,
  }) =>
      bytes;

  Future<WhisperDiagnostics> getDiagnostics({
    WhisperModelTier tier = WhisperModelTier.balanced,
  }) async {
    return WhisperDiagnostics(
      hasExecutable: false,
      hasModel: false,
      tier: tier,
    );
  }

  Future<bool> isModelReady({
    WhisperModelTier tier = WhisperModelTier.balanced,
  }) async =>
      false;

  Future<void> ensureModelDownloaded({
    WhisperModelTier tier = WhisperModelTier.balanced,
    void Function(double progress, String status)? onStatus,
  }) async {}

  Future<bool> startRecording({
    WhisperModelTier tier = WhisperModelTier.balanced,
    void Function(double? progress, String status)? onStatus,
  }) async {
    onStatus?.call(null, '웹 환경에서는 브라우저 기본 음성 인식을 사용합니다.');
    return false;
  }

  Future<void> pauseRecording() async {}

  Future<void> resumeRecording() async {}

  Future<String> stopAndTranscribe({
    WhisperModelTier? tier,
    void Function(double? progress, String status)? onStatus,
  }) async =>
      '';

  Future<void> cancel() async {}

  void dispose() {}
}
