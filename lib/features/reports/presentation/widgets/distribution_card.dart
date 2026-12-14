import 'package:flutter/material.dart';

import '../../../../core/format/money.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../data/models/sales_report.dart';
import 'report_card.dart';
import 'split_bar.dart';

/// Ödeme dağılımı (Nakit | Kart) ve kanal dağılımı (Masa | Paket).
/// İkisi de SalesReport'tan gelir ve her zaman Toplam Ciro'ya eşittir.
class DistributionCard extends StatelessWidget {
  const DistributionCard({super.key, required this.report, this.onShowIssues});

  final SalesReport report;

  /// Mutabakat kartına kaydırmak için (kayıt düzeltmesi varsa).
  final VoidCallback? onShowIssues;

  @override
  Widget build(BuildContext context) {
    final r = report;
    final issueCount = r.hasIssues ? r.issues.length : 0;

    return ReportCard(
      title: 'Ödeme dağılımı',
      subtitle:
          'Nakit / kart ve masa / paket · toplam ${formatKurus(r.revenueKurus)}',
      tableBuilder:
          (_) => ReportTable(
            columns: const ['Tür', 'Tutar', 'Pay', 'Adisyon'],
            rows: [
              ['Nakit', formatKurus(r.cashKurus), _pct(r.cashKurus), '–'],
              ['Kart', formatKurus(r.cardKurus), _pct(r.cardKurus), '–'],
              [
                'Masa',
                formatKurus(r.tableKurus),
                _pct(r.tableKurus),
                formatInt(r.tableOrderCount),
              ],
              [
                'Paket',
                formatKurus(r.packageKurus),
                _pct(r.packageKurus),
                formatInt(r.packageOrderCount),
              ],
            ],
            footer: [
              'Toplam ciro',
              formatKurus(r.revenueKurus),
              r.revenueKurus > 0 ? '%100' : '–',
              formatInt(r.orderCount),
            ],
          ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SubTitle('Ödeme türü'),
          SplitBar(
            totalKurus: r.revenueKurus,
            segments: [
              SplitSegment(
                label: 'Nakit',
                kurus: r.cashKurus,
                color: AppColors.cash,
                icon: Icons.payments_outlined,
              ),
              SplitSegment(
                label: 'Kart',
                kurus: r.cardKurus,
                color: AppColors.card,
                icon: Icons.credit_card,
              ),
            ],
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 10),
            child: Divider(height: 1, color: AppColors.outlineSoft),
          ),
          const _SubTitle('Masa / Paket'),
          SplitBar(
            totalKurus: r.revenueKurus,
            segments: [
              SplitSegment(
                label: 'Masa',
                kurus: r.tableKurus,
                color: AppColors.table,
                icon: Icons.table_restaurant_outlined,
                detail: '${formatInt(r.tableOrderCount)} adisyon',
              ),
              SplitSegment(
                label: 'Paket',
                kurus: r.packageKurus,
                color: AppColors.package,
                icon: Icons.takeout_dining_outlined,
                detail: '${formatInt(r.packageOrderCount)} adisyon',
              ),
            ],
          ),
          if (issueCount > 0) ...[
            const SizedBox(height: 8),
            Material(
              color: AppColors.warningContainer,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                onTap: onShowIssues,
                borderRadius: BorderRadius.circular(12),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.info_outline,
                          size: 20,
                          color: AppColors.onWarningContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '$issueCount adisyonda nakit/kart kaydı satış '
                            'tutarına eşitlendi. Ayrıntı: Mutabakat.',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: AppColors.onWarningContainer,
                            ),
                          ),
                        ),
                        if (onShowIssues != null)
                          const Icon(
                            Icons.chevron_right,
                            color: AppColors.onWarningContainer,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _pct(int kurus) =>
      report.revenueKurus > 0
          ? formatPercent(kurus / report.revenueKurus)
          : '–';
}

class _SubTitle extends StatelessWidget {
  const _SubTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w800,
          color: AppColors.textSecondary,
          letterSpacing: 0.2,
        ),
      ),
    );
  }
}
