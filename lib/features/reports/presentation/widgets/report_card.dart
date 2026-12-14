import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/constants.dart';
import '../../../../core/format/money.dart';
import '../../../../core/theme/app_theme.dart';

/// Rapor bölüm kartı: başlık, isteğe bağlı araç satırı, içerik ve
/// "Tablo" görünümü (erişilebilirlik / tam değerler için).
class ReportCard extends StatefulWidget {
  const ReportCard({
    super.key,
    required this.title,
    required this.child,
    this.subtitle,
    this.toolbar,
    this.tableBuilder,
    this.footer,
  });

  final String title;
  final String? subtitle;

  /// Başlığın altında tam genişlikte duran kontroller (ör. sıralama).
  final Widget? toolbar;
  final Widget child;

  /// Verilirse başlıkta "Tablo / Grafik" düğmesi çıkar.
  final WidgetBuilder? tableBuilder;
  final Widget? footer;

  @override
  State<ReportCard> createState() => _ReportCardState();
}

class _ReportCardState extends State<ReportCard> {
  bool _showTable = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final narrow =
        MediaQuery.sizeOf(context).width < AppConstants.phoneBreakpoint;
    final pad = narrow ? 16.0 : 20.0;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.outlineSoft),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(pad, pad - 4, pad - 4, pad),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.title,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                            color: AppColors.textPrimary,
                          ),
                        ),
                        if (widget.subtitle != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            widget.subtitle!,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: AppColors.textSecondary,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                if (widget.tableBuilder != null)
                  TextButton.icon(
                    onPressed: () => setState(() => _showTable = !_showTable),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      foregroundColor: AppColors.textSecondary,
                      textStyle: const TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    icon: Icon(
                      _showTable
                          ? Icons.bar_chart_rounded
                          : Icons.table_rows_outlined,
                      size: 18,
                    ),
                    label: Text(_showTable ? 'Grafik' : 'Tablo'),
                  )
                else
                  const SizedBox(width: 4),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.toolbar != null) ...[
                    const SizedBox(height: 10),
                    widget.toolbar!,
                  ],
                  const SizedBox(height: 14),
                  if (_showTable && widget.tableBuilder != null)
                    widget.tableBuilder!(context)
                  else
                    widget.child,
                  if (widget.footer != null) ...[
                    const SizedBox(height: 12),
                    widget.footer!,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Basit veri tablosu: ilk sütun metin, diğerleri sağa yaslı sayılar.
/// Dar ekranda yatay kayar; taşma hatası vermez.
class ReportTable extends StatelessWidget {
  const ReportTable({
    super.key,
    required this.columns,
    required this.rows,
    this.footer,
  });

  final List<String> columns;
  final List<List<String>> rows;

  /// Kalın yazılan son satır (ör. Toplam).
  final List<String>? footer;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final base = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 14,
      color: AppColors.textPrimary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final head = base?.copyWith(
      color: AppColors.textSecondary,
      fontWeight: FontWeight.w700,
      fontSize: 13,
    );
    final bold = base?.copyWith(fontWeight: FontWeight.w800);

    TableRow row(List<String> cells, TextStyle? style, {bool top = false}) {
      return TableRow(
        decoration: BoxDecoration(
          border: Border(
            top:
                top
                    ? const BorderSide(color: AppColors.outline)
                    : BorderSide.none,
            bottom: const BorderSide(color: AppColors.outlineSoft),
          ),
        ),
        children: [
          for (var i = 0; i < cells.length; i++)
            Padding(
              padding: EdgeInsets.fromLTRB(i == 0 ? 0 : 12, 10, 0, 10),
              child: Text(
                cells[i],
                style: style,
                textAlign: i == 0 ? TextAlign.left : TextAlign.right,
              ),
            ),
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, c) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: c.maxWidth),
            child: Table(
              columnWidths: {
                0: const MaxColumnWidth(
                  IntrinsicColumnWidth(),
                  FlexColumnWidth(),
                ),
                for (var i = 1; i < columns.length; i++)
                  i: const IntrinsicColumnWidth(),
              },
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                row(columns, head),
                for (final r in rows) row(r, base),
                if (footer != null) row(footer!, bold, top: true),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Efsane öğesi: renkli işaret + metin (metin hiçbir zaman seri renginde
/// değil). [onTap] verilirse seriyi aç/kapat düğmesi gibi davranır.
///
/// Düğme olsun olmasın her öğe aynı kutuyu kullanır (48dp yükseklik, 6px
/// yatay iç boşluk, ortalanmış içerik); böylece yan yana duran sabit ve
/// dokunulabilir öğeler aynı satırda hizalanır. Kutunun sol iç boşluğunu
/// başlıkla hizalamak için [LegendRow] kullanın.
class LegendItem extends StatelessWidget {
  const LegendItem({
    super.key,
    required this.color,
    required this.label,
    this.enabled = true,
    this.onTap,
  });

  final Color color;
  final String label;
  final bool enabled;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 12,
          height: 12,
          decoration: BoxDecoration(
            color: enabled ? color : AppColors.transparent,
            borderRadius: BorderRadius.circular(3),
            border:
                enabled
                    ? null
                    : Border.all(color: AppColors.outline, width: 1.5),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: enabled ? AppColors.textSecondary : AppColors.textMuted,
            decoration: enabled ? null : TextDecoration.lineThrough,
          ),
        ),
      ],
    );
    final box = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _height),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: inset),
        child: Center(widthFactor: 1, child: content),
      ),
    );
    if (onTap == null) return box;
    return Semantics(
      button: true,
      toggled: enabled,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: box,
      ),
    );
  }

  static const double _height = 48;

  /// Kutunun yatay iç boşluğu.
  static const double inset = 6;
}

