import 'package:flutter/material.dart';

import '../../../../core/format/money.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../data/models/sales_report.dart';
import 'column_chart.dart';
import 'report_card.dart';
import 'report_formatting.dart';
import 'report_period.dart';

/// Ciro trendi: günlükte saatlik, haftalıkta 7 gün, aylıkta her gün bir
/// sütun. Önceki dönem soluk "hayalet" sütun olarak arkada (efsaneli,
/// efsaneye dokununca gizlenir).
///
/// Günlükte saat penceresi YALNIZCA bu dönemin satışlarından hesaplanır
/// (gece yarısından hemen sonra dünün 10–23 sütunları grafiği kaplamasın);
/// pencere dışındaki önceki dönem sütunları gösterilmez. Bu dönemde henüz
/// satış yoksa grafik yerine boş durum metni çıkar.
class TrendCard extends StatefulWidget {
  const TrendCard({
    super.key,
    required this.report,
    required this.range,
    this.previous,
    this.compact = false,
    this.inProgress = false,
  });

  final SalesReport report;
  final ReportRange range;

  /// Önceki dönemin TAM raporu (yüklenmediyse null).
  final SalesReport? previous;
  final bool compact;

  /// Dönem hâlâ sürüyor mu (boş durum metni için: "henüz").
  final bool inProgress;

  @override
  State<TrendCard> createState() => _TrendCardState();
}

class _TrendCardState extends State<TrendCard> {
  bool _showGhost = true;

  List<ColumnDatum> _data() {
    final r = widget.report;
    final p = widget.previous;
    switch (widget.range.period) {
      case ReportPeriod.daily:
        // Pencere yalnızca bu dönemden (önceki dönem pencereyi genişletmez).
        final w = activeHourWindow(r.hourlyOrders);
        return [
          for (var h = w.from; h <= w.to; h++)
            ColumnDatum(
              axisLabel: twoDigits(h),
              tooltipTitle: hourRangeLabel(h),
              kurus: r.hourlyKurus[h],
              orders: r.hourlyOrders[h],
              ghostKurus: p?.hourlyKurus[h],
            ),
        ];
      case ReportPeriod.weekly:
      case ReportPeriod.monthly:
        final weekly = widget.range.period == ReportPeriod.weekly;
        return [
          for (var i = 0; i < r.daily.length; i++)
            ColumnDatum(
              axisLabel:
                  weekly
                      ? '${trWeekdaysShort[r.daily[i].day.weekday - 1]}\n${r.daily[i].day.day}'
                      : '${r.daily[i].day.day}',
              tooltipTitle:
                  '${formatDayMonth(r.daily[i].day)}, ${weekdayName(r.daily[i].day)}',
              kurus: r.daily[i].amountKurus,
              orders: r.daily[i].orderCount,
              ghostKurus:
                  p != null && i < p.daily.length
                      ? p.daily[i].amountKurus
                      : null,
            ),
        ];
    }
  }

  /// Tablo görünümü. Her sütun KENDİ toplam satırına eşit toplanır:
  /// önceki dönem sütununda grafikte gösterilmeyen saatler / günler (günlükte
  /// bu dönemin satış penceresi dışı, aylıkta bu ayda olmayan 31. gün vb.)
  /// "Diğer saatler" / "Diğer günler" satırında toplanır; böylece önceki
  /// dönemin toplamı tam dönem cirosudur ve satırların toplamına eşittir.
  Widget _table(
    List<ColumnDatum> data, {
    required bool daily,
    required String prevLabel,
  }) {
    final prev = widget.previous;
    var shownPrev = 0, shownCur = 0, shownOrders = 0;
    for (final d in data) {
      shownPrev += d.ghostKurus ?? 0;
      shownCur += d.kurus;
      shownOrders += d.orders;
    }
    final restPrev = prev == null ? 0 : prev.revenueKurus - shownPrev;
    // Bu dönemin satırları zaten tüm satışı kapsar (pencere bu dönemden
    // hesaplanır); yine de bir fark olursa aynı satırda gösterilir.
    final restCur = widget.report.revenueKurus - shownCur;
    final restOrders = widget.report.orderCount - shownOrders;
    final hasRest = restPrev != 0 || restCur != 0 || restOrders != 0;

    return ReportTable(
      columns: [
        daily ? 'Saat' : 'Gün',
        'Ciro',
        'Adisyon',
        if (prev != null) prevLabel,
      ],
      rows: [
        for (final d in data)
          [
            d.tooltipTitle,
            formatKurus(d.kurus),
            formatInt(d.orders),
            if (prev != null) formatKurus(d.ghostKurus ?? 0),
          ],
        if (hasRest)
          [
            daily ? 'Diğer saatler' : 'Diğer günler',
            formatKurus(restCur),
            formatInt(restOrders),
            if (prev != null) formatKurus(restPrev),
          ],
      ],
      footer: [
        'Toplam',
        formatKurus(shownCur + restCur),
        formatInt(shownOrders + restOrders),
        if (prev != null) formatKurus(shownPrev + restPrev),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final daily = widget.range.period == ReportPeriod.daily;
    final subtitle =
        daily
            ? 'Saatlik ciro (kapanış saatine göre)'
            : 'Günlük ciro (kapanış gününe göre)';

    // Bu dönemde satış yoksa önceki dönemin hayalet sütunları tek başına
    // gösterilmez.
    if (widget.report.orderCount == 0) {
      return ReportCard(
        title: 'Ciro trendi',
        subtitle: subtitle,
        child: ReportEmpty(
          message:
              widget.inProgress
                  ? 'Bu dönemde henüz satış yok'
                  : 'Bu dönemde satış yok',
          icon: Icons.bar_chart_rounded,
        ),
      );
    }

    final data = _data();
    final hasPrev = widget.previous != null;
    final showGhost = hasPrev && _showGhost;
    final prevLabel = widget.range.previousShortLabel;

    return ReportCard(
      title: 'Ciro trendi',
      subtitle: subtitle,
      toolbar:
          hasPrev
              ? LegendRow(
                items: [
                  const LegendItem(
                    color: AppColors.chartPrimary,
                    label: 'Bu dönem',
                  ),
                  LegendItem(
                    color: AppColors.chartMuted,
                    label: prevLabel,
                    enabled: _showGhost,
                    onTap: () => setState(() => _showGhost = !_showGhost),
                  ),
                ],
              )
              : null,
      tableBuilder: (_) => _table(data, daily: daily, prevLabel: prevLabel),
      child: ColumnChart(
        data: data,
        showGhost: showGhost,
        ghostLabel: prevLabel,
        height: widget.compact ? 230 : 270,
        // Günlük telefonda 16px: tipik 10–23 penceresi 360px'e kaydırmasız sığar.
        minSlotWidth:
            daily
                ? (widget.compact ? 16 : 20)
                : (widget.range.period == ReportPeriod.weekly ? 36 : 22),
        semanticLabel:
            'Ciro trendi grafiği. Tam değerler için Tablo görünümünü açın.',
      ),
    );
  }
}
