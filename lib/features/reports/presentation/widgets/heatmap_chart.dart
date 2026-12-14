import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/format/money.dart';
import '../../../../core/theme/app_theme.dart';
import 'report_card.dart';
import 'report_formatting.dart';

/// Gün × saat yoğunluk haritası (adisyon sayısı).
///
/// Sıralı tek ton (AppColors.heatScale, açıktan koyuya), 2px yüzey boşluğu,
/// ölçek efsanesi; hücreye dokun/üzerine gel → "Salı 20:00 · 14 adisyon".
class HeatmapChart extends StatefulWidget {
  const HeatmapChart({
    super.key,
    required this.heat,
    required this.fromHour,
    required this.toHour,
    this.tooltipSuffix,
  });

  /// [gün 0..6][saat 0..23].
  final List<List<int>> heat;
  final int fromHour;
  final int toHour;

  /// İpucuna eklenecek açıklama (ör. "ay boyunca").
  final String? tooltipSuffix;

  /// 0 → ilk ton; diğerleri en yoğuna oranla 1..6.
  static int binOf(int v, int max) {
    if (v <= 0 || max <= 0) return 0;
    final steps = AppColors.heatScale.length - 1;
    return (v / max * steps).ceil().clamp(1, steps);
  }

  @override
  State<HeatmapChart> createState() => _HeatmapChartState();
}

class _HeatmapChartState extends State<HeatmapChart> {
  static const double _labelWidth = 34;
  static const double _headerHeight = 22;
  static const double _gap = 2;

  /// Telefonda 16px: tipik 10–23 penceresi (15 sütun) 360px'e kaydırmasız
  /// sığar. Daha geniş pencerede yatay kayar ve en yoğun saate açılır.
  static const double _minCellNarrow = 16;
  static const double _minCellWide = 20;

  ({int row, int col})? _active;
  bool _pinned = false;

  final ScrollController _scroll = ScrollController();

  /// En yoğun saate otomatik kaydırmanın yapıldığı pencere ("from-to").
  /// Canlı güncellemelerde kullanıcının kaydırması bozulmasın diye pencere
  /// değişmedikçe tekrar kaydırılmaz.
  String? _autoScrolledFor;

  int get _cols => widget.toHour - widget.fromHour + 1;

