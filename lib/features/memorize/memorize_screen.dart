import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/blank_engine.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/services/speech_service.dart';
import '../../core/services/tts_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/level_track.dart';
import '../../core/widgets/mic_pulse_button.dart';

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

  List<VerseEntry> get _verses =>
      widget.overrideVerses ?? widget.controller.selectedVerses;

  String _bookKeyFor(VerseEntry v) =>
      v.bookKey.isNotEmpty ? v.bookKey : widget.controller.currentBook.key;

  @override
  void initState() {
    super.initState();
    _blankLevel = widget.controller.settings.blankLevel;
  }

  @override
  void dispose() {
    _speakToken++;
    _tts.dispose();
    _speech.cancel();
    _speech.dispose();
    super.dispose();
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
    });
  }

  void _setBlankLevel(int lv) {
    setState(() {
      _blankLevel = lv;
      _revealedWords.clear();
      _revealAll = false;
    });
    final s = widget.controller.settings;
    widget.controller.updateSettings(s.copyWith(blankLevel: lv));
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

    _stopSpeaking();
    setState(() {
      _spoken = '';
      _lastResult = null;
      _statusMsg = _speech.isBatchWhisper ? '로컬 Whisper 준비 중…' : '';
      _downloadProgress = null;
    });
    try {
      final ok = await _speech.startListening(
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
    final lastAcc = _lastResult?.accuracy;
    final showGradeOverlay = _lastResult != null && !_listening && !_processing;
    final progress = (_idx + 1) / _verses.length;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
          if (_idx > 0 && !_processing) _goTo(_idx - 1);
        },
        const SingleActivator(LogicalKeyboardKey.arrowRight): () {
          if (_idx < _verses.length - 1 && !_processing) _goTo(_idx + 1);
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
                        widget.titleOverride ?? cur.label,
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
                      '${_idx + 1}/${_verses.length}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: p.inkMuted,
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
              const SizedBox(width: 6),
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
                    // Sanctuary Scripture Stage
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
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
                              padding: const EdgeInsets.fromLTRB(26, 22, 26, 30),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Eyebrow row
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        cur.label,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w800,
                                          color: p.accent,
                                          letterSpacing: -0.1,
                                        ),
                                      ),
                                      if (bestPct != null)
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 9, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: bestPct >=
                                                    AppController
                                                        .masteryThresholdPct
                                                ? p.successSoft
                                                : p.recessed,
                                            borderRadius:
                                                BorderRadius.circular(999),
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
                                              fontFeatures: AppTheme.tabular,
                                            ),
                                          ),
                                        ),
                                      const SizedBox(width: 4),
                                      InkWell(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        onTap: () => setState(
                                            () => _revealAll = !_revealAll),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 4.5),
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
                                                    : Icons.visibility_rounded,
                                                size: 14,
                                                color: _revealAll
                                                    ? p.accent
                                                    : p.inkMuted,
                                              ),
                                              const SizedBox(width: 5),
                                              Text(
                                                _revealAll ? '빈칸 가리기' : '정답 보기',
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
                                      InkWell(
                                        borderRadius:
                                            BorderRadius.circular(999),
                                        onTap: _processing
                                            ? null
                                            : () => _toggleSpeak(cur),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 10, vertical: 4.5),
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
                                              const SizedBox(width: 5),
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
                                            else if (blanks.contains(i) &&
                                                !_revealAll &&
                                                !_revealedWords.contains(i) &&
                                                !showGradeOverlay)
                                              _buildBlankPill(
                                                p,
                                                words[i],
                                                () => setState(() =>
                                                    _revealedWords.add(i)),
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

                                  if (!showGradeOverlay &&
                                      !_revealAll &&
                                      blanks.isNotEmpty) ...[
                                    const SizedBox(height: 28),
                                    Text(
                                      '빈칸을 눌러 확인하고, 다시 눌러 가릴 수 있습니다.',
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

                    // Live speech status strip
                    AnimatedSize(
                      duration: const Duration(milliseconds: 220),
                      curve: Curves.easeOutCubic,
                      child: (_spoken.isNotEmpty ||
                              _listening ||
                              _processing ||
                              _statusMsg.isNotEmpty)
                          ? Container(
                              margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 11),
                              decoration: BoxDecoration(
                                color: p.surface,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: _listening
                                      ? p.danger.withValues(alpha: 0.4)
                                      : p.border,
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
                                              : Icons.record_voice_over_rounded,
                                          size: 17,
                                          color: _listening
                                              ? p.danger
                                              : p.accent,
                                        ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          _statusMsg.isNotEmpty
                                              ? _statusMsg
                                              : (_spoken.isEmpty
                                                  ? '말씀을 천천히 암송해 주세요…'
                                                  : _spoken),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            color: p.ink,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      if (lastAcc != null) ...[
                                        const SizedBox(width: 8),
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

                    // Floating Bottom Study Dock
                    Container(
                      margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: p.surface,
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(color: p.border),
                        boxShadow: p.dockShadow,
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: LevelTrack(
                                  level: _blankLevel,
                                  compact: true,
                                  onChanged: _setBlankLevel,
                                ),
                              ),
                              const SizedBox(width: 10),
                              GestureDetector(
                                onTap: () => setState(
                                    () => _showChoseong = !_showChoseong),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 13, vertical: 10),
                                  decoration: BoxDecoration(
                                    color: _showChoseong
                                        ? p.goldSoft
                                        : p.recessed,
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: _showChoseong
                                          ? p.gold.withValues(alpha: 0.55)
                                          : p.border,
                                    ),
                                  ),
                                  child: Text(
                                    '초성 힌트',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w800,
                                      color: _showChoseong ? p.gold : p.inkMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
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
                                onTap: _idx < _verses.length - 1 && !_processing
                                    ? () => _goTo(_idx + 1)
                                    : null,
                              ),
                            ],
                          ),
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

  Widget _buildBlankPill(AppPalette p, String word, VoidCallback onTap) {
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
          child: Text(
            hintText,
            style: TextStyle(
              fontSize: _showChoseong ? 17 : 19,
              fontWeight: FontWeight.w800,
              letterSpacing: _showChoseong ? 0.5 : 1.5,
              color: _showChoseong ? p.gold : p.accent.withValues(alpha: 0.75),
            ),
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
