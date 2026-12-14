import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/constants.dart';
import '../../../core/errors/user_message.dart';
import '../../../core/format/money.dart';
import '../../../core/providers/app_providers.dart';
import '../../../core/responsive/responsive.dart';
import '../../../core/router/app_router.dart';
import '../../../core/theme/app_theme.dart';
import '../../../data/models/order_item_model.dart';
import '../../../data/models/order_model.dart';
import '../../../data/models/order_payment_model.dart';
import '../../../data/repositories/order_repository.dart'
    show OrderException, OrderRepository, PartialPaymentResult;

/// Hesap / tahsilat ekranı (para açısından kritik).
///
/// Kurallar:
///  - Sipariş canlı stream ile dinlenir; başka cihazdaki tahsilat, ürün
///    değişikliği, kapatma ve iptal anında görünür.
///  - "Hesabı X ile Kapat" / "Tüm Hesabı Kapat" → [OrderRepository.closeOrder]:
///    kalan PARA (Σ kalem − Σ tahsilat) ekranda gösterilen tutarla
///    (`expectedAmount`) gönderilir. Arada hesap değiştiyse hiçbir şey
///    yazılmaz ve kasiyer uyarılır.
///  - Seçili kalemler → recordPartialPayment; alınan = min(seçili, kalan).
///    Ekranda görülen kalan da (`expectedRemaining`) gönderilir.
///  - Manuel tutar → recordAmountPayment; Türkçe biçimle ayrıştırılır ve
///    kuruş bazında doğrulanır.
///  - İşlem sürerken ödeme yöntemi, seçimler, geri tuşu ve tüm aksiyonlar
///    kilitlidir (çift tahsilat olmasın).
///  - Sonucu belirsiz hatada (bağlantı / zaman aşımı) seçimler ve tutar
///    temizlenir; kasiyer tahsilat listesini kontrol edip yeniden seçer.
///  - Kalan ₺0 olan açık adisyon (kalemsiz ama tahsilatlı eski kayıt, ₺0
///    ikram, tahsilatı toplamı aşan eski kayıt, tamamı tahsil edilmiş ama
///    açık kalmış): durumu anlatan bant + tek kapatma butonu (yeni tahsilat
///    alınmaz, expectedAmount 0).
///  - Tutarlar ve ödeme yöntemi butonlarda "…" ile kesilmez.
class CloseCheckPage extends ConsumerStatefulWidget {
  const CloseCheckPage({
    super.key,
    required this.orderId,
    required this.total,
    this.tableName = '',
  });

  final String orderId;

  /// Adisyon ekranında görünen toplam (sayfa açılırken). Kayıtlı toplamdan
  /// farklıysa (bekleyen yazma ya da başka cihaz değişikliği) uyarı gösterilir.
  final double total;
  final String tableName;

  @override
  ConsumerState<CloseCheckPage> createState() => _CloseCheckPageState();
}

/// Sürmekte olan tahsilat işlemi (hangi butonda ilerleme gösterileceği).
enum _PayAction { closeAll, selected, amount }

class _CloseCheckPageState extends ConsumerState<CloseCheckPage> {
  OrderModel? _order;
  StreamSubscription<OrderModel?>? _orderSub;
  bool _loading = true;

  /// Canlı bağlantı hatası (Türkçe, kullanıcıya gösterilecek).
  String? _streamError;

  PaymentType _paymentType = PaymentType.cash;

  /// itemId → bu tahsilatta seçilen adet.
  final Map<String, int> _selected = {};

  final TextEditingController _amountCtrl = TextEditingController();

  _PayAction? _busyAction;

  /// Hesap bu cihazda kapandı; ana sayfaya dönülüyor.
  bool _leaving = false;

  bool get _busy => _busyAction != null || _leaving;

  @override
  void initState() {
    super.initState();
    _subscribe();
  }

  @override
  void dispose() {
    _orderSub?.cancel();
    _amountCtrl.dispose();
    super.dispose();
  }

  // ───────────────────────────────────────────────────────────────────────
  // Canlı veri
  // ───────────────────────────────────────────────────────────────────────

