import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import 'report_period.dart';

/// Dönem seçimi: Günlük / Haftalık / Aylık, önceki/sonraki, takvim, Bugün.
class PeriodToolbar extends StatelessWidget {
  const PeriodToolbar({
    super.key,
    required this.range,
    required this.now,
    required this.compact,
    required this.onPeriodChanged,
    required this.onShift,
    required this.onPickDate,
    required this.onToday,
  });

  final ReportRange range;
  final DateTime now;
  final bool compact;
  final ValueChanged<ReportPeriod> onPeriodChanged;
  final ValueChanged<int> onShift;
  final VoidCallback onPickDate;
  final VoidCallback onToday;

  @override
  Widget build(BuildContext context) {
    // Gelecek dönemlere gidilmez (boş rapor); bugünü içeren dönemde "ileri" kapalı.
    final canNext = !range.end.isAfter(now);
    final showToday = !range.isInProgress(now);

    final segments = SegmentedButton<ReportPeriod>(
      segments: [
        for (final p in ReportPeriod.values)
          ButtonSegment(value: p, label: Text(p.label)),
      ],
      selected: {range.period},
      showSelectedIcon: false,
      style: const ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(48, 48)),
        visualDensity: VisualDensity.compact,
      ),
      onSelectionChanged: (s) => onPeriodChanged(s.first),
    );

    final navigator = Row(
      mainAxisSize: compact ? MainAxisSize.max : MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Önceki',
          onPressed: () => onShift(-1),
          icon: const Icon(Icons.chevron_left),
        ),
        Flexible(
          fit: compact ? FlexFit.tight : FlexFit.loose,
          child: _RangeLabel(
            title: range.title,
            caption: range.caption(now),
            onTap: onPickDate,
          ),
        ),
        IconButton(
          tooltip: 'Sonraki',
          onPressed: canNext ? () => onShift(1) : null,
          icon: const Icon(Icons.chevron_right),
        ),
        if (showToday)
          TextButton(
            onPressed: onToday,
            style: TextButton.styleFrom(
              minimumSize: const Size(48, 48),
              padding: const EdgeInsets.symmetric(horizontal: 10),
            ),
            child: const Text('Bugün'),
          ),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.outlineSoft),
      ),
      child:
          compact
              ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [segments, const SizedBox(height: 6), navigator],
              )
              : Row(
                children: [
                  segments,
                  const SizedBox(width: 12),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: navigator,
                    ),
                  ),
                ],
              ),
    );
  }
}

class _RangeLabel extends StatelessWidget {
  const _RangeLabel({
    required this.title,
    required this.caption,
    required this.onTap,
  });

  final String title;
  final String caption;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Tarih seç: $title',
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 52),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            // Telefonda geçmiş bir günde "Bugün" düğmesi de satıra girince
            // etikete ~100px kalır: tarih "12 Aral…" diye kesilmesin; dar
            // alanda takvim simgesi gizlenir, başlık gerekirse küçülür.
            child: LayoutBuilder(
              builder: (context, c) {
                final showIcon = c.maxWidth >= 170;
                return Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (showIcon) ...[
                      const Icon(
                        Icons.calendar_month_outlined,
                        size: 20,
                        color: AppColors.textSecondary,
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(child: _texts()),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _texts() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            title,
            maxLines: 1,
            softWrap: false,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
            ),
          ),
        ),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            caption,
            maxLines: 1,
            softWrap: false,
            style: const TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}
