import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/format/money.dart';
import '../../../../core/theme/app_theme.dart';
import 'report_card.dart';

/// Sütun grafiğinin bir noktası (tutarlar kuruş).
class ColumnDatum {
  const ColumnDatum({
    required this.axisLabel,
    required this.tooltipTitle,
    required this.kurus,
    required this.orders,
    this.ghostKurus,
  });

  /// X ekseni etiketi (çok satırlı olabilir: "Pzt\n8").
  final String axisLabel;

  /// İpucunda değerin altında görünen etiket.
  final String tooltipTitle;
  final int kurus;
  final int orders;

  /// Önceki dönemin karşılığı (soluk "hayalet" sütun).
  final int? ghostKurus;
}

/// Özel çizimli sütun grafiği.
///
///  - Sütun ≤ 24px, veri ucu 4px yuvarlak, taban kare; tek taban çizgisi.
///  - 1px düz, silik ızgara; eksen etiketleri formatTLCompact.
///  - Yalnızca en yüksek sütuna değer etiketi.
///  - Dokun (telefon) / üzerine gel (web) → ipucu. İsabet alanı tüm dilim.
///  - Dar ekranda [minSlotWidth] altına inmez; kart içinde yatay kayar.
class ColumnChart extends StatefulWidget {
  const ColumnChart({
    super.key,
    required this.data,
    this.showGhost = false,
    this.ghostLabel = 'Önceki dönem',
    this.height = 240,
    this.minSlotWidth = 22,
    this.semanticLabel,
  });

  final List<ColumnDatum> data;
  final bool showGhost;
  final String ghostLabel;
  final double height;
  final double minSlotWidth;
  final String? semanticLabel;

  @override
  State<ColumnChart> createState() => _ColumnChartState();
}

class _ColumnChartState extends State<ColumnChart> {
  static const double _axisWidth = 56;
  static const double _topPad = 24;
  static const double _bottomBand = 40;

  int? _active;
  bool _pinned = false;