  void _subscribe() {
    final tenantId = ref.read(tenantIdProvider);
    if (tenantId == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.go(AppRouter.tenantSelect);
      });
      return;
    }
    _orderSub?.cancel();
    _orderSub = ref
        .read(orderRepositoryProvider)
        .streamOrder(tenantId, widget.orderId)
        .listen(
          (order) {
            if (!mounted) return;
            setState(() {
              _order = order;
              _loading = false;
              _streamError = null;
              _syncSelections(order);
            });
          },
          onError: (Object e) {
            if (!mounted) return;
            setState(() {
              _streamError = userMessage(e);
              _loading = false;
            });
          },
        );
  }

  void _retrySubscribe() {
    setState(() {
      _streamError = null;
      _loading = _order == null;
    });
    _subscribe();
  }

  /// Yeni snapshot geldiğinde seçimleri güncel kalan adetlere göre daraltır.
  /// Sipariş açık değilse ya da kalan para 0 ise seçim tamamen temizlenir.
  void _syncSelections(OrderModel? order) {
    if (order == null || !order.isOpen || order.remainingKurus == 0) {
      _selected.clear();
      return;
    }
    final selectable = _selectableIds(order);
    final byId = {
      for (final i in order.items)
        if (selectable.contains(i.id)) i.id: i,
    };
    _selected.removeWhere((id, qty) => qty <= 0 || !byId.containsKey(id));
    for (final id in _selected.keys.toList()) {
      final max = byId[id]!.remainingQuantity;
      if (_selected[id]! > max) _selected[id] = max;
    }
  }

  // ───────────────────────────────────────────────────────────────────────
  // Türetilen değerler
  // ───────────────────────────────────────────────────────────────────────

  /// Kalem bazlı seçilebilen satırlar. Boş ya da tekrarlanan id'li eski
  /// kayıtlar seçilemez (tahsilat yanlış satıra yazılmasın); bunlar
  /// "Hesabı Kapat" veya manuel tutar ile tahsil edilir.
  Set<String> _selectableIds(OrderModel order) {
    final counts = <String, int>{};
    for (final i in order.items) {
      counts[i.id] = (counts[i.id] ?? 0) + 1;
    }
    return {
      for (final i in order.items)
        if (i.id.isNotEmpty && counts[i.id] == 1 && i.remainingQuantity > 0)
          i.id,
    };
  }

  int _selectedKurus(OrderModel order) {
    var sum = 0;
    for (final item in order.items) {
      final q = _selected[item.id] ?? 0;
      if (q > 0) sum += item.unitPriceKurus * q;
    }
    return sum;
  }

  /// Seçili kalemler için alınacak tutar: min(seçili, kalan).
  int _chargeKurus(OrderModel order) {
    final selected = _selectedKurus(order);
    final remaining = order.remainingKurus;
    return selected < remaining ? selected : remaining;
  }

  int? get _typedKurus {
    final v = parseTL(_amountCtrl.text);
    return v == null ? null : toKurus(v);
  }

  /// Bu ekrandan işlem yapılabilir mi: açık ve kalemi (ya da eski sürümden
  /// kalma tahsilatı) var.
  static bool _canPay(OrderModel order) =>
      order.isOpen && (order.items.isNotEmpty || order.hasPayments);

  /// Kalemleri eski sürümde silinmiş ama tahsilatı duran açık adisyon.
  /// Yeni tahsilat alınmadan kapatılır; tutar raporda Mutabakat'ta görünür.
  static bool _isLeftover(OrderModel order) =>
      order.isOpen && order.items.isEmpty && order.hasPayments;

  /// Kalan 0 olan (yeni tahsilat alınmadan kapatılacak) açık adisyonun
  /// hangi durumda olduğu. Yalnızca `_canPay && remainingKurus == 0` iken
  /// anlamlıdır; kapatma yolu hepsinde aynıdır (closeOrder, expectedAmount 0).
  static _StuckKind _stuckKind(OrderModel order) {
    if (_isLeftover(order)) return _StuckKind.leftover;
    if (order.paidKurus == 0 && order.totalKurus == 0) {
      return _StuckKind.complimentary;
    }
    if (order.paidKurus > order.totalKurus) return _StuckKind.excess;
    return _StuckKind.fullyPaid;
  }

  // ───────────────────────────────────────────────────────────────────────
  // Seçim
  // ───────────────────────────────────────────────────────────────────────

  void _setQty(OrderItemModel item, int qty) {
    if (_busy) return;
    final clamped = qty.clamp(0, item.remainingQuantity).toInt();
    setState(() {
      if (clamped == 0) {
        _selected.remove(item.id);
      } else {
        _selected[item.id] = clamped;
      }
    });
  }

  void _selectAll(OrderModel order, Set<String> selectable) {
    if (_busy) return;
    setState(() {
      _selected.clear();
      for (final item in order.items) {
        if (selectable.contains(item.id)) {
          _selected[item.id] = item.remainingQuantity;
        }
      }
    });
  }

  void _clearSelection() {
    if (_busy) return;
    setState(_selected.clear);
  }

  void _setQuickAmount(int kurus) {
    if (_busy) return;
    // Türkçe biçim ("1.250,50"): parseTL ile birebir geri okunur.
    final text = formatKurus(kurus).replaceFirst('₺', '');
    _amountCtrl.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    setState(() {});
  }

  // ───────────────────────────────────────────────────────────────────────
  // Tahsilat aksiyonları
  // ───────────────────────────────────────────────────────────────────────

  /// Kalan tutarın tamamını seçili yöntemle alıp hesabı kapatır. Kalan 0 ise
  /// (eski/takılı adisyon ya da kalemsiz ama tahsilatlı eski kayıt) yeni
  /// tahsilat yazmadan yalnızca kapatır (expectedAmount 0).
  void _closeAll() {
    final order = _order;
    if (order == null || !_canPay(order)) return;
    final expected = order.remainingKurus;
    _run(
      _PayAction.closeAll,
      (repo, tenantId, type) => repo.closeOrder(
        tenantId,
        widget.orderId,
        type,
        expectedAmount: fromKurus(expected),
      ),
    );
  }

  void _paySelected() {
    final order = _order;
    if (order == null || !order.isOpen) return;
    final selections = <String, int>{
      for (final e in _selected.entries)
        if (e.value > 0) e.key: e.value,
    };
    final charge = _chargeKurus(order);
    if (selections.isEmpty || charge <= 0) return;
    // Ekranda görülen KALAN da gönderilir: yanıtı kaybolmuş (ama yazılmış)
    // bir tahsilattan sonra aynı kalemler ikinci kez tahsil edilmez.
    final expectedRemaining = order.remainingKurus;
    _run(
      _PayAction.selected,
      (repo, tenantId, type) => repo.recordPartialPayment(
        tenantId,
        widget.orderId,
        paymentType: type,
        selections: selections,
        expectedAmount: fromKurus(charge),
        expectedRemaining: fromKurus(expectedRemaining),
      ),
    );
  }

  void _payAmount() {
    final order = _order;
    final kurus = _typedKurus;
    if (order == null ||
        !order.isOpen ||
        kurus == null ||
        kurus <= 0 ||
        kurus > order.remainingKurus) {
      return;
    }
    _run(
      _PayAction.amount,
      (repo, tenantId, type) => repo.recordAmountPayment(
        tenantId,
        widget.orderId,
        paymentType: type,
        amount: fromKurus(kurus),
        expectedRemaining: fromKurus(order.remainingKurus),
      ),
    );
  }

  Future<void> _run(
    _PayAction action,
    Future<PartialPaymentResult> Function(
      OrderRepository repo,
      String tenantId,
      PaymentType type,
    )
    call,
  ) async {
    if (_busy) return;
    final tenantId = ref.read(tenantIdProvider);
    if (tenantId == null) {
      context.go(AppRouter.tenantSelect);
      return;
    }
    final repo = ref.read(orderRepositoryProvider);
    // Tip, işlem başlarken sabitlenir; mesaj da bunu kullanır.
    final type = _paymentType;
    FocusScope.of(context).unfocus();
    setState(() => _busyAction = action);

    try {
      final result = await call(repo, tenantId, type);
      if (!mounted) return;
      setState(() {
        _busyAction = null;
        _selected.clear();
        _amountCtrl.clear();
        if (result.orderClosed) _leaving = true;
      });
      _showInfo(_successText(result, type));
      if (result.orderClosed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) context.go(AppRouter.home);
        });
      }
    } on OrderException catch (e) {
      // İş kuralı reddi: transaction içinde atıldı, HİÇBİR ŞEY yazılmadı.
      if (!mounted) return;
      final changed = e.message.contains('başka bir cihazda değişti');
      setState(() {
        _busyAction = null;
        // Hesap değiştiyse eski seçim/tutar geçersiz olabilir: kasiyer güncel
        // ekrana bakıp yeniden seçsin (aynı kalemler iki kez alınmasın).
        if (changed) {
          _selected.clear();
          _amountCtrl.clear();
        }
      });
      if (changed) {
        await _showChangedElsewhereDialog(e.message);
      } else {
        _showError(e.message);
      }
    } catch (e) {
      // Sonucu BELİRSİZ hata (bağlantı kopması, zaman aşımı, bilinmeyen):
      // yazım sunucuya ulaşmış ama yanıt kaybolmuş olabilir. Seçimler ve
      // girilen tutar temizlenir; aynı tahsilat tek dokunuşla tekrarlanamaz.
      if (!mounted) return;
      setState(() {
        _busyAction = null;
        _selected.clear();
        _amountCtrl.clear();
      });
      await _showUncertainResultDialog(userMessage(e));
    }
  }

  String _successText(PartialPaymentResult r, PaymentType type) {
    final kurus = toKurus(r.amount);
    if (kurus <= 0) {
      return r.orderClosed ? 'Hesap kapatıldı.' : 'İşlem tamamlandı.';
    }
    final how = type == PaymentType.cash ? 'nakit' : 'kartla';
    final base = '${formatKurus(kurus)} $how tahsil edildi';
    return r.orderClosed ? '$base, hesap kapatıldı.' : '$base.';
  }

  Future<void> _showChangedElsewhereDialog(String message) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          icon: const Icon(
            Icons.sync_problem_rounded,
            size: 44,
            color: AppColors.warning,
          ),
          title: const Text('Hesap başka bir cihazda değişti'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(message, style: theme.textTheme.bodyLarge),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.warningContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'Bu işlemden tahsilat ALINMADI. Seçimler sıfırlandı. '
                    'Ekrandaki güncel kalan tutarı ve "Alınan Tahsilatlar" '
                    'listesini kontrol edin, müşteriyle teyit edip yeniden '
                    'seçin.',
                    style: TextStyle(
                      color: AppColors.onWarningContainer,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Anladım, kontrol edeceğim'),
            ),
          ],
        );
      },
    );
  }

  /// Sonucu bilinmeyen hata (bağlantı / zaman aşımı / bilinmeyen): tahsilat
  /// kaydedilmiş OLABİLİR. Kasiyer listeyi kontrol etmeden tekrar almasın.
  Future<void> _showUncertainResultDialog(String detail) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          icon: const Icon(
            Icons.cloud_off_rounded,
            size: 44,
            color: AppColors.warning,
          ),
          title: const Text('Tahsilat sonucu doğrulanamadı'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Sunucudan onay alınamadı (ör. bağlantı koptu); tahsilat '
                  'yine de kaydedilmiş olabilir.',
                  style: theme.textTheme.bodyLarge,
                ),
                const SizedBox(height: 6),
                Text(
                  'Ayrıntı: $detail',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.warningContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'Seçimler ve girilen tutar temizlendi. Tekrar almadan önce '
                    '"Alınan Tahsilatlar" listesini ve kalan tutarı kontrol '
                    'edin; tahsilat yoksa yeniden seçin.',
                    style: TextStyle(
                      color: AppColors.onWarningContainer,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Anladım, kontrol edeceğim'),
            ),
          ],
        );
      },
    );
  }

  void _showInfo(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  void _showError(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: AppColors.error,
          duration: const Duration(seconds: 6),
        ),
      );
  }

  // ───────────────────────────────────────────────────────────────────────
  // Navigasyon
  // ───────────────────────────────────────────────────────────────────────

  void _goBack() {
    if (_busy) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRouter.home);
    }
  }

  void _goTables() => context.go(AppRouter.home);

  // ───────────────────────────────────────────────────────────────────────
  // Ekran
  // ───────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      canPop: !_busy,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _busyAction != null) {
          _showInfo('Tahsilat işleniyor, lütfen bekleyin.');
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            widget.tableName.isEmpty ? 'Hesap' : '${widget.tableName} · Hesap',
          ),
          leading: IconButton(
            tooltip: 'Geri',
            icon: const Icon(Icons.arrow_back),
            onPressed: _busy ? null : _goBack,
          ),
        ),
        // Klavye yüksekliği Scaffold'un ÜSTÜNDE okunur: Scaffold gövdeye
        // giden MediaQuery'den alt viewInsets'i siler.
        body: SafeArea(
          top: false,
          child: _buildBody(
            context,
            keyboard: MediaQuery.viewInsetsOf(context).bottom,
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, {required double keyboard}) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final order = _order;
    if (order == null) {
      final failed = _streamError != null;
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppConstants.screenPadding),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: _StatePanel(
              icon:
                  failed
                      ? Icons.cloud_off_rounded
                      : Icons.receipt_long_outlined,
              tone: failed ? _Tone.error : _Tone.neutral,
              title: failed ? 'Adisyon yüklenemedi' : 'Adisyon bulunamadı',
              message: _streamError ?? 'Bu adisyon silinmiş olabilir.',
              actions: [
                if (failed)
                  OutlinedButton.icon(
                    onPressed: _retrySubscribe,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Tekrar Dene'),
                  ),
                _backToTablesButton(),
              ],
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        // Yönelim ve "aksiyonlar sabit mi" kararı klavyeden etkilenmesin:
        // klavye açılınca ağaç yapısı değişirse TextField odağını kaybeder.
        final screen = MediaQuery.sizeOf(context);
        final keyboardOpen = keyboard > 0;
        final cls = screenClassForWidth(constraints.maxWidth);
        final split =
            cls.isTabletLandscape ||
            (!cls.isPhone && screen.width > screen.height);
        final pad =
            cls.isPhone ? 12.0 : (split ? AppConstants.screenPadding : 16.0);
        final banners = _banners(order);
        return split
            ? _buildSplit(order, pad: pad, banners: banners, keyboard: keyboard)
            : _buildStacked(
              order,
              pad: pad,
              compact: cls.isPhone,
              pinActions: constraints.maxHeight + keyboard >= 520,
              keyboardOpen: keyboardOpen,
              banners: banners,
            );
      },
    );
  }

  List<Widget> _banners(OrderModel order) {
    final openedKurus = toKurus(widget.total);
    return [
      if (_streamError != null)
        _InlineBanner(
          tone: _Tone.error,
          icon: Icons.cloud_off_rounded,
          text: 'Canlı bağlantı kesildi: $_streamError',
          action: TextButton(
            onPressed: _retrySubscribe,
            child: const Text('Yeniden bağlan'),
          ),
        ),
      if (order.isOpen && openedKurus != order.totalKurus)
        _InlineBanner(
          tone: _Tone.warning,
          icon: Icons.info_outline_rounded,
          text:
              'Adisyon ekranında ${formatKurus(openedKurus)} görünüyordu; '
              'kayıtlı toplam ${formatKurus(order.totalKurus)}. '
              'Hesap değişmiş olabilir, kalemleri kontrol edin.',
        ),
    ];
  }

  // ── Tablet yatay: kalemler (%58) | ödeme kartı (%42) ─────────────────
  Widget _buildSplit(
    OrderModel order, {
    required double pad,
    required List<Widget> banners,
    required double keyboard,
  }) {
    final selectable = _selectableIds(order);
    return Padding(
      padding: EdgeInsets.all(pad),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 58,
            child: Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: LayoutBuilder(
                builder:
                    (context, c) => _itemsPane(
                      order,
                      selectable,
                      banners: banners,
                      // Klavye açıkken alan daralır; her şey kaydırılabilir olsun.
                      scrollAll: c.maxHeight < 420,
                    ),
              ),
            ),
          ),
          const SizedBox(width: AppConstants.panelGap),
          Expanded(
            flex: 42,
            child: Card(
              margin: EdgeInsets.zero,
              clipBehavior: Clip.antiAlias,
              child: LayoutBuilder(
                builder:
                    (context, c) => _paymentPane(
                      order,
                      pinActions: c.maxHeight + keyboard >= 460,
                      keyboardOpen: keyboard > 0,
                    ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _itemsPane(
    OrderModel order,
    Set<String> selectable, {
    required List<Widget> banners,
    required bool scrollAll,
  }) {
    const inner = EdgeInsets.all(16);
    final head = <Widget>[
      for (final b in banners)
        Padding(padding: const EdgeInsets.only(bottom: 10), child: b),
      _OrderHeader(order: order, tableName: widget.tableName),
      const SizedBox(height: 12),
      _TotalsStrip(order: order),
      const SizedBox(height: 8),
      _itemsToolbar(order, selectable),
      const SizedBox(height: 6),
    ];
    Widget row(int i) =>
        _itemRow(order, order.items[i], selectable, compact: false);

    if (scrollAll) {
      return CustomScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverPadding(
            padding: inner,
            sliver: SliverList.list(
              children: [
                ...head,
                if (order.items.isEmpty) const _EmptyItems(),
                for (var i = 0; i < order.items.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: row(i),
                  ),
              ],
            ),
          ),
        ],
      );
    }
    return Padding(
      padding: inner,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...head,
          Expanded(
            child:
                order.items.isEmpty
                    ? const Center(child: _EmptyItems())
                    : ListView.separated(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      itemCount: order.items.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => row(i),
                    ),
          ),
        ],
      ),
    );
  }

  Widget _paymentPane(
    OrderModel order, {
    required bool pinActions,
    required bool keyboardOpen,
  }) {
    final canPay = _canPay(order);
    if (!canPay) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: _statePanelFor(order),
        ),
      );
    }
    final theme = Theme.of(context);
    final stuck = order.remainingKurus == 0;
    final scroll = SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (stuck)
            _stuckBanner(order)
          else ...[
            Text('Ödeme Yöntemi', style: theme.textTheme.titleMedium),
            const SizedBox(height: 10),
            _methodRow(dense: false),
          ],
          if (!pinActions) ...[const SizedBox(height: 14), _actionArea(order)],
          if (!stuck) ...[
            const SizedBox(height: 18),
            const Divider(height: 1),
            const SizedBox(height: 16),
            _manualAmountSection(order),
          ],
          if (order.payments.isNotEmpty) ...[
            const SizedBox(height: 16),
            _PaymentHistory(payments: order.payments),
          ],
        ],
      ),
    );
    // Yapı her zaman Column[Expanded(scroll), alt bar] — klavye açılınca alt
    // bar yerinde gizlenir (manuel tutar alanı ve "Tahsil Al" görünür kalır),
    // kaydırma alanının elementi değişmez, odak korunur.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: scroll),
        if (pinActions && !keyboardOpen)
          DecoratedBox(
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border: Border(top: BorderSide(color: AppColors.outlineSoft)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: _actionArea(order),
            ),
          ),
      ],
    );
  }

  // ── Tablet dikey / telefon: kalemler üstte, ödeme altta ──────────────
  Widget _buildStacked(
    OrderModel order, {
    required double pad,
    required bool compact,
    required bool pinActions,
    required bool keyboardOpen,
    required List<Widget> banners,
  }) {
    final selectable = _selectableIds(order);
    final canPay = _canPay(order);
    final stuck = canPay && order.remainingKurus == 0;

    final scroll = CustomScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, pad, pad, 0),
          sliver: SliverList.list(
            children: [
              for (final b in banners)
                Padding(padding: const EdgeInsets.only(bottom: 10), child: b),
              _OrderHeader(order: order, tableName: widget.tableName),
              const SizedBox(height: 12),
              _TotalsStrip(order: order),
              const SizedBox(height: 8),
              _itemsToolbar(order, selectable),
              const SizedBox(height: 6),
              if (order.items.isEmpty) const _EmptyItems(),
            ],
          ),
        ),
        if (order.items.isNotEmpty)
          SliverPadding(
            padding: EdgeInsets.symmetric(horizontal: pad),
            sliver: SliverList.separated(
              itemCount: order.items.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder:
                  (_, i) => _itemRow(
                    order,
                    order.items[i],
                    selectable,
                    compact: compact,
                  ),
            ),
          ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(pad, 16, pad, pad),
          sliver: SliverList.list(
            children: [
              if (!canPay && !pinActions) _statePanelFor(order, compact: true),
              if (stuck) ...[_stuckBanner(order), const SizedBox(height: 12)],
              if (canPay && !pinActions) ...[
                _actionsBlock(order, stuck: stuck),
                const SizedBox(height: 16),
              ],
              if (canPay && !stuck)
                Card(
                  margin: EdgeInsets.zero,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: _manualAmountSection(order),
                  ),
                ),
              if (order.payments.isNotEmpty) ...[
                const SizedBox(height: 12),
                _PaymentHistory(payments: order.payments),
              ],
            ],
          ),
        ),
      ],
    );

    // Klavye açıkken sabit bar yerinde gizlenir; kaydırma alanı (ve içindeki
    // TextField) aynı element olarak kalır.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: scroll),
        if (pinActions && !keyboardOpen)
          DecoratedBox(
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border: Border(top: BorderSide(color: AppColors.outlineSoft)),
            ),
            child: Padding(
              padding: EdgeInsets.fromLTRB(pad, 12, pad, 12),
              child:
                  canPay
                      ? _actionsBlock(order, stuck: stuck)
                      : _statePanelFor(order, compact: true),
            ),
          ),
      ],
    );
  }

  // ── Parçalar ────────────────────────────────────────────────────────

  Widget _backToTablesButton() => FilledButton.icon(
    onPressed: _goTables,
    icon: const Icon(Icons.table_restaurant_outlined),
    label: const Text('Masalara dön'),
  );

  Widget _itemsToolbar(OrderModel order, Set<String> selectable) {
    final theme = Theme.of(context);
    final canSelect =
        order.isOpen && order.remainingKurus > 0 && selectable.isNotEmpty;
    final hasButtons = canSelect || _selected.isNotEmpty;
    // Dar ekranda butonlar başlığı ezmez, alt satıra geçer (taşma olmaz).
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runSpacing: 2,
      children: [
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Kalemler',
              style: theme.textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            if (canSelect)
              Text(
                'Parçalı ödeme için kalem seçin (isteğe bağlı)',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
          ],
        ),
        if (hasButtons)
          Wrap(
            children: [
              if (canSelect)
                TextButton.icon(
                  onPressed: _busy ? null : () => _selectAll(order, selectable),
                  icon: const Icon(Icons.done_all, size: 20),
                  label: const Text('Tümünü Seç'),
                ),
              if (_selected.isNotEmpty)
                TextButton.icon(
                  onPressed: _busy ? null : _clearSelection,
                  icon: const Icon(Icons.clear, size: 20),
                  label: const Text('Sıfırla'),
                ),
            ],
          ),
      ],
    );
  }

  Widget _itemRow(
    OrderModel order,
    OrderItemModel item,
    Set<String> selectable, {
    required bool compact,
  }) {
    final canSelect =
        order.isOpen &&
        order.remainingKurus > 0 &&
        selectable.contains(item.id);
    return _ItemRow(
      item: item,
      selectedQty: canSelect ? (_selected[item.id] ?? 0) : 0,
      selectable: canSelect,
      enabled: !_busy,
      compact: compact,
      onChanged: (q) => _setQty(item, q),
    );
  }

  Widget _methodRow({required bool dense}) {
    return Row(
      children: [
        Expanded(
          child: _MethodTile(
            label: 'Nakit',
            icon: _methodIcon(PaymentType.cash),
            selected: _paymentType == PaymentType.cash,
            dense: dense,
            onTap:
                _busy
                    ? null
                    : () => setState(() => _paymentType = PaymentType.cash),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _MethodTile(
            label: 'Kredi Kartı',
            icon: _methodIcon(PaymentType.card),
            selected: _paymentType == PaymentType.card,
            dense: dense,
            onTap:
                _busy
                    ? null
                    : () => setState(() => _paymentType = PaymentType.card),
          ),
        ),
      ],
    );
  }

  /// Dikey düzende sabit alt bar: ödeme yöntemi + aksiyonlar.
  Widget _actionsBlock(OrderModel order, {required bool stuck}) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!stuck) ...[_methodRow(dense: true), const SizedBox(height: 10)],
        _actionArea(order),
      ],
    );
  }

  /// Birincil aksiyonlar. Gösterilen tutar, gönderilen `expectedAmount` ile
  /// birebir aynıdır.
  Widget _actionArea(OrderModel order) {
    final remaining = order.remainingKurus;
    final closeBusy = _busyAction == _PayAction.closeAll;

    // Kalan 0: her şey tahsil edilmiş ama açık kalmış, kalemleri silinmiş
    // ama tahsilatı duruyor, toplam ₺0 (ikram) ya da tahsilat toplamı aşıyor.
    // Yeni tahsilat alınmaz (expectedAmount 0); ödeme yöntemi seçimi
    // anlamsız, gösterilmez.
    if (remaining == 0) {
      return _PrimaryActionButton(
        label:
            _stuckKind(order) == _StuckKind.fullyPaid
                ? 'Hesabı Kapat'
                : 'Adisyonu Kapat',
        amountText: formatKurus(0),
        icon: Icons.task_alt_rounded,
        busy: closeBusy,
        onPressed: _busy ? null : _closeAll,
      );
    }

    final method = _methodLabel(_paymentType);
    final selectedKurus = _selectedKurus(order);
    if (selectedKurus <= 0) {
      return _PrimaryActionButton(
        label: 'Hesabı $method ile Kapat',
        amountText: formatKurus(remaining),
        icon: _methodIcon(_paymentType),
        busy: closeBusy,
        onPressed: _busy ? null : _closeAll,
      );
    }

    final charge = selectedKurus < remaining ? selectedKurus : remaining;
    final capped = selectedKurus > remaining;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (capped) ...[
          // Tutar ayrı ve kesilmez; yalnızca açıklama kırılabilir.
          _InlineBanner(
            tone: _Tone.warning,
            icon: Icons.info_outline_rounded,
            dense: true,
            text: 'Önceki tahsilat düşüldü, alınacak:',
            amountText: formatKurus(charge),
          ),
          const SizedBox(height: 8),
        ],
        _PrimaryActionButton(
          label: 'Seçilenleri Al · $method',
          amountText: formatKurus(charge),
          icon: Icons.playlist_add_check_rounded,
          busy: _busyAction == _PayAction.selected,
          onPressed: _busy ? null : _paySelected,
        ),
        const SizedBox(height: 8),
        // Yükseklik en az dokunma hedefi; etiket iki satıra kırılırsa büyür.
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppConstants.minTouchTarget,
          ),
          child: OutlinedButton(
            onPressed: _busy ? null : _closeAll,
            style: OutlinedButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            ),
            child: _LabelAmount(
              leading:
                  closeBusy
                      ? const _ButtonSpinner()
                      : Icon(_methodIcon(_paymentType), size: 22),
              gap: 8,
              label: 'Tüm Hesabı Kapat · $method',
              labelStyle: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
              amountText: formatKurus(remaining),
              amountStyle: const TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w900,
                fontFeatures: _tabular,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _stuckBanner(OrderModel order) {
    switch (_stuckKind(order)) {
      case _StuckKind.leftover:
        return _InlineBanner(
          tone: _Tone.warning,
          icon: Icons.info_outline_rounded,
          text:
              'Adisyonda ürün yok. Önceki tahsilat: '
              '${formatKurus(order.paidKurus)}. Yeni tahsilat alınmadan '
              'kapatılacak; tutar raporda Mutabakat altında görünür.',
        );
      case _StuckKind.complimentary:
        return _InlineBanner(
          tone: _Tone.neutral,
          icon: Icons.info_outline_rounded,
          text:
              'Adisyon tutarı ${formatKurus(order.totalKurus)} (ikram). '
              'Tahsilat alınmadan kapatılacak.',
        );
      case _StuckKind.excess:
        return _InlineBanner(
          tone: _Tone.warning,
          icon: Icons.info_outline_rounded,
          text:
              'Bu adisyonda tahsilat hesap toplamını '
              '${formatKurus(order.paidKurus - order.totalKurus)} aşıyor '
              '(eski sürüm kaydı). Yeni tahsilat alınmadan kapatılacak; '
              'fark raporda Mutabakat altında görünür.',
        );
      case _StuckKind.fullyPaid:
        return _InlineBanner(
          tone: _Tone.warning,
          icon: Icons.info_outline_rounded,
          text:
              'Bu adisyonun tamamı (${formatKurus(order.paidKurus)}) tahsil '
              'edilmiş ama hesap açık kalmış. Yeni tahsilat alınmadan '
              'kapatmak için "Hesabı Kapat"a dokunun.',
        );
    }
  }

  Widget _manualAmountSection(OrderModel order) {
    final theme = Theme.of(context);
    final remaining = order.remainingKurus;
    final method = _methodLabel(_paymentType);
    final raw = _amountCtrl.text.trim();
    final typed = _typedKurus;

    String? errorText;
    String? helperText;
    if (raw.isNotEmpty) {
      if (typed == null) {
        errorText = 'Geçersiz tutar. Örnek: 250 veya 1.250,50';
      } else if (typed <= 0) {
        errorText = 'Tutar sıfırdan büyük olmalı.';
      } else if (typed > remaining) {
        errorText = 'Kalan tutardan (${formatKurus(remaining)}) fazla olamaz.';
      } else if (typed == remaining) {
        helperText =
            'Alınacak: ${formatKurus(typed)} · $method · hesap kapanır';
      } else {
        helperText =
            'Alınacak: ${formatKurus(typed)} · $method · '
            'sonra kalan ${formatKurus(remaining - typed)}';
      }
    }
    final canTake = !_busy && typed != null && typed > 0 && typed <= remaining;
    final amountBusy = _busyAction == _PayAction.amount;

    final field = TextField(
      controller: _amountCtrl,
      enabled: !_busy,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      textInputAction: TextInputAction.done,
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]'))],
      onChanged: (_) => setState(() {}),
      onSubmitted: (_) => _payAmount(),
      // Klavye açılınca alanın altındaki "Tahsil Al" da görünür olsun
      // (dar düzende buton alanın altında).
      scrollPadding: const EdgeInsets.fromLTRB(20, 20, 20, 120),
      style: const TextStyle(
        fontSize: 22,
        fontWeight: FontWeight.w800,
        color: AppColors.textPrimary,
      ),
      decoration: InputDecoration(
        prefixText: '₺ ',
        hintText: '0',
        errorText: errorText,
        errorMaxLines: 2,
        helperText: helperText,
        helperMaxLines: 2,
        helperStyle: const TextStyle(
          color: AppColors.primaryText,
          fontWeight: FontWeight.w700,
        ),
        suffixIcon:
            raw.isNotEmpty && !_busy
                ? IconButton(
                  tooltip: 'Temizle',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(_amountCtrl.clear),
                )
                : null,
      ),
    );
    final takeButton = FilledButton.icon(
      onPressed: canTake ? _payAmount : null,
      icon:
          amountBusy ? const _ButtonSpinner() : Icon(_methodIcon(_paymentType)),
      label: Text(amountBusy ? 'Alınıyor…' : 'Tahsil Al'),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              Icons.calculate_outlined,
              size: 20,
              color: AppColors.primaryText,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text('Manuel Tutar', style: theme.textTheme.titleMedium),
            ),
            Text(
              'Kalan ${formatKurus(remaining)}',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: AppColors.primaryText,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(
          'Müşterinin ödediği tutarı girin; seçili yöntemle ($method) alınır.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: AppColors.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, c) {
            // Dar kartta (telefon) buton alanın altına, tam genişlikte.
            // Karar genişliğe bağlı; klavye açılınca değişmez (odak korunur).
            if (c.maxWidth < 380) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  field,
                  const SizedBox(height: 10),
                  SizedBox(
                    height: AppConstants.minTouchTarget,
                    child: takeButton,
                  ),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: field),
                const SizedBox(width: 10),
                SizedBox(height: 60, child: takeButton),
              ],
            );
          },
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final q in _quickAmounts(remaining))
              ActionChip(
                avatar: q.isAll ? const Icon(Icons.done_all, size: 18) : null,
                // Dar kartta tutar kesilmez, küçülür.
                label: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    q.isAll
                        ? 'Tamamı ${formatKurus(q.kurus)}'
                        : formatKurus(q.kurus),
                  ),
                ),
                onPressed: _busy ? null : () => _setQuickAmount(q.kurus),
              ),
          ],
        ),
      ],
    );
  }

  /// Hızlı tutar önerileri (kuruş). "Tamamı" her zaman listede ve kalan
  /// tutarın kuruşu dahil birebir aynısıdır.
  static List<({int kurus, bool isAll})> _quickAmounts(int remaining) {
    if (remaining <= 0) return const [];
    final picks = <int>{};
    for (final lira in const [50, 100, 200, 500, 1000]) {
      final k = lira * 100;
      if (k < remaining) picks.add(k);
    }
    final half = (remaining ~/ 2) ~/ 100 * 100; // yarısı, tam liraya
    if (half > 0 && half < remaining) picks.add(half);
    final sorted = picks.toList()..sort();
    final tail = sorted.length > 5 ? sorted.sublist(sorted.length - 5) : sorted;
    return [
      for (final k in tail) (kurus: k, isAll: false),
      (kurus: remaining, isAll: true),
    ];
  }

  Widget _statePanelFor(OrderModel order, {bool compact = false}) {
    switch (order.status) {
      case OrderStatus.closed:
        final closedAt = order.closedAt;
        final paid = formatKurus(order.paidKurus);
        return _StatePanel(
          icon: Icons.check_circle_rounded,
          tone: _Tone.success,
          compact: compact,
          title: 'Bu adisyon kapatıldı',
          message:
              closedAt != null
                  ? '${_hhmm(closedAt)} itibarıyla kapandı · $paid tahsil edildi.'
                  : '$paid tahsil edildi.',
          actions: [_backToTablesButton()],
        );
      case OrderStatus.cancelled:
        final reason = switch (order.cancelReason) {
          'empty' =>
            'Tüm ürünler silindiği için adisyon otomatik iptal edildi.',
          'duplicate' =>
            'Aynı masada fazladan açılan adisyon olduğu için iptal edildi.',
          _ => 'Adisyon iptal edildi; bu ekrandan tahsilat alınamaz.',
        };
        return _StatePanel(
          icon: Icons.cancel_outlined,
          tone: _Tone.error,
          compact: compact,
          title: 'Bu adisyon iptal edildi',
          message: reason,
          actions: [_backToTablesButton()],
        );
      case OrderStatus.open:
        return _StatePanel(
          icon: Icons.remove_shopping_cart_outlined,
          tone: _Tone.neutral,
          compact: compact,
          title: 'Adisyonda ürün yok',
          message: 'Hesap kapatmak için önce adisyona ürün ekleyin.',
          actions: [
            OutlinedButton.icon(
              onPressed: _busy ? null : _goBack,
              icon: const Icon(Icons.arrow_back),
              label: const Text('Adisyona dön'),
            ),
            _backToTablesButton(),
          ],
        );
    }
  }
}

