import 'package:flutter/material.dart';

import '../../../../core/format/money.dart';
import '../../../../data/models/sales_report.dart';
import 'heatmap_chart.dart';
import 'report_card.dart';
import 'report_formatting.dart';
import 'report_period.dart';

/// Yoğun saatler (haftalık / aylık): gün × saat adisyon sayısı.
class HeatmapCard extends StatelessWidget {
  const HeatmapCard({super.key, required this.report, required this.range});

  final SalesReport report;
  final ReportRange range;

  @override
  Widget build(BuildContext context) {
    final w = activeHourWindow(report.hourlyOrders, minSpan: 8);
    final monthly = range.period == ReportPeriod.monthly;

    return ReportCard(
      title: 'Yoğun saatler',
      subtitle:
          monthly
              ? 'Ay boyunca gün ve saate göre kapanan adisyon'
              : 'Gün ve saate göre kapanan adisyon',
      tableBuilder:
          (_) => ReportTable(
            columns: ['Gün', for (var h = w.from; h <= w.to; h++) twoDigits(h)],
            rows: [
              for (var d = 0; d < 7; d++)
                [
                  trWeekdays[d],
                  for (var h = w.from; h <= w.to; h++)
                    formatInt(report.heatOrders[d][h]),
                ],
            ],
          ),
      child: HeatmapChart(
        heat: report.heatOrders,
        fromHour: w.from,
        toHour: w.to,
        tooltipSuffix: monthly ? 'ay boyunca toplam' : null,
      ),
    );
  }
}
