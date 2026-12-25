import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/pill_segment.dart';
import '../../core/widgets/progress_ring.dart';
import '../memorize/memorize_screen.dart';
import 'timed_screen.dart';

class TimedResultScreen extends StatefulWidget {
  final AppController controller;
  final PassageGradeReport report;
  final List<VerseEntry>? overrideVerses;
  final String? titleOverride;

  const TimedResultScreen({
    super.key,
    required this.controller,
    required this.report,
    this.overrideVerses,
    this.titleOverride,
  });

  @override
  State<TimedResultScreen> createState() => _TimedResultScreenState();
}

class _TimedResultScreenState extends State<TimedResultScreen> {
  bool _wrongOnly = false;

  String _bookKeyFor(VerseEntry v) =>
      v.bookKey.isNotEmpty ? v.bookKey : widget.controller.currentBook.key;

  String _verdict(int pct, bool hasTranscript) {
    if (!hasTranscript) return '페이스 완주 완료';
    if (pct >= 95) return '완벽한 암송입니다';
    if (pct >= 80) return '훌륭하게 완주했습니다';
    if (pct >= 60) return '조금만 더 다듬어 보세요';
    return '차분히 다시 도전해 보세요';
  }

  Widget _buildHighlightedVerse(
    VerseGradeResult item,
    AppPalette p,
    bool hasTranscript,
  ) {
    if (!hasTranscript || item.wordTokens.isEmpty) {
      return Text(
        item.verse.text,
        style: TextStyle(fontSize: 15, height: 1.65, color: p.ink),
      );
    }
    return Text.rich(
      TextSpan(
        style: const TextStyle(fontSize: 15, height: 1.7),
        children: [
          for (int i = 0; i < item.wordTokens.length; i++)
            if (item.wordTokens[i] == '/')
              const TextSpan(text: '\n')
            else
              TextSpan(
                text: '${item.wordTokens[i]} ',
                style: TextStyle(
                  fontWeight:
                      item.isWordMatched(i) ? FontWeight.w600 : FontWeight.w700,
                  color: item.isWordMatched(i) ? p.success : p.danger,
                  decoration:
                      item.isWordMatched(i) ? null : TextDecoration.underline,
                  decorationColor: p.danger,
                  decorationThickness: 1.8,
                ),
              ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final r = widget.report;
    final pct = (r.overallAccuracy * 100).round();
    final hasTranscript = r.spokenTranscript.trim().isNotEmpty;
    final missedVerses =
        r.results.where((x) => !x.passed).map((x) => x.verse).toList();
    final items = _wrongOnly
        ? r.results.where((x) => !x.passed).toList()
        : r.results;
    final ringColor = !hasTranscript
        ? p.accent
        : (pct >= 72 ? p.success : (pct >= 45 ? p.gold : p.danger));

    return Scaffold(
      appBar: AppBar(title: const Text('완주 리포트')),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: Column(
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                    children: [
                      // Hero summary gauge card
                      Container(
                        padding: const EdgeInsets.all(22),
                        decoration: BoxDecoration(
                          color: p.surface,
                          borderRadius: BorderRadius.circular(26),
                          border: Border.all(color: p.border),
                          boxShadow: p.cardShadow,
                        ),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                ProgressRing(
                                  progress: hasTranscript
                                      ? r.overallAccuracy
                                      : 1.0,
                                  size: 92,
                                  strokeWidth: 8.5,
                                  color: ringColor,
                                  trackColor: p.recessed,
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        hasTranscript ? '$pct%' : '완주',
                                        style: TextStyle(
                                          fontSize: hasTranscript ? 20 : 16,
                                          fontWeight: FontWeight.w800,
                                          color: ringColor,
                                          fontFeatures: AppTheme.tabular,
                                        ),
                                      ),
                                      if (hasTranscript)
                                        Text(
                                          '정확도',
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w600,
                                            color: p.inkMuted,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 20),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _verdict(pct, hasTranscript),
                                        style: TextStyle(
                                          fontSize: 20,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: -0.35,
                                          color: p.ink,
                                          height: 1.25,
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      Wrap(
                                        spacing: 8,
                                        runSpacing: 6,
                                        children: [
                                          _statPill(
                                            p,
                                            '통과 ${r.passedCount}/${r.results.length}절',
                                          ),
                                          _statPill(
                                            p,
                                            '소요 ${r.elapsedSeconds}초',
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 18),
                            PillSegment<bool>(
                              value: _wrongOnly,
                              options: const [
                                PillSegmentOption(value: false, label: '전체 구절'),
                                PillSegmentOption(value: true, label: '보완 필요'),
                              ],
                              onChanged: (v) => setState(() => _wrongOnly = v),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),

                      // Transcript quote card
                      Material(
                        color: p.surface,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(20),
                          side: BorderSide(color: p.border),
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Theme(
                          data: Theme.of(context).copyWith(
                            dividerColor: Colors.transparent,
                          ),
                          child: ExpansionTile(
                            tilePadding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 2),
                            childrenPadding:
                                const EdgeInsets.fromLTRB(16, 0, 16, 16),
                            leading: Icon(
                              Icons.record_voice_over_rounded,
                              size: 19,
                              color: p.accent,
                            ),
                            title: Text(
                              hasTranscript
                                  ? '인식된 전체 음성 보기'
                                  : '인식된 음성이 없습니다',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: p.ink,
                              ),
                            ),
                            children: [
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(14),
                                decoration: BoxDecoration(
                                  color: p.recessed,
                                  borderRadius: BorderRadius.circular(14),
                                  border: Border(
                                    left: BorderSide(
                                      color: p.gold,
                                      width: 3,
                                    ),
                                  ),
                                ),
                                child: SelectableText(
                                  hasTranscript
                                      ? r.spokenTranscript
                                      : '마이크 권한이 없거나 무음으로 기록되어 페이스 연습 모드로 완료되었습니다.',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    color: p.inkMuted,
                                    height: 1.6,
                                  ),
                                ),
                              ),
                              if (hasTranscript) ...[
                                const SizedBox(height: 8),
                                Align(
                                  alignment: Alignment.centerRight,
                                  child: TextButton.icon(
                                    onPressed: () async {
                                      await Clipboard.setData(
                                        ClipboardData(text: r.spokenTranscript),
                                      );
                                      if (!context.mounted) return;
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        const SnackBar(
                                          content: Text('인식된 전체 음성을 복사했습니다.'),
                                          duration: Duration(seconds: 2),
                                        ),
                                      );
                                    },
                                    icon: const Icon(Icons.copy_rounded,
                                        size: 16),
                                    label: const Text('인식 내용 복사'),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),

                      // Verse breakdown cards
                      if (items.isEmpty)
                        Container(
                          padding: const EdgeInsets.all(32),
                          decoration: BoxDecoration(
                            color: p.surface,
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: p.border),
                          ),
                          child: Center(
                            child: Text(
                              '보완이 필요한 구절이 없습니다!',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: p.success,
                              ),
                            ),
                          ),
                        )
                      else
                        for (final item in items)
                          _buildVerseResultCard(item, p, hasTranscript),
                    ],
                  ),
                ),

                // Sticky bottom action dock
                Container(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                  decoration: BoxDecoration(
                    color: p.surface,
                    border: Border(top: BorderSide(color: p.border)),
                    boxShadow: p.dockShadow,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (missedVerses.isNotEmpty) ...[
                        SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: p.gold,
                              foregroundColor: Colors.white,
                            ),
                            icon: const Icon(Icons.auto_fix_high_rounded,
                                size: 19),
                            label: Text('보완 필요 ${missedVerses.length}구절만 집중 암송'),
                            onPressed: () {
                              Navigator.of(context).push(
                                MaterialPageRoute(
                                  builder: (_) => MemorizeScreen(
                                    controller: widget.controller,
                                    overrideVerses: missedVerses,
                                    titleOverride: '보완 구절 집중 암송',
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: () => Navigator.of(context).pop(),
                              child: const Text('홈으로'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.icon(
                              icon: const Icon(Icons.replay_rounded, size: 19),
                              label: const Text('다시 완주 도전'),
                              onPressed: () {
                                Navigator.of(context).pushReplacement(
                                  MaterialPageRoute(
                                    builder: (_) => TimedScreen(
                                      controller: widget.controller,
                                      overrideVerses: widget.overrideVerses,
                                      titleOverride: widget.titleOverride,
                                    ),
                                  ),
                                );
                              },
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
    );
  }

  Widget _statPill(AppPalette p, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: p.recessed,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: p.inkMuted,
          fontFeatures: AppTheme.tabular,
        ),
      ),
    );
  }

  Widget _buildVerseResultCard(
    VerseGradeResult item,
    AppPalette p,
    bool hasTranscript,
  ) {
    final vPct = (item.accuracy * 100).round();
    final bk = _bookKeyFor(item.verse);
    final starred = widget.controller.isBookmarked(bk, item.verse.verseNum);
    final statusColor = !hasTranscript
        ? p.accent
        : (item.passed ? p.success : p.danger);

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: p.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 4, color: statusColor),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.verse.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: p.ink,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: starred ? '북마크 해제' : '북마크 저장',
                          visualDensity: VisualDensity.compact,
                          onPressed: () async {
                            await widget.controller.toggleBookmark(
                              bk,
                              item.verse.verseNum,
                            );
                            if (mounted) setState(() {});
                          },
                          icon: Icon(
                            starred
                                ? Icons.star_rounded
                                : Icons.star_outline_rounded,
                            color: starred ? p.gold : p.inkFaint,
                            size: 20,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 3.5),
                          decoration: BoxDecoration(
                            color: item.passed ? p.successSoft : p.dangerSoft,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            item.passed ? '통과 $vPct%' : '보완 $vPct%',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: item.passed ? p.success : p.danger,
                              fontFeatures: AppTheme.tabular,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    _buildHighlightedVerse(item, p, hasTranscript),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