// ═════════════════════════════════════════════════════════════════════════
// Yardımcılar
// ═════════════════════════════════════════════════════════════════════════

String _methodLabel(PaymentType t) => t == PaymentType.cash ? 'Nakit' : 'Kart';

IconData _methodIcon(PaymentType t) =>
    t == PaymentType.cash ? Icons.payments_outlined : Icons.credit_card;

String _hhmm(DateTime t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

const _tabular = [FontFeature.tabularFigures()];

enum _Tone { neutral, success, warning, error }

/// Kalan 0 olan açık adisyonun durumu (bkz. `_stuckKind`).
enum _StuckKind {
  /// Kalemleri eski sürümde silinmiş, tahsilatı duruyor.
  leftover,

  /// Toplam ₺0 (ikram), tahsilat yok.
  complimentary,

  /// Kalemli, tahsilat hesap toplamını aşıyor (eski sürüm kaydı).
  excess,

  /// Tamamı tahsil edilmiş ama hesap açık kalmış.
  fullyPaid,
}

({Color fg, Color bg, Color onBg}) _toneColors(_Tone tone) {
  switch (tone) {
    case _Tone.success:
      return (
        fg: AppColors.success,
        bg: AppColors.successContainer,
        onBg: AppColors.onSuccessContainer,
      );
    case _Tone.warning:
      return (
        fg: AppColors.warning,
        bg: AppColors.warningContainer,
        onBg: AppColors.onWarningContainer,
      );
    case _Tone.error:
      return (
        fg: AppColors.error,
        bg: AppColors.errorContainer,
        onBg: AppColors.onErrorContainer,
      );
    case _Tone.neutral:
      return (
        fg: AppColors.textSecondary,
        bg: AppColors.surfaceMuted,
        onBg: AppColors.textPrimary,
      );
  }
}

// ═════════════════════════════════════════════════════════════════════════
// Widget'lar
// ═════════════════════════════════════════════════════════════════════════

class _OrderHeader extends StatelessWidget {
  const _OrderHeader({required this.order, required this.tableName});

  final OrderModel order;
  final String tableName;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final title =
        tableName.isNotEmpty
            ? tableName
            : (order.isPackage ? 'Paket' : 'Adisyon');
    final opened =
        order.createdAt.millisecondsSinceEpoch > 0
            ? ' · ${_hhmm(order.createdAt)}'
            : '';
    final note = order.customerNote;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleLarge?.copyWith(
                  color: AppColors.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.surfaceMuted,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '${order.itemCount} ürün$opened',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.textSecondary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        if (note != null && note.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.primarySoft,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.primaryContainer),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.place_outlined,
                  size: 18,
                  color: AppColors.primaryText,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    note,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: AppColors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

/// Toplam / Ödenen / Kalan şeridi. Kalan turuncu ve büyük.
class _TotalsStrip extends StatelessWidget {
  const _TotalsStrip({required this.order});

  final OrderModel order;

  @override
  Widget build(BuildContext context) {
    final remaining = order.remainingKurus;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.surfaceMuted,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          _TotalCell(
            label: 'Toplam',
            value: formatKurus(order.totalKurus),
            color: AppColors.textPrimary,
          ),
          _TotalCell(
            label: 'Ödenen',
            value: formatKurus(order.paidKurus),
            color:
                order.paidKurus > 0
                    ? AppColors.success
                    : AppColors.textSecondary,
          ),
          _TotalCell(
            label: 'Kalan',
            value: formatKurus(remaining),
            color:
                remaining > 0 ? AppColors.primaryText : AppColors.textSecondary,
            emphasize: true,
          ),
        ],
      ),
    );
  }
}

