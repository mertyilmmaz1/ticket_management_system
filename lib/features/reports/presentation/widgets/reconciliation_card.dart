import 'package:flutter/material.dart';

import '../../../../core/format/money.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../data/models/sales_report.dart';
import 'report_formatting.dart';

/// Mutabakat metni: rapor ekranı ve Z raporu aynı cümleyi kullanır.
const String reconciliationExplanation =
    'Eski sürümdeki bir hata nedeniyle bu adisyonlarda tahsilat kaydı satış '
    'tutarından farklı. Ciro, ürün satışlarından hesaplanır; nakit/kart '
    'dağılımı satış tutarına eşitlenerek gösterilir. Kayıtlar değiştirilmedi.';

/// Tahsil edilmiş bir kalemin fiyatı sonradan değişmiş adisyonlar için not
/// (OrderSettlement.priceChanged). Hesaplar değişmez; yalnızca uyarıdır.
const String priceChangedShortNote =
    'Fiyat değişikliği — POS/kasa fişiyle kontrol edin';

/// Kart başlığındaki açıklama (rapor ekranı ve Z raporu aynı cümleyi
/// kullanır). Yalnızca kayıt düzeltmesi OLAN adisyonlar için.
String priceChangedExplanation(int count) =>
    '$count adisyonda tahsil edilmiş bir ürünün fiyatı sonradan değişmiş '
    '(eski sürüm). Bu adisyonlarda gerçek nakit/kart tutarını POS / kasa '
    'fişiyle kontrol edin; ciro yine kalem toplamından hesaplanır.';

/// Kayıtları tutarlı ama tahsil edilmiş bir ürünün fiyatı sonradan
/// değişmiş adisyonlar (SalesReport.priceChangedOnly) için grup başlığı.
String priceChangedOnlyTitle(int count) => 'Fiyat değişikliği: $count adisyon';

/// SalesReport.priceChangedOnly açıklaması (rapor ekranı ve Z raporu aynı
/// cümleyi kullanır). Ciro / nakit / kart bu adisyonlar için düzeltilmez.
String priceChangedOnlyExplanation(int count) =>
    '$count adisyonda tahsil edilmiş bir ürünün fiyatı sonradan değişmiş '
    '(eski sürüm). Kayıtlar tutarlı; ancak ödenmiş ürün için yeni fiyat '
    'alınmış olabilir. POS / kasa fişiyle kontrol edin.';

/// Ödenmiş kalemlerde tahsilat anındaki birim fiyat ile kalemin şimdiki
/// birim fiyatı farklı olanlar ("Tantuni: tahsilatta ₺100 → şimdi ₺120").
/// Yalnızca gösterim içindir; hiçbir hesaba girmez.
List<String> _priceChangeDetails(OrderSettlement s) {
  final byId = {for (final it in s.order.items) it.id: it};
  final seen = <String>{};
  final out = <String>[];
  for (final p in s.order.payments) {
    for (final l in p.lines) {
      final item = byId[l.itemId];
      if (item == null) continue;
      final paid = (l.unitPrice * 100).round();
      final now = item.unitPriceKurus;
      if (paid == now || !seen.add('${l.itemId}|$paid')) continue;
      final name = item.productName.trim();
      out.add(
        '${name.isEmpty ? 'Ürün' : name}: '
        'tahsilatta ${formatKurus(paid)} → şimdi ${formatKurus(now)}',
      );
    }
  }
  return out;
}

String settlementIssueLabel(SettlementIssue issue) {
  switch (issue) {
    case SettlementIssue.overpaid:
      return 'Fazla kayıt';
    case SettlementIssue.underpaid:
      return 'Eksik kayıt';
    case SettlementIssue.unknownPaymentType:
      return 'Ödeme türü yok';
    case SettlementIssue.none:
      return 'Uyumlu';
  }
}

