import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/blank_engine.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/services/speech_service.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';
import 'timed_result_screen.dart';

class TimedScreen extends StatefulWidget {
  final AppController controller;
  final List<VerseEntry>? overrideVerses;
  final String? titleOverride;

  const TimedScreen({
    super.key,
    required this.controller,
    this.overrideVerses,
    this.titleOverride,
  });

  @override
  State<TimedScreen> createState() => _TimedScreenState();
}

class _TimedScreenState extends State<TimedScreen>
    with SingleTickerProviderStateMixin {
  final SpeechService _speech = SpeechService();
  final ScrollController _scrollController = ScrollController();
  final TextEditingController _typingCtrl = TextEditingController();
  final FocusNode _typingFocus = FocusNode();
  late final Ticker _ticker;
  late final List<VerseEntry> _verses;
  late final TimedKaraokeSchedule _schedule;
  late final List<Set<int>> _blankSets;
  late final List<GlobalKey> _rowKeys;

  late PracticeInputMode _inputMode;
  double _accumulatedMs = 0;
  double _elapsedMs = 0;
  int _activeVi = 0;
  int _lastRenderKey = -1;
  bool _paused = false;
  bool _finished = false;
  bool _transcribing = false;
  String _spokenTranscript = '';
  String _micStatus = '';
  double? _downloadProgress;
  bool _micActive = false;

  bool get _isKeyboard => _inputMode == PracticeInputMode.keyboard;

  @override
  void initState() {
    super.initState();
    final s = widget.controller.settings;
    _inputMode = s.practiceInputMode;
    _verses = widget.overrideVerses ?? widget.controller.selectedVerses;
    _schedule = KaraokeEngine.buildSchedule(
      _verses,
      s.timedTotalSeconds * 1000.0,
    );
    _blankSets = _verses.map((v) {
      if (s.timedDisplayMode != TimedDisplayMode.blanks) return <int>{};
      return BlankEngine.pickBlankIndices(
        BlankEngine.splitWords(v.text),
        s.blankLevel,
        seedOffset: v.verseNum,
      );
    }).toList();
    _rowKeys = List.generate(_verses.length, (_) => GlobalKey());

    _ticker = createTicker(_onTick);
    if (_verses.isNotEmpty) {
      if (_isKeyboard) {
        _ticker.start();
      } else {
        _startMicAndTicker();
      }
    }
  }

  Future<void> _toggleInputMode() async {
    if (_finished || _transcribing || _verses.isEmpty) return;
    final next = _isKeyboard
        ? PracticeInputMode.voice
        : PracticeInputMode.keyboard;
    widget.controller.updateSettings(
      widget.controller.settings.copyWith(practiceInputMode: next),
    );
    if (next == PracticeInputMode.keyboard) {
      await _speech.cancel();
      if (!mounted || _finished) return;
      setState(() {
        _inputMode = next;
        _micActive = false;
        _micStatus = '';
        _downloadProgress = null;
      });
      _typingFocus.requestFocus();
    } else {
      _typingFocus.unfocus();
      setState(() {
        _inputMode = next;
        _micStatus = '';
      });
      if (!_paused) {
        try {
          final ok = await _speech.startListening(
            continuous: true,
            windowsSttEngine: widget.controller.settings.windowsSttEngine,
            whisperModelTier: WhisperModelTier.accurate,
            onStatus: (p, msg) {
              if (!mounted || _finished) return;
              setState(() {
                _downloadProgress = p;
                _micStatus = msg;
              });
            },
            onResult: (text, _) {
              if (!mounted || _finished) return;
              setState(() => _spokenTranscript = text);
            },
          );
          if (!mounted || _finished) return;
          setState(() {
            _micActive = ok;
            _downloadProgress = null;
          });
        } catch (e) {
          if (!mounted || _finished) return;
          setState(() {
            _micActive = false;
            _downloadProgress = null;
            _micStatus = '마이크 준비 오류: $e';
          });
        }
      }
    }
  }

  Future<void> _startMicAndTicker() async {
    try {
      final ok = await _speech.startListening(
        continuous: true,
        windowsSttEngine: widget.controller.settings.windowsSttEngine,
        whisperModelTier: WhisperModelTier.accurate,
        onStatus: (p, msg) {
          if (!mounted || _finished) return;
          setState(() {
            _downloadProgress = p;
            _micStatus = msg;
          });
        },
        onResult: (text, _) {
          if (!mounted || _finished) return;
          setState(() => _spokenTranscript = text);
        },
      );
      if (!mounted || _finished) return;
      setState(() {
        _micActive = ok;
        _downloadProgress = null;
      });
    } catch (e) {
      if (!mounted || _finished) return;
      setState(() {
        _micActive = false;
        _downloadProgress = null;
        _micStatus = '마이크 준비 오류: $e';
      });
    }
    if (mounted && !_finished && !_paused) {
      _ticker.start();
    }
  }

  int _computeRenderKey(double ms, int vi, int remainSec) {
    if (vi >= _schedule.verses.length) return -1;
    final vs = _schedule.verses[vi];
    int sylCursor = 0;
    for (final wt in vs.words) {
      if (wt.isSep) continue;
      if (ms < wt.startMs) break;
      for (final syl in wt.syllables) {
        if (ms >= syl.startMs) {
          sylCursor++;
        } else {
          break;
        }
      }
      if (ms < wt.endMs) break;
    }
    return (vi * 1000000) + (sylCursor * 1000) + (remainSec % 1000);
  }

  void _onTick(Duration elapsed) {
    if (_finished || _paused || _verses.isEmpty) return;
    final ms = _accumulatedMs + elapsed.inMilliseconds.toDouble();
    if (ms >= _schedule.totalDurationMs) {
      _elapsedMs = _schedule.totalDurationMs;
      _finishNow();
      return;
    }

    int nextVi = _activeVi;
    while (nextVi < _schedule.verses.length - 1 &&
        ms >= _schedule.verses[nextVi].endMs) {
      nextVi++;
    }
    final changedVerse = nextVi != _activeVi;
    final remainSec = ((_schedule.totalDurationMs - ms) / 1000)
        .ceil()
        .clamp(0, widget.controller.settings.timedTotalSeconds);
    final renderKey = _computeRenderKey(ms, nextVi, remainSec);

    _elapsedMs = ms;
    _activeVi = nextVi;

    if (changedVerse || renderKey != _lastRenderKey) {
      _lastRenderKey = renderKey;
      setState(() {});
    }

    if (changedVerse &&
        widget.controller.settings.timedViewMode == TimedViewMode.cumulative) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _finished) return;
        _scrollToVerse(nextVi);
      });
    }
  }

  void _scrollToVerse(int index) {
    if (index < 0 || index >= _rowKeys.length) return;
    final ctx = _rowKeys[index].currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(
        ctx,
        alignment: 0.38,
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutCubic,
      );
      return;
    }
    if (_scrollController.hasClients && _schedule.verses.length > 1) {
      final maxExtent = _scrollController.position.maxScrollExtent;
      final ratio = index / (_schedule.verses.length - 1);
      _scrollController.animateTo(
        (maxExtent * ratio).clamp(0.0, maxExtent),
        duration: const Duration(milliseconds: 380),
        curve: Curves.easeOutCubic,
      );
    }
  }

  Future<void> _togglePause() async {
    if (_finished || _transcribing || _verses.isEmpty) return;
    if (_paused) {
      setState(() {
        _paused = false;
        _lastRenderKey = -1;
      });
      if (!_isKeyboard) {
        await _speech.resume();
      }
      if (mounted && !_finished && !_paused) {
        _ticker.start();
      }
    } else {
      _accumulatedMs = _elapsedMs;
      _ticker.stop();
      setState(() => _paused = true);
      if (!_isKeyboard) {
        await _speech.pause();
      }
    }
  }

  Future<void> _finishNow() async {
    if (_finished) return;
    _finished = true;
    _paused = false;
    _ticker.stop();

    final typedText = _typingCtrl.text.trim();
    String finalTranscript;
    bool strictMode;
    if (_isKeyboard) {
      finalTranscript = typedText;
      strictMode = true;
    } else {
      if (mounted && _speech.isBatchWhisper && _micActive) {
        setState(() {
          _transcribing = true;
          _micStatus = '로컬 Whisper(오프라인)로 전체 암송을 채점하는 중…';
        });
      }
      final batchText = await _speech.stopAndTranscribe(
        onStatus: (p, msg) {
          if (!mounted) return;
          setState(() {
            _downloadProgress = p;
            _micStatus = msg;
          });
        },
      );
      finalTranscript = batchText.isNotEmpty
          ? batchText
          : (_spokenTranscript.isNotEmpty ? _spokenTranscript : typedText);
      strictMode = false;
    }

    if (!mounted) return;
    final report = KaraokeEngine.gradePassage(
      _verses,
      finalTranscript,
      elapsedSeconds: (_elapsedMs / 1000).round(),
      strict: strictMode,
    );
    await widget.controller.recordPassageResults(report.results);
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => TimedResultScreen(
          controller: widget.controller,
          report: report,
          overrideVerses: widget.overrideVerses,
          titleOverride: widget.titleOverride,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _ticker.dispose();
    _scrollController.dispose();
    _typingCtrl.dispose();
    _typingFocus.dispose();
    _speech.cancel();
    _speech.dispose();
    super.dispose();
  }

  String _fmt(int sec) {
    final mm = (sec ~/ 60).toString().padLeft(2, '0');
    final ss = (sec % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  String _plainBlankText(VerseSchedule vs, Set<int> blankSet) {
    final buf = StringBuffer();
    for (final wt in vs.words) {
      if (wt.isSep) {
        buf.write('\n');
      } else if (blankSet.contains(wt.wordIdx)) {
        buf.write('${'·' * wt.text.length.clamp(2, 5)} ');
      } else {
        buf.write('${wt.text} ');
      }
    }
    return buf.toString().trimRight();
  }

  InlineSpan _buildActiveWordSpan(
    WordTiming wt,
    bool isBlank,
    AppPalette p,
  ) {
    if (wt.isSep) {
      return const TextSpan(text: '\n');
    }
    if (isBlank) {
      final sung = _elapsedMs >= wt.endMs;
      final current = !sung && _elapsedMs >= wt.startMs;
      return TextSpan(
        text: '${'·' * wt.text.length.clamp(2, 5)} ',
        style: TextStyle(
          fontWeight: FontWeight.w800,
          letterSpacing: 1.2,
          color: current ? p.gold : (sung ? p.accent : p.inkFaint),
          backgroundColor: current ? p.goldSoft : null,
        ),
      );
    }

    return TextSpan(
      children: [
        for (final syl in wt.syllables)
          TextSpan(
            text: syl.char,
            style: TextStyle(
              fontWeight:
                  _elapsedMs >= syl.startMs ? FontWeight.w800 : FontWeight.w500,
              color: (_elapsedMs >= syl.startMs &&
                      _elapsedMs < syl.endMs &&
                      syl.endMs > syl.startMs)
                  ? p.gold
                  : (_elapsedMs >= syl.startMs ? p.accent : p.inkFaint),
              backgroundColor: (_elapsedMs >= syl.startMs &&
                      _elapsedMs < syl.endMs &&
                      syl.endMs > syl.startMs)
                  ? p.goldSoft
                  : null,
            ),
          ),
        const TextSpan(text: ' '),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final s = widget.controller.settings;
    final book = widget.controller.currentBook;

    if (_verses.isEmpty) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.titleOverride ?? book.name)),
        body: const Center(child: Text('선택한 범위에 구절이 없습니다.')),
      );
    }

    final totalMs = _schedule.totalDurationMs;
    final remainSec =
        ((totalMs - _elapsedMs) / 1000).ceil().clamp(0, s.timedTotalSeconds);
    final pct = totalMs > 0 ? (_elapsedMs / totalMs).clamp(0.0, 1.0) : 0.0;
    final isCum = s.timedViewMode == TimedViewMode.cumulative;
    final isWarn = remainSec <= 30 && remainSec > 10;
    final isCrit = remainSec <= 10;
    final headerName = widget.titleOverride ?? book.name;

    final timerBg = isCrit
        ? p.dangerSoft
        : (isWarn ? p.warningSoft : p.surface);
    final timerFg = isCrit ? p.danger : (isWarn ? p.warning : p.ink);
    final timerBorder = isCrit
        ? p.danger.withValues(alpha: 0.4)
        : (isWarn ? p.warning.withValues(alpha: 0.4) : p.border);

    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !_finished) {
          _finished = true;
          _ticker.stop();
          _speech.cancel();
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                headerName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w800,
                  color: p.ink,
                ),
              ),
              Text(
                widget.overrideVerses != null
                    ? '${_verses[_activeVi].label} (${_activeVi + 1}/${_verses.length}) · ${isCum ? "누적" : "한 절"}'
                    : '${_verses[_activeVi].verseNum}${book.itemUnit} (${_activeVi + 1}/${_verses.length}) · ${isCum ? "누적" : "한 절"}',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: p.inkMuted,
                  fontFeatures: AppTheme.tabular,
                ),
              ),
            ],
          ),
          actions: [
            Container(
              margin: const EdgeInsets.only(right: 16),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
              decoration: BoxDecoration(
                color: timerBg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: timerBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: _paused
                          ? p.inkFaint
                          : (_micActive ? p.danger : p.gold),
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _fmt(remainSec),
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: timerFg,
                      letterSpacing: 0.4,
                      fontFeatures: AppTheme.tabular,
                    ),
                  ),
                ],
              ),
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(3),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: pct,
                  minHeight: 3,
                  backgroundColor: p.recessed,
                  valueColor: AlwaysStoppedAnimation<Color>(
                    isCrit ? p.danger : p.gold,
                  ),
                ),
              ),
            ),
          ),
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 860),
              child: Column(
                children: [
                  Expanded(
                    child: isCum
                        ? ListView.builder(
                            controller: _scrollController,
                            padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
                            itemCount: _schedule.verses.length,
                            itemBuilder: (context, vi) {
                              final vs = _schedule.verses[vi];
                              final isActive = vi == _activeVi;
                              final isDone = vi < _activeVi;
                              final blankSet = _blankSets[vi];
                              return AnimatedContainer(
                                key: _rowKeys[vi],
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOutCubic,
                                margin: const EdgeInsets.only(bottom: 8),
                                padding: EdgeInsets.symmetric(
                                  horizontal: isActive ? 18 : 14,
                                  vertical: isActive ? 18 : 11,
                                ),
                                decoration: BoxDecoration(
                                  color: isActive
                                      ? p.surface
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: isActive
                                        ? p.gold.withValues(alpha: 0.45)
                                        : Colors.transparent,
                                    width: isActive ? 1.4 : 1,
                                  ),
                                  boxShadow: isActive ? p.cardShadow : null,
                                ),
                                child: Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.baseline,
                                  textBaseline: TextBaseline.alphabetic,
                                  children: [
                                    SizedBox(
                                      width: widget.overrideVerses != null
                                          ? 110
                                          : 54,
                                      child: isActive
                                          ? Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 8,
                                                vertical: 3,
                                              ),
                                              decoration: BoxDecoration(
                                                color: p.goldSoft,
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                border: Border.all(
                                                  color: p.gold
                                                      .withValues(alpha: 0.45),
                                                ),
                                              ),
                                              child: Text(
                                                widget.overrideVerses != null
                                                    ? vs.label
                                                    : '${vs.verseNum}${book.itemUnit}',
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  fontSize: 13.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: p.gold,
                                                  fontFeatures:
                                                      AppTheme.tabular,
                                                ),
                                              ),
                                            )
                                          : Text(
                                              widget.overrideVerses != null
                                                  ? vs.label
                                                  : '${vs.verseNum}${book.itemUnit}',
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w700,
                                                color: isDone
                                                    ? p.accent
                                                        .withValues(alpha: 0.65)
                                                    : p.inkFaint,
                                                fontFeatures: AppTheme.tabular,
                                              ),
                                            ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: isActive
                                          ? Text.rich(
                                              TextSpan(
                                                style: const TextStyle(
                                                  fontSize: 21,
                                                  height: 1.8,
                                                ),
                                                children: [
                                                  for (final wt in vs.words)
                                                    _buildActiveWordSpan(
                                                      wt,
                                                      blankSet
                                                          .contains(wt.wordIdx),
                                                      p,
                                                    ),
                                                ],
                                              ),
                                            )
                                          : Text(
                                              _plainBlankText(vs, blankSet),
                                              style: TextStyle(
                                                fontSize: isDone ? 18 : 17.5,
                                                height: 1.65,
                                                fontWeight: isDone
                                                    ? FontWeight.w600
                                                    : FontWeight.w500,
                                                color: isDone
                                                    ? p.accent
                                                        .withValues(alpha: 0.72)
                                                    : p.inkFaint
                                                        .withValues(alpha: 0.7),
                                              ),
                                            ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          )
                        : Padding(
                            padding: const EdgeInsets.all(20),
                            child: Center(
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 28, vertical: 40),
                                decoration: BoxDecoration(
                                  color: p.surface,
                                  borderRadius: BorderRadius.circular(28),
                                  border: Border.all(color: p.border),
                                  boxShadow: p.cardShadow,
                                ),
                                child: SingleChildScrollView(
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 14, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: p.goldSoft,
                                          borderRadius:
                                              BorderRadius.circular(999),
                                          border: Border.all(
                                            color:
                                                p.gold.withValues(alpha: 0.45),
                                          ),
                                        ),
                                        child: Text(
                                          _schedule.verses[_activeVi].label,
                                          style: TextStyle(
                                            fontSize: 14.5,
                                            fontWeight: FontWeight.w800,
                                            color: p.gold,
                                            fontFeatures: AppTheme.tabular,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 26),
                                      Text.rich(
                                        TextSpan(
                                          style: const TextStyle(
                                            fontSize: 25,
                                            height: 1.9,
                                          ),
                                          children: [
                                            for (final wt in _schedule
                                                .verses[_activeVi].words)
                                              _buildActiveWordSpan(
                                                wt,
                                                _blankSets[_activeVi]
                                                    .contains(wt.wordIdx),
                                                p,
                                              ),
                                          ],
                                        ),
                                        textAlign: TextAlign.center,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                  ),

                  // Floating Bottom Focus Dock
                  Container(
                    margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    padding: EdgeInsets.fromLTRB(
                      14,
                      _isKeyboard ? 18 : 14,
                      14,
                      14,
                    ),
                    decoration: BoxDecoration(
                      color: p.surface,
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(color: p.border),
                      boxShadow: p.dockShadow,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_isKeyboard) ...[
                          TextField(
                            controller: _typingCtrl,
                            focusNode: _typingFocus,
                            minLines: 1,
                            maxLines: 3,
                            enabled: !_paused && !_transcribing,
                            autocorrect: false,
                            enableSuggestions: false,
                            keyboardType: TextInputType.multiline,
                            style: TextStyle(
                              fontSize: 14.5,
                              height: 1.4,
                              fontWeight: FontWeight.w600,
                              color: p.ink,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              labelText:
                                  '${_verses[_activeVi].label} (${_activeVi + 1}/${_verses.length})',
                              floatingLabelBehavior:
                                  FloatingLabelBehavior.always,
                              labelStyle: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                color: _paused ? p.inkFaint : p.gold,
                                fontFeatures: AppTheme.tabular,
                              ),
                              hintText: _paused
                                  ? '일시정지됨 · 계속을 눌러 입력을 이어갑니다.'
                                  : '흐름에 맞춰 말씀을 키보드로 입력해 보세요…',
                              hintStyle: TextStyle(
                                fontSize: 13,
                                color: p.inkFaint,
                              ),
                              prefixIcon: Icon(
                                Icons.keyboard_rounded,
                                size: 18,
                                color: _paused ? p.inkFaint : p.accent,
                              ),
                              filled: true,
                              fillColor: p.recessed,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 12,
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                                borderSide: BorderSide(color: p.border),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                                borderSide: BorderSide(
                                  color: p.accent,
                                  width: 1.6,
                                ),
                              ),
                              disabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                                borderSide: BorderSide(
                                  color: p.border.withValues(alpha: 0.6),
                                ),
                              ),
                            ),
                          ),
                        ] else ...[
                          Row(
                            children: [
                              if (_transcribing)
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
                                  _paused
                                      ? Icons.pause_circle_outline_rounded
                                      : (_micActive
                                          ? Icons.graphic_eq_rounded
                                          : Icons.mic_off_outlined),
                                  size: 17,
                                  color: _paused
                                      ? p.inkMuted
                                      : (_micActive ? p.danger : p.inkFaint),
                                ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _paused
                                      ? '일시정지됨 · 계속을 눌러 이어갑니다.'
                                      : (_spokenTranscript.isNotEmpty
                                          ? _spokenTranscript
                                          : (_micStatus.isNotEmpty
                                              ? _micStatus
                                              : (_micActive
                                                  ? '흐름에 맞춰 차분히 암송해 주세요…'
                                                  : '마이크 없이 페이스 연습 중'))),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: p.inkMuted,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          if (_downloadProgress != null) ...[
                            const SizedBox(height: 8),
                            ClipRRect(
                              borderRadius: BorderRadius.circular(999),
                              child: LinearProgressIndicator(
                                value: _downloadProgress!.clamp(0.0, 1.0),
                                minHeight: 5,
                                backgroundColor: p.recessed,
                                valueColor:
                                    AlwaysStoppedAnimation<Color>(p.accent),
                              ),
                            ),
                          ],
                        ],
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Tooltip(
                              message: _isKeyboard
                                  ? '음성 인식으로 전환'
                                  : '키보드 입력으로 전환',
                              child: Material(
                                color: _isKeyboard ? p.accentSoft : p.recessed,
                                borderRadius: BorderRadius.circular(14),
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(14),
                                  onTap: _transcribing
                                      ? null
                                      : _toggleInputMode,
                                  child: Container(
                                    width: 46,
                                    height: 46,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: _isKeyboard
                                            ? p.accent.withValues(alpha: 0.45)
                                            : p.border,
                                      ),
                                    ),
                                    child: Icon(
                                      _isKeyboard
                                          ? Icons.mic_rounded
                                          : Icons.keyboard_rounded,
                                      size: 20,
                                      color:
                                          _isKeyboard ? p.accent : p.inkMuted,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 46),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                              ),
                              onPressed: _transcribing
                                  ? null
                                  : () => Navigator.of(context).pop(),
                              child: const Text(
                                '중단',
                                maxLines: 1,
                                softWrap: false,
                              ),
                            ),
                            const SizedBox(width: 6),
                            OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                minimumSize: const Size(0, 46),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                              ),
                              onPressed: _transcribing ? null : _togglePause,
                              icon: Icon(
                                _paused
                                    ? Icons.play_arrow_rounded
                                    : Icons.pause_rounded,
                                size: 18,
                              ),
                              label: Text(
                                _paused ? '계속' : '정지',
                                maxLines: 1,
                                softWrap: false,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(0, 46),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 10),
                                ),
                                onPressed: _transcribing ? null : _finishNow,
                                icon: const Icon(
                                  Icons.check_rounded,
                                  size: 18,
                                ),
                                label: Text(
                                  _transcribing ? '채점 중…' : '끝내고 채점',
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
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
    );
  }
}