class _TotalCell extends StatelessWidget {
  const _TotalCell({
    required this.label,
    required this.value,
    required this.color,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final Color color;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: AppColors.textSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              maxLines: 1,
              style: TextStyle(
                fontSize: emphasize ? 26 : 20,
                fontWeight: emphasize ? FontWeight.w900 : FontWeight.w800,
                color: color,
                fontFeatures: _tabular,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyItems extends StatelessWidget {
  const _EmptyItems();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Text(
        'Adisyonda ürün yok',
        textAlign: TextAlign.center,
        style: Theme.of(
          context,
        ).textTheme.bodyLarge?.copyWith(color: AppColors.textSecondary),
      ),
    );
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({
    required this.item,
    required this.selectedQty,
    required this.selectable,
    required this.enabled,
    required this.compact,
    required this.onChanged,
  });

  final OrderItemModel item;
  final int selectedQty;
  final bool selectable;
  final bool enabled;
  final bool compact;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paid = item.isFullyPaid;
    final remaining = item.remainingQuantity;
    final isSelected = selectedQty > 0;
    final selectedKurus = item.unitPriceKurus * selectedQty;
    final canTap = selectable && enabled && !paid && remaining > 0;

    final bg =
        paid
            ? AppColors.successContainer.withValues(alpha: 0.5)
            : (isSelected ? AppColors.primarySoft : AppColors.surface);
    final border =
        paid
            ? AppColors.success.withValues(alpha: 0.45)
            : (isSelected ? AppColors.primary : AppColors.outlineSoft);

    final details = <InlineSpan>[
      TextSpan(text: '${item.quantity} × ${formatKurus(item.unitPriceKurus)}'),
      if (compact) TextSpan(text: ' = ${formatKurus(item.subtotalKurus)}'),
      if (item.paidQuantity > 0 && !paid)
        TextSpan(
          text: ' · ${item.paidQuantity} ödendi',
          style: const TextStyle(
            color: AppColors.success,
            fontWeight: FontWeight.w700,
          ),
        ),
      if (compact && isSelected)
        TextSpan(
          text: ' · Seçili ${formatKurus(selectedKurus)}',
          style: const TextStyle(
            color: AppColors.primaryText,
            fontWeight: FontWeight.w800,
          ),
        ),
    ];

    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: border, width: isSelected && !paid ? 2 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        // Satıra dokunmak: kalan adedin tamamını seç / seçimi kaldır.
        onTap:
            canTap
                ? () => onChanged(selectedQty >= remaining ? 0 : remaining)
                : null,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: AppConstants.minTouchTarget,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              item.productName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodyLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                                decoration:
                                    paid ? TextDecoration.lineThrough : null,
                                color:
                                    paid
                                        ? AppColors.textSecondary
                                        : AppColors.textPrimary,
                              ),
                            ),
                          ),
                          if (paid) ...[
                            const SizedBox(width: 6),
                            const _PaidChip(),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text.rich(
                        TextSpan(children: details),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: AppColors.textSecondary,
                          fontSize: compact ? 13 : 14,
                        ),
                      ),
                    ],
                  ),
                ),
                if (selectable && !paid) ...[
                  const SizedBox(width: 8),
                  _QtyStepper(
                    selected: selectedQty,
                    max: remaining,
                    enabled: enabled,
                    size: compact ? 48 : AppConstants.minTouchTarget,
                    onChanged: onChanged,
                  ),
                ],
                if (!compact)
                  SizedBox(
                    width: 104,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        // Dar sütunda büyük tutar kesilmez/kırılmaz, küçülür.
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          alignment: Alignment.centerRight,
                          child: Text(
                            formatKurus(item.subtotalKurus),
                            maxLines: 1,
                            softWrap: false,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              color:
                                  paid
                                      ? AppColors.textSecondary
                                      : AppColors.textPrimary,
                              fontFeatures: _tabular,
                            ),
                          ),
                        ),
                        if (isSelected)
                          FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.centerRight,
                            child: Text(
                              'Seçili ${formatKurus(selectedKurus)}',
                              maxLines: 1,
                              softWrap: false,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: AppColors.primaryText,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                      ],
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

