import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/format/money.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../data/models/sales_report.dart';
import 'reconciliation_card.dart';
import 'report_card.dart';
import 'report_formatting.dart';

/// Gün sonu Z raporu. Yalnızca O GÜNÜN SalesReport'u ile açılır (money-11);
/// rakamlar rapor ekranıyla birebir aynıdır.
Future<void> showZReportDialog(
  BuildContext context, {
  required SalesReport report,
  required DateTime day,
}) {
  return showDialog<void>(
    context: context,
    builder:
        (_) => ZReportDialog(
          report: report,
          day: day,
          generatedAt: DateTime.now(),
        ),
  );
}

class ZReportDialog extends StatefulWidget {
  const ZReportDialog({
    super.key,
    required this.report,
    required this.day,
    required this.generatedAt,
  });

  final SalesReport report;
  final DateTime day;
  final DateTime generatedAt;

  bool get inProgress =>
      !generatedAt.isBefore(report.start) && generatedAt.isBefore(report.end);

  /// Panoya kopyalanan düz metin.
  String buildPlainText() {
    final r = report;
    final buf = StringBuffer();
    String kv(String k, String v) => '${k.padRight(18)}: $v';
    const line = '----------------------------------------';

    buf.writeln('=== GÜN SONU Z RAPORU ===');
    buf.writeln(kv('Tarih', '${formatDateNumeric(day)} ${weekdayName(day)}'));
    buf.writeln(
      kv(
        'Rapor saati',
        '${formatDateNumeric(generatedAt)} ${formatHm(generatedAt)}',
      ),
    );
    if (inProgress) buf.writeln('(Gün henüz bitmedi; ara rapordur.)');
    buf.writeln(line);
    buf.writeln(kv('Adisyon sayısı', formatInt(r.orderCount)));
    buf.writeln(kv('Toplam ciro', formatKurus(r.revenueKurus)));
    buf.writeln(line);
    buf.writeln(kv('Nakit', formatKurus(r.cashKurus)));
    buf.writeln(kv('Kredi kartı', formatKurus(r.cardKurus)));
    buf.writeln(
      kv(
        'Masa (${formatInt(r.tableOrderCount)} adisyon)',
        formatKurus(r.tableKurus),
      ),
    );
    buf.writeln(
      kv(
        'Paket (${formatInt(r.packageOrderCount)} adisyon)',
        formatKurus(r.packageKurus),
      ),
    );
    buf.writeln(kv('Ortalama adisyon', formatKurus(r.averageTicketKurus)));
    buf.writeln(kv('Satılan ürün', '${formatInt(r.itemCount)} adet'));
    buf.writeln(line);
    buf.writeln('ÜRÜN SATIŞLARI');
    buf.writeln(line);
    if (r.products.isEmpty) {
      buf.writeln('Satış yok.');
    }
    for (final p in r.products) {
      final name = p.name.length > 22 ? '${p.name.substring(0, 21)}…' : p.name;
      buf.writeln(
        '${name.padRight(22)} x${formatInt(p.quantity).padLeft(4)}  ${formatKurus(p.amountKurus)}',
      );
    }
    buf.writeln(line);
    buf.writeln(
      '${'TOPLAM'.padRight(22)} x${formatInt(r.itemCount).padLeft(4)}  ${formatKurus(r.revenueKurus)}',
    );
    buf.writeln('========================================');
    if (r.hasIssues) {
      buf.writeln(
        'NOT — Kayıt düzeltmesi: ${formatInt(r.issues.length)} adisyon',
      );
      buf.writeln(reconciliationExplanation);
      buf.writeln(
        'Kayıtlı tahsilat ${formatKurus(r.recordedKurus)} · '
        'Satış ${formatKurus(r.revenueKurus)} · '
        'Fark ${formatSignedKurus(r.recordedKurus - r.revenueKurus)}',
      );
      final priceChanged = r.issues.where((s) => s.priceChanged).length;
      if (priceChanged > 0) {
        buf.writeln(priceChangedExplanation(priceChanged));
      }
    }
    // Kayıtları tutarlı, yalnızca fiyatı değişmiş adisyonlar: rakamlar
    // düzeltilmez; ayrı ve kısa bir not.
    final priceOnly = r.priceChangedOnly.length;
    if (priceOnly > 0) {
      buf.writeln('NOT — ${priceChangedOnlyTitle(priceOnly)}');
      buf.writeln(priceChangedOnlyExplanation(priceOnly));
    }
    return buf.toString();
  }

  @override
  State<ZReportDialog> createState() => _ZReportDialogState();
}

