import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/errors/user_message.dart';
import '../../../../core/format/money.dart';
import '../../../../core/providers/app_providers.dart';
import '../../../../core/theme/app_theme.dart';

/// "Şu an" kartı: açık adisyonların canlı özeti (dönem bugünü içeriyorsa).
///
/// Açık adisyonlar ciroya henüz dahil değildir; kapanınca SalesReport'a
/// girer. Sayılar ve tutarlar masalar ekranı / Canlı Masalar ile AYNI
/// hesaptır ([OpenOrdersSummary.of], app_providers.dart):
///  - Kalın "Açık tutar" = tahsil edilecek kalan toplamı, masalar ekranındaki
///    "Açık tutar" çipiyle birebir aynı sayı.
///  - "Hesap toplamı" (kalemler) ve "Alınan" (içeride alınmış tahsilat)
///    ikincil satırlardır.
class LiveNowCard extends ConsumerWidget {
  const LiveNowCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tenantId = ref.watch(tenantIdProvider);
    final ordersAsync = ref.watch(openOrdersStreamProvider);
    final tablesAsync = ref.watch(tablesStreamProvider);
    // Yalnızca seçili şubenin verisi: şube değiştirildikten sonra yeni
    // şubenin verisi gelene kadar önceki şubenin parası gösterilmez.
    final orders = tenantScoped(ordersAsync, tenantId);
    final tables = tenantScoped(tablesAsync, tenantId);

    final Widget content;
    if (orders == null && ordersAsync.hasError && !ordersAsync.isLoading) {
      content = _ErrorText(userMessage(ordersAsync.error!));
    } else if (tables == null &&
        tablesAsync.hasError &&
        !tablesAsync.isLoading) {
      content = _ErrorText(userMessage(tablesAsync.error!));
    } else if (orders == null || tables == null) {
      content = const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
        ),
      );
    } else {
      content = _LiveBody(
        summary: OpenOrdersSummary.of(orders, tables: tables),
        stale: ordersAsync.hasError || tablesAsync.hasError,
      );
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.outlineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: const BoxDecoration(
                  color: AppColors.brandOrange,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              const Text(
                'Şu an',
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Canlı · açık adisyonlar',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          content,
        ],
      ),
    );
  }
}

class _ErrorText extends StatelessWidget {
  const _ErrorText(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    return Text(
      message,
      style: const TextStyle(color: AppColors.error, fontSize: 14),
    );
  }
}

class _LiveBody extends StatelessWidget {
  const _LiveBody({required this.summary, required this.stale});

  final OpenOrdersSummary summary;

  /// Canlı bağlantı koptu; son görülen veri gösteriliyor.
  final bool stale;

  @override
  Widget build(BuildContext context) {
    final s = summary;
    const note = TextStyle(
      fontSize: 12.5,
      fontWeight: FontWeight.w600,
      color: AppColors.textMuted,
    );
    if (s.openOrders == 0) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Şu an açık adisyon yok.',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          if (stale)
            const Text(
              'Canlı bağlantı koptu; veriler güncel olmayabilir.',
              style: note,
            ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _Metric(
                label: 'Açık masa',
                value: formatInt(s.occupiedTables),
                icon: Icons.table_restaurant_outlined,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _Metric(
                label: 'Açık paket',
                value: formatInt(s.openPackages),
                icon: Icons.takeout_dining_outlined,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _AmountRow(label: 'Açık tutar', kurus: s.openAmountKurus, strong: true),
        _AmountRow(label: 'Hesap toplamı', kurus: s.totalKurus),
        _AmountRow(label: 'Alınan', kurus: s.paidKurus),
        if (s.needsClosing > 0) ...[
          const SizedBox(height: 6),
          _AttentionNote(
            text:
                '${formatInt(s.needsClosing)} adisyon kapatılmalı: tahsilat '
                'hesap toplamını ${formatKurus(s.excessKurus)} aşıyor. Fazla '
                'tahsilat açık tutardan düşülmez.',
          ),
        ],
        const SizedBox(height: 8),
        const Text('Açık adisyonlar kapanınca ciroya eklenir.', style: note),
        if (stale) ...[
          const SizedBox(height: 4),
          const Text(
            'Canlı bağlantı koptu; veriler güncel olmayabilir.',
            style: note,
          ),
        ],
      ],
    );
  }
}

class _AttentionNote extends StatelessWidget {
  const _AttentionNote({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.warningContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            size: 18,
            color: AppColors.warning,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppColors.onWarningContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Metric extends StatelessWidget {
  const _Metric({required this.label, required this.value, required this.icon});

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceMuted,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: AppColors.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.textSecondary,
              ),
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

class _AmountRow extends StatelessWidget {
  const _AmountRow({
    required this.label,
    required this.kurus,
    this.strong = false,
  });

  final String label;
  final int kurus;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
                color: strong ? AppColors.textPrimary : AppColors.textSecondary,
              ),
            ),
          ),
          Text(
            formatKurus(kurus),
            style: TextStyle(
              fontSize: strong ? 17 : 15,
              fontWeight: FontWeight.w800,
              color: AppColors.textPrimary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