class _PaidChip extends StatelessWidget {
  const _PaidChip();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.successContainer,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.success.withValues(alpha: 0.4)),
      ),
      child: const Text(
        'ÖDENDİ',
        style: TextStyle(
          color: AppColors.onSuccessContainer,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

/// Bir kalem için "şimdi kaç adedini tahsil et" seçici.
class _QtyStepper extends StatelessWidget {
  const _QtyStepper({
    required this.selected,
    required this.max,
    required this.enabled,
    required this.size,
    required this.onChanged,
  });

  final int selected;
  final int max;
  final bool enabled;
  final double size;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.surfaceMuted,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StepButton(
            icon: Icons.remove,
            tooltip: 'Azalt',
            size: size,
            onTap:
                enabled && selected > 0 ? () => onChanged(selected - 1) : null,
          ),
          SizedBox(
            width: size,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '$selected/$max',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color:
                      selected > 0
                          ? AppColors.primaryText
                          : AppColors.textSecondary,
                  fontFeatures: _tabular,
                ),
              ),
            ),
          ),
          _StepButton(
            icon: Icons.add,
            tooltip: 'Artır',
            size: size,
            onTap:
                enabled && selected < max
                    ? () => onChanged(selected + 1)
                    : null,
          ),
        ],
      ),
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({
    required this.icon,
    required this.tooltip,
    required this.size,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final double size;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: enabled ? AppColors.surface : AppColors.transparent,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: size,
            height: size,
            child: Icon(
              icon,
              size: 22,
              color: enabled ? AppColors.primaryText : AppColors.textMuted,
            ),
          ),
        ),
      ),
    );
  }
}