  @override
  void didUpdateWidget(covariant HeatmapChart oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Pencere daralırsa seçili hücre dışarıda kalmasın.
    final a = _active;
    if (a != null && a.col >= _cols) {
      _active = null;
      _pinned = false;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Penceredeki en yoğun saatin sütunu (tüm günlerin toplamı); veri yoksa null.
  int? get _busiestCol {
    var best = -1;
    var bestSum = 0;
    for (var c = 0; c < _cols; c++) {
      var sum = 0;
      for (final row in widget.heat) {
        sum += row[widget.fromHour + c];
      }
      if (sum > bestSum) {
        bestSum = sum;
        best = c;
      }
    }
    return best < 0 ? null : best;
  }

  /// Izgara sığmıyorsa ilk gösterimde en yoğun saati ortaya getirir.
  void _scrollToBusiest(double cellW, double viewport) {
    final key = '${widget.fromHour}-${widget.toHour}';
    if (_autoScrolledFor == key) return;
    _autoScrolledFor = key;
    final col = _busiestCol;
    if (col == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final target = cellW * (col + 0.5) - viewport / 2;
      _scroll.jumpTo(target.clamp(0.0, _scroll.position.maxScrollExtent));
    });
  }

  int get _max {
    var m = 0;
    for (final row in widget.heat) {
      for (var h = widget.fromHour; h <= widget.toHour; h++) {
        m = math.max(m, row[h]);
      }
    }
    return m;
  }

  ({int row, int col})? _cellAt(Offset p, double cellW, double cellH) {
    final y = p.dy - _headerHeight;
    if (y < 0) return null;
    final row = (y / cellH).floor();
    final col = (p.dx / cellW).floor();
    if (row < 0 || row > 6 || col < 0 || col >= _cols) return null;
    return (row: row, col: col);
  }

  @override
  Widget build(BuildContext context) {
    final max = _max;
    final narrow = MediaQuery.sizeOf(context).width < 760;
    final cellH = narrow ? 28.0 : 32.0;
    final minCell = narrow ? _minCellNarrow : _minCellWide;
    final gridHeight = _headerHeight + cellH * 7;
    final base = Theme.of(context).textTheme.bodySmall ?? const TextStyle();
    final labelStyle = base.copyWith(
      color: AppColors.textSecondary,
      fontSize: 11,
      fontWeight: FontWeight.w600,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, c) {
            final avail = math.max(0.0, c.maxWidth - _labelWidth);
            final cellW = math.max(minCell, avail / _cols);
            final gridWidth = cellW * _cols;
            final scrolls = gridWidth > avail + 0.5;
            if (scrolls) _scrollToBusiest(cellW, avail);

            final grid = SizedBox(
              width: gridWidth,
              height: gridHeight,
              child: _buildGrid(cellW, cellH, max, labelStyle),
            );

            return SizedBox(
              height: gridHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(
                    width: _labelWidth,
                    child: CustomPaint(
                      painter: _RowLabelPainter(
                        headerHeight: _headerHeight,
                        cellH: cellH,
                        style: labelStyle,
                      ),
                    ),
                  ),
                  Expanded(
                    child:
                        scrolls
                            ? SingleChildScrollView(
                              controller: _scroll,
                              scrollDirection: Axis.horizontal,
                              child: grid,
                            )
                            : grid,
                  ),
                ],
              ),
            );
          },
        ),
        const SizedBox(height: 12),
        _ScaleLegend(max: max),
      ],
    );
  }

  Widget _buildGrid(double cellW, double cellH, int max, TextStyle labelStyle) {
    Widget? tooltip;
    final a = _active;
    if (a != null) {
      final hour = widget.fromHour + a.col;
      final v = widget.heat[a.row][hour];
      final cx = cellW * (a.col + 0.5);
      final top = _headerHeight + cellH * a.row;
      tooltip = Positioned.fill(
        child: CustomSingleChildLayout(
          delegate: TooltipLayoutDelegate(
            anchorTop: Offset(cx, top),
            anchorBottom: Offset(cx, top + cellH),
          ),
          child: ChartTooltip(
            value: '${formatInt(v)} adisyon',
            lines: [
              '${trWeekdays[a.row]} ${hourLabel(hour)}',
              if (widget.tooltipSuffix != null) widget.tooltipSuffix!,
            ],
          ),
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
          final cell = _cellAt(e.localPosition, cellW, cellH);
          if (cell != _active) setState(() => _active = cell);
        },
        onExit: (_) {
          if (!_pinned && _active != null) setState(() => _active = null);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (e) {
            final cell = _cellAt(e.localPosition, cellW, cellH);
            setState(() {
              if (cell == null || (_pinned && cell == _active)) {
                _active = null;
                _pinned = false;
              } else {
                _active = cell;
                _pinned = true;
              }
            });
          },
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _HeatPainter(
                    heat: widget.heat,
                    fromHour: widget.fromHour,
                    cols: _cols,
                    max: max,
                    cellW: cellW,
                    cellH: cellH,
                    headerHeight: _headerHeight,
                    gap: _gap,
                    active: _active,
                    labelStyle: labelStyle,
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

class _RowLabelPainter extends CustomPainter {
  _RowLabelPainter({
    required this.headerHeight,
    required this.cellH,
    required this.style,
  });

  final double headerHeight;
  final double cellH;
  final TextStyle style;

  @override
  void paint(Canvas canvas, Size size) {
    for (var r = 0; r < 7; r++) {
      final tp = TextPainter(
        text: TextSpan(text: trWeekdaysShort[r], style: style),
        textDirection: TextDirection.ltr,
        maxLines: 1,
      )..layout(maxWidth: size.width - 6);
      final cy = headerHeight + cellH * (r + 0.5);
      tp.paint(canvas, Offset(size.width - 8 - tp.width, cy - tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(_RowLabelPainter old) =>
      old.cellH != cellH || old.style != style;
}

class _HeatPainter extends CustomPainter {
  _HeatPainter({
    required this.heat,
    required this.fromHour,
    required this.cols,
    required this.max,
    required this.cellW,
    required this.cellH,
    required this.headerHeight,
    required this.gap,
    required this.active,
    required this.labelStyle,
  });

  final List<List<int>> heat;
  final int fromHour;
  final int cols;
  final int max;
  final double cellW;
  final double cellH;
  final double headerHeight;
  final double gap;
  final ({int row, int col})? active;
  final TextStyle labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (var r = 0; r < 7; r++) {
      for (var c = 0; c < cols; c++) {
        final v = heat[r][fromHour + c];
        paint.color = AppColors.heatScale[HeatmapChart.binOf(v, max)];
        final rect = Rect.fromLTWH(
          c * cellW + gap / 2,
          headerHeight + r * cellH + gap / 2,
          cellW - gap,
          cellH - gap,
        );
        canvas.drawRRect(
          RRect.fromRectAndRadius(rect, const Radius.circular(3)),
          paint,
        );
      }
    }

    // Seçili hücre: koyu halka (vurgu durumu).
    final a = active;
    if (a != null) {
      final rect = Rect.fromLTWH(
        a.col * cellW + gap / 2,
        headerHeight + a.row * cellH + gap / 2,
        cellW - gap,
        cellH - gap,
      ).deflate(1);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(3)),
        Paint()
          ..color = AppColors.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }

    // Saat başlıkları: sığdığı kadar sık.
    final sample = TextPainter(
      text: TextSpan(text: '00', style: labelStyle),
      textDirection: TextDirection.ltr,
    )..layout();
    final every = math.max(1, ((sample.width + 8) / cellW).ceil());
    for (var c = 0; c < cols; c++) {
      if (c % every != 0) continue;
      final tp = TextPainter(
        text: TextSpan(text: twoDigits(fromHour + c), style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      final cx = cellW * (c + 0.5);
      final x =
          (cx - tp.width / 2)
              .clamp(0.0, math.max(0.0, size.width - tp.width))
              .toDouble();
      tp.paint(canvas, Offset(x, (headerHeight - tp.height) / 2 - 2));
    }
  }

  @override
  bool shouldRepaint(_HeatPainter old) =>
      old.heat != heat ||
      old.fromHour != fromHour ||
      old.cols != cols ||
      old.max != max ||
      old.cellW != cellW ||
      old.cellH != cellH ||
      old.active != active;
}

class _ScaleLegend extends StatelessWidget {
  const _ScaleLegend({required this.max});

  final int max;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(
      fontSize: 12,
      color: AppColors.textSecondary,
      fontWeight: FontWeight.w600,
    );
    final steps = AppColors.heatScale.length - 1;
    String rangeOf(int bin) {
      if (bin == 0) return '0';
      final lo = ((bin - 1) * max / steps).floor() + 1;
      final hi = (bin * max / steps).floor();
      return lo >= hi ? formatInt(hi) : '${formatInt(lo)}–${formatInt(hi)}';
    }

    return Semantics(
      label:
          'Renk ölçeği: açık ton az, koyu ton çok adisyon. En yoğun hücre '
          '${formatInt(max)} adisyon.',
      excludeSemantics: true,
      // İki blok: ölçek (Az ▮▮▮ Çok) ve en yoğun değer. Dar ekranda ikinci
      // blok alt satıra temiz iner (başta ayraç işareti kalmaz).
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 16,
        runSpacing: 6,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Az', style: style),
              const SizedBox(width: 8),
              for (var i = 0; i < AppColors.heatScale.length; i++)
                Tooltip(
                  message: '${rangeOf(i)} adisyon',
                  child: Container(
                    width: 18,
                    height: 12,
                    margin: EdgeInsets.only(
                      right: i < AppColors.heatScale.length - 1 ? 2 : 0,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.heatScale[i],
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              const SizedBox(width: 8),
              const Text('Çok', style: style),
            ],
          ),
          Text('En yoğun: ${formatInt(max)} adisyon', style: style),
        ],
      ),
    );
  }
}
