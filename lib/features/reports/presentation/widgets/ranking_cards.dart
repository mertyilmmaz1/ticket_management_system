import 'package:flutter/material.dart';

import '../../../../core/format/money.dart';
import '../../../../data/models/sales_report.dart';
import 'ranked_bars.dart';
import 'report_card.dart';
import 'report_formatting.dart';

/// En çok satan ürünler: ilk 10, Tutar / Adet sıralaması, "Tümünü göster".
class ProductsCard extends StatefulWidget {
  const ProductsCard({super.key, required this.report});

  final SalesReport report;

  @override
  State<ProductsCard> createState() => _ProductsCardState();
}

class _ProductsCardState extends State<ProductsCard> {
  static const int _top = 10;
  bool _byQuantity = false;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final r = widget.report;
    final products =
        _byQuantity
            ? ([...r.products]..sort((a, b) {
              final c = b.quantity.compareTo(a.quantity);
              return c != 0 ? c : b.amountKurus.compareTo(a.amountKurus);
            }))
            : r.products;
    final visible = _expanded ? products : products.take(_top).toList();

    String share(ProductSale p) =>
        r.revenueKurus > 0
            ? formatPercent(p.amountKurus / r.revenueKurus)
            : '–';

    return ReportCard(
      title: 'En çok satan ürünler',
      subtitle:
          '${formatInt(products.length)} çeşit · ${formatInt(r.itemCount)} adet',
      toolbar:
          products.isEmpty
              ? null
              : Align(
                alignment: Alignment.centerLeft,
                child: SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('Tutar')),
                    ButtonSegment(value: true, label: Text('Adet')),
                  ],
                  selected: {_byQuantity},
                  showSelectedIcon: false,
                  style: const ButtonStyle(
                    minimumSize: WidgetStatePropertyAll(Size(72, 48)),
                    visualDensity: VisualDensity.compact,
                  ),
                  onSelectionChanged:
                      (s) => setState(() => _byQuantity = s.first),
                ),
              ),
      footer:
          products.length > _top
              ? ShowAllButton(
                expanded: _expanded,
                total: products.length,
                onPressed: () => setState(() => _expanded = !_expanded),
              )
              : null,
      child:
          products.isEmpty
              ? const ReportEmpty(
                message: 'Bu dönemde ürün satışı yok.',
                icon: Icons.restaurant_outlined,
              )
              : RankedBarList(
                items: [
                  for (final p in visible)
                    RankedItem(
                      label: p.name,
                      barValue: _byQuantity ? p.quantity : p.amountKurus,
                      valueText:
                          _byQuantity
                              ? '${formatInt(p.quantity)} adet'
                              : formatKurus(p.amountKurus),
                      secondaryText:
                          _byQuantity
                              ? formatKurus(p.amountKurus)
                              : '${formatInt(p.quantity)} adet · ${share(p)}',
                    ),
                ],
              ),
    );
  }
}

/// Kategori dağılımı (SalesReport.categoryBreakdown).
class CategoryCard extends StatelessWidget {
  const CategoryCard({
    super.key,
    required this.report,
    required this.categories,
  });

  final SalesReport report;

  /// null → ürün/kategori listesi henüz yüklenmedi.
  final List<ProductSale>? categories;

  @override
  Widget build(BuildContext context) {
    final list = categories;
    final r = report;
    return ReportCard(
      title: 'Kategori dağılımı',
      subtitle: 'Kategoriye göre satış',
      child:
          list == null
              ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(
                  child: SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              )
              : list.isEmpty
              ? const ReportEmpty(message: 'Bu dönemde satış yok.')
              : RankedBarList(
                showRank: false,
                items: [
                  for (final c in list)
                    RankedItem(
                      label: c.name,
                      barValue: c.amountKurus,
                      valueText: formatKurus(c.amountKurus),
                      secondaryText:
                          '${formatInt(c.quantity)} adet · '
                          '${r.revenueKurus > 0 ? formatPercent(c.amountKurus / r.revenueKurus) : '–'}',
                    ),
                ],
              ),
    );
  }
}

/// Masa performansı: ciroya göre masalar ve paket slotları.
class TablesCard extends StatefulWidget {
  const TablesCard({super.key, required this.report, required this.names});

  final SalesReport report;
  final ReportNames names;

  @override
  State<TablesCard> createState() => _TablesCardState();
}

class _TablesCardState extends State<TablesCard> {
  static const int _top = 8;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final tables = widget.report.tables;
    final visible = _expanded ? tables : tables.take(_top).toList();
    return ReportCard(
      title: 'Masa performansı',
      subtitle: 'Ciroya göre masa ve paketler',
      footer:
          tables.length > _top
              ? ShowAllButton(
                expanded: _expanded,
                total: tables.length,
                onPressed: () => setState(() => _expanded = !_expanded),
              )
              : null,
      child:
          tables.isEmpty
              ? const ReportEmpty(
                message: 'Bu dönemde kapanan adisyon yok.',
                icon: Icons.table_restaurant_outlined,
              )
              : RankedBarList(
                items: [
                  for (final t in visible)
                    RankedItem(
                      label: widget.names.tableName(
                        t.tableId,
                        isPackage: t.isPackage,
                      ),
                      barValue: t.amountKurus,
                      valueText: formatKurus(t.amountKurus),
                      secondaryText: '${formatInt(t.orderCount)} adisyon',
                    ),
                ],
              ),
    );
  }
}