/// Ödeme yöntemi kutucuğu. Seçili: marka siyahı zemin, turuncu ikon.
class _MethodTile extends StatelessWidget {
  const _MethodTile({
    required this.label,
    required this.icon,
    required this.selected,
    required this.dense,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final bool dense;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final fg = selected ? AppColors.onDark : AppColors.textPrimary;
    final iconColor =
        selected ? AppColors.brandOrange : AppColors.textSecondary;
    final textStyle = TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w800,
      color: fg,
    );
    final content =
        dense
            ? Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 22, color: iconColor),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textStyle,
                  ),
                ),
              ],
            )
            : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 30, color: iconColor),
                const SizedBox(height: 6),
                Text(label, style: textStyle),
              ],
            );

    return Semantics(
      button: true,
      selected: selected,
      child: Opacity(
        opacity: onTap == null && !selected ? 0.5 : 1,
        child: Material(
          color: selected ? AppColors.ink : AppColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: selected ? AppColors.ink : AppColors.outline,
              width: selected ? 2 : 1,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: dense ? AppConstants.minTouchTarget : 80,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Center(child: content),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Ana aksiyon: solda etiket, sağda büyük tutar. İşlemdeyken ilerleme.
class _PrimaryActionButton extends StatelessWidget {
  const _PrimaryActionButton({
    required this.label,
    required this.amountText,
    required this.icon,
    required this.busy,
    required this.onPressed,
  });

  final String label;
  final String? amountText;
  final IconData icon;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    // Renk verilmez: yazı/ikon butonun ön plan rengini (beyaz ya da pasif
    // gri) miras alır.
    const labelStyle = TextStyle(fontSize: 17, fontWeight: FontWeight.w800);
    // Sabit yükseklik yerine alt sınır: dar panelde ya da büyük yazı
    // boyutunda etiket iki satıra kırılır ve buton büyür; tutar ve ödeme
    // yöntemi hiçbir zaman "…" ile kesilmez. Dokunma hedefi küçülmez.
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: AppConstants.stickyActionHeight + 8,
      ),
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        ),
        child:
            busy
                ? const Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _ButtonSpinner(size: 22),
                    SizedBox(width: 12),
                    Flexible(child: Text('Kaydediliyor…', style: labelStyle)),
                  ],
                )
                : _LabelAmount(
                  leading: Icon(icon, size: 24),
                  gap: 10,
                  label: label,
                  labelStyle: labelStyle,
                  amountText: amountText,
                  amountStyle: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                    fontFeatures: _tabular,
                  ),
                ),
      ),
    );
  }
}

