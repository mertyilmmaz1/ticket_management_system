import 'package:flutter/material.dart';

import '../../../../core/format/money.dart';
import '../../../../core/theme/app_theme.dart';

/// %100 yığılmış yatay çubuğun bir parçası.
class SplitSegment {
  const SplitSegment({
    required this.label,
    required this.kurus,
    required this.color,
    required this.icon,
    this.detail,
  });

  final String label;
  final int kurus;
  final Color color;
  final IconData icon;

  /// Ek bilgi (ör. "42 adisyon").
  final String? detail;
}

/// Bütünü parçalara bölen ince çubuk + efsane (simge, ad, tutar, yüzde).
///
/// Parçalar arasında 2px yüzey boşluğu; çubukta metin yok — tam değerler
/// efsanede. Sıfır olan parça çizilmez ama efsanede ₺0 olarak görünür.
class SplitBar extends StatelessWidget {
  const SplitBar({
    super.key,
    required this.segments,
    required this.totalKurus,
    this.height = 14,
  });

  final List<SplitSegment> segments;

  /// Yüzdelerin paydası (rapordaki ciro). Parçaların toplamına eşit olmalı.
  final int totalKurus;
  final double height;

  @override
  Widget build(BuildContext context) {
    final visible = segments.where((s) => s.kurus > 0).toList();
    final a11y = [
      for (final s in segments)
        '${s.label} ${formatKurus(s.kurus)}'
            '${totalKurus > 0 ? ', ${formatPercent(s.kurus / totalKurus)}' : ''}',
    ].join('; ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          label: a11y,
          excludeSemantics: true,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(height / 2),
            child: SizedBox(
              height: height,
              child:
                  visible.isEmpty
                      ? const ColoredBox(color: AppColors.surfaceMuted)
                      : Row(
                        // stretch: çocuksuz ColoredBox gevşek kısıtta 0 yükseklik alır.
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var i = 0; i < visible.length; i++) ...[
                            if (i > 0) const SizedBox(width: 2),
                            Expanded(
                              flex: visible[i].kurus,
                              child: ColoredBox(color: visible[i].color),
                            ),
                          ],
                        ],
                      ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        for (final s in segments)
          _LegendRow(segment: s, totalKurus: totalKurus),
      ],
    );
  }
}

class _LegendRow extends StatelessWidget {
  const _LegendRow({required this.segment, required this.totalKurus});

  final SplitSegment segment;
  final int totalKurus;

  @override
  Widget build(BuildContext context) {
    const numStyle = TextStyle(
      fontSize: 15,
      fontWeight: FontWeight.w800,
      color: AppColors.textPrimary,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final pct =
        totalKurus > 0 ? formatPercent(segment.kurus / totalKurus) : '–';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: segment.color,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 8),
          Icon(segment.icon, size: 18, color: AppColors.textSecondary),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: segment.label,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.textPrimary,
                    ),
                  ),
                  if (segment.detail != null)
                    TextSpan(
                      text: '  ${segment.detail}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textSecondary,
                      ),
                    ),
                ],
              ),
              style: const TextStyle(fontSize: 15),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Text(formatKurus(segment.kurus), style: numStyle),
          SizedBox(
            width: 60,
            child: Text(
              pct,
              textAlign: TextAlign.right,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: AppColors.textSecondary,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
