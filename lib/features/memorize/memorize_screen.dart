import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/blank_engine.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/services/korean_stt_aligner.dart';
import '../../core/services/speech_service.dart';
import '../../core/services/tts_service.dart';
import '../../core/services/windows_realtime_stt.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/level_track.dart';
import '../../core/widgets/mic_pulse_button.dart';
import '../../core/widgets/pill_segment.dart';

class MemorizeScreen extends StatefulWidget {
  final AppController controller;
  final List<VerseEntry>? overrideVerses;
  final String? titleOverride;

  const MemorizeScreen({
    super.key,
    required this.controller,
    this.overrideVerses,
    this.titleOverride,
  });

  @override
  State<MemorizeScreen> createState() => _MemorizeScreenState();
}

class _MemorizeScreenState extends State<MemorizeScreen> {
  final SpeechService _speech = SpeechService();
  final TtsService _tts = TtsService();
  final TextEditingController _typingCtrl = TextEditingController();
  final FocusNode _typingFocus = FocusNode();
  int _idx = 0;
  bool _revealAll = false;
  bool _showChoseong = false;
  final Set<int> _revealedWords = {};
  bool _listening = false;
  bool _speaking = false;
  int _speakToken = 0;
  bool _processing = false;
  String _statusMsg = '';
  double? _downloadProgress;
  String _spoken = '';
  VerseGradeResult? _lastResult;
  late int _blankLevel;
  late PracticeInputMode _inputMode;
  late bool _keyboardFull;
  int _activeBlankIdx = 0;
  final Map<int, String> _solvedBlanks = {};
  final Set<int> _missedBlankAttempts = {};
  bool _activeBlankError = false;
  String _blankFeedback = '';
  double? _blankAccuracy;
  bool _usedRevealBeforeComplete = false;
  late final List<GlobalKey> _stripKeys;

  List<VerseEntry> get _verses =>
      widget.overrideVerses ?? widget.controller.selectedVerses;

  String _bookKeyFor(VerseEntry v) =>
      v.bookKey.isNotEmpty ? v.bookKey : widget.controller.currentBook.key;

  @override
  void initState() {
    super.initState();
    _blankLevel = widget.controller.settings.blankLevel;
    _inputMode = widget.controller.settings.practiceInputMode;
    _keyboardFull = _blankLevel == 5;
    _stripKeys = List.generate(_verses.length, (_) => GlobalKey());
  }

  @override
  void dispose() {
    _speakToken++;
    _tts.dispose();
    _speech.cancel();
    _speech.dispose();
    _typingCtrl.dispose();
    _typingFocus.dispose();
    super.dispose();
  }

  void _resetKeyboardState() {
    _activeBlankIdx = 0;
    _solvedBlanks.clear();
    _missedBlankAttempts.clear();
    _activeBlankError = false;
    _blankFeedback = '';
    _blankAccuracy = null;
    _usedRevealBeforeComplete = false;
    _typingCtrl.clear();
  }

  void _setInputMode(PracticeInputMode mode) {
    if (_inputMode == mode || _processing) return;
    _stopSpeaking();
    if (_listening) {
      _speech.stop();
    }
    if (mode == PracticeInputMode.voice) {
      _typingFocus.unfocus();
    }
    setState(() {
      _inputMode = mode;
      _listening = false;
      _statusMsg = '';
      _downloadProgress = null;
      _activeBlankError = false;
      _blankFeedback = '';
    });
    final s = widget.controller.settings;
    widget.controller.updateSettings(s.copyWith(practiceInputMode: mode));
  }

