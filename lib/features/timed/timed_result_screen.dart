import 'package:material_ui/material_ui.dart';
import '../../core/models/bible_book.dart';
import '../../core/services/karaoke_engine.dart';
import '../../core/state/app_controller.dart';
import '../../core/theme/app_theme.dart';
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

  Widget _buildHighlightedVerse(
    VerseGradeResult item,
    ColorScheme cs,
    Color success,
    bool hasTranscript,
  ) {
    if (!hasTranscript || item.wordTokens.isEmpty) {
      return Text(item.verse.text);
    }
    return Text.rich(
      TextSpan(
        style: const TextStyle(height: 1.55),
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
                  color: item.isWordMatched(i) ? success : cs.error,
                  decoration:
                      item.isWordMatched(i) ? null : TextDecoration.underline,
                  decorationColor: cs.error,
                ),
              ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final success = AppTheme.successColor(theme.brightness);
    final r = widget.report;
    final pct = (r.overallAccuracy * 100).round();
    final hasTranscript = r.spokenTranscript.trim().isNotEmpty;
    final missedVerses =
        r.results.where((x) => !x.passed).map((x) => x.verse).toList();
    final items = _wrongOnly
        ? r.results.where((x) => !x.passed).toList()
        : r.results;

    return Scaffold(
      appBar: AppBar(title: const Text('완주 일괄 채점 결과')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 12,
                          runSpacing: 12,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '전체 정확도 $pct%',
                                  style: theme.textTheme.headlineSmall
                                      ?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    color: pct >= 72 ? success : cs.primary,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '통과 ${r.passedCount} / ${r.results.length}구절 · 소요 ${r.elapsedSeconds}초',
                                ),
                              ],
                            ),
                            SegmentedButton<bool>(
                              segments: const [
                                ButtonSegment(value: false, label: Text('전체')),
                                ButtonSegment(
                                    value: true, label: Text('보완 필요')),
                              ],
                              selected: {_wrongOnly},
                              onSelectionChanged: (set) =>
                                  setState(() => _wrongOnly = set.first),
                            ),
                          ],
                        ),
                        if (hasTranscript) ...[
                          const SizedBox(height: 10),
                          Text(
                            '녹색: 일치 단어 · 빨간 밑줄: 보완 필요 단어',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Card(
                  child: ExpansionTile(
                    tilePadding:
                        const EdgeInsets.symmetric(horizontal: 16, vertical: 0),
                    childrenPadding:
                        const EdgeInsets.fromLTRB(16, 0, 16, 14),
                    leading: const Icon(Icons.record_voice_over_rounded,
                        size: 20),
                    title: Text(
                      hasTranscript ? '인식된 전체 음성 보기' : '인식된 음성이 없습니다',
                      style: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          hasTranscript
                              ? r.spokenTranscript
                              : '마이크 권한이 없거나 무음으로 기록되어 페이스 연습 모드로 완료되었습니다.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: cs.onSurfaceVariant,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: items.isEmpty
                      ? const Center(child: Text('보완이 필요한 구절이 없습니다!'))
                      : ListView.separated(
                          itemCount: items.length,
                          separatorBuilder: (_, _) => const SizedBox(height: 8),
                          itemBuilder: (context, i) {
                            final item = items[i];
                            final vPct = (item.accuracy * 100).round();
                            final bk = _bookKeyFor(item.verse);
                            final starred = widget.controller
                                .isBookmarked(bk, item.verse.verseNum);
                            return Card(
                              child: ListTile(
                                title: Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        item.verse.label,
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w800),
                                        overflow: TextOverflow.ellipsis,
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
                                            : Icons.star_border_rounded,
                                        color: starred ? Colors.amber : null,
                                        size: 20,
                                      ),
                                    ),
                                    Chip(
                                      label: Text(
                                        item.passed ? '통과 $vPct%' : '보완 $vPct%',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          color:
                                              item.passed ? success : cs.error,
                                        ),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                    ),
                                  ],
                                ),
                                subtitle: Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: _buildHighlightedVerse(
                                    item,
                                    cs,
                                    success,
                                    hasTranscript,
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                ),
                const SizedBox(height: 12),
                if (missedVerses.isNotEmpty) ...[
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      icon: const Icon(Icons.auto_fix_high_rounded),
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
                        icon: const Icon(Icons.replay_rounded),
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
        ),
      ),
    );
  }
}
