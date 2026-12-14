import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';

/// Sıralı liste satırı: ad, değer metni, ince yatay çubuk, ikincil bilgi.
class RankedItem {
  const RankedItem({
    required this.label,
    required this.barValue,
    required this.valueText,
    this.secondaryText,
  });

  final String label;

  /// Çubuk uzunluğu için (en büyüğe oranlanır).
  final int barValue;
  final String valueText;
  final String? secondaryText;
}

/// Satır içi çubuklu sıralı liste (ürünler, kategoriler, masalar).
///
/// Çubuk 8px kalın, veri ucu 4px yuvarlak, taban kare; değerler metin
/// renginde (seri renginde değil).
class RankedBarList extends StatelessWidget {
  const RankedBarList({
    super.key,
    required this.items,
    this.showRank = true,
    this.color = AppColors.chartPrimary,
  });

  final List<RankedItem> items;
  final bool showRank;
  final Color color;

  @override
  Widget build(BuildContext context) {
    var max = 0;
    for (final i in items) {
      if (i.barValue > max) max = i.barValue;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < items.length; i++)
          _RankedRow(
            rank: showRank ? i + 1 : null,
            item: items[i],
            fraction: max > 0 ? items[i].barValue / max : 0,
            color: color,
            divider: i < items.length - 1,
          ),
      ],
    );
  }
}

class _RankedRow extends StatelessWidget {
  const _RankedRow({
    required this.rank,
    required this.item,
    required this.fraction,
    required this.color,
    required this.divider,
  });

  final int? rank;
  final RankedItem item;
  final double fraction;
  final Color color;
  final bool divider;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border:
            divider
                ? const Border(bottom: BorderSide(color: AppColors.outlineSoft))
                : null,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (rank != null)
            SizedBox(
              width: 28,
              child: Text(
                '$rank',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textMuted,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        item.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      item.valueText,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: AppColors.textPrimary,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: fraction.clamp(0.0, 1.0),
                          child: Container(
                            height: 8,
                            constraints: const BoxConstraints(minWidth: 2),
                            decoration: BoxDecoration(
                              color: color,
                              borderRadius: const BorderRadius.horizontal(
                                right: Radius.circular(4),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (item.secondaryText != null) ...[
                      const SizedBox(width: 10),
                      Text(
                        item.secondaryText!,
                        style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textSecondary,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "Tümünü göster / Daha az göster" düğmesi.
class ShowAllButton extends StatelessWidget {
  const ShowAllButton({
    super.key,
    required this.expanded,
    required this.total,
    required this.onPressed,
  });

  final bool expanded;
  final int total;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: onPressed,
        icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
        label: Text(expanded ? 'Daha az göster' : 'Tümünü göster ($total)'),
      ),
    );
  }
}
