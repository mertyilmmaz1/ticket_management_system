import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';
import 'report_formatting.dart';
import 'report_period.dart';

/// Türkçe tarih seçici (uygulamada flutter_localizations yok; Material
/// seçicisi İngilizce ay adları gösteriyordu).
///
/// Aylık dönemde ay ızgarası, günlük/haftalıkta gün takvimi açılır.
/// Haftalıkta seçili hafta satırı vurgulanır. Hücreler ≥ 48dp.
Future<DateTime?> showTrDatePicker(
  BuildContext context, {
  required DateTime initial,
  required ReportPeriod period,
  required DateTime first,
  required DateTime last,
}) {
  return showDialog<DateTime>(
    context: context,
    builder:
        (_) => _TrDatePickerDialog(
          initial: initial,
          period: period,
          first: dateOnly(first),
          last: dateOnly(last),
        ),
  );
}

class _TrDatePickerDialog extends StatefulWidget {
  const _TrDatePickerDialog({
    required this.initial,
    required this.period,
    required this.first,
    required this.last,
  });

  final DateTime initial;
  final ReportPeriod period;
  final DateTime first;
  final DateTime last;

  @override
  State<_TrDatePickerDialog> createState() => _TrDatePickerDialogState();
}

class _TrDatePickerDialogState extends State<_TrDatePickerDialog> {
  /// Gösterilen ay (gün modu) veya yıl (ay modu) — ayın 1'i.
  late DateTime _view;

  bool get _monthMode => widget.period == ReportPeriod.monthly;

  @override
  void initState() {
    super.initState();
    _view = DateTime(widget.initial.year, widget.initial.month, 1);
  }

  bool _canGo(int dir) {
    if (_monthMode) {
      final y = _view.year + dir;
      return y >= widget.first.year && y <= widget.last.year;
    }
    final m = DateTime(_view.year, _view.month + dir, 1);
    final firstMonth = DateTime(widget.first.year, widget.first.month, 1);
    final lastMonth = DateTime(widget.last.year, widget.last.month, 1);
    return !m.isBefore(firstMonth) && !m.isAfter(lastMonth);
  }

  void _go(int dir) {
    setState(() {
      _view =
          _monthMode
              ? DateTime(_view.year + dir, _view.month, 1)
              : DateTime(_view.year, _view.month + dir, 1);
    });
  }

  @override
  Widget build(BuildContext context) {
    final title =
        _monthMode
            ? '${_view.year}'
            : '${trMonths[_view.month - 1]} ${_view.year}';

    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  _monthMode ? 'Ay seçin' : 'Tarih seçin',
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              Row(
                children: [
                  IconButton(
                    tooltip: _monthMode ? 'Önceki yıl' : 'Önceki ay',
                    onPressed: _canGo(-1) ? () => _go(-1) : null,
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Expanded(
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: _monthMode ? 'Sonraki yıl' : 'Sonraki ay',
                    onPressed: _canGo(1) ? () => _go(1) : null,
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              if (_monthMode) _buildMonthGrid() else _buildDayGrid(),
              const SizedBox(height: 4),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context, DateTime.now()),
                    child: const Text('Bugün'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Vazgeç'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildMonthGrid() {
    final now = DateTime.now();
    return LayoutBuilder(
      builder: (context, c) {
        final cellW = c.maxWidth / 3;
        return Wrap(
          children: [
            for (var m = 1; m <= 12; m++)
              _cell(
                width: cellW,
                label: trMonths[m - 1],
                selected:
                    widget.initial.year == _view.year &&
                    widget.initial.month == m,
                today: now.year == _view.year && now.month == m,
                enabled:
                    !DateTime(_view.year, m, 1).isAfter(widget.last) &&
                    DateTime(_view.year, m + 1, 1).isAfter(widget.first),
                onTap: () => Navigator.pop(context, DateTime(_view.year, m, 1)),
              ),
          ],
        );
      },
    );
  }

  Widget _buildDayGrid() {
    final now = DateTime.now();
    final firstOfMonth = _view;
    final lead = firstOfMonth.weekday - 1; // Pazartesi başlangıç
    final daysInMonth = DateTime(_view.year, _view.month + 1, 0).day;
    final cells = lead + daysInMonth;
    final rows = (cells / 7).ceil();
    final selectedWeek =
        widget.period == ReportPeriod.weekly
            ? ReportRange.of(ReportPeriod.weekly, widget.initial)
            : null;

    return LayoutBuilder(
      builder: (context, c) {
        final cellW = c.maxWidth / 7;
        return Column(
          children: [
            Row(
              children: [
                for (final d in trWeekdaysShort)
                  SizedBox(
                    width: cellW,
                    height: 28,
                    child: Center(
                      child: Text(
                        d,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            for (var r = 0; r < rows; r++)
              Row(
                children: [
                  for (var col = 0; col < 7; col++)
                    Builder(
                      builder: (context) {
                        final dayNum = r * 7 + col - lead + 1;
                        if (dayNum < 1 || dayNum > daysInMonth) {
                          return SizedBox(width: cellW, height: 48);
                        }
                        final day = DateTime(_view.year, _view.month, dayNum);
                        final inWeek = selectedWeek?.contains(day) ?? false;
                        return _cell(
                          width: cellW,
                          label: '$dayNum',
                          selected:
                              selectedWeek == null &&
                              isSameDay(day, widget.initial),
                          band: inWeek,
                          today: isSameDay(day, now),
                          enabled:
                              !day.isBefore(widget.first) &&
                              !day.isAfter(widget.last),
                          onTap: () => Navigator.pop(context, day),
                        );
                      },
                    ),
                ],
              ),
          ],
        );
      },
    );
  }

  Widget _cell({
    required double width,
    required String label,
    required bool selected,
    required bool today,
    required bool enabled,
    required VoidCallback onTap,
    bool band = false,
  }) {
    final fg =
        !enabled
            ? AppColors.textMuted.withValues(alpha: 0.5)
            : selected
            ? AppColors.white
            : AppColors.textPrimary;
    return SizedBox(
      width: width,
      height: 48,
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Material(
          color:
              selected
                  ? AppColors.brandBlack
                  : band
                  ? AppColors.primaryContainer
                  : AppColors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side:
                today && !selected
                    ? const BorderSide(color: AppColors.primary, width: 1.5)
                    : BorderSide.none,
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: enabled ? onTap : null,
            child: Center(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight:
                      selected || today ? FontWeight.w800 : FontWeight.w600,
                  color: fg,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