  @override
  void didUpdateWidget(covariant ColumnChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_active != null && _active! >= widget.data.length) {
      _active = null;
      _pinned = false;
    }
  }

  double get _maxTl {
    var m = 0;
    for (final d in widget.data) {
      m = math.max(m, d.kurus);
      if (widget.showGhost) m = math.max(m, d.ghostKurus ?? 0);
    }
    return m / 100.0;
  }

  int _indexAt(double dx, double plotWidth) {
    final n = widget.data.length;
    final slot = plotWidth / n;
    return (dx / slot).floor().clamp(0, n - 1);
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    if (data.isEmpty) return SizedBox(height: widget.height);
    final scale = NiceScale.of(_maxTl);
    final baseStyle =
        Theme.of(context).textTheme.bodySmall ?? const TextStyle();

    return Semantics(
      label: widget.semanticLabel,
      child: LayoutBuilder(
        builder: (context, c) {
          final avail = math.max(0.0, c.maxWidth - _axisWidth);
          final needed = data.length * widget.minSlotWidth;
          final plotWidth = math.max(avail, needed);
          final scrolls = plotWidth > avail + 0.5;

          final plot = SizedBox(
            width: plotWidth,
            height: widget.height,
            child: _buildPlot(plotWidth, scale, baseStyle),
          );

          return SizedBox(
            height: widget.height,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: _axisWidth,
                  child: CustomPaint(
                    painter: _YAxisPainter(
                      scale: scale,
                      topPad: _topPad,
                      bottomBand: _bottomBand,
                      style: baseStyle.copyWith(
                        color: AppColors.textSecondary,
                        fontSize: 11,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child:
                      scrolls
                          ? SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: plot,
                          )
                          : plot,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildPlot(double plotWidth, NiceScale scale, TextStyle baseStyle) {
    final data = widget.data;
    final n = data.length;
    final slot = plotWidth / n;
    final plotTop = _topPad;
    final plotBottom = widget.height - _bottomBand;
    final plotH = plotBottom - plotTop;
    double yOf(int kurus) => plotBottom - (kurus / 100.0) / scale.max * plotH;

    var maxIndex = -1;
    var maxKurus = 0;
    for (var i = 0; i < n; i++) {
      if (data[i].kurus > maxKurus) {
        maxKurus = data[i].kurus;
        maxIndex = i;
      }
    }

    Widget? tooltip;
    final a = _active;
    if (a != null && a < n) {
      final d = data[a];
      final cx = slot * (a + 0.5);
      var topKurus = d.kurus;
      if (widget.showGhost) topKurus = math.max(topKurus, d.ghostKurus ?? 0);
      final top = yOf(topKurus);
      final lines = <String>[
        d.tooltipTitle,
        '${formatInt(d.orders)} adisyon',
        if (widget.showGhost && d.ghostKurus != null)
          '${widget.ghostLabel}: ${formatKurus(d.ghostKurus!)}',
      ];
      tooltip = Positioned.fill(
        child: CustomSingleChildLayout(
          delegate: TooltipLayoutDelegate(
            anchorTop: Offset(cx, top),
            anchorBottom: Offset(cx, plotBottom),
          ),
          child: ChartTooltip(value: formatKurus(d.kurus), lines: lines),
        ),
      );
    }

    return TapRegion(
      onTapOutside: (_) {
        if (_pinned) {
          setState(() {
            _active = null;
            _pinned = false;
          });
        }
      },
      child: MouseRegion(
        onHover: (e) {
          if (_pinned) return;
          final i = _indexAt(e.localPosition.dx, plotWidth);
          if (i != _active) setState(() => _active = i);
        },
        onExit: (_) {
          if (!_pinned && _active != null) setState(() => _active = null);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (e) {
            final i = _indexAt(e.localPosition.dx, plotWidth);
            setState(() {
              if (_pinned && _active == i) {
                _active = null;
                _pinned = false;
              } else {
                _active = i;
                _pinned = true;
              }
            });
          },
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _ColumnsPainter(
                    data: data,
                    scale: scale,
                    showGhost: widget.showGhost,
                    active: _active,
                    maxIndex: maxIndex,
                    topPad: plotTop,
                    bottomBand: _bottomBand,
                    labelStyle: baseStyle.copyWith(
                      color: AppColors.textSecondary,
                      fontSize: 11,
                      height: 1.2,
                    ),
                    valueStyle: baseStyle.copyWith(
                      color: AppColors.textPrimary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              if (tooltip != null) tooltip,
            ],
          ),
        ),
      ),
    );
  }
}

class _YAxisPainter extends CustomPainter {
  _YAxisPainter({
    required this.scale,
    required this.topPad,
    required this.bottomBand,
    required this.style,
  });

  final NiceScale scale;
  final double topPad;
  final double bottomBand;
  final TextStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    final plotBottom = size.height - bottomBand;
    final plotH = plotBottom - topPad;
    for (final t in scale.ticks) {
      final y = plotBottom - t / scale.max * plotH;
      final tp = TextPainter(
        text: TextSpan(text: formatTLCompact(t), style: style),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: size.width - 6);
      tp.paint(canvas, Offset(size.width - 6 - tp.width, y - tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(_YAxisPainter old) =>
      old.scale.max != scale.max || old.style != style;
}

class _ColumnsPainter extends CustomPainter {
  _ColumnsPainter({
    required this.data,
    required this.scale,
    required this.showGhost,
    required this.active,
    required this.maxIndex,
    required this.topPad,
    required this.bottomBand,
    required this.labelStyle,
    required this.valueStyle,
  });

  final List<ColumnDatum> data;
  final NiceScale scale;
  final bool showGhost;
  final int? active;
  final int maxIndex;
  final double topPad;
  final double bottomBand;
  final TextStyle labelStyle;
  final TextStyle valueStyle;

  static const double _radius = 4;
  static const double _maxBar = 24;

  @override
  void paint(Canvas canvas, Size size) {
    final n = data.length;
    if (n == 0) return;
    final w = size.width;
    final plotBottom = size.height - bottomBand;
    final plotH = plotBottom - topPad;
    double yOf(int kurus) => plotBottom - (kurus / 100.0) / scale.max * plotH;

    // Izgara: 1px düz, silik. Taban ayrı ve tek.
    final grid =
        Paint()
          ..color = AppColors.chartGrid
          ..strokeWidth = 1;
    for (final t in scale.ticks) {
      if (t == 0) continue;
      final y = (plotBottom - t / scale.max * plotH).roundToDouble() + 0.5;
      canvas.drawLine(Offset(0, y), Offset(w, y), grid);
    }

    final slot = w / n;
    final outer = math.min(_maxBar, slot * (showGhost ? 0.74 : 0.62));
    final inner = showGhost ? math.max(4.0, outer * 0.56) : outer;

    final ghostPaint = Paint()..color = AppColors.chartMuted;
    final barPaint = Paint()..color = AppColors.chartPrimary;
    final activePaint = Paint()..color = AppColors.primaryText;

    void column(double cx, double width, int kurus, Paint paint) {
      if (kurus <= 0) return;
      var top = yOf(kurus);
      if (plotBottom - top < 2) top = plotBottom - 2;
      final r = math.min(_radius, math.min(width / 2, plotBottom - top));
      final rect = Rect.fromLTRB(
        cx - width / 2,
        top,
        cx + width / 2,
        plotBottom,
      );
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          rect,
          topLeft: Radius.circular(r),
          topRight: Radius.circular(r),
        ),
        paint,
      );
    }

    for (var i = 0; i < n; i++) {
      final cx = slot * (i + 0.5);
      final d = data[i];
      if (showGhost) column(cx, outer, d.ghostKurus ?? 0, ghostPaint);
      column(cx, inner, d.kurus, i == active ? activePaint : barPaint);
    }

    // Taban çizgisi.
    final base =
        Paint()
          ..color = AppColors.outline
          ..strokeWidth = 1;
    final by = plotBottom.roundToDouble() + 0.5;
    canvas.drawLine(Offset(0, by), Offset(w, by), base);

    // Seçici doğrudan etiket: yalnızca en yüksek sütun (ipucu açık değilken).
    if (maxIndex >= 0 && active == null) {
      final d = data[maxIndex];
      var topKurus = d.kurus;
      if (showGhost) topKurus = math.max(topKurus, d.ghostKurus ?? 0);
      final tp = TextPainter(
        text: TextSpan(
          text: formatTLCompact(d.kurus / 100.0),
          style: valueStyle,
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout();
      final cx = slot * (maxIndex + 0.5);
      final x =
          (cx - tp.width / 2)
              .clamp(0.0, math.max(0.0, w - tp.width))
              .toDouble();
      final y = math.max(0.0, yOf(topKurus) - tp.height - 4);
      tp.paint(canvas, Offset(x, y));
    }

    // X etiketleri: sığdığı kadar sık.
    final painters = [
      for (final d in data)
        TextPainter(
          text: TextSpan(text: d.axisLabel, style: labelStyle),
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.center,
          maxLines: 2,
        )..layout(),
    ];
    var widest = 0.0;
    for (final p in painters) {
      widest = math.max(widest, p.width);
    }
    final every = math.max(1, ((widest + 6) / slot).ceil());
    for (var i = 0; i < n; i++) {
      if (i % every != 0) continue;
      final p = painters[i];
      final cx = slot * (i + 0.5);
      final x =
          (cx - p.width / 2).clamp(0.0, math.max(0.0, w - p.width)).toDouble();
      p.paint(canvas, Offset(x, plotBottom + 6));
    }
  }

  @override
  bool shouldRepaint(_ColumnsPainter old) =>
      old.data != data ||
      old.scale.max != scale.max ||
      old.showGhost != showGhost ||
      old.active != active ||
      old.maxIndex != maxIndex ||
      old.labelStyle != labelStyle;
}