/// Mutabakat kartı. İki ayrı grup içerir:
///  - "Kayıt düzeltmesi" (report.issues): tahsilat kaydı satıştan farklı,
///    nakit/kart dağılımı satışa eşitlenerek gösterilir.
///  - "Fiyat değişikliği" (report.priceChangedOnly): kayıtlar tutarlı ama
///    tahsil edilmiş bir ürünün fiyatı sonradan değişmiş; yalnızca bilgi.
/// Rapor ekranı kartı, gruplardan en az biri doluysa gösterir.
class ReconciliationCard extends StatefulWidget {
  const ReconciliationCard({
    super.key,
    required this.report,
    required this.tableName,
    required this.multiDay,
  });

  final SalesReport report;
  final String Function(String? tableId, bool isPackage) tableName;

  /// Kapanış zamanında tarih de gösterilsin mi (haftalık/aylık).
  final bool multiDay;

  @override
  State<ReconciliationCard> createState() => _ReconciliationCardState();
}

class _ReconciliationCardState extends State<ReconciliationCard> {
  bool _expanded = false;
  bool _priceExpanded = false;

  static const TextStyle _body = TextStyle(
    fontSize: 14,
    height: 1.4,
    fontWeight: FontWeight.w500,
    color: AppColors.onWarningContainer,
  );

  @override
  Widget build(BuildContext context) {
    final r = widget.report;
    final issues = r.issues;
    final priceOnly = r.priceChangedOnly;

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      decoration: BoxDecoration(
        color: AppColors.warningContainer,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (issues.isNotEmpty) ..._issuesGroup(r, issues),
          if (issues.isNotEmpty && priceOnly.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 12),
              child: Divider(
                height: 1,
                color: AppColors.warning.withValues(alpha: 0.35),
              ),
            ),
          if (priceOnly.isNotEmpty) ..._priceOnlyGroup(priceOnly),
        ],
      ),
    );
  }

  /// "Kayıt düzeltmesi": tahsilat kaydı satıştan farklı adisyonlar.
  List<Widget> _issuesGroup(SalesReport r, List<OrderSettlement> issues) {
    final diff = r.recordedKurus - r.revenueKurus;
    final hasUnknown = issues.any(
      (s) => s.issue == SettlementIssue.unknownPaymentType,
    );
    final priceChangedCount = issues.where((s) => s.priceChanged).length;

    return [
      _GroupHeader(
        icon: Icons.warning_amber_rounded,
        text: 'Kayıt düzeltmesi: ${formatInt(issues.length)} adisyon',
      ),
      const SizedBox(height: 8),
      const Text(reconciliationExplanation, style: _body),
      if (hasUnknown) ...[
        const SizedBox(height: 6),
        const Text(
          'Ödeme türü kaydı olmayan çok eski adisyonlar nakit sayıldı.',
          style: _body,
        ),
      ],
      if (priceChangedCount > 0) ...[
        const SizedBox(height: 6),
        Text(
          priceChangedExplanation(priceChangedCount),
          style: _body.copyWith(fontWeight: FontWeight.w700),
        ),
      ],
      const SizedBox(height: 12),
      Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _Pair(
              label: 'Kayıtlı tahsilat',
              value: formatKurus(r.recordedKurus),
            ),
            const _Dot(),
            _Pair(label: 'Satış', value: formatKurus(r.revenueKurus)),
            const _Dot(),
            _Pair(label: 'Fark', value: formatSignedKurus(diff)),
          ],
        ),
      ),
      const SizedBox(height: 4),
      ..._rowList(
        issues,
        expanded: _expanded,
        onToggle: () => setState(() => _expanded = !_expanded),
        priceOnly: false,
      ),
    ];
  }

  /// "Fiyat değişikliği": kayıtlar tutarlı, yalnızca bilgi notu.
  List<Widget> _priceOnlyGroup(List<OrderSettlement> priceOnly) {
    return [
      _GroupHeader(
        icon: Icons.price_change_outlined,
        text: priceChangedOnlyTitle(priceOnly.length),
      ),
      const SizedBox(height: 8),
      Text(priceChangedOnlyExplanation(priceOnly.length), style: _body),
      const SizedBox(height: 4),
      ..._rowList(
        priceOnly,
        expanded: _priceExpanded,
        onToggle: () => setState(() => _priceExpanded = !_priceExpanded),
        priceOnly: true,
      ),
    ];
  }

  List<Widget> _rowList(
    List<OrderSettlement> list, {
    required bool expanded,
    required VoidCallback onToggle,
    required bool priceOnly,
  }) {
    return [
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: onToggle,
          style: TextButton.styleFrom(
            foregroundColor: AppColors.onWarningContainer,
          ),
          icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
          label: Text(
            expanded
                ? 'Adisyonları gizle'
                : 'Adisyonları göster (${formatInt(list.length)})',
          ),
        ),
      ),
      if (expanded)
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(
            children: [
              for (final s in list) ...[
                _IssueRow(
                  settlement: s,
                  tableName: widget.tableName(
                    s.order.tableId,
                    s.order.isPackage,
                  ),
                  multiDay: widget.multiDay,
                  priceOnly: priceOnly,
                ),
                const SizedBox(height: 8),
              ],
            ],
          ),
        ),
    ];
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, color: AppColors.warning, size: 26),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w800,
              color: AppColors.onWarningContainer,
            ),
          ),
        ),
      ],
    );
  }
}

