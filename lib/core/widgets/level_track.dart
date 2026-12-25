import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Tactile 6-step connected difficulty track for Lv.0..Lv.5 blank ratios.
class LevelTrack extends StatelessWidget {
  final int level;
  final ValueChanged<int> onChanged;
  final bool showPercent;
  final bool compact;

  const LevelTrack({
    super.key,
    required this.level,
    required this.onChanged,
    this.showPercent = false,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: p.recessed,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.border),
      ),
      child: Row(
        children: [
          for (int lv = 0; lv <= 5; lv++)
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(lv),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  padding: EdgeInsets.symmetric(
                    vertical: compact ? 7 : 9,
                    horizontal: 2,
                  ),
                  decoration: BoxDecoration(
                    color: lv == level
                        ? p.accent
                        : (lv < level
                            ? p.accent.withValues(alpha: 0.12)
                            : Colors.transparent),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Lv.$lv',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: compact ? 11.5 : 12,
                          fontWeight:
                              lv == level ? FontWeight.w800 : FontWeight.w700,
                          color: lv == level
                              ? Theme.of(context).colorScheme.onPrimary
                              : (lv < level ? p.accent : p.inkMuted),
                          fontFeatures: AppTheme.tabular,
                        ),
                      ),
                      if (showPercent) ...[
                        const SizedBox(height: 1),
                        Text(
                          lv == 0 ? '전체' : '${lv * 20}%',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: lv == level
                                ? Theme.of(context)
                                    .colorScheme
                                    .onPrimary
                                    .withValues(alpha: 0.85)
                                : p.inkFaint,
                            fontFeatures: AppTheme.tabular,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