class _ZReportDialogState extends State<ZReportDialog> {
  _CopyState _copy = _CopyState.idle;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copyText() async {
    try {
      await Clipboard.setData(ClipboardData(text: widget.buildPlainText()));
      if (!mounted) return;
      setState(() => _copy = _CopyState.done);
    } catch (_) {
      if (!mounted) return;
      setState(() => _copy = _CopyState.failed);
    }
    _reset?.cancel();
    _reset = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copy = _CopyState.idle);
    });
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.report;
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 600;

    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: narrow ? 12 : 48,
        vertical: narrow ? 16 : 32,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            narrow ? 16 : 22,
            12,
            narrow ? 8 : 14,
            16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.receipt_long,
                    color: AppColors.primaryText,
                    size: 26,
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Text(
                      'Gün Sonu Z Raporu',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Kapat',
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Text(
                  '${formatDayLong(widget.day)}, ${weekdayName(widget.day)}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              if (widget.inProgress) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primarySoft,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: AppColors.primaryContainer),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.schedule,
                          size: 16,
                          color: AppColors.onPrimaryContainer,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Gün henüz bitmedi · ${formatHm(widget.generatedAt)} itibarıyla',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: AppColors.onPrimaryContainer,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.only(right: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _TotalBand(kurus: r.revenueKurus, orders: r.orderCount),
                      const SizedBox(height: 12),
                      _SummaryRow(
                        'Nakit',
                        formatKurus(r.cashKurus),
                        Icons.payments_outlined,
                      ),
                      _SummaryRow(
                        'Kredi kartı',
                        formatKurus(r.cardKurus),
                        Icons.credit_card,
                      ),
                      _SummaryRow(
                        'Masa · ${formatInt(r.tableOrderCount)} adisyon',
                        formatKurus(r.tableKurus),
                        Icons.table_restaurant_outlined,
                      ),
                      _SummaryRow(
                        'Paket · ${formatInt(r.packageOrderCount)} adisyon',
                        formatKurus(r.packageKurus),
                        Icons.takeout_dining_outlined,
                      ),
                      _SummaryRow(
                        'Ortalama adisyon',
                        formatKurus(r.averageTicketKurus),
                        Icons.receipt_outlined,
                      ),
                      _SummaryRow(
                        'Satılan ürün',
                        '${formatInt(r.itemCount)} adet',
                        Icons.restaurant_outlined,
                      ),
                      const SizedBox(height: 16),
                      const Text(
                        'Satılan ürünler',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w800,
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      if (r.products.isEmpty)
                        const ReportEmpty(
                          message: 'Bu gün için satış kaydı yok.',
                        )
                      else
                        ReportTable(
                          columns: const ['Ürün', 'Adet', 'Tutar'],
                          rows: [
                            for (final p in r.products)
                              [
                                p.name,
                                formatInt(p.quantity),
                                formatKurus(p.amountKurus),
                              ],
                          ],
                          footer: [
                            'Toplam',
                            formatInt(r.itemCount),
                            formatKurus(r.revenueKurus),
                          ],
                        ),
                      if (r.hasIssues || r.hasPriceChangedOnly) ...[
                        const SizedBox(height: 16),
                        _ZNotes(report: r),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: _copyText,
                        icon: Icon(switch (_copy) {
                          _CopyState.idle => Icons.copy,
                          _CopyState.done => Icons.check,
                          _CopyState.failed => Icons.error_outline,
                        }),
                        label: Text(switch (_copy) {
                          _CopyState.idle => 'Kopyala',
                          _CopyState.done => 'Kopyalandı',
                          _CopyState.failed => 'Kopyalanamadı',
                        }),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Kapat'),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

enum _CopyState { idle, done, failed }

/// Z raporu notları: "Kayıt düzeltmesi" (yalnızca report.issues) ve kayıtları
/// tutarlı "Fiyat değişikliği" (report.priceChangedOnly) ayrı başlıklarla.
class _ZNotes extends StatelessWidget {
  const _ZNotes({required this.report});

  final SalesReport report;

  static const TextStyle _body = TextStyle(
    fontSize: 13,
    height: 1.4,
    color: AppColors.onWarningContainer,
  );

  @override
  Widget build(BuildContext context) {
    final r = report;
    final issues = r.issues;
    final issuePriceChanged = issues.where((s) => s.priceChanged).length;
    final priceOnly = r.priceChangedOnly.length;

    Widget header(IconData icon, String text) => Row(
      children: [
        Icon(icon, color: AppColors.warning, size: 20),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w800,
              color: AppColors.onWarningContainer,
            ),
          ),
        ),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.warningContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (issues.isNotEmpty) ...[
            header(
              Icons.warning_amber_rounded,
              'Kayıt düzeltmesi: ${formatInt(issues.length)} adisyon',
            ),
            const SizedBox(height: 6),
            const Text(reconciliationExplanation, style: _body),
            const SizedBox(height: 6),
            Text(
              'Kayıtlı tahsilat ${formatKurus(r.recordedKurus)} · '
              'Satış ${formatKurus(r.revenueKurus)} · '
              'Fark ${formatSignedKurus(r.recordedKurus - r.revenueKurus)}',
              style: _body.copyWith(fontWeight: FontWeight.w700),
            ),
            if (issuePriceChanged > 0) ...[
              const SizedBox(height: 6),
              Text(
                priceChangedExplanation(issuePriceChanged),
                style: _body.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ],
          if (issues.isNotEmpty && priceOnly > 0) const SizedBox(height: 12),
          if (priceOnly > 0) ...[
            header(
              Icons.price_change_outlined,
              priceChangedOnlyTitle(priceOnly),
            ),
            const SizedBox(height: 6),
            Text(priceChangedOnlyExplanation(priceOnly), style: _body),
          ],
        ],
      ),
    );
  }
}

class _TotalBand extends StatelessWidget {
  const _TotalBand({required this.kurus, required this.orders});

  final int kurus;
  final int orders;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.ink,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Toplam ciro',
                  style: TextStyle(
                    color: AppColors.brandOrange,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  '${formatInt(orders)} adisyon',
                  style: const TextStyle(
                    color: AppColors.onDarkMuted,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                formatKurus(kurus),
                style: const TextStyle(
                  color: AppColors.onDark,
                  fontSize: 30,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow(this.label, this.value, this.icon);

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.outlineSoft)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: AppColors.textSecondary),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