/// Efsane öğelerini tek satırda (sığmazsa temiz alt satırlarda) dizer;
/// öğelerin iç boşluğunu telafi ederek ilk işareti kart başlığıyla hizalar.
class LegendRow extends StatelessWidget {
  const LegendRow({super.key, required this.items});

  final List<LegendItem> items;

  @override
  Widget build(BuildContext context) {
    return Transform.translate(
      offset: const Offset(-LegendItem.inset, 0),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: items,
      ),
    );
  }
}

/// Grafik ipucu kutusu: değer önde (kalın), etiket arkada.
class ChartTooltip extends StatelessWidget {
  const ChartTooltip({super.key, required this.value, this.lines = const []});

  final String value;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: AppColors.ink,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: const TextStyle(
                    color: AppColors.onDark,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                for (final l in lines)
                  Text(
                    l,
                    style: const TextStyle(
                      color: AppColors.onDarkMuted,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// İpucunu işaretin üstüne (sığmazsa altına) yerleştirir, kenarlarda
/// taşmayı engeller.
class TooltipLayoutDelegate extends SingleChildLayoutDelegate {
  TooltipLayoutDelegate({required this.anchorTop, required this.anchorBottom});

  /// İşaretin üst orta noktası.
  final Offset anchorTop;

  /// İşaretin alt orta noktası (üstte yer yoksa ipucu buraya iner).
  final Offset anchorBottom;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxX = math.max(0.0, size.width - childSize.width);
    final x = (anchorTop.dx - childSize.width / 2).clamp(0.0, maxX);
    var y = anchorTop.dy - childSize.height - 8;
    if (y < 0) y = anchorBottom.dy + 8;
    final maxY = math.max(0.0, size.height - childSize.height);
    return Offset(x, y.clamp(0.0, maxY));
  }

  @override
  bool shouldRelayout(TooltipLayoutDelegate oldDelegate) =>
      oldDelegate.anchorTop != anchorTop ||
      oldDelegate.anchorBottom != anchorBottom;
}

/// Eksen için "yuvarlak" ölçek (TL cinsinden).
class NiceScale {
  const NiceScale._(this.max, this.ticks);

  factory NiceScale.of(double maxValue, {int targetTicks = 4}) {
    if (maxValue <= 0) {
      return const NiceScale._(1000, [0, 500, 1000]);
    }
    final raw = maxValue / targetTicks;
    final mag = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final norm = raw / mag;
    final double stepNorm;
    if (norm <= 1) {
      stepNorm = 1;
    } else if (norm <= 2) {
      stepNorm = 2;
    } else if (norm <= 2.5) {
      stepNorm = 2.5;
    } else if (norm <= 5) {
      stepNorm = 5;
    } else {
      stepNorm = 10;
    }
    final step = stepNorm * mag;
    final top = (maxValue / step).ceil() * step;
    final ticks = <double>[];
    for (var v = 0.0; v <= top + step * 0.01; v += step) {
      ticks.add(v);
    }
    return NiceScale._(top, ticks);
  }

  final double max;
  final List<double> ticks;
}

/// Satış olan ilk..son saat, ±1 saat pay, en az [minSpan] saat.
({int from, int to}) activeHourWindow(
  List<int> perHour, {
  int minSpan = 8,
  int emptyFrom = 10,
  int emptyTo = 23,
}) {
  final first = perHour.indexWhere((v) => v > 0);
  if (first < 0) return (from: emptyFrom, to: emptyTo);
  final last = perHour.lastIndexWhere((v) => v > 0);
  var from = math.max(0, first - 1);
  var to = math.min(23, last + 1);
  while (to - from + 1 < minSpan && (from > 0 || to < 23)) {
    if (from > 0) from--;
    if (to - from + 1 < minSpan && to < 23) to++;
  }
  return (from: from, to: to);
}

/// Önceki döneme göre değişim rozeti (▲/▼ + yüzde). Renk tek başına
/// anlam taşımaz: ok simgesi her zaman yanında.
class DeltaBadge extends StatelessWidget {
  const DeltaBadge({
    super.key,
    required this.current,
    required this.previous,
    this.pill = true,
    this.higherIsBetter = true,
  });

  final int current;
  final int previous;

  /// true: dolgulu kapsül (koyu zemin için); false: yalnızca simge + metin.
  final bool pill;
  final bool higherIsBetter;

  @override
  Widget build(BuildContext context) {
    final diff = current - previous;
    final IconData icon;
    final String text;
    final Color fg;
    final Color bg;
    final String semantic;
    if (previous == 0) {
      icon = Icons.fiber_new_outlined;
      text = 'yeni';
      fg = pill ? AppColors.ink : AppColors.textSecondary;
      bg = AppColors.surfaceMuted;
      semantic = 'Önceki dönemde veri yok';
    } else if (diff == 0) {
      icon = Icons.remove_rounded;
      text = '%0';
      fg = pill ? AppColors.ink : AppColors.textSecondary;
      bg = AppColors.surfaceMuted;
      semantic = 'Değişim yok';
    } else {
      final up = diff > 0;
      final good = up == higherIsBetter;
      icon = up ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded;
      text = formatPercent(diff.abs() / previous);
      if (pill) {
        fg = good ? AppColors.onSuccessContainer : AppColors.onErrorContainer;
        bg = good ? AppColors.successContainer : AppColors.errorContainer;
      } else {
        fg = good ? AppColors.success : AppColors.error;
        bg = AppColors.transparent;
      }
      semantic = up ? '$text artış' : '$text düşüş';
    }

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: pill ? 16 : 14, color: fg),
        const SizedBox(width: 2),
        Text(
          text,
          style: TextStyle(
            color: fg,
            fontSize: pill ? 14 : 12.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );

    return Semantics(
      label: semantic,
      excludeSemantics: true,
      child:
          pill
              ? DecoratedBox(
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  child: content,
                ),
              )
              : content,
    );
  }
}

/// Boş durum metni.
class ReportEmpty extends StatelessWidget {
  const ReportEmpty({super.key, required this.message, this.icon});

  final String message;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 20),
      child: Column(
        children: [
          Icon(
            icon ?? Icons.insights_outlined,
            color: AppColors.textMuted,
            size: 28,
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}