/// Buton içeriği: ikon + etiket (gerekirse satır kırar) + tutar.
///
/// Tutar hiçbir zaman "…" ile kesilmez: satır genişliğinin en fazla %55'ini
/// alır, sığmazsa yalnızca küçültülür (FittedBox.scaleDown). Etiket (ödeme
/// yöntemini de içerir) kısaltılmaz, alt satıra kırılır.
class _LabelAmount extends StatelessWidget {
  const _LabelAmount({
    required this.leading,
    required this.gap,
    required this.label,
    required this.labelStyle,
    required this.amountText,
    required this.amountStyle,
  });

  final Widget leading;
  final double gap;
  final String label;
  final TextStyle labelStyle;
  final String? amountText;
  final TextStyle amountStyle;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final maxAmount =
            c.maxWidth.isFinite ? c.maxWidth * 0.55 : double.infinity;
        return Row(
          children: [
            leading,
            SizedBox(width: gap),
            Expanded(child: Text(label, softWrap: true, style: labelStyle)),
            if (amountText != null) ...[
              const SizedBox(width: 12),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxAmount),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerRight,
                  child: Text(
                    amountText!,
                    maxLines: 1,
                    softWrap: false,
                    style: amountStyle,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Pasif (gri) buton zemininde görünür ilerleme göstergesi.
class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner({this.size = 20});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: const CircularProgressIndicator(
        strokeWidth: 2.5,
        color: AppColors.primary,
      ),
    );
  }
}

class _PaymentHistory extends StatelessWidget {
  const _PaymentHistory({required this.payments});