  void _setKeyboardFull(bool full) {
    if (_keyboardFull == full) return;
    setState(() {
      _keyboardFull = full;
      _resetKeyboardState();
      _revealAll = false;
      _lastResult = null;
      _spoken = '';
      _statusMsg = '';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _inputMode == PracticeInputMode.keyboard) {
        _typingFocus.requestFocus();
      }
    });
  }

  int _nextUnsolvedBlankPos(List<int> blankList, int startPos) {
    if (blankList.isEmpty) return -1;
    for (int step = 1; step <= blankList.length; step++) {
      final cand = (startPos + step) % blankList.length;
      if (!_solvedBlanks.containsKey(blankList[cand])) {
        return cand;
      }
    }
    return -1;
  }

  void _selectBlankWord(int wordIdx, List<int> blankList) {
    final pos = blankList.indexOf(wordIdx);
    if (pos == -1 || _solvedBlanks.containsKey(wordIdx)) return;
    setState(() {
      _activeBlankIdx = pos;
      _activeBlankError = false;
      _blankFeedback = '';
      _typingCtrl.clear();
    });
    _typingFocus.requestFocus();
  }

  void _skipBlankWord(List<int> blankList) {
    final nextPos = _nextUnsolvedBlankPos(blankList, _activeBlankIdx);
    if (nextPos == -1 || nextPos == _activeBlankIdx) return;
    setState(() {
      _activeBlankIdx = nextPos;
      _activeBlankError = false;
      _blankFeedback = '';
      _typingCtrl.clear();
    });
    _typingFocus.requestFocus();
  }

  void _submitBlankWord(
    VerseEntry cur,
    List<String> words,
    List<int> blankList,
  ) {
    if (blankList.isEmpty || _blankAccuracy != null) return;
    var pos = _activeBlankIdx.clamp(0, blankList.length - 1);
    if (_solvedBlanks.containsKey(blankList[pos])) {
      final next = _nextUnsolvedBlankPos(blankList, pos);
      if (next == -1) return;
      pos = next;
    }
    final targetWordIdx = blankList[pos];
    final targetWord = words[targetWordIdx];
    final typed = _typingCtrl.text.trim();
    if (typed.isEmpty) return;

    if (KaraokeEngine.isWordExactMatch(typed, targetWord)) {
      _solvedBlanks[targetWordIdx] = targetWord;
      final nextPos = _nextUnsolvedBlankPos(blankList, pos);
      double? completedAcc;
      String feedback;
      if (nextPos == -1) {
        final missedCount =
            _missedBlankAttempts.intersection(blankList.toSet()).length;
        final firstTryCorrect = (blankList.length - missedCount).clamp(
          0,
          blankList.length,
        );
        completedAcc = firstTryCorrect / blankList.length;
        feedback =
            '빈칸 완료! 첫 시도 $firstTryCorrect/${blankList.length} 정답 (${(completedAcc * 100).round()}%)';
        if (!_usedRevealBeforeComplete) {
          widget.controller.recordVerseAccuracy(
            _bookKeyFor(cur),
            cur.verseNum,
            completedAcc,
          );
        }
      } else {
        feedback = '정답! 다음 빈칸을 입력해 주세요.';
      }
      setState(() {
        _activeBlankError = false;
        _typingCtrl.clear();
        if (nextPos != -1) {
          _activeBlankIdx = nextPos;
        }
        _blankAccuracy = completedAcc;
        _blankFeedback = feedback;
      });
      if (nextPos != -1) {
        _typingFocus.requestFocus();
      }
    } else {
      setState(() {
        _missedBlankAttempts.add(targetWordIdx);
        _activeBlankError = true;
        _blankFeedback = '다시 확인해 주세요: "$typed" (힌트는 초성 버튼)';
        _typingCtrl.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _typingCtrl.text.length,
        );
      });
      _typingFocus.requestFocus();
    }
  }

  void _submitFullTyping(VerseEntry cur) {
    final typed = _typingCtrl.text.trim();
    if (typed.isEmpty) return;
    final report = KaraokeEngine.gradePassage(
      [cur],
      typed,
      elapsedSeconds: 0,
      strict: true,
    );
    final grade = report.results.isNotEmpty ? report.results.first : null;
    if (grade != null && !_usedRevealBeforeComplete) {
      widget.controller.recordVerseAccuracy(
        _bookKeyFor(cur),
        cur.verseNum,
        grade.accuracy,
      );
    }
    setState(() {
      _spoken = typed;
      _lastResult = grade;
      _statusMsg = '';
      _blankFeedback = '';
      _activeBlankError = false;
      if (grade != null && grade.accuracy >= 0.78) {
        _revealAll = true;
      }
    });
  }

  void _retryKeyboardVerse() {
    setState(() {
      _resetKeyboardState();
      _revealAll = false;
      _revealedWords.clear();
      _lastResult = null;
      _spoken = '';
      _statusMsg = '';
    });
    _typingFocus.requestFocus();
  }

  void _stopSpeaking() {
    _speakToken++;
    if (!_speaking) return;
    _tts.stop();
    if (mounted) {
      setState(() => _speaking = false);
    }
  }

  Future<void> _toggleSpeak(VerseEntry cur) async {
    if (_processing) return;
    if (_speaking) {
      _stopSpeaking();
      return;
    }
    if (_listening) {
      await _speech.cancel();
      if (!mounted) return;
      setState(() => _listening = false);
    }
    final token = ++_speakToken;
    final s = widget.controller.settings;
    final ok = await _tts.ensureInitialized(
      speed: s.ttsSpeed,
      preferredVoiceName: s.ttsVoiceName,
    );
    if (!mounted || token != _speakToken) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('이 기기에서 음성 합성을 사용할 수 없습니다.'),
        ),
      );
      return;
    }
    setState(() => _speaking = true);
    final spoken = TtsService.prepareTextForSpeech(cur, readLabel: false);
    final started = await _tts.speak(
      text: spoken,
      onComplete: () {
        if (!mounted || token != _speakToken) return;
        setState(() => _speaking = false);
      },
      onError: (err) {
        if (!mounted || token != _speakToken) return;
        setState(() => _speaking = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(err)),
        );
      },
    );
    if (!started && mounted && token == _speakToken) {
      setState(() => _speaking = false);
    }
  }

  void _scrollStripToActive() {
    if (_idx < 0 || _idx >= _stripKeys.length) return;
    final ctx = _stripKeys[_idx].currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.5,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    }
  }

  String _levelSummary(int lv) => lv == 0 ? 'Lv.0 · 전체 보기' : 'Lv.$lv · ${lv * 20}%';

  void _goTo(int nextIdx) {
    if (nextIdx < 0 || nextIdx >= _verses.length || _processing) return;
    _stopSpeaking();
    _speech.stop();
    setState(() {
      _idx = nextIdx;
      _revealAll = false;
      _revealedWords.clear();
      _listening = false;
      _statusMsg = '';
      _downloadProgress = null;
      _spoken = '';
      _lastResult = null;
      _resetKeyboardState();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollStripToActive();
    });
  }

  void _setBlankLevel(int lv) {
    setState(() {
      _blankLevel = lv;
      _revealedWords.clear();
      _revealAll = false;
      _lastResult = null;
      _spoken = '';
      _resetKeyboardState();
    });
    final s = widget.controller.settings;
    widget.controller.updateSettings(s.copyWith(blankLevel: lv));
  }

  Future<void> _showSettingsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, sheetSetState) {
            final p = ctx.palette;
            final isKb = _inputMode == PracticeInputMode.keyboard;
            return SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.tune_rounded, size: 19, color: p.accent),
                        const SizedBox(width: 8),
                        Text(
                          '연습 설정',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w800,
                            color: p.ink,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),

                    // Section 1: Input mode
                    Text(
                      '입력 방식',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: p.inkMuted,
                      ),
                    ),
                    const SizedBox(height: 8),
                    PillSegment<PracticeInputMode>(
                      value: _inputMode,
                      onChanged: (mode) {
                        _setInputMode(mode);
                        sheetSetState(() {});
                      },
                      options: const [
                        PillSegmentOption(
                          value: PracticeInputMode.voice,
                          label: '음성 인식',
                          icon: Icons.mic_rounded,
                        ),
                        PillSegmentOption(
                          value: PracticeInputMode.keyboard,
                          label: '키보드 입력',
                          icon: Icons.keyboard_rounded,
                        ),
                      ],
                    ),
                    if (isKb) ...[
                      const SizedBox(height: 10),
                      if (_blankLevel == 0)
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: p.accentSoft,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            'Lv.0에서는 말씀 전체를 보며 따라쓰기(전체 입력)로 연습합니다.',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: p.accent,
                            ),
                          ),
                        )
                      else ...[
                        PillSegment<bool>(
                          height: 38,
                          value: _keyboardFull,
                          onChanged: (full) {
                            _setKeyboardFull(full);
                            sheetSetState(() {});
                          },
                          options: const [
                            PillSegmentOption(
                              value: false,
                              label: '빈칸 입력',
                            ),
                            PillSegmentOption(
                              value: true,
                              label: '전체 입력',
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _keyboardFull
                              ? '구절 전체를 입력하고 Ctrl+Enter 또는 채점 버튼으로 확인합니다.'
                              : '빈칸 단어만 Enter로 하나씩 채웁니다.',
                          style: TextStyle(
                            fontSize: 12,
                            color: p.inkFaint,
                          ),
                        ),
                      ],
                    ],
                    const SizedBox(height: 20),

                    // Section 2: Difficulty
                    Row(
                      children: [
                        Text(
                          '빈칸 난이도',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: p.inkMuted,
                          ),
                        ),
                        const Spacer(),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: p.accentSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            _levelSummary(_blankLevel),
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: p.accent,
                              fontFeatures: AppTheme.tabular,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    LevelTrack(
                      level: _blankLevel,
                      showPercent: true,
                      onChanged: (lv) {
                        _setBlankLevel(lv);
                        sheetSetState(() {});
                      },
                    ),
                    const SizedBox(height: 16),

                    // Section 3: Helper toggle
                    Material(
                      color: p.recessed,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: p.border),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: SwitchListTile(
                        dense: true,
                        title: Text(
                          '초성 힌트',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: _blankLevel == 0 ? p.inkFaint : p.ink,
                          ),
                        ),
                        subtitle: Text(
                          _blankLevel == 0
                              ? 'Lv.1 이상에서 사용할 수 있습니다.'
                              : '빈칸 안에 단어의 첫 자음을 표시합니다.',
                          style: TextStyle(
                            fontSize: 12,
                            color: p.inkMuted,
                          ),
                        ),
                        value: _blankLevel > 0 && _showChoseong,
                        onChanged: _blankLevel == 0
                            ? null
                            : (val) {
                                setState(() => _showChoseong = val);
                                sheetSetState(() {});
                              },
                      ),
                    ),
                    if (_speech.isWindowsDesktop) ...[
                      const SizedBox(height: 18),
                      Text(
                        '음성 인식 엔진 (Windows 오프라인)',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: p.inkMuted,
                        ),
                      ),
                      const SizedBox(height: 8),
                      PillSegment<WindowsSttEngine>(
                        height: 38,
                        value: widget.controller.settings.windowsSttEngine,
                        onChanged: (engine) {
                          final s = widget.controller.settings;
                          widget.controller.updateSettings(
                            s.copyWith(windowsSttEngine: engine),
                          );
                          setState(() {});
                          sheetSetState(() {});
                        },
                        options: const [
                          PillSegmentOption(
                            value: WindowsSttEngine.senseVoiceRealtime,
                            label: 'SenseVoice',
                          ),
                          PillSegmentOption(
                            value: WindowsSttEngine.zipformerStreaming,
                            label: 'Zipformer (비권장)',
                          ),
                          PillSegmentOption(
                            value: WindowsSttEngine.whisperTurbo,
                            label: 'Whisper',
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        WindowsRealtimeSttService.specFor(
                          widget.controller.settings.windowsSttEngine,
                        ).description,
                        style: TextStyle(
                          fontSize: 12,
                          color: p.inkFaint,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _copyToClipboard(String text, String message) async {
    if (text.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  String _buildDiagnosticReport(VerseEntry cur, double? accuracy) {
    final diag = _speech.lastRealtimeDiagnostics;
    final engineLabel = WindowsRealtimeSttService.specFor(
      widget.controller.settings.windowsSttEngine,
    ).label;
    if (diag != null) {
      return diag.formatReport(
        verseLabel: cur.label,
        originalText: cur.text,
        recognizedText: _spoken,
        accuracy: accuracy,
        engineLabel: engineLabel,
      );
    }
    return [
      '[구절] ${cur.label}',
      '[원문] ${cur.text}',
      '[인식] $_spoken',
      if (accuracy != null) '[점수] ${(accuracy * 100).round()}%',
      if (_speech.isWindowsDesktop) '[엔진] $engineLabel',
    ].join('\n');
  }

  Future<void> _showTranscriptDialog(VerseEntry cur) async {
    if (_spoken.isEmpty) return;
    final diag = _speech.lastRealtimeDiagnostics;
    final fullReport = _buildDiagnosticReport(
      cur,
      _lastResult?.accuracy ?? _blankAccuracy,
    );
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final p = ctx.palette;
        return AlertDialog(
          title: Text(
            '인식 결과 비교 · ${cur.label}',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: p.ink,
            ),
          ),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '인식된 문장',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: p.accent,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: p.recessed,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SelectableText(
                    _spoken,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.55,
                      color: p.ink,
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  '원본 말씀',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: p.gold,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: p.goldSoft,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SelectableText(
                    cur.text,
                    style: TextStyle(
                      fontSize: 14,
                      height: 1.55,
                      color: p.ink,
                    ),
                  ),
                ),
                if (_speech.isWindowsDesktop) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(Icons.memory_rounded, size: 15, color: p.inkMuted),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '사용 엔진: ${WindowsRealtimeSttService.specFor(widget.controller.settings.windowsSttEngine).label}',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: p.inkMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (diag != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: p.recessed,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: p.border),
                    ),
                    child: SelectableText(
                      fullReport,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.5,
                        color: p.inkMuted,
                        fontFeatures: AppTheme.tabular,
                      ),
                    ),
                  ),
                ],
                if (_lastResult != null &&
                    _lastResult!.wordStatuses.isNotEmpty) ...[
                  () {
                    final res = _lastResult!;
                    final diffs = <Widget>[];
                    for (int i = 0; i < res.wordTokens.length; i++) {
                      final st = res.statusOf(i);
                      if (st == AlignedWordStatus.wrong) {
                        final frag = res.spokenFragmentOf(i);
                        diffs.add(
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: p.dangerSoft,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              frag.isNotEmpty
                                  ? '오독: ${res.wordTokens[i]} ← "$frag"'
                                  : '오독: ${res.wordTokens[i]}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: p.danger,
                              ),
                            ),
                          ),
                        );
                      } else if (st == AlignedWordStatus.missing) {
                        diffs.add(
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: p.goldSoft,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '누락: ${res.wordTokens[i]}',
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: p.gold,
                              ),
                            ),
                          ),
                        );
                      }
                    }
                    if (diffs.isEmpty) return const SizedBox.shrink();
                    return Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: diffs,
                      ),
                    );
                  }(),
                ],
              ],
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () =>
                  _copyToClipboard(_spoken, '인식된 문장을 복사했습니다.'),
              icon: const Icon(Icons.copy_rounded, size: 17),
              label: const Text('인식문 복사'),
            ),
            TextButton.icon(
              onPressed: () =>
                  _copyToClipboard(fullReport, '원문·인식·진단 결과를 복사했습니다.'),
              icon: const Icon(Icons.assignment_outlined, size: 17),
              label: const Text('전체·진단 복사'),
            ),
            if (_speech.isWindowsDesktop)
              TextButton(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _showSettingsSheet();
                },
                child: const Text('엔진 변경'),
              ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('닫기'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showVersePicker() async {
    if (_verses.length <= 1 || _processing) return;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final p = ctx.palette;
        return DraggableScrollableSheet(
          initialChildSize: 0.62,
          minChildSize: 0.35,
          maxChildSize: 0.9,
          expand: false,
          builder: (_, scrollCtrl) {
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
                  child: Row(
                    children: [
                      Text(
                        '구절 바로 이동',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: p.ink,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2.5),
                        decoration: BoxDecoration(
                          color: p.recessed,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${_verses.length}구절',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: p.inkMuted,
                            fontFeatures: AppTheme.tabular,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: p.border),
                Expanded(
                  child: ListView.separated(
                    controller: scrollCtrl,
                    padding: const EdgeInsets.all(12),
                    itemCount: _verses.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, i) {
                      final v = _verses[i];
                      final bk = _bookKeyFor(v);
                      final best =
                          widget.controller.bestAccuracyFor(bk, v.verseNum);
                      final starred =
                          widget.controller.isBookmarked(bk, v.verseNum);
                      final isCurrent = i == _idx;
                      return Material(
                        color: isCurrent ? p.accentSoft : p.surfaceRaised,
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          borderRadius: BorderRadius.circular(14),
                          onTap: () => Navigator.of(ctx).pop(i),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 12),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: isCurrent ? p.accent : p.border,
                              ),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 28,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    color: isCurrent ? p.accent : p.recessed,
                                    shape: BoxShape.circle,
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    '${i + 1}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w800,
                                      color: isCurrent
                                          ? Theme.of(ctx).colorScheme.onPrimary
                                          : p.inkMuted,
                                      fontFeatures: AppTheme.tabular,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        v.label,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w800,
                                          color: isCurrent ? p.accent : p.ink,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        v.text,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          color: p.inkMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (best != null)
                                  Container(
                                    margin: const EdgeInsets.only(left: 8),
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: best >=
                                              AppController.masteryThresholdPct
                                          ? p.successSoft
                                          : p.recessed,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      '$best%',
                                      style: TextStyle(
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                        color: best >=
                                                AppController
                                                    .masteryThresholdPct
                                            ? p.success
                                            : p.inkMuted,
                                        fontFeatures: AppTheme.tabular,
                                      ),
                                    ),
                                  ),
                                if (starred) ...[
                                  const SizedBox(width: 6),
                                  Icon(Icons.star_rounded,
                                      size: 18, color: p.gold),
                                ],
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            );
          },
        );
      },
    );
    if (picked != null && picked != _idx && mounted) {
      _goTo(picked);
    }
  }

  Future<void> _toggleMic() async {
    if (_processing) return;
    final cur = _verses[_idx];
    final bk = _bookKeyFor(cur);

    if (_listening) {
      setState(() {
        _listening = false;
        _processing = _speech.isBatchWhisper;
      });
      final text = await _speech.stopAndTranscribe(
        onStatus: (p, msg) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = p;
            _statusMsg = msg;
          });
        },
      );
      if (!mounted) return;
      final finalText = text.isNotEmpty ? text : _spoken;
      VerseGradeResult? grade;
      if (finalText.isNotEmpty) {
        final report =
            KaraokeEngine.gradePassage([cur], finalText, elapsedSeconds: 0);
        if (report.results.isNotEmpty) {
          grade = report.results.first;
          await widget.controller
              .recordVerseAccuracy(bk, cur.verseNum, grade.accuracy);
        }
      }
      if (!mounted) return;
      setState(() {
        _processing = false;
        _downloadProgress = null;
        if (finalText.isEmpty && _statusMsg.isEmpty) {
          _statusMsg = '인식된 음성이 없습니다. 다시 시도해 주세요.';
        } else if (finalText.isNotEmpty) {
          _statusMsg = '';
        }
        _spoken = finalText;
        _lastResult = grade;
        if (grade != null && grade.accuracy >= 0.78) {
          _revealAll = true;
        }
      });
      return;
    }

    final engine = widget.controller.settings.windowsSttEngine;
    final willBatch = _speech.isBatchWhisperFor(engine);
    _stopSpeaking();
    setState(() {
      _spoken = '';
      _lastResult = null;
      _statusMsg = willBatch
          ? '로컬 Whisper 준비 중…'
          : (_speech.isWindowsDesktop
              ? '${WindowsRealtimeSttService.specFor(engine).shortLabel} 준비 중…'
              : '');
      _downloadProgress = null;
    });
    try {
      final ok = await _speech.startListening(
        windowsSttEngine: engine,
        whisperModelTier: WhisperModelTier.accurate,
        targetVerseText: cur.text,
        onStatus: (p, msg) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = p;
            _statusMsg = msg;
          });
        },
        onResult: (text, isFinal) {
          if (!mounted) return;
          final report =
              KaraokeEngine.gradePassage([cur], text, elapsedSeconds: 0);
          final grade =
              report.results.isNotEmpty ? report.results.first : null;
          if (isFinal && grade != null) {
            widget.controller
                .recordVerseAccuracy(bk, cur.verseNum, grade.accuracy);
          }
          setState(() {
            _spoken = text;
            _lastResult = grade;
            if (grade != null && grade.accuracy >= 0.78) {
              _revealAll = true;
            }
            if (isFinal) _listening = false;
          });
        },
      );
      if (!mounted) return;
      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _statusMsg.isNotEmpty
                  ? _statusMsg
                  : '이 기기에서 마이크 음성 인식을 시작할 수 없습니다.',
            ),
          ),
        );
        return;
      }
      setState(() {
        _listening = true;
        _downloadProgress = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _listening = false;
        _downloadProgress = null;
        _statusMsg = '음성 준비 오류: $e';
      });
    }
  }

  String _blankDisplay(String word) {
    if (_showChoseong) {
      final ch = BlankEngine.extractChoseong(word);
      if (ch.isNotEmpty) return ch.split('').join(' ');
    }
    return '·' * word.length.clamp(2, 5);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final book = widget.controller.currentBook;
    if (_verses.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.titleOverride ?? book.name)),
        body: Center(
          child: Text(
            '선택한 범위에 구절이 없습니다.',
            style: TextStyle(color: p.inkMuted),
          ),
        ),
      );
    }
    final cur = _verses[_idx.clamp(0, _verses.length - 1)];
    final curBookKey = _bookKeyFor(cur);
    final words = BlankEngine.splitWords(cur.text);
    final blanks = BlankEngine.pickBlankIndices(
      words,
      _blankLevel,
      seedOffset: cur.verseNum,
    );
    final bookmarked = widget.controller.isBookmarked(curBookKey, cur.verseNum);
    final bestPct = widget.controller.bestAccuracyFor(curBookKey, cur.verseNum);
    final lastAcc = _lastResult?.accuracy ?? _blankAccuracy;
    final showGradeOverlay = _lastResult != null && !_listening && !_processing;
    final progress = (_idx + 1) / _verses.length;
    final blankList = blanks.toList()..sort();
    final isKeyboard = _inputMode == PracticeInputMode.keyboard;
    final isBlankTyping = isKeyboard && !_keyboardFull && blankList.isNotEmpty;

    int activeBlankWordIdx = -1;
    int activeBlankPos = 0;
    if (isBlankTyping && _blankAccuracy == null) {
      final clamped = _activeBlankIdx.clamp(0, blankList.length - 1);
      if (!_solvedBlanks.containsKey(blankList[clamped])) {
        activeBlankPos = clamped;
        activeBlankWordIdx = blankList[clamped];
      } else {
        final next = _nextUnsolvedBlankPos(blankList, clamped);
        if (next != -1) {
          activeBlankPos = next;
          activeBlankWordIdx = blankList[next];
        }
      }
    }

    final showStatusStrip = _spoken.isNotEmpty ||
        _listening ||
        _processing ||
        _statusMsg.isNotEmpty ||
        (isKeyboard && _blankFeedback.isNotEmpty);

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (_idx > 0 && !_processing && !_typingFocus.hasFocus) {
            _goTo(_idx - 1);
          }
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (_idx < _verses.length - 1 &&
              !_processing &&
              !_typingFocus.hasFocus) {
            _goTo(_idx + 1);
          }
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            leading: IconButton(
              tooltip: '뒤로',
              icon: const Icon(Icons.arrow_back_rounded),
              onPressed: () => Navigator.of(context).pop(),
            ),
            title: GestureDetector(
              onTap: _verses.length > 1 ? _showVersePicker : null,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: p.surface,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: p.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        widget.overrideVerses != null ? cur.label : book.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: p.ink,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      widget.overrideVerses != null
                          ? '(${_idx + 1}/${_verses.length})'
                          : '${cur.verseNum}${book.itemUnit} (${_idx + 1}/${_verses.length})',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: p.gold,
                        fontFeatures: AppTheme.tabular,
                      ),
                    ),
                    if (_verses.length > 1) ...[
                      const SizedBox(width: 2),
                      Icon(Icons.expand_more_rounded,
                          size: 16, color: p.inkMuted),
                    ],
                  ],
                ),
              ),
            ),
            centerTitle: true,
            actions: [
              IconButton(
                tooltip: bookmarked ? '북마크 해제' : '북마크 저장',
                onPressed: () async {
                  await widget.controller
                      .toggleBookmark(curBookKey, cur.verseNum);
                  if (mounted) setState(() {});
                },
                icon: Icon(
                  bookmarked ? Icons.star_rounded : Icons.star_outline_rounded,
                  color: bookmarked ? p.gold : p.inkMuted,
                ),
              ),
              IconButton(
                tooltip: '연습 설정',
                onPressed: _processing ? null : _showSettingsSheet,
                icon: Icon(
                  Icons.tune_rounded,
                  color: p.ink,
                ),
              ),
              const SizedBox(width: 4),
            ],
            bottom: PreferredSize(
              preferredSize: const Size.fromHeight(3),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 3,
                    backgroundColor: p.recessed,
                    valueColor: AlwaysStoppedAnimation<Color>(p.gold),
                  ),
                ),
              ),
            ),
          ),
          body: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 820),
                child: Column(
                  children: [
                    if (_verses.length > 1) _buildVerseStrip(p, book),
                    // Sanctuary Scripture Stage
                    Expanded(
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          16,
                          _verses.length > 1 ? 6 : 16,
                          16,
                          10,
                        ),
                        child: Container(
                          width: double.infinity,
                          decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(28),
                            border: Border.all(color: p.border),
                            boxShadow: p.cardShadow,
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(28),
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.fromLTRB(26, 20, 26, 28),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Prominent verse header + minimal actions
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      Expanded(
                                        child: Wrap(
                                          spacing: 8,
                                          runSpacing: 6,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          children: [
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 12,
                                                vertical: 5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: p.goldSoft,
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                                border: Border.all(
                                                  color: p.gold
                                                      .withValues(alpha: 0.45),
                                                ),
                                              ),
                                              child: Text(
                                                widget.overrideVerses != null
                                                    ? cur.label
                                                    : '${cur.verseNum}${book.itemUnit}',
                                                style: TextStyle(
                                                  fontSize:
                                                      widget.overrideVerses !=
                                                              null
                                                          ? 14
                                                          : 19,
                                                  fontWeight: FontWeight.w800,
                                                  color: p.gold,
                                                  fontFeatures:
                                                      AppTheme.tabular,
                                                ),
                                              ),
                                            ),
                                            if (widget.overrideVerses == null)
                                              Text(
                                                book.name,
                                                style: TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w700,
                                                  color: p.inkMuted,
                                                ),
                                              ),
                                            if (bestPct != null)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 8,
                                                        vertical: 3),
                                                decoration: BoxDecoration(
                                                  color: bestPct >=
                                                          AppController
                                                              .masteryThresholdPct
                                                      ? p.successSoft
                                                      : p.recessed,
                                                  borderRadius:
                                                      BorderRadius.circular(
                                                          999),
                                                ),
                                                child: Text(
                                                  '최고 $bestPct%',
                                                  style: TextStyle(
                                                    fontSize: 11,
                                                    fontWeight: FontWeight.w800,
                                                    color: bestPct >=
                                                            AppController
                                                                .masteryThresholdPct
                                                        ? p.success
                                                        : p.inkMuted,
                                                    fontFeatures:
                                                        AppTheme.tabular,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      if (blanks.isNotEmpty) ...[
                                        InkWell(
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          onTap: () => setState(() {
                                            final nextReveal = !_revealAll;
                                            _revealAll = nextReveal;
                                            if (nextReveal &&
                                                isKeyboard &&
                                                _lastResult == null &&
                                                _blankAccuracy == null) {
                                              _usedRevealBeforeComplete = true;
                                            }
                                          }),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                                horizontal: 10, vertical: 5.5),
                                            decoration: BoxDecoration(
                                              color: _revealAll
                                                  ? p.accentSoft
                                                  : p.recessed,
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  _revealAll
                                                      ? Icons
                                                          .visibility_off_rounded
                                                      : Icons
                                                          .visibility_rounded,
                                                  size: 14,
                                                  color: _revealAll
                                                      ? p.accent
                                                      : p.inkMuted,
                                                ),
                                                const SizedBox(width: 4),
                                                Text(
                                                  _revealAll
                                                      ? '빈칸 가리기'
                                                      : '정답 보기',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w700,
                                                    color: _revealAll
                                                        ? p.accent
                                                        : p.inkMuted,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 6),
                                      ],
                                      InkWell(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        onTap: _processing
                                            ? null
                                            : () => _toggleSpeak(cur),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 5.5),
                                          decoration: BoxDecoration(
                                            color: _speaking
                                                ? p.goldSoft
                                                : p.recessed,
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                _speaking
                                                    ? Icons.stop_rounded
                                                    : Icons.volume_up_rounded,
                                                size: 14,
                                                color: _speaking
                                                    ? p.gold
                                                    : p.inkMuted,
                                              ),
                                              const SizedBox(width: 4),
                                              Text(
                                                _speaking ? '정지' : '듣기',
                                                style: TextStyle(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                  color: _speaking
                                                      ? p.gold
                                                      : p.inkMuted,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 18),
                                  Container(
                                    height: 1,
                                    width: 36,
                                    color: p.gold.withValues(alpha: 0.65),
                                  ),
                                  const SizedBox(height: 22),

                                  // Scripture word flow
                                  AnimatedSwitcher(
                                    duration: const Duration(milliseconds: 220),
                                    switchInCurve: Curves.easeOutCubic,
                                    child: Align(
                                      key: ValueKey(
                                        '${cur.storageKey}_$_blankLevel',
                                      ),
                                      alignment: Alignment.topLeft,
                                      child: Wrap(
                                        spacing: 8,
                                        runSpacing: 14,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          for (int i = 0; i < words.length; i++)
                                            if (words[i] == '/')
                                              Padding(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        vertical: 6),
                                                child: Divider(
                                                  height: 1,
                                                  color: p.border,
                                                ),
                                              )
                                            else if (isBlankTyping &&
                                                _solvedBlanks.containsKey(i) &&
                                                !showGradeOverlay)
                                              Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                        horizontal: 10,
                                                        vertical: 4),
                                                decoration: BoxDecoration(
                                                  color: _missedBlankAttempts
                                                          .contains(i)
                                                      ? p.goldSoft
                                                      : p.successSoft,
                                                  borderRadius:
                                                      BorderRadius.circular(10),
                                                  border: Border.all(
                                                    color: _missedBlankAttempts
                                                            .contains(i)
                                                        ? p.gold.withValues(
                                                            alpha: 0.45)
                                                        : p.success.withValues(
                                                            alpha: 0.45),
                                                  ),
                                                ),
                                                child: Text(
                                                  words[i],
                                                  style: TextStyle(
                                                    fontSize: 21,
                                                    height: 1.45,
                                                    fontWeight: FontWeight.w800,
                                                    color: _missedBlankAttempts
                                                            .contains(i)
                                                        ? p.gold
                                                        : p.success,
                                                  ),
                                                ),
                                              )
                                            else if (blanks.contains(i) &&
                                                !_revealAll &&
                                                !_revealedWords.contains(i) &&
                                                !showGradeOverlay)
                                              (isBlankTyping &&
                                                      i == activeBlankWordIdx)
                                                  ? _buildActiveBlankTypingPill(
                                                      p,
                                                      words[i],
                                                      activeBlankPos,
                                                      _typingCtrl.text,
                                                      _activeBlankError,
                                                    )
                                                  : _buildBlankPill(
                                                      p,
                                                      words[i],
                                                      isBlankTyping
                                                          ? () =>
                                                              _selectBlankWord(
                                                                i,
                                                                blankList,
                                                              )
                                                          : () => setState(() =>
                                                              _revealedWords
                                                                  .add(i)),
                                                      badgeNumber: isBlankTyping
                                                          ? blankList
                                                                  .indexOf(i) +
                                                              1
                                                          : null,
                                                    )
                                            else if (blanks.contains(i) &&
                                                !_revealAll &&
                                                !showGradeOverlay)
                                              InkWell(
                                                borderRadius:
                                                    BorderRadius.circular(10),
                                                onTap: () => setState(() =>
                                                    _revealedWords.remove(i)),
                                                child: Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                      horizontal: 6,
                                                      vertical: 2),
                                                  decoration: BoxDecoration(
                                                    color: p.accentSoft,
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            8),
                                                  ),
                                                  child: Text(
                                                    words[i],
                                                    style: TextStyle(
                                                      fontSize: 22,
                                                      height: 1.55,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      color: p.accent,
                                                    ),
                                                  ),
                                                ),
                                              )
                                            else
                                              Text(
                                                words[i],
                                                style: TextStyle(
                                                  fontSize: 22,
                                                  height: 1.75,
                                                  fontWeight: showGradeOverlay
                                                      ? FontWeight.w700
                                                      : (blanks.contains(i)
                                                          ? FontWeight.w800
                                                          : FontWeight.w500),
                                                  color: showGradeOverlay
                                                      ? (_lastResult!
                                                              .isWordMatched(i)
                                                          ? p.success
                                                          : p.danger)
                                                      : (blanks.contains(i)
                                                          ? p.accent
                                                          : p.ink),
                                                  decoration: showGradeOverlay &&
                                                          !_lastResult!
                                                              .isWordMatched(i)
                                                      ? TextDecoration.underline
                                                      : null,
                                                  decorationColor: p.danger,
                                                  decorationThickness: 2,
                                                ),
                                              ),
                                        ],
                                      ),
                                    ),
                                  ),

                                  if (showGradeOverlay) ...[
                                    const SizedBox(height: 22),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 12, vertical: 8),
                                      decoration: BoxDecoration(
                                        color: p.recessed,
                                        borderRadius: BorderRadius.circular(12),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Container(
                                            width: 8,
                                            height: 8,
                                            decoration: BoxDecoration(
                                              color: p.success,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            '일치 ${_lastResult!.matchedWords}',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: p.inkMuted,
                                              fontFeatures: AppTheme.tabular,
                                            ),
                                          ),
                                          const SizedBox(width: 12),
                                          Container(
                                            width: 8,
                                            height: 8,
                                            decoration: BoxDecoration(
                                              color: p.danger,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            '보완 ${_lastResult!.totalWords - _lastResult!.matchedWords}',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w700,
                                              color: p.inkMuted,
                                              fontFeatures: AppTheme.tabular,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],

                                  if (!showGradeOverlay && !_revealAll) ...[
                                    const SizedBox(height: 28),
                                    Text(
                                      blanks.isEmpty
                                          ? (isKeyboard
                                              ? 'Lv.0 · 말씀을 보며 아래 입력창에 따라 써 보세요 (Ctrl+Enter 채점).'
                                              : 'Lv.0 · 말씀 전체를 보며 소리내어 암송해 보세요.')
                                          : (isBlankTyping
                                              ? '빈칸을 누르거나 아래 입력창에 단어를 쓰고 Enter로 확인하세요.'
                                              : (isKeyboard
                                                  ? '말씀 전체를 아래 입력창에 쓰고 Ctrl+Enter 또는 채점 버튼을 누르세요.'
                                                  : '빈칸을 눌러 확인하고, 다시 눌러 가릴 수 있습니다.')),
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: p.inkFaint,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),

                    // Live speech / keyboard status strip
                    AnimatedSize(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      child: showStatusStrip
                          ? Container(
                              margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 11),
                              decoration: BoxDecoration(
                                color: _activeBlankError
                                    ? p.dangerSoft
                                    : p.surface,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: _listening || _activeBlankError
                                      ? p.danger.withValues(alpha: 0.45)
                                      : (_blankAccuracy != null
                                          ? p.success.withValues(alpha: 0.45)
                                          : p.border),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      if (_processing)
                                        SizedBox(
                                          width: 15,
                                          height: 15,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: p.accent,
                                          ),
                                        )
                                      else
                                        Icon(
                                          _listening
                                              ? Icons.graphic_eq_rounded
                                              : (_activeBlankError
                                                  ? Icons.error_outline_rounded
                                                  : (isKeyboard
                                                      ? (_blankAccuracy != null
                                                          ? Icons
                                                              .check_circle_outline_rounded
                                                          : Icons
                                                              .keyboard_rounded)
                                                      : Icons
                                                          .record_voice_over_rounded)),
                                          size: 17,
                                          color: _listening || _activeBlankError
                                              ? p.danger
                                              : (_blankAccuracy != null
                                                  ? p.success
                                                  : p.accent),
                                        ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: InkWell(
                                          borderRadius:
                                              BorderRadius.circular(8),
                                          onTap: _spoken.isNotEmpty
                                              ? () => _showTranscriptDialog(cur)
                                              : null,
                                          child: Text(
                                            (!_processing && _spoken.isNotEmpty)
                                                ? _spoken
                                                : (_statusMsg.isNotEmpty
                                                    ? _statusMsg
                                                    : (isKeyboard &&
                                                            _blankFeedback
                                                                .isNotEmpty
                                                        ? _blankFeedback
                                                        : '말씀을 천천히 암송해 주세요…')),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13,
                                              color: _activeBlankError
                                                  ? p.danger
                                                  : p.ink,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                      if (_spoken.isNotEmpty) ...[
                                        const SizedBox(width: 4),
                                        IconButton(
                                          tooltip: '인식 내용 복사',
                                          visualDensity: VisualDensity.compact,
                                          constraints: const BoxConstraints(
                                            minWidth: 32,
                                            minHeight: 32,
                                          ),
                                          padding: EdgeInsets.zero,
                                          onPressed: () => _copyToClipboard(
                                            _spoken,
                                            '인식된 내용을 복사했습니다.',
                                          ),
                                          icon: Icon(
                                            Icons.copy_rounded,
                                            size: 16,
                                            color: p.inkMuted,
                                          ),
                                        ),
                                      ],
                                      if (lastAcc != null) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 9, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: lastAcc >= 0.78
                                                ? p.successSoft
                                                : p.dangerSoft,
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            '${(lastAcc * 100).round()}%',
                                            style: TextStyle(
                                              fontSize: 12.5,
                                              fontWeight: FontWeight.w800,
                                              color: lastAcc >= 0.78
                                                  ? p.success
                                                  : p.danger,
                                              fontFeatures: AppTheme.tabular,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  if ((!isKeyboard && _speech.isWindowsDesktop) ||
                                      _spoken.isNotEmpty) ...[
                                    const SizedBox(height: 5),
                                    Row(
                                      children: [
                                        if (!isKeyboard &&
                                            _speech.isWindowsDesktop)
                                          Expanded(
                                            child: Text(
                                              _speech.lastRealtimeDiagnostics !=
                                                      null
                                                  ? '${WindowsRealtimeSttService.specFor(widget.controller.settings.windowsSttEngine).shortLabel} · ${_speech.lastRealtimeDiagnostics!.toCompactLine()}'
                                                  : WindowsRealtimeSttService
                                                          .specFor(
                                                        widget
                                                            .controller
                                                            .settings
                                                            .windowsSttEngine,
                                                      )
                                                      .shortLabel,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w700,
                                                color: p.inkFaint,
                                                fontFeatures: AppTheme.tabular,
                                              ),
                                            ),
                                          )
                                        else
                                          const Spacer(),
                                        if (_spoken.isNotEmpty)
                                          InkWell(
                                            onTap: () =>
                                                _showTranscriptDialog(cur),
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            child: Padding(
                                              padding: const EdgeInsets.only(
                                                  left: 8),
                                              child: Text(
                                                '전체·진단 보기',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.w700,
                                                  color: p.accent,
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                  if (_downloadProgress != null) ...[
                                    const SizedBox(height: 8),
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(999),
                                      child: LinearProgressIndicator(
                                        value:
                                            _downloadProgress!.clamp(0.0, 1.0),
                                        minHeight: 5,
                                        backgroundColor: p.recessed,
                                        valueColor:
                                            AlwaysStoppedAnimation<Color>(
                                                p.accent),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),

                    // Floating Bottom Study Dock (compact 2-row layout)
                    Container(
                      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(color: p.border),
                        boxShadow: p.dockShadow,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // Row 1: calm config summary chip + 1-tap quick toggles
                          Row(
                            children: [
                              Expanded(
                                child: Align(
                                  alignment: Alignment.centerLeft,
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(10),
                                    onTap:
                                        _processing ? null : _showSettingsSheet,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 5.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: p.recessed,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(color: p.border),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.tune_rounded,
                                            size: 13.5,
                                            color: p.accent,
                                          ),
                                          const SizedBox(width: 5),
                                          Flexible(
                                            child: Text(
                                              isKeyboard
                                                  ? (_blankLevel == 0
                                                      ? 'Lv.0 전체 · 따라쓰기'
                                                      : 'Lv.$_blankLevel · ${_keyboardFull ? '전체 입력' : '빈칸 입력'}')
                                                  : (_blankLevel == 0
                                                      ? 'Lv.0 · 전체 보기'
                                                      : 'Lv.$_blankLevel · ${_blankLevel * 20}%'),
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: FontWeight.w800,
                                                color: p.ink,
                                                fontFeatures: AppTheme.tabular,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              if (_blankLevel > 0) ...[
                                const SizedBox(width: 6),
                                _dockQuickChip(
                                  p,
                                  label: '초성',
                                  active: _showChoseong,
                                  activeColor: p.gold,
                                  activeBg: p.goldSoft,
                                  onTap: () => setState(
                                    () => _showChoseong = !_showChoseong,
                                  ),
                                ),
                              ],
                              const SizedBox(width: 6),
                              _dockQuickChip(
                                p,
                                icon: isKeyboard
                                    ? Icons.mic_rounded
                                    : Icons.keyboard_rounded,
                                label: isKeyboard ? '음성' : '키보드',
                                active: false,
                                activeColor: p.accent,
                                activeBg: p.accentSoft,
                                onTap: () => _setInputMode(
                                  isKeyboard
                                      ? PracticeInputMode.voice
                                      : PracticeInputMode.keyboard,
                                ),
                              ),
                            ],
                          ),
                          SizedBox(height: isKeyboard ? 14 : 10),
                          // Row 2: primary practice control
                          if (!isKeyboard)
                            Row(
                              children: [
                                _navCircle(
                                  p,
                                  tooltip: '이전 구절',
                                  icon: Icons.chevron_left_rounded,
                                  onTap: _idx > 0 && !_processing
                                      ? () => _goTo(_idx - 1)
                                      : null,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: MicPulseButton(
                                    listening: _listening,
                                    processing: _processing,
                                    label: _processing
                                        ? '로컬 Whisper 인식 중…'
                                        : (_listening
                                            ? (_speech.isBatchWhisper
                                                ? '녹음 완료 · 채점하기'
                                                : '음성 중지')
                                            : '음성 암송 체크'),
                                    onPressed: _toggleMic,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                _navCircle(
                                  p,
                                  tooltip: '다음 구절',
                                  icon: Icons.chevron_right_rounded,
                                  onTap:
                                      _idx < _verses.length - 1 && !_processing
                                          ? () => _goTo(_idx + 1)
                                          : null,
                                ),
                              ],
                            )
                          else ...[
                            if (isBlankTyping && _blankAccuracy != null)
                              Row(
                                children: [
                                  Expanded(
                                    child: OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        minimumSize: const Size(0, 46),
                                      ),
                                      onPressed: _retryKeyboardVerse,
                                      icon: const Icon(
                                        Icons.refresh_rounded,
                                        size: 18,
                                      ),
                                      label: const Text(
                                        '다시 연습',
                                        maxLines: 1,
                                        softWrap: false,
                                      ),
                                    ),
                                  ),
                                  if (_idx < _verses.length - 1) ...[
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: FilledButton.icon(
                                        style: FilledButton.styleFrom(
                                          minimumSize: const Size(0, 46),
                                        ),
                                        onPressed: () => _goTo(_idx + 1),
                                        icon: const Icon(
                                          Icons.arrow_forward_rounded,
                                          size: 18,
                                        ),
                                        label: const Text(
                                          '다음 구절',
                                          maxLines: 1,
                                          softWrap: false,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              )
                            else ...[
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Expanded(
                                    child: isBlankTyping
                                        ? TextField(
                                            controller: _typingCtrl,
                                            focusNode: _typingFocus,
                                            autocorrect: false,
                                            enableSuggestions: false,
                                            textInputAction:
                                                TextInputAction.done,
                                            onChanged: (_) => setState(() {
                                              if (_activeBlankError) {
                                                _activeBlankError = false;
                                              }
                                            }),
                                            onSubmitted: (_) =>
                                                _submitBlankWord(
                                              cur,
                                              words,
                                              blankList,
                                            ),
                                            style: TextStyle(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
                                              color: p.ink,
                                            ),
                                            decoration: InputDecoration(
                                              isDense: true,
                                              labelText: activeBlankWordIdx >= 0
                                                  ? '${cur.label} · 빈칸 ${activeBlankPos + 1}/${blankList.length}'
                                                  : cur.label,
                                              floatingLabelBehavior:
                                                  FloatingLabelBehavior.always,
                                              labelStyle: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w800,
                                                color: _activeBlankError
                                                    ? p.danger
                                                    : p.gold,
                                                fontFeatures: AppTheme.tabular,
                                              ),
                                              hintText: activeBlankWordIdx >= 0
                                                  ? (_showChoseong
                                                      ? '${_blankDisplay(words[activeBlankWordIdx])} (Enter)'
                                                      : '빈칸 단어 입력 (Enter)')
                                                  : '빈칸 단어 입력',
                                              hintStyle: TextStyle(
                                                fontSize: 13.5,
                                                color: p.inkFaint,
                                              ),
                                              filled: true,
                                              fillColor: p.recessed,
                                              contentPadding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 14,
                                                vertical: 13,
                                              ),
                                              enabledBorder: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                                borderSide: BorderSide(
                                                  color: _activeBlankError
                                                      ? p.danger
                                                      : p.border,
                                                ),
                                              ),
                                              focusedBorder: OutlineInputBorder(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                                borderSide: BorderSide(
                                                  color: _activeBlankError
                                                      ? p.danger
                                                      : p.gold,
                                                  width: 1.6,
                                                ),
                                              ),
                                            ),
                                          )
                                        : CallbackShortcuts(
                                            bindings: {
                                              const SingleActivator(
                                                LogicalKeyboardKey.enter,
                                                control: true,
                                              ): () => _submitFullTyping(cur),
                                            },
                                            child: TextField(
                                              controller: _typingCtrl,
                                              focusNode: _typingFocus,
                                              minLines: 1,
                                              maxLines: 3,
                                              autocorrect: false,
                                              enableSuggestions: false,
                                              keyboardType:
                                                  TextInputType.multiline,
                                              style: TextStyle(
                                                fontSize: 15,
                                                height: 1.4,
                                                fontWeight: FontWeight.w600,
                                                color: p.ink,
                                              ),
                                              decoration: InputDecoration(
                                                isDense: true,
                                                labelText: cur.label,
                                                floatingLabelBehavior:
                                                    FloatingLabelBehavior
                                                        .always,
                                                labelStyle: TextStyle(
                                                  fontSize: 12.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: p.accent,
                                                  fontFeatures:
                                                      AppTheme.tabular,
                                                ),
                                                hintText: _blankLevel == 0
                                                    ? '말씀을 따라 입력해 보세요… (Ctrl+Enter)'
                                                    : '말씀 전체를 입력해 보세요… (Ctrl+Enter)',
                                                hintStyle: TextStyle(
                                                  fontSize: 13.5,
                                                  color: p.inkFaint,
                                                ),
                                                filled: true,
                                                fillColor: p.recessed,
                                                contentPadding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 14,
                                                  vertical: 12,
                                                ),
                                                enabledBorder:
                                                    OutlineInputBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(14),
                                                  borderSide: BorderSide(
                                                    color: p.border,
                                                  ),
                                                ),
                                                focusedBorder:
                                                    OutlineInputBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(14),
                                                  borderSide: BorderSide(
                                                    color: p.accent,
                                                    width: 1.6,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton(
                                    style: FilledButton.styleFrom(
                                      backgroundColor:
                                          isBlankTyping ? p.gold : p.accent,
                                      foregroundColor: Colors.white,
                                      minimumSize: const Size(68, 46),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 14,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                    ),
                                    onPressed: isBlankTyping
                                        ? () => _submitBlankWord(
                                              cur,
                                              words,
                                              blankList,
                                            )
                                        : () => _submitFullTyping(cur),
                                    child: Text(
                                      isBlankTyping ? '확인' : '채점',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Row(
                                children: [
                                  _textNavButton(
                                    p,
                                    icon: Icons.chevron_left_rounded,
                                    label: '이전',
                                    trailingIcon: false,
                                    onTap: _idx > 0 && !_processing
                                        ? () => _goTo(_idx - 1)
                                        : null,
                                  ),
                                  const Spacer(),
                                  if (isBlankTyping &&
                                      _blankAccuracy == null &&
                                      blankList.length - _solvedBlanks.length >
                                          1)
                                    _textNavButton(
                                      p,
                                      label: '빈칸 건너뛰기',
                                      trailingIcon: false,
                                      onTap: () => _skipBlankWord(blankList),
                                    )
                                  else if (!isBlankTyping &&
                                      _lastResult != null)
                                    _textNavButton(
                                      p,
                                      icon: Icons.refresh_rounded,
                                      label: '다시 쓰기',
                                      trailingIcon: false,
                                      onTap: _retryKeyboardVerse,
                                    ),
                                  const Spacer(),
                                  _textNavButton(
                                    p,
                                    icon: Icons.chevron_right_rounded,
                                    label: '다음',
                                    trailingIcon: true,
                                    onTap: _idx < _verses.length - 1 &&
                                            !_processing
                                        ? () => _goTo(_idx + 1)
                                        : null,
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVerseStrip(AppPalette p, BibleBook book) {
    return SizedBox(
      height: 46,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Row(
          children: [
            for (int i = 0; i < _verses.length; i++) ...[
              Builder(
                builder: (_) {
                  final v = _verses[i];
                  final bk = _bookKeyFor(v);
                  final best =
                      widget.controller.bestAccuracyFor(bk, v.verseNum);
                  final mastered =
                      best != null && best >= AppController.masteryThresholdPct;
                  final isCurrent = i == _idx;
                  final pillText = widget.overrideVerses != null
                      ? '${i + 1}'
                      : '${v.verseNum}${book.itemUnit}';
                  return GestureDetector(
                    key: _stripKeys[i],
                    onTap: _processing ? null : () => _goTo(i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      curve: Curves.easeOutCubic,
                      margin: EdgeInsets.only(
                        right: i == _verses.length - 1 ? 0 : 6,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: isCurrent
                            ? p.accent
                            : (mastered ? p.successSoft : p.surface),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: isCurrent
                              ? p.accent
                              : (mastered
                                  ? p.success.withValues(alpha: 0.45)
                                  : p.border),
                        ),
                        boxShadow: isCurrent
                            ? [
                                BoxShadow(
                                  color: p.accent.withValues(alpha: 0.2),
                                  blurRadius: 6,
                                  offset: const Offset(0, 2),
                                ),
                              ]
                            : null,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            pillText,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight:
                                  isCurrent ? FontWeight.w800 : FontWeight.w700,
                              color: isCurrent
                                  ? Theme.of(context).colorScheme.onPrimary
                                  : (mastered ? p.success : p.inkMuted),
                              fontFeatures: AppTheme.tabular,
                            ),
                          ),
                          if (mastered && !isCurrent) ...[
                            const SizedBox(width: 3),
                            Icon(
                              Icons.check_rounded,
                              size: 12,
                              color: p.success,
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _dockQuickChip(
    AppPalette p, {
    IconData? icon,
    required String label,
    required bool active,
    required Color activeColor,
    required Color activeBg,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5.5),
        decoration: BoxDecoration(
          color: active ? activeBg : p.recessed,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: active ? activeColor.withValues(alpha: 0.5) : p.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 13.5, color: active ? activeColor : p.inkMuted),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: active ? activeColor : p.inkMuted,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _textNavButton(
    AppPalette p, {
    IconData? icon,
    required String label,
    required bool trailingIcon,
    required VoidCallback? onTap,
  }) {
    final fg = onTap == null ? p.inkFaint.withValues(alpha: 0.55) : p.inkMuted;
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null && !trailingIcon) ...[
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 2),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: fg,
              ),
            ),
            if (icon != null && trailingIcon) ...[
              const SizedBox(width: 2),
              Icon(icon, size: 16, color: fg),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildActiveBlankTypingPill(
    AppPalette p,
    String targetWord,
    int blankPos,
    String liveTyped,
    bool hasError,
  ) {
    final trimmed = liveTyped.trim();
    final placeholder =
        _showChoseong ? _blankDisplay(targetWord) : '${blankPos + 1}';
    final display = trimmed.isNotEmpty ? liveTyped : placeholder;
    final fg = hasError ? p.danger : (trimmed.isNotEmpty ? p.ink : p.gold);
    return Container(
      constraints: const BoxConstraints(minWidth: 54),
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
      decoration: BoxDecoration(
        color: hasError ? p.dangerSoft : p.goldSoft,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: hasError ? p.danger : p.gold,
          width: 1.8,
        ),
      ),
      child: Text(
        display,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: trimmed.isNotEmpty ? 19 : (_showChoseong ? 17 : 16),
          fontWeight: FontWeight.w800,
          letterSpacing: _showChoseong && trimmed.isEmpty ? 0.5 : 0.0,
          color: fg,
          fontFeatures: AppTheme.tabular,
        ),
      ),
    );
  }

  Widget _buildBlankPill(
    AppPalette p,
    String word,
    VoidCallback onTap, {
    int? badgeNumber,
  }) {
    final hintText = _blankDisplay(word);
    return Material(
      color: _showChoseong ? p.goldSoft.withValues(alpha: 0.7) : p.recessed,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: _showChoseong
                  ? p.gold.withValues(alpha: 0.55)
                  : p.accent.withValues(alpha: 0.28),
              width: 1.2,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (badgeNumber != null) ...[
                Text(
                  '$badgeNumber',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: p.inkFaint,
                    fontFeatures: AppTheme.tabular,
                  ),
                ),
                const SizedBox(width: 5),
              ],
              Text(
                hintText,
                style: TextStyle(
                  fontSize: _showChoseong ? 17 : 19,
                  fontWeight: FontWeight.w800,
                  letterSpacing: _showChoseong ? 0.5 : 1.5,
                  color:
                      _showChoseong ? p.gold : p.accent.withValues(alpha: 0.75),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _navCircle(
    AppPalette p, {
    required String tooltip,
    required IconData icon,
    required VoidCallback? onTap,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: onTap == null ? p.recessed.withValues(alpha: 0.5) : p.recessed,
        shape: const CircleBorder(),
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: onTap == null ? Colors.transparent : p.border,
              ),
            ),
            child: Icon(
              icon,
              size: 24,
              color: onTap == null ? p.inkFaint : p.ink,
            ),
          ),
        ),
      ),
    );
  }
}