class _Pair extends StatelessWidget {
  const _Pair({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label ',
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              color: AppColors.textSecondary,
            ),
          ),
          TextSpan(
            text: value,
            style: const TextStyle(
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
            ),
          ),
        ],
      ),
      style: const TextStyle(fontSize: 14),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot();

  @override
  Widget build(BuildContext context) {
    return const Text(
      '·',
      style: TextStyle(color: AppColors.textMuted, fontSize: 14),
    );
  }
}

class _IssueRow extends StatelessWidget {
  const _IssueRow({
    required this.settlement,
    required this.tableName,
    required this.multiDay,
    this.priceOnly = false,
  });

  final OrderSettlement settlement;
  final String tableName;
  final bool multiDay;

  /// Kayıtları tutarlı, yalnızca fiyatı değişmiş adisyon: "Gösterilen" ve
  /// "Fark" yerine yalnızca kayıtlı tahsilat ve fiyat değişikliği yazılır.
  final bool priceOnly;

  @override
  Widget build(BuildContext context) {
    final s = settlement;
    final closed = s.order.closedAt;
    final when =
        closed == null
            ? '–'
            : multiDay
            ? '${formatDayMonthShort(closed)} ${formatHm(closed)}'
            : formatHm(closed);

    const label = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w600,
      color: AppColors.textSecondary,
    );
    const value = TextStyle(
      fontSize: 13.5,
      fontWeight: FontWeight.w700,
      color: AppColors.textPrimary,
      fontFeatures: [FontFeature.tabularFigures()],
    );

    Widget line(String l, String v) => Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 92, child: Text(l, style: label)),
          Expanded(child: Text(v, style: value)),
        ],
      ),
    );

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '$when · $tableName',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.warningContainer,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  priceOnly ? 'Fiyat değişti' : settlementIssueLabel(s.issue),
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: AppColors.onWarningContainer,
                  ),
                ),
              ),
            ],
          ),
          line('Satış', formatKurus(s.totalKurus)),
          line(
            'Kayıtlı',
            'Nakit ${formatKurus(s.recordedCashKurus)} · Kart ${formatKurus(s.recordedCardKurus)}',
          ),
          if (!priceOnly) ...[
            line(
              'Gösterilen',
              'Nakit ${formatKurus(s.cashKurus)} · Kart ${formatKurus(s.cardKurus)}',
            ),
            line('Fark', formatSignedKurus(s.differenceKurus)),
          ],
          if (s.priceChanged) ...[
            for (final d in _priceChangeDetails(s)) line('Fiyat', d),
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.price_change_outlined,
                    size: 18,
                    color: AppColors.warning,
                  ),
                  const SizedBox(width: 6),
                  const Expanded(
                    child: Text(
                      priceChangedShortNote,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: AppColors.onWarningContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