  final List<OrderPaymentModel> payments;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sorted = [...payments]..sort((a, b) => a.paidAt.compareTo(b.paidAt));
    final totalKurus = sorted.fold<int>(0, (s, p) => s + p.amountKurus);
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.outlineSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(
                Icons.history_rounded,
                size: 18,
                color: AppColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Alınan Tahsilatlar',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
              Text(
                '${sorted.length} işlem',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final p in sorted)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  SizedBox(
                    width: 50,
                    child: Text(
                      _hhmm(p.paidAt),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: AppColors.textSecondary,
                        fontFeatures: _tabular,
                      ),
                    ),
                  ),
                  Icon(
                    _methodIcon(p.type),
                    size: 20,
                    color:
                        p.type == PaymentType.cash
                            ? AppColors.cash
                            : AppColors.card,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: _methodLabel(p.type),
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          TextSpan(
                            text: p.isAmountOnly ? ' · tutar' : ' · kalem',
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  Text(
                    formatKurus(p.amountKurus),
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: AppColors.textPrimary,
                      fontFeatures: _tabular,
                    ),
                  ),
                ],
              ),
            ),
          if (sorted.length > 1) ...[
            const Divider(height: 14),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Toplam tahsilat',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  formatKurus(totalKurus),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w900,
                    color: AppColors.success,
                    fontFeatures: _tabular,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _InlineBanner extends StatelessWidget {
  const _InlineBanner({
    required this.tone,
    required this.icon,
    required this.text,
    this.action,
    this.dense = false,
    this.amountText,
  });

  final _Tone tone;
  final IconData icon;
  final String text;
  final Widget? action;
  final bool dense;

  /// Açıklamanın sağında ayrı gösterilen tutar. Kesilmez; sığmazsa yalnızca
  /// küçültülür. Açıklama ise satır kırar.
  final String? amountText;

  @override
  Widget build(BuildContext context) {
    final c = _toneColors(tone);
    final fontSize = dense ? 14.0 : 15.0;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: dense ? 8 : 10),
      decoration: BoxDecoration(
        color: c.bg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.fg.withValues(alpha: 0.35)),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final maxAmount =
              box.maxWidth.isFinite ? box.maxWidth * 0.5 : double.infinity;
          return Row(
            children: [
              Icon(icon, size: dense ? 18 : 20, color: c.fg),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    color: c.onBg,
                    fontSize: fontSize,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (amountText != null) ...[
                const SizedBox(width: 8),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxAmount),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      amountText!,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        color: c.onBg,
                        fontSize: fontSize + 2,
                        fontWeight: FontWeight.w900,
                        fontFeatures: _tabular,
                      ),
                    ),
                  ),
                ),
              ],
              if (action != null) ...[const SizedBox(width: 8), action!],
            ],
          );
        },
      ),
    );
  }
}

/// Kapalı / iptal / boş adisyon için aksiyonların yerine geçen durum paneli.
class _StatePanel extends StatelessWidget {
  const _StatePanel({
    required this.icon,
    required this.tone,
    required this.title,
    required this.message,
    required this.actions,
    this.compact = false,
  });

  final IconData icon;
  final _Tone tone;
  final String title;
  final String message;
  final List<Widget> actions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = _toneColors(tone);
    final badge = Container(
      width: compact ? 48 : 76,
      height: compact ? 48 : 76,
      decoration: BoxDecoration(color: c.bg, shape: BoxShape.circle),
      child: Icon(icon, size: compact ? 26 : 40, color: c.fg),
    );
    final titleText = Text(
      title,
      textAlign: compact ? TextAlign.start : TextAlign.center,
      style: (compact
              ? theme.textTheme.titleMedium
              : theme.textTheme.titleLarge)
          ?.copyWith(color: AppColors.textPrimary),
    );
    final messageText = Text(
      message,
      textAlign: compact ? TextAlign.start : TextAlign.center,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: AppColors.textSecondary,
      ),
    );

    if (compact) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              badge,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [titleText, const SizedBox(height: 2), messageText],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              for (var i = 0; i < actions.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(child: actions[i]),
              ],
            ],
          ),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        badge,
        const SizedBox(height: 14),
        titleText,
        const SizedBox(height: 6),
        messageText,
        const SizedBox(height: 20),
        Wrap(
          spacing: 10,
          runSpacing: 10,
          alignment: WrapAlignment.center,
          children: actions,
        ),
      ],
    );
  }
}
