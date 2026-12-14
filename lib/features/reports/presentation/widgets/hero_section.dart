import 'package:flutter/material.dart';

import '../../../../core/format/money.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../data/models/sales_report.dart';
import 'report_card.dart';
import 'report_formatting.dart';

/// "Toplam Ciro" kahraman kartı: siyah zemin, büyük beyaz rakam, turuncu
/// vurgu ve önceki döneme göre değişim.
class RevenueHero extends StatelessWidget {
  const RevenueHero({
    super.key,
    required this.report,
    required this.rangeTitle,
    required this.comparable,
    required this.comparisonLabel,
    required this.compact,
    this.comparing = false,
  });

  final SalesReport report;
  final String rangeTitle;

  /// Karşılaştırılacak önceki dönem raporu (yükleniyorsa / yoksa null).
  final SalesReport? comparable;

  /// Önceki dönem hâlâ yükleniyor mu?
  final bool comparing;
  final String comparisonLabel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final prev = comparable;
    return Semantics(
      container: true,
      label: 'Toplam ciro ${formatKurus(report.revenueKurus)}, $rangeTitle',
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.ink,
          borderRadius: BorderRadius.circular(20),
        ),
        padding: EdgeInsets.fromLTRB(
          compact ? 18 : 24,
          compact ? 18 : 22,
          compact ? 18 : 24,
          compact ? 18 : 22,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 4,
                  height: 18,
                  decoration: BoxDecoration(
                    color: AppColors.brandOrange,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                const Text(
                  'Toplam Ciro',
                  style: TextStyle(
                    color: AppColors.brandOrange,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    rangeTitle,
                    textAlign: TextAlign.right,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.onDarkMuted,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  formatKurus(report.revenueKurus),
                  style: TextStyle(
                    color: AppColors.onDark,
                    fontSize: compact ? 44 : 56,
                    fontWeight: FontWeight.w800,
                    height: 1.05,
                    letterSpacing: -0.5,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (prev == null)
              comparing
                  ? const Text(
                    'Önceki dönemle karşılaştırılıyor…',
                    style: TextStyle(
                      color: AppColors.onDarkMuted,
                      fontSize: 13,
                    ),
                  )
                  : const SizedBox.shrink()
            else if (prev.revenueKurus == 0 && report.revenueKurus == 0)
              const SizedBox.shrink()
            else if (prev.revenueKurus == 0)
              const Text(
                'Önceki dönemde satış yok',
                style: TextStyle(
                  color: AppColors.onDarkMuted,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DeltaBadge(
                    current: report.revenueKurus,
                    previous: prev.revenueKurus,
                  ),
                  Text(
                    '$comparisonLabel · önceki ${formatKurus(prev.revenueKurus)}',
                    style: const TextStyle(
                      color: AppColors.onDarkMuted,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Küçük gösterge kutusu.
class KpiTile extends StatelessWidget {
  const KpiTile({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    this.current,
    this.previous,
    this.caption,
  });

  final String label;
  final String value;
  final IconData icon;

  /// Değişim rozeti için (ikisi de verilirse gösterilir).
  final int? current;
  final int? previous;

  /// Rozet yoksa altta gösterilecek açıklama.
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final showDelta = current != null && previous != null && previous! > 0;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.outlineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 2,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textSecondary,
                    height: 1.25,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  icon,
                  size: 17,
                  color: AppColors.onPrimaryContainer,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                  height: 1.1,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          if (showDelta)
            DeltaBadge(current: current!, previous: previous!, pill: false)
          else
            Text(
              caption ?? ' ',
              // Uzun açıklama kesilmesin; gerekirse ikinci satıra iner.
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: AppColors.textMuted,
              ),
            ),
        ],
      ),
    );
  }
}

/// KPI kutuları: telefonda 2, geniş ekranda 4 sütun (yatay kaydırma yok).
class KpiGrid extends StatelessWidget {
  const KpiGrid({super.key, required this.report, required this.comparable});

  final SalesReport report;
  final SalesReport? comparable;

  @override
  Widget build(BuildContext context) {
    final prev = comparable;
    final stay = report.medianStay;
    final tiles = <Widget>[
      KpiTile(
        label: 'Adisyon sayısı',
        value: formatInt(report.orderCount),
        icon: Icons.receipt_long_outlined,
        current: report.orderCount,
        previous: prev?.orderCount,
      ),
      KpiTile(
        label: 'Ortalama adisyon',
        value: formatKurus(report.averageTicketKurus),
        icon: Icons.payments_outlined,
        current: report.averageTicketKurus,
        previous: prev?.averageTicketKurus,
      ),
      KpiTile(
        label: 'Satılan ürün',
        value: '${formatInt(report.itemCount)} adet',
        icon: Icons.restaurant_outlined,
        current: report.itemCount,
        previous: prev?.itemCount,
      ),
      // Değer MEDYAN (SalesReport.medianStay), ortalama değil: birkaç çok
      // uzun masa (ör. 3 saatlik grup) ortalamayı şişirir, medyanı oynatmaz.
      // Etiket bu yüzden "Ortalama" demez.
      KpiTile(
        label: 'Masa süresi (medyan)',
        value: stay == null ? '–' : formatStay(stay),
        icon: Icons.timer_outlined,
        // Kısa: 375px'te 2 sütunlu kutuya kesilmeden sığar.
        caption: stay == null ? 'Veri yok' : 'Masaların yarısı daha kısa',
      ),
    ];

    return LayoutBuilder(
      builder: (context, c) {
        final cols = c.maxWidth >= 640 ? 4 : 2;
        const gap = 12.0;
        final rows = <Widget>[];
        for (var i = 0; i < tiles.length; i += cols) {
          final slice = tiles.sublist(i, (i + cols).clamp(0, tiles.length));
          rows.add(
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = 0; j < cols; j++) ...[
                    if (j > 0) const SizedBox(width: gap),
                    Expanded(
                      child:
                          j < slice.length ? slice[j] : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < rows.length; i++) ...[
              if (i > 0) const SizedBox(height: gap),
              rows[i],
            ],
          ],
        );
      },
    );
  }
}
