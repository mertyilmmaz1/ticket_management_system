import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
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
import '../../../data/models/category_model.dart';
import '../../../data/models/order_item_model.dart';
import '../../../data/models/order_model.dart';
import '../../../data/models/product_model.dart';
import '../../../data/repositories/order_mutations.dart' show OrderMutations;
import '../../../data/repositories/order_repository.dart';
import '../application/pending_order_writes.dart';

/// Hızlı art arda dokunuşları tek yazmada birleştirme penceresi.
const Duration _coalesceWindow = Duration(milliseconds: 120);

/// Yazması biten işlem bu süre içinde canlı snapshot'ta (belgenin
/// `appliedOps` listesinde) görünmezse adisyon sunucudan bir kez daha
/// okunur ve "sunucu onayı bekleniyor" işareti gösterilir. Süre dolunca işlem
/// körlemesine düşülmez: canlı dinleyici gecikiyorsa ürün ekrandan kaybolur,
/// garson aynı ürünü tekrar girerdi.
const Duration _confirmAfter = Duration(seconds: 6);

/// Onay hâlâ yoksa (bağlantı yok / canlı görünüm gecikiyor) yeniden deneme
/// aralığının üst sınırı.
const Duration _confirmRetryMax = Duration(seconds: 30);

/// "Hesabı Kapat" / "Diğerine geç": yazılmış ürünlerin canlı snapshot'ta
/// görünmesi için en fazla bu kadar beklenir; görünmezse işlem yapılmaz.
const Duration _confirmWaitMax = Duration(seconds: 4);

/// `appliedOps` taşması (belgeye bu işlemden sonra en az
/// [OrderMutations.appliedOpsLimit] işlem daha yazıldı, kimlik listeden
/// düştü) için yedek kural: canlı snapshot yazmadan en az bu kadar SONRA
/// gelmiş ve belgenin `rev` sayacı işlemin alt sınırından en az liste boyu
/// kadar ilerlemiş olmalı.
const Duration _overflowGrace = Duration(seconds: 10);

/// Taşmada işlemin `rev` alt sınırı bilinmiyorsa (adisyon bu cihazda hiç
/// görülmeden yazıldı) yalnızca süreye bakılır; daha uzun beklenir.
const Duration _overflowBlindAfter = Duration(seconds: 30);

/// "Adisyon açık değil" reddi dokunuştan en fazla bu kadar sonra (ve ilk
/// denemede) geldiyse masaya yeni adisyon açılıp ürün oraya yazılabilir
/// (bkz. [_AdisyonPageState._mayReopen]). Daha geç gelen red (yeniden
/// denemeler, kayıt sırası) dokunuştan SONRA kapanmış bir hesaba aittir:
/// ürün sessizce başka / yeni bir adisyona taşınmaz, ürün adıyla hata
/// gösterilir.
const Duration _reopenWindow = Duration(seconds: 8);

/// Ürün sütunu bundan darsa (yazı ölçeği 1.0) sütun düzeni yerine kategori
/// çipleri + ızgara kullanılır; ürün adları en az iki satır okunur kalsın.
/// Yazı büyütülmüşse (en fazla 1.2) eşik [_columnWidthPerScale] kadar artar.
const double _minColumnWidth = 180;
const double _columnWidthPerScale = 30;

/// Henüz sunucuya yazılmamış (iyimser) satırların id öneki.
const String _localLinePrefix = 'local-';

/// Kategorisi bulunamayan (silinmiş kategori) ürünlerin sanal grubu.
const String _otherGroupId = '__diger__';

/// Adisyon (sipariş alma) ekranı — garsonların gün boyu kullandığı ekran.
///
/// Durum modeli (OVERLAY):
///   ekrandaki kalemler = son sunucu snapshot'ı + o snapshot'ta HENÜZ
///   BULUNMAYAN işlemler.
/// Her ürün ekleme / adet değiştirme yazımı kendi işlem kimliğini belgenin
/// `appliedOps` listesine ekler. Bir snapshot'ın listesi işlemin kimliğini
/// içeriyorsa işlemin etkisi o snapshot'ta KESİNLİKLE vardır: iyimser katman
/// kaldırılır (çift sayılmaz); içermiyorsa gösterilmeye devam eder (kaybolmaz).
/// Karar saate, `updatedAt`'e, içerik tahminine ya da "sunucu okuması"na
/// dayanmaz: aktif dinleyici varken `get(Source.server)` dinleyicinin bayat
/// görünümünü döndürebilir. Bekleyen bir işlem ayrıca başarısız olursa
/// (yalnızca o işlem geri alınır, Türkçe hata gösterilir) listeden düşer.
///
/// Yazmalar sayfa başına SERİ bir kuyrukta çalışır (aynı belgede paralel
/// transaction yok); kuyrukta bekleyen aynı ürün / aynı satır dokunuşları tek
/// çağrıda birleştirilir.
///
/// Başlayan her ürün / adet yazması sayfa ömründen bağımsız
/// [PendingOrderWrites] kaydında çalışır: belirsiz bağlantı hatasında AYNI
/// işlem kimliğiyle ve AYNI adisyona yeniden denenir (yeni kimlikle tekrar
/// gönderilmez); sayfa kapansa da sürer. Yazılmış ama henüz görünmeyen
/// işlemler kayıtta yaşar; masa yeniden açılınca bu ekran onları kanıt
/// gelene kadar gösterir ama yeniden yazmaz. Kayda henüz verilmemiş işlem
/// (sıradaki ya da adisyon açılırken bekleyen ekleme) sayfa kapanınca
/// gönderilmez ve ürün adıyla hemen bildirilir: yeni ekran onu bilemezdi.
class AdisyonPage extends ConsumerStatefulWidget {
  const AdisyonPage({
    super.key,
    this.tableId,
    this.tableName,
    this.isPackage = false,
    this.orderId,
  });

  final String? tableId;
  final String? tableName;
  final bool isPackage;

  /// Verilirse sayfa doğrudan bu açık adisyona bağlanır (masalar ekranındaki
  /// "Diğer açık adisyonlar": silinmiş masa, eski paket, çift adisyon).
  /// Bu modda masa / paket bilgisi adisyonun kendisinden alınır ve adisyon
  /// kapandıktan sonra bu ekrandan yeni adisyon açılmaz.
  final String? orderId;

  @override
  ConsumerState<AdisyonPage> createState() => _AdisyonPageState();
}

// ═══════════════════════════════════════════════════════════════════════════
// Bekleyen işlem (yazma kuyruğu elemanı)
// ═══════════════════════════════════════════════════════════════════════════

enum _OpKind { add, delta, note }

enum _OpState { queued, running, written }

class _PendingOp {
  _PendingOp.add({
    required this.seq,
    required this.opId,
    required this.productId,
    required this.productName,
    required this.unitPrice,
    required this.amount,
  }) : kind = _OpKind.add,
       itemId = null,
       targetOrderId = null,
       note = null,
       adopted = false;

  _PendingOp.delta({
    required this.seq,
    required this.opId,
    required this.productId,
    required this.productName,
    required this.unitPrice,
    required this.amount,
    this.itemId,
    this.targetOrderId,
  }) : kind = _OpKind.delta,
       note = null,
       adopted = false;

  _PendingOp.note({required this.seq, required String text})
    : kind = _OpKind.note,
      opId = null,
      productId = '',
      productName = '',
      unitPrice = 0,
      amount = 0,
      itemId = null,
      targetOrderId = null,
      note = text,
      adopted = false;

  /// Kayıttan ([PendingOrderWrites]) devralınan işlem: başka (kapanmış)
  /// bir ekranın başlattığı, yazılıyor ya da onay bekleyen yazma. Bu ekran
  /// onu YAZMAZ; yalnızca kanıt gelene kadar gösterir ve sonucunu izler.
  _PendingOp.adopted(PendingWrite w, {required this.seq})
    : kind = w.kind == PendingWriteKind.add ? _OpKind.add : _OpKind.delta,
      opId = w.opId,
      productId = w.productId,
      productName = w.productName,
      unitPrice = w.unitPrice,
      amount = w.amount,
      itemId = w.itemId,
      targetOrderId = w.itemId == null ? null : w.orderId,
      note = null,
      adopted = true,
      write = w {
    state =
        w.status == PendingWriteStatus.written
            ? _OpState.written
            : _OpState.running;
    orderId = w.orderId;
    startedAtMs = w.createdAt.millisecondsSinceEpoch;
    revFloor = w.revFloor;
    lineId = w.lineId;
  }

  final int seq;
  final _OpKind kind;

  /// Bkz. [_PendingOp.adopted].
  final bool adopted;

  /// Kayıttaki yazma (yazma başlayınca / devralınınca dolar).
  PendingWrite? write;

  /// Yazma şu anda [PendingOrderWrites] kaydında çalışıyor (yalnızca
  /// `await _submit(...)` sürerken). Çalışan ama kayıtta OLMAYAN işlem
  /// (adisyon açılıyor ya da kapanan adisyondan yenisine geçiliyor) henüz
  /// sunucuya gönderilmemiştir: sayfa kapanırsa yeni ekran onu bilemez;
  /// sıradakiler gibi düşülür ve ürün adıyla bildirilir.
  bool inRegistry = false;

  /// Sayfa kapanırken (henüz gönderilmeden) düşüldü ve bildirildi: yazma
  /// akışı sessizce durur, hiçbir şey göndermez.
  bool abandoned = false;

  /// Dokunuş anı (sayfanın monoton saati, ms); bkz. [_reopenWindow].
  int? createdAtTick;

  /// Kapanan / boş kalıp iptal olan adisyondan yeni açılan adisyona
  /// yazıldı ve önceki "sonucu ayrıca bildirilecek" sözü verilmişti: başarı
  /// bu durumla birlikte bildirilir (null: söz yok).
  OrderStatus? announceReopenFrom;

  /// add: açılacak satırın id'si; yeniden denemelerde aynı kalır.
  String? lineId;

  /// İşlem kimliği (add / delta). Transaction yeniden denense de aynı işlem
  /// belgeye iki kez uygulanmaz (OrderMutations.opApplied). Sırada bekleyen
  /// işleme yeni dokunuş birleştirilirse kimlik aynı kalır (henüz
  /// gönderilmedi); çalışmaya başlamış işlemin adedi/kimliği değişmez.
  final String? opId;
  final String productId;
  final String productName;
  final double unitPrice;

  /// delta: sunucu satır id'si. null ise satır ürün + fiyat (+ notsuz)
  /// anahtarıyla TRANSACTION İÇİNDE bulunur (henüz sunucudan gelmemiş geçici
  /// satır; addProduct'ın birleştirme kuralı). Ekrandaki iyimser gösterim de
  /// aynı kuralla ([matchesLine]) ilk eşleşen satıra uygulanır.
  final String? itemId;

  /// delta (itemId ile): satırın ait olduğu adisyon.
  final String? targetOrderId;

  /// add: eklenecek adet; delta: adet farkı.
  int amount;

  /// note: yazılacak müşteri / adres notu.
  String? note;

  _OpState state = _OpState.queued;

  /// İşlemin yazıldığı adisyon (çalışmaya başlayınca dolar).
  String? orderId;

  /// Yazma çağrısının başladığı an (yerel saat, ms). null: yazma henüz
  /// başlamadı (ör. adisyon açılırken hata oldu).
  int? startedAtMs;

  /// Bu sayfadaki yazma sırası (seri kuyruk: sıra = commit sırası). Aynı
  /// adisyona SONRA yazılmış bir işlem snapshot'ta görünüyorsa bundan önce
  /// yazılanlar da o snapshot'tadır.
  int? writeSeq;

  /// İşlemin belgeye yazılacağı `rev` değerinin alt sınırı: yazma başlamadan
  /// görülmüş, işlemi içermeyen bir sunucu durumunun `rev`'i + 1. Yalnızca
  /// `appliedOps` taşması yedek kuralında kullanılır. null: bilinmiyor.
  int? revFloor;

  /// Yazma onayının geldiği an (sayfanın monoton saati, ms).
  int? writtenAtTick;

  int get unitPriceKurus => toKurus(unitPrice);

  /// Sunucunun birleştirme kuralının aynısı: aynı ürün + aynı fiyat + notsuz.
  bool matchesLine(OrderItemModel line) =>
      line.productId == productId &&
      line.unitPriceKurus == unitPriceKurus &&
      (line.note == null || line.note!.trim().isEmpty);

  bool targetsLine(OrderItemModel line) {
    final id = itemId;
    return id != null ? line.id == id : matchesLine(line);
  }

  /// Kısa etiket: '"Ayran" ×2' / '"Ayran" adet değişikliği'.
  String get label =>
      kind == _OpKind.add
          ? '"$productName" ×$amount'
          : '"$productName" adet değişikliği';
}

/// Yazma kaydı "doğrulanamadı" dedi (yeniden denemeler tükendi).
class _UnverifiedWrite implements Exception {
  const _UnverifiedWrite();
}

/// Saf fonksiyon: bekleyen bir işlemi kalem listesine uygular.
/// paidQuantity korunur; adet hiçbir zaman ödenmiş adedin altına inmez.
List<OrderItemModel> _applyOp(List<OrderItemModel> items, _PendingOp op) {
  switch (op.kind) {
    case _OpKind.note:
      return items;
    case _OpKind.add:
      if (op.amount <= 0) return items;
      final idx = items.indexWhere(op.matchesLine);
      if (idx >= 0) {
        final next = List<OrderItemModel>.of(items);
        next[idx] = items[idx].copyWith(
          quantity: items[idx].quantity + op.amount,
        );
        return next;
      }
      return [
        ...items,
        OrderItemModel(
          id: '$_localLinePrefix${op.seq}',
          productId: op.productId,
          productName: op.productName,
          unitPrice: op.unitPrice,
          quantity: op.amount,
        ),
      ];
    case _OpKind.delta:
      final idx = items.indexWhere(op.targetsLine);
      if (idx < 0) return items;
      final line = items[idx];
      var qty = line.quantity + op.amount;
      if (qty < line.paidQuantity) qty = line.paidQuantity;
      final next = List<OrderItemModel>.of(items);
      if (qty <= 0) {
        next.removeAt(idx);
      } else {
        next[idx] = line.copyWith(quantity: qty);
      }
      return next;
  }
}

int _totalKurus(List<OrderItemModel> items) =>
    items.fold(0, (s, i) => s + i.subtotalKurus);

/// Düşülen işlemlerin kullanıcıya özeti: "3 ürün ve 1 adet değişikliği
/// kaydedilmedi." Özetlenecek bir şey yoksa null.
String? _lostSummary(Iterable<_PendingOp> ops) {
  var products = 0;
  var changes = 0;
  var note = false;
  for (final o in ops) {
    switch (o.kind) {
      case _OpKind.add:
        products += o.amount;
      case _OpKind.delta:
        changes++;
      case _OpKind.note:
        note = true;
    }
  }
  final parts = <String>[
    if (products > 0) '$products ürün',
    if (changes > 0) '$changes adet değişikliği',
    if (note) 'müşteri notu',
  ];
  if (parts.isEmpty) return null;
  final joined =
      parts.length == 1
          ? parts.first
          : '${parts.sublist(0, parts.length - 1).join(', ')} ve ${parts.last}';
  return '$joined kaydedilmedi.';
}

/// Ürün adları, tırnak içinde: '"Kola"', '"Kola" ve "Ayran"'.
String _quotedNames(Iterable<String> names) {
  final unique = <String>[];
  for (final n in names) {
    if (!unique.contains(n)) unique.add(n);
  }
  final q = [for (final n in unique) '"$n"'];
  if (q.length <= 1) return q.join();
  return '${q.sublist(0, q.length - 1).join(', ')} ve ${q.last}';
}

/// Çıkışta düşülen (hiç gönderilmemiş) işlemler, ürün adlarıyla:
/// '"Ayran" ×2 ve "Kola" adet değişikliği kaydedilmedi.' Yoksa null.
String? _lostLabels(Iterable<_PendingOp> ops) {
  final adds = <String, int>{};
  final changes = <String>[];
  var note = false;
  for (final o in ops) {
    switch (o.kind) {
      case _OpKind.add:
        if (o.amount > 0) {
          adds[o.productName] = (adds[o.productName] ?? 0) + o.amount;
        }
      case _OpKind.delta:
        if (!changes.contains(o.productName)) changes.add(o.productName);
      case _OpKind.note:
        note = true;
    }
  }
  final parts = <String>[
    for (final e in adds.entries) '"${e.key}" ×${e.value}',
    for (final n in changes) '"$n" adet değişikliği',
    if (note) 'müşteri notu',
  ];
  if (parts.isEmpty) return null;
  final joined =
      parts.length == 1
          ? parts.first
          : '${parts.sublist(0, parts.length - 1).join(', ')} ve ${parts.last}';
  return '$joined kaydedilmedi.';
}

int _nowMs() => DateTime.now().millisecondsSinceEpoch;

/// Türkçe büyük harf ("Diğer" → "DİĞER"; Dart'ın toUpperCase'i i → I yapar).
String _trUpper(String s) =>
    s.replaceAll('i', 'İ').replaceAll('ı', 'I').toUpperCase();

// ═══════════════════════════════════════════════════════════════════════════
// Sayfa durumu
// ═══════════════════════════════════════════════════════════════════════════

class _AdisyonPageState extends ConsumerState<AdisyonPage> {
  // Senkron alınan bağımlılıklar: await sonrasında `ref` KULLANILMAZ.
  late final OrderRepository _repo;

  /// Sayfadan bağımsız bekleyen yazımlar kaydı (yazma + yeniden deneme).
  late final PendingOrderWrites _writes;
  String? _tenantId;
  String? _explicitOrderId;
  ScaffoldMessengerState? _messenger;
  bool _disposed = false;
  bool _inInit = false;
  bool _refreshScheduled = false;

  // ── Bağlı adisyon ──────────────────────────────────────────────────────
  String? _orderId;
  OrderModel? _serverOrder;
  StreamSubscription<OrderModel?>? _sub;

  /// [_serverOrder] canlı dinleyiciden (ilk/önbellek snapshot'ı hariç) hangi
  /// anda geldi ([_clock], ms). null: bilinmiyor (önbellek, liste ya da tek
  /// seferlik okuma). Yalnızca `appliedOps` taşması yedek kuralında kullanılır.
  int? _serverOrderTick;

  /// Sayfanın monoton saati (cihaz saati değişse de geri gitmez).
  final Stopwatch _clock = Stopwatch()..start();

  /// Paylaşılan sipariş oluşturma işlemi; tüm yazmalar bunu bekler.
  Future<String>? _creating;

  /// Doğrudan adisyon modunda (orderId) adisyondan okunan masa / paket.
  String? _boundTableId;
  bool? _boundIsPackage;

  /// Sunucuda AÇIK olduğu doğrulanan adisyonlar: sunucu okuması, bu cihazın
  /// başarılı bir yazması ya da canlı stream'den gelen bir DEĞİŞİKLİK. İlk
  /// snapshot önbellekten (bayat) gelebileceği için tek başına yetmez.
  final Set<String> _verifiedOrders = {};

  /// Bu bağlantıda ilk snapshot alındı mı, updatedAt'i neydi?
  bool _firstSnapshotSeen = false;
  int? _firstSnapshotAt;

  /// Bağlı adisyon için gelen snapshot sayacı (sunucu okuması sürerken
  /// snapshot geldi mi?).
  int _snapshotSeq = 0;

  /// Süren tek seferlik sunucu okuması (aynı adisyon için paylaşılır).
  String? _syncOrderId;
  Future<bool>? _syncFuture;

  /// Sonraki bağlanmada adisyon doğrulanmış olsa da sunucudan bir kez
  /// okunsun ('Yenile' / 'Tekrar Dene', diğer adisyona geçiş): ekran
  /// önbellekteki (bayat olabilecek) kopyada kalmasın.
  bool _forceSyncNextAttach = false;

  /// Bu bağlantının ilk snapshot'ı işlenince sunucudan bir kez okunacak.
  /// (İlk snapshot önbellekten gelir; okuma ondan önce başlarsa sonucu
  /// `_doSync`'te yok sayılırdı.)
  bool _syncAfterFirstSnapshot = false;

  /// Açık olmadığı bilinen adisyonlar (bayat önbellekten tekrar bağlanma).
  final Set<String> _deadOrders = {};

  /// Bu cihazın adet azalttığı adisyonlar ('empty' iptalini kendimiz mi
  /// tetikledik?).
  final Set<String> _negativeDeltaOrders = {};

  /// Bu cihazda iptal edilen ya da hesap ekranı açılan adisyonlar.
  final Set<String> _selfClosedOrders = {};

  List<OrderModel>? _openOrders;

  // ── Yazma kuyruğu ──────────────────────────────────────────────────────
  final List<_PendingOp> _ops = [];
  int _seq = 0;
  bool _runnerActive = false;
  int _failureCount = 0;
  int _writeSeq = 0;
  final List<Completer<void>> _idleWaiters = [];

  /// Yazılmış işlemlerin canlı snapshot'ta görünmesini bekleyenler
  /// ([_waitConfirmed]); onaylanmamış yazma kalmayınca ya da sayfa / adisyon
  /// değişince çözülür (aksi halde süre sınırıyla).
  final List<Completer<void>> _confirmWaiters = [];
  String? _noteOverride;
  int? _noteOverrideSince;

  /// İşlem kimliklerine eklenen sayfa başına rastgele ek (iki cihazın aynı
  /// anda ürettiği kimlikler çakışmasın).
  final String _opSalt = math.Random().nextInt(0x3fffffff).toRadixString(36);

  /// "Yine de çık" denildi: sonradan gelen hatalar ürün adıyla gösterilir.
  bool _leftPage = false;

  /// "Adisyon açık değil" hatası gösterilen adisyonlar: "kapatıldı" özeti o
  /// hatayı ekrandan silmesin (ardından sıraya girsin).
  final Set<String> _notOpenShown = {};

  // ── Yazılan ama canlı snapshot'ta henüz görünmeyen değişiklikler ───────
  Timer? _confirmTimer;

  /// Art arda başarısız sunucu doğrulaması (0: sorun yok).
  int _confirmFailures = 0;

  // ── Ekran durumu ───────────────────────────────────────────────────────
  bool _loadingOrder = false;
  String? _loadError;
  String? _streamError;
  bool _leaveRequested = false;
  bool _closeRequested = false;
  bool _closePushed = false;
  bool _cancelling = false;
  bool _sheetOpen = false;

  @override
  void initState() {
    super.initState();
    _repo = ref.read(orderRepositoryProvider);
    _writes = ref.read(pendingOrderWritesProvider);
    _writes.addListener(_onPendingWritesChanged);
    _tenantId = ref.read(tenantIdProvider);
    _explicitOrderId = widget.orderId;
    // Yalnızca bu şubenin listesi (şube değişiminden kalan veri değil).
    _openOrders = tenantScoped(ref.read(openOrdersStreamProvider), _tenantId);
    ref.listenManual<AsyncValue<List<OrderModel>>>(openOrdersStreamProvider, (
      _,
      next,
    ) {
      final list = tenantScoped(next, _tenantId);
      if (list != null) _onOpenOrders(list);
    });
    if (_tenantId == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) context.go(AppRouter.tenantSelect);
      });
      return;
    }
    _inInit = true;
    _bootstrap();
    _inInit = false;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Kök ScaffoldMessenger: sayfa kapandıktan sonra da hata gösterebilmek
    // için saklanır (arka planda biten yazma hataları yutulmaz).
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  @override
  void dispose() {
    _disposed = true;
    _writes.removeListener(_onPendingWritesChanged);
    _sub?.cancel();
    _sub = null;
    _confirmTimer?.cancel();
    _confirmTimer = null;
    // Henüz sunucuya GÖNDERİLMEMİŞ işlemler (sıradakiler ve adisyon açılırken
    // ya da kapanan adisyondan yenisine geçilirken bekleyen ekleme) yazılmaz:
    // masa yeniden açılınca yeni sayfa bunları bilmez, garson aynı ürünleri
    // tekrar girer ve ikisi birden yazılırdı. Ürün adlarıyla bildirilir.
    // Kayıtta ([PendingOrderWrites]) çalışan ve yazılmış ama henüz görünmeyen
    // işlemler yaşamaya devam eder (yazma / yeniden deneme sürer; masa
    // yeniden açılınca gösterilir). Sonuçlar kök ScaffoldMessenger'da ürün
    // adıyla gösterilir.
    final lost = _dropUnsentOps();
    if (lost != null) {
      // dispose sırasında başka widget'a setState yapılamaz; mikro görevde.
      scheduleMicrotask(
        () => _showMessage(
          'Adisyon ekranı kapandı; $lost Masayı tekrar açıp ekleyin.',
          replace: false,
        ),
      );
    }
    _checkIdle();
    _settleConfirmWaiters(force: true);
    super.dispose();
  }

  // ── Yardımcılar ────────────────────────────────────────────────────────

  String? get _tableId =>
      _explicitOrderId != null && _boundIsPackage != null
          ? _boundTableId
          : widget.tableId;

  bool get _isPackage =>
      _explicitOrderId != null
          ? (_boundIsPackage ?? widget.isPackage)
          : widget.isPackage;

  String get _title => widget.tableName ?? (_isPackage ? 'Paket' : 'Adisyon');

  /// Kaydedilmemiş (sırada / yazılıyor) işlem ya da sipariş oluşturma var mı?
  bool get _hasUnsaved =>
      _creating != null || _ops.any((o) => o.state != _OpState.written);

  /// Bağlı adisyona yazılmış ama canlı snapshot'ta henüz görünmeyen işlem
  /// var mı?
  bool get _hasUnconfirmed =>
      _ops.any((o) => o.state == _OpState.written && o.orderId == _orderId);

  /// Sunucu doğrulaması başarısız oldu ve yazılmış değişiklikler hâlâ
  /// onay bekliyor ("sunucu onayı bekleniyor" işareti).
  bool get _awaitingConfirm => _confirmFailures > 0 && _hasUnconfirmed;

  /// Eski sürümden kalma "kalemsiz ama tahsilatlı" açık adisyon: kayıtlı
  /// tahsilat (kuruş). Değilse 0. Bu adisyona ürün eklenemez (önceki
  /// müşterinin parası yeni hesaptan düşerdi); önce kapatılmalıdır.
  int get _leftoverKurus {
    final o = _boundServerOrder;
    if (o == null || o.items.isNotEmpty) return 0;
    return o.paymentsKurus;
  }

  /// Eski sürümden kalma, tahsilatı kalem toplamını AŞAN (kalemli) açık
  /// adisyon: fazla tahsilat (kuruş). Değilse 0. Kalemsiz durumla aynı
  /// kural: yeni ürün / '+' eklenemez (fazlalık yeni müşterinin hesabından
  /// sessizce düşerdi); önce kapatılmalıdır. Sunucu da reddeder
  /// (OrderMutations.ensureNoCarryOver).
  int get _excessKurus {
    final o = _boundServerOrder;
    if (o == null || o.items.isEmpty) return 0;
    final excess = o.paymentsKurus - o.totalKurus;
    return excess > 0 ? excess : 0;
  }

  /// Bağlı adisyonun ekrandaki (açık) sunucu durumu.
  OrderModel? get _boundServerOrder {
    final o = _serverOrder;
    if (_orderId == null || o == null || o.id != _orderId || !o.isOpen) {
      return null;
    }
    return o;
  }

  /// Doğrudan adisyon modunda bağlı adisyon kapandı mı?
  bool get _explicitClosed => _explicitOrderId != null && _orderId == null;

  bool get _canCancel {
    final o = _serverOrder;
    if (_orderId == null || o == null || _cancelling) return false;
    if (o.hasPayments) return false;
    return !o.items.any((i) => i.paidQuantity > 0);
  }

  bool _belongsHere(OrderModel o) =>
      OrderModel.openOrderFor([o], tableId: _tableId, isPackage: _isPackage) !=
      null;

  void _refresh() {
    if (_inInit || !mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_refreshScheduled) return;
      _refreshScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _refreshScheduled = false;
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  /// Kök ScaffoldMessenger'da mesaj. [replace] false ise ekrandaki mesajın
  /// ardından sıraya girer (ör. çıkışta düşülen ürün özeti silinmesin).
  void _showMessage(String text, {bool replace = true}) {
    final m = _messenger;
    if (m == null || !m.mounted) return;
    if (replace) m.hideCurrentSnackBar();
    m.showSnackBar(SnackBar(content: Text(text)));
  }

  String _nextOpId(int seq) => '${OrderRepository.newOpId()}-$_opSalt$seq';

  // ── Bağlanma / stream ──────────────────────────────────────────────────

  /// Adisyon ekranı açılınca SİPARİŞ YARATILMAZ. Önce paylaşımlı açık
  /// siparişler stream'ine bakılır; yoksa (ya da stream hatalıysa) sunucuya
  /// tek seferlik sorgu yapılır. İlk ürün eklenince sipariş oluşturulur.
  Future<void> _bootstrap() async {
    final tenantId = _tenantId;
    if (tenantId == null) return;

    final explicit = _explicitOrderId;
    if (explicit != null) {
      final cached = _openOrders?.where((o) => o.id == explicit).firstOrNull;
      if (cached != null) {
        _boundTableId = cached.tableId;
        _boundIsPackage = cached.isPackage;
      }
      _attach(explicit, initial: cached);
      return;
    }

    final cached = _openOrders;
    if (cached != null) {
      final match = OrderModel.openOrderFor(
        cached.where((o) => !_deadOrders.contains(o.id)),
        tableId: _tableId,
        isPackage: _isPackage,
      );
      if (match != null) {
        _attach(match.id, initial: match);
        return;
      }
    }
    // Bu masaya daha önce (kapanmış bir ekrandan) yazılıp henüz onaylanmamış
    // ürün var: açık adisyonlar listesi yetişmemiş olabilir, o adisyona
    // bağlanılır (ekran boş görünüp garson ürünü tekrar girmesin).
    if (_attachPendingOrder()) return;
    if (cached != null) {
      // Canlı stream masada açık adisyon göstermiyor; stream sağlıklıysa
      // sunucuya ayrıca sormaya gerek yok.
      if (!ref.read(openOrdersStreamProvider).hasError) return;
    }

    _loadingOrder = true;
    _loadError = null;
    _refresh();
    try {
      final existing = await _repo.getOpenOrder(
        tenantId,
        tableId: _tableId,
        isPackage: _isPackage,
      );
      if (existing != null &&
          _orderId == null &&
          !_hasUnsaved &&
          !_deadOrders.contains(existing.id)) {
        _attach(existing.id, initial: existing);
      }
    } catch (e) {
      _loadError = userMessage(e);
    } finally {
      _loadingOrder = false;
      _refresh();
    }
  }

  void _onOpenOrders(List<OrderModel> list) {
    _openOrders = list;
    _maybeAutoAttach();
    _refresh();
  }

  /// Masa modunda, bağlı adisyon yokken masada açık adisyon belirirse
  /// (başka cihaz açtı) ona bağlanır. Bağlı bir adisyon varken ASLA başka
  /// adisyona atlamaz; çift adisyon uyarı bandında gösterilir.
  void _maybeAutoAttach() {
    if (_disposed || _explicitOrderId != null) return;
    if (_orderId != null || _hasUnsaved) return;
    final list = _openOrders;
    if (list == null) return;
    final match = OrderModel.openOrderFor(
      list.where((o) => !_deadOrders.contains(o.id)),
      tableId: _tableId,
      isPackage: _isPackage,
    );
    if (match != null) {
      _attach(match.id, initial: match);
    } else {
      _attachPendingOrder();
    }
  }

  /// Bu masaya / pakete yazılıyor ya da onay bekleyen yazması olan adisyon
  /// kayıtta ([PendingOrderWrites]) varsa ona bağlanır.
  bool _attachPendingOrder() {
    final tenantId = _tenantId;
    if (tenantId == null || _disposed || _explicitOrderId != null) {
      return false;
    }
    final id = _writes.pendingOrderFor(
      tenantId,
      tableId: _tableId,
      isPackage: _isPackage,
      exclude: _deadOrders,
    );
    if (id == null) return false;
    _attach(id);
    return true;
  }

  void _attach(String id, {OrderModel? initial}) {
    if (_orderId == id && _sub != null) return;
    final forceSync = _forceSyncNextAttach;
    _forceSyncNextAttach = false;
    _syncAfterFirstSnapshot = false;
    _sub?.cancel();
    _sub = null;
    _orderId = id;
    _deadOrders.remove(id);
    _serverOrder =
        (initial != null && initial.id == id && initial.isOpen)
            ? initial
            : null;
    _serverOrderTick = null;
    _streamError = null;
    _noteOverride = null;
    _firstSnapshotSeen = false;
    _firstSnapshotAt = null;
    _confirmFailures = 0;
    // Başka adisyona ait yazılmış ve devralınmış işlemler bu ekrandan çıkar
    // (kayıtta yaşarlar; o adisyon yeniden açılınca gösterilir).
    _ops.removeWhere(
      (o) => o.orderId != id && (o.adopted || o.state == _OpState.written),
    );
    // Kapanmış bir ekranın bu adisyona başlattığı / yazdığı ama henüz
    // görünmeyen işlemler kanıt gelene kadar gösterilir (yeniden yazılmaz).
    final adopted = _adoptPendingWrites();
    // Başlangıç kopyası (açık adisyonlar listesi) bazı yazmaları zaten
    // içeriyor olabilir (kanıt: appliedOps).
    _dropCoveredOps();
    if (adopted) _armConfirm();
    final tenantId = _tenantId;
    if (!_disposed && tenantId != null) {
      _sub = _repo
          .streamOrder(tenantId, id)
          .listen(
            (order) => _onOrderSnapshot(id, order),
            onError: (Object e) => _onOrderStreamError(id, e),
          );
      // Önbellekten (bayat olabilir) bağlanılmış olabilir: adisyonun gerçekten
      // açık olduğunu sunucudan bir kez doğrula. Kapanmışsa bekleyen
      // dokunuşlar kaybolmaz, yeni adisyona yazılır (bkz. _handleOrderGone).
      if (!_verifiedOrders.contains(id)) unawaited(_syncFromServer());
      // Kullanıcı yeniledi / adisyon değiştirdi: doğrulanmış olsa da ekran
      // sunucu haline getirilir (ilk snapshot'tan sonra; bkz. alan notu).
      if (forceSync) _syncAfterFirstSnapshot = true;
    }
    _refresh();
  }

  void _detach(String id) {
    if (_orderId != id) return;
    _sub?.cancel();
    _sub = null;
    _orderId = null;
    _serverOrder = null;
    _serverOrderTick = null;
    _streamError = null;
    _noteOverride = null;
    _firstSnapshotSeen = false;
    _firstSnapshotAt = null;
    _confirmFailures = 0;
    _syncAfterFirstSnapshot = false;
    _deadOrders.add(id);
    // Bu adisyonun yazmalarını bekleyenler (Hesabı Kapat / Diğerine geç)
    // beklemesin; adisyon değişti.
    _settleConfirmWaiters(force: true);
  }

  void _onOrderSnapshot(String id, OrderModel? order) {
    if (_orderId != id) return;
    _snapshotSeq++;
    if (order == null || !order.isOpen) {
      _handleOrderGone(id, order);
      return;
    }
    // İlk snapshot yerel önbellekten gelebilir: adisyon sunucuda çoktan
    // kapanmış olabilir. Sonraki ve FARKLI bir snapshot sunucudan gelmiştir
    // (adisyon yazmaları transaction ile yapılır, önbellekte bekleyen yerel
    // yazma olmaz).
    final at = order.updatedAt?.millisecondsSinceEpoch;
    final first = !_firstSnapshotSeen;
    if (first) {
      _firstSnapshotSeen = true;
      _firstSnapshotAt = at;
    } else if (at != _firstSnapshotAt) {
      _verifiedOrders.add(id);
    }
    _streamError = null;
    // İlk snapshot önbellekten (eski) gelebilir: geliş anı taşma yedek
    // kuralında sayılmaz.
    _acceptOrder(id, order, tick: first ? null : _clock.elapsedMilliseconds);
    if (_syncAfterFirstSnapshot && _orderId == id) {
      _syncAfterFirstSnapshot = false;
      // Bu snapshot'tan ÖNCE başlamış bir okuma paylaşılmaz (sonucu yok
      // sayılacaktı); yeni okuma başlatılır.
      unawaited(_syncFromServer(fresh: true));
    }
  }

  /// Açık adisyonun sunucu halini ekrana uygular (canlı snapshot ya da tek
  /// seferlik sunucu okuması). [tick]: canlı dinleyiciden geliş anı (bkz.
  /// [_serverOrderTick]).
  void _acceptOrder(String id, OrderModel order, {int? tick}) {
    if (_explicitOrderId == id) {
      _boundTableId = order.tableId;
      _boundIsPackage = order.isPackage;
    }
    _serverOrder = order;
    _serverOrderTick = tick;
    _refineRevFloors(order);
    // Kayıttaki (başka ekranların) yazmaları için de kanıt.
    final tenantId = _tenantId;
    if (tenantId != null) _writes.observeOrder(tenantId, order);
    final at = order.updatedAt?.millisecondsSinceEpoch;
    final since = _noteOverrideSince;
    if (_noteOverride != null &&
        (since == null || (at != null && at >= since))) {
      _noteOverride = null;
    }
    _dropCoveredOps();
    _refresh();
  }

  /// Bağlı adisyonu SUNUCUDAN bir kez okur (önbellek değil) ve ekrana
  /// uygular. Aynı adisyon için süren okuma varsa onu paylaşır.
  /// Dönen değer: okuma başarılı mı (sonuç artık bu sayfaya / adisyona ait
  /// değilse de true; yok sayılır). [fresh]: süren okuma paylaşılmaz.
  Future<bool> _syncFromServer({bool fresh = false}) {
    final id = _orderId;
    final tenantId = _tenantId;
    if (_disposed || id == null || tenantId == null) {
      return Future<bool>.value(false);
    }
    final inflight = _syncFuture;
    if (!fresh && inflight != null && _syncOrderId == id) return inflight;
    final future = _doSync(tenantId, id);
    _syncOrderId = id;
    _syncFuture = future;
    future.whenComplete(() {
      if (identical(_syncFuture, future)) {
        _syncFuture = null;
        _syncOrderId = null;
      }
    }).ignore();
    return future;
  }

  /// NOT: Aynı belgeyi dinleyen aktif bir dinleyici varken Firestore istemcisi
  /// `get(Source.server)` isteğini o dinleyicinin görünümünden karşılayabilir;
  /// yani sonuç, az önce yazması onaylanmış bir işlemi henüz İÇERMEYEBİLİR.
  /// Bu yüzden okuma hiçbir işlemi saate göre düşürmez: işlemler yalnızca
  /// sonucun `appliedOps` kanıtıyla ([_dropCoveredOps]) düşer.
  Future<bool> _doSync(String tenantId, String id) async {
    final seq = _snapshotSeq;
    final OrderModel? fresh;
    try {
      fresh = await _repo.getOrder(tenantId, id, serverOnly: true);
    } catch (_) {
      return false;
    }
    // Sayfa kapandı ya da başka adisyona geçildi: sonuç yok sayılır.
    if (_disposed || _orderId != id) return true;
    if (fresh == null || !fresh.isOpen) {
      _handleOrderGone(id, fresh);
      return true;
    }
    _verifiedOrders.add(id);
    // Sonuç ekrana uygulanmasa da (daha eski olabilir) `appliedOps` kanıttır.
    _writes.observeOrder(tenantId, fresh);
    final cur = _serverOrder;
    final sameDoc = cur != null && cur.id == id;
    if (_snapshotSeq == seq && (!sameDoc || fresh.rev >= cur.rev)) {
      // Okuma sürerken canlı snapshot gelmedi ve sonuç ekrandakinden eski
      // değil (rev). Aynı rev: aynı durum; canlı geliş anı korunur.
      _acceptOrder(
        id,
        fresh,
        tick: sameDoc && fresh.rev == cur.rev ? _serverOrderTick : null,
      );
    } else {
      // Arada snapshot geldi ya da sonuç daha eski: ekrandaki korunur.
      _dropCoveredOps();
      _refresh();
    }
    return true;
  }

  void _onOrderStreamError(String id, Object e) {
    if (_orderId != id) return;
    _streamError = userMessage(e);
    _refresh();
  }

  /// Bağlı adisyon kapandı / iptal edildi / silindi.
  void _handleOrderGone(String id, OrderModel? order) {
    final wasVerified = _verifiedOrders.contains(id);
    final selfEmptied =
        order != null &&
        order.status == OrderStatus.cancelled &&
        order.cancelReason == 'empty' &&
        _negativeDeltaOrders.contains(id);
    final selfAction = _selfClosedOrders.contains(id);
    _detach(id);
    // Kayıttaki yazılmış (kapanan hesapta) ve belirsiz girdiler silinir;
    // yazılmakta olanlar sürer, sonuçları ayrıca gelir.
    final tenantId = _tenantId;
    if (tenantId != null) _writes.orderGone(tenantId, id);
    // Bu adisyon için "açık değil" hatası (ürün adıyla) bu ekranda ya da
    // başka bir ekranda (kapanmış ekranın kök mesajı) gösterildiyse özet onu
    // ekrandan silmez; ardından sıraya girer.
    final replace =
        !(_notOpenShown.contains(id) ||
            (tenantId != null && _writes.notOpenRejected(tenantId, id)));

    if (selfEmptied || !wasVerified) {
      // Son kalemi bu cihaz sildi (adisyon boş kaldığı için iptal oldu) ya da
      // bayat önbellekten bağlanılmıştı: sırada bekleyen dokunuşlar kaybolmaz,
      // masaya yeni adisyon açar. Eski adisyonun satırlarına yönelik
      // işlemler düşer.
      _ops.removeWhere(
        (o) =>
            o.state == _OpState.written ||
            (o.state == _OpState.queued && o.targetOrderId == id),
      );
      // Bu adisyona GÖNDERİLMİŞ (kayıtta yeniden denenen ya da devralınan)
      // işlemler yeni adisyona taşınmaz: eski adisyona inmiş olabilirler.
      // Yalnızca ilk denemede kesin red gelirse yeni adisyona yazılırlar
      // (bkz. [_mayReopen]; o durumda da ayrıca bildirilir). "Yeni adisyona
      // yazılıyor" denmez; sonuçları kapanış türüne göre ürün adıyla gelir.
      final tracked = _markOutcomeReported(id, order, sentOnly: true);
      if (!selfEmptied && !selfAction) {
        // Ekrandaki (önbellekten gelen) kalemler neden kayboldu, belli olsun.
        final pending = _ops.any(
          (o) => o.kind != _OpKind.note && !tracked.contains(o),
        );
        final text =
            pending && _explicitOrderId == null
                ? 'Önceki adisyon kapanmış; bekleyen ürünler yeni adisyona '
                    'yazılıyor.'
                : (_goneMessage(order) ?? (tracked.isEmpty ? null : ''));
        final note = _runningNote(tracked);
        if (text != null) {
          _showMessage(
            [if (text.isNotEmpty) text, if (note != null) note].join(' '),
            replace: replace,
          );
        }
      }
    } else {
      // Başka cihaz kapattı / iptal etti: eski adisyona ait bekleyenler
      // anlamsız. Yazılmış (written) işlemler kapanan hesaptadır (kapatma,
      // ekranda gösterilen kalanla doğrulanır): kayıp sayılmaz. Sıradakiler
      // hiç gönderilmedi: hiçbir hesapta yoklar, garsona söylenmeli.
      // Yazılmakta olan (running) işlemler kayıp sayısına katılmaz (kapanan
      // hesaba yazılmış olabilir); adlarıyla "sonucu ayrıca bildirilecek"
      // denir ve sonuçları (kaydedildi / kaydedilemedi) ürün adıyla gelir.
      final dropped = _ops.where((o) => o.state == _OpState.queued).toList();
      final running = _markOutcomeReported(id, order, sentOnly: false);
      _ops.removeWhere((o) => o.state != _OpState.running);
      final lost = _lostSummary(dropped);
      final gone = selfAction ? null : _goneMessage(order);
      final pendingNote = _runningNote(running);
      if (lost != null) {
        // Bekleyen otomatik çıkış iptal: garson mesajı ve ekranı görsün
        // (aksi halde "kayıt bitince çıkılacak" deyip ürünler kaydedilmeden
        // sayfa kapanırdı).
        _leaveRequested = false;
        _showMessage(
          [
            '${gone ?? 'Adisyon kapandı.'} $lost Masayı tekrar açıp ekleyin.',
            if (pendingNote != null) pendingNote,
          ].join(' '),
          replace: replace,
        );
      } else if (gone != null) {
        _showMessage(
          [gone, if (pendingNote != null) pendingNote].join(' '),
          replace: replace,
        );
      }
    }
    _checkIdle();
    _refresh();
    _maybeAutoAttach();
  }

  /// Kapanan / iptal edilen / silinen [id] adisyonuna yazılmakta olan
  /// (running) ürün / adet işlemleri: sonuçları (kaydedildi / kaydedilemedi)
  /// kapanış türüne göre ürün adıyla bildirilsin diye işaretlenir.
  /// [sentOnly]: yalnızca sunucuya gönderilmiş olanlar (kayıtta çalışan ya da
  /// devralınan); henüz gönderilmemiş işlem (adisyon açılıyor) yeni adisyona
  /// yazılacağı için sayılmaz.
  List<_PendingOp> _markOutcomeReported(
    String id,
    OrderModel? order, {
    required bool sentOnly,
  }) {
    final running =
        _ops
            .where(
              (o) =>
                  o.state == _OpState.running &&
                  o.kind != _OpKind.note &&
                  o.orderId == id &&
                  (!sentOnly || o.inRegistry || o.adopted),
            )
            .toList();
    for (final o in running) {
      final w = o.write ?? (o.opId == null ? null : _writes.entry(o.opId!));
      if (w == null) continue;
      w.reportOutcome = true;
      // Sonuç mesajı kapanış türüne göre: kapatılan adisyon hesaptadır,
      // iptal edilen / silinen hiçbir hesapta değildir.
      w.goneStatus = order?.status;
    }
    return running;
  }

  /// "… kaydı sürüyor; sonucu ayrıca bildirilecek." (boşsa null).
  String? _runningNote(List<_PendingOp> running) {
    if (running.isEmpty) return null;
    final names = _quotedNames(running.map((o) => o.productName));
    return running.length == 1
        ? '$names kaydı sürüyor; sonucu ayrıca bildirilecek.'
        : '$names kayıtları sürüyor; sonuçları ayrıca bildirilecek.';
  }

  /// Başka cihazda kapanan / iptal edilen / silinen adisyon mesajı. Çift
  /// açılışta otomatik iptal edilen boş kopya ('duplicate') için mesaj yok.
  static String? _goneMessage(OrderModel? order) {
    if (order?.cancelReason == 'duplicate') return null;
    return switch (order?.status) {
      OrderStatus.closed => 'Bu adisyon başka bir cihazda kapatıldı.',
      OrderStatus.cancelled => 'Bu adisyon başka bir cihazda iptal edildi.',
      _ => 'Bu adisyon başka bir cihazda silindi.',
    };
  }

  /// 'Tekrar Dene' / 'Yenile': hatayı temizler, aboneliği iptal eder,
  /// durumu sıfırlar ve yeniden başlatır. Her iki yolda da bağlanılan adisyon
  /// (doğrulanmış olsa da) sunucudan bir kez okunur.
  void _retry() {
    _loadError = null;
    _streamError = null;
    if (_hasUnsaved || _hasUnconfirmed) {
      // Bekleyen ya da yazılmış ama canlı bağlantıda henüz görünmemiş
      // değişiklikler var: durumu silmeden yalnızca canlı aboneliği yenile.
      // (Tam sıfırlama yazılmış ürünleri ekrandan siler, adisyon bayat
      // önbellekten gelirdi; garson aynı ürünü tekrar girerdi.) Onay
      // zamanlayıcısı ve "sunucu onayı bekleniyor" durumu korunur.
      final id = _orderId;
      if (id != null) {
        final keep = _serverOrder;
        final failures = _confirmFailures;
        final note = _noteOverride;
        _sub?.cancel();
        _sub = null;
        _orderId = null;
        _forceSyncNextAttach = true;
        _attach(id, initial: keep);
        _confirmFailures = failures;
        _noteOverride = note;
        _armConfirm();
      }
      _refresh();
      return;
    }
    _sub?.cancel();
    _sub = null;
    _orderId = null;
    _serverOrder = null;
    _noteOverride = null;
    _firstSnapshotSeen = false;
    _firstSnapshotAt = null;
    // Buraya yalnızca kaydedilmemiş / onay bekleyen değişiklik YOKKEN gelinir;
    // kalanlar başka adisyonlara ait (zaten anlamsız) yazılmış işlemlerdir.
    _ops.clear();
    _confirmTimer?.cancel();
    _confirmTimer = null;
    _confirmFailures = 0;
    _forceSyncNextAttach = true;
    ref.invalidate(openOrdersStreamProvider);
    _openOrders = null;
    _bootstrap();
    _refresh();
  }

  /// Masadaki diğer açık adisyona geçer. Yazılmış ama canlı snapshot'ta henüz
  /// görünmeyen ürünler varken geçilmez: geçişte ekrandan silinir, geri
  /// dönünce önbellekteki bayat kopya görünür, garson ürünü tekrar girerdi.
  /// Önce snapshot'ın bunları içermesi (appliedOps) kısa süre beklenir.
  Future<void> _switchTo(OrderModel other) async {
    if (_hasUnsaved) {
      _showMessage('Kaydediliyor, lütfen birkaç saniye sonra tekrar deneyin.');
      return;
    }
    var target = other;
    if (_hasUnconfirmed) {
      final from = _orderId;
      final seqBefore = _seq;
      await _waitConfirmed();
      if (_disposed || _orderId != from) return;
      if (_unsettledAfterConfirmWait(seqBefore)) return;
      // Beklerken diğer adisyon kapanmış olabilir.
      final latest =
          (_openOrders ?? const <OrderModel>[])
              .where((o) => o.id == other.id)
              .firstOrNull;
      if (latest == null || !latest.isOpen || _deadOrders.contains(latest.id)) {
        return;
      }
      target = latest;
    }
    _forceSyncNextAttach = true;
    _attach(target.id, initial: target);
  }

  // ── Kuyruk ─────────────────────────────────────────────────────────────

  Future<void> _whenIdle() {
    if (!_hasUnsaved) return Future<void>.value();
    final c = Completer<void>();
    _idleWaiters.add(c);
    return c.future;
  }

  void _checkIdle() {
    if (_hasUnsaved || _idleWaiters.isEmpty) return;
    final waiters = List<Completer<void>>.of(_idleWaiters);
    _idleWaiters.clear();
    for (final c in waiters) {
      if (!c.isCompleted) c.complete();
    }
  }

  void _kick() {
    if (_runnerActive) return;
    _runnerActive = true;
    Future<void>.delayed(_coalesceWindow, _drain);
  }

  Future<void> _drain() async {
    try {
      while (true) {
        final next = _ops.where((o) => o.state == _OpState.queued).firstOrNull;
        if (next == null) break;
        await _execute(next);
      }
    } finally {
      _runnerActive = false;
      _checkIdle();
      // Kuyruk boşaldı: bu sırada masada (başka cihazda) açılmış bir adisyon
      // varsa ona bağlan.
      _maybeAutoAttach();
      _refresh();
    }
  }

  Future<void> _execute(_PendingOp op) async {
    final tenantId = _tenantId;
    op.state = _OpState.running;
    _refresh();
    try {
      if (tenantId == null) {
        throw const OrderException('İşletme seçili değil.');
      }
      switch (op.kind) {
        case _OpKind.add:
          await _writeAdd(op, tenantId);
        case _OpKind.delta:
          await _writeDelta(op, tenantId);
        case _OpKind.note:
          await _writeNote(op, tenantId);
      }
    } on _UnverifiedWrite {
      _onOpUnverified(op);
    } catch (e) {
      if (op.abandoned) {
        // Çıkışta düşüldü ve bildirildi (hiç gönderilmedi); ikinci mesaj yok.
        _ops.remove(op);
      } else {
        _onOpFailed(op, e);
      }
    } finally {
      _checkIdle();
      _refresh();
    }
  }

  /// Başarısız işlem ekrandan geri alınır ve Türkçe hata gösterilir.
  /// Buraya yalnızca KESİN sonuçlar gelir: ürün / adet yazmasında kalıcı hata
  /// (işlem uygulanmadı; belirsiz bağlantı hataları [PendingOrderWrites]
  /// içinde aynı kimlikle yeniden denenir), adisyon açılamadı ya da not.
  void _onOpFailed(_PendingOp op, Object e) {
    _ops.remove(op);
    if (op.kind == _OpKind.add) {
      // Bu eklemeye bağlı (geçici satır üzerindeki) azaltmalar da düşer.
      _ops.removeWhere(
        (o) =>
            o.state == _OpState.queued &&
            o.kind == _OpKind.delta &&
            o.itemId == null &&
            o.productId == op.productId &&
            o.unitPriceKurus == op.unitPriceKurus,
      );
    }
    _failureCount++;

    var text = userMessage(e);
    // Adisyon açılamadı (ör. bağlantı yok; ensureOpenOrder artık hemen hata
    // verir): sıradaki işlemlerin hepsi aynı hatayı alacaktı. Tek tek
    // denenip ekranda asılı kalmasınlar; tek mesajla bildirilir.
    final openFailed =
        op.kind != _OpKind.delta && op.startedAtMs == null && _orderId == null;
    if (openFailed) {
      final rest = _ops.where((o) => o.state == _OpState.queued).toList();
      _ops.removeWhere(rest.contains);
      final lost = _lostSummary([op, ...rest]);
      if (lost != null) text = '$text $lost';
    } else if (op.kind == _OpKind.add) {
      // Hangi ürünün kaydedilemediği her zaman belli olsun.
      text = '"${op.productName}" kaydedilemedi: $text';
    } else if (op.kind == _OpKind.delta) {
      text = '"${op.productName}" adet değişikliği kaydedilemedi: $text';
    }
    final failedOrder = op.orderId;
    final notOpen = e is OrderNotOpenException;
    if (notOpen && failedOrder != null) _notOpenShown.add(failedOrder);
    // Adisyon başka cihazda kapandıktan sonra (ya da kapanış snapshot'ı
    // gelmeden "açık değil" hatası) gelen hata, "kapatıldı / N ürün
    // kaydedilmedi" mesajını ekrandan silmesin; ardından sıraya girsin.
    // Sayfadan çıkılmışsa da çıkışta gösterilen özetin ardından gelsin.
    final orderGone =
        failedOrder != null &&
        failedOrder != _orderId &&
        _deadOrders.contains(failedOrder);
    // Kapanmış bu ekranın yazmasını devralan açık ekran sonucu ürün adıyla
    // zaten bildirdi (bkz. [_onPendingWritesChanged]): tekrarlanmaz.
    if (!op.adopted && (op.write?.outcomeReported ?? false)) return;
    _showMessage(
      text,
      replace: !(_leftPage || _disposed || notOpen || orderGone),
    );
  }

  /// Yeniden denemeler tükendi: yazma sunucuya ulaşmış OLABİLİR. Ekrandan
  /// (toplamdan) çıkar ama kayıtta "doğrulanamadı" olarak kalır (bantta
  /// gösterilir); kanıt gelirse sessizce düşer. Garsona körlemesine "tekrar
  /// ekleyin" denmez: önce bağlantı gelince adisyona bakması söylenir.
  void _onOpUnverified(_PendingOp op) {
    _ops.remove(op);
    _failureCount++;
    final text =
        op.kind == _OpKind.add
            ? '"${op.productName}" kaydı doğrulanamadı; bağlantı gelince '
                'adisyonu kontrol edin — görünmüyorsa ekleyin.'
            : '"${op.productName}" adet değişikliği doğrulanamadı; bağlantı '
                'gelince adisyonu kontrol edin.';
    _showMessage(text, replace: !(_leftPage || _disposed));
    // Kanıt gelirse kayıttaki girdi sessizce düşer.
    unawaited(_syncFromServer());
  }

  Future<String> _ensureOrder() {
    if (_disposed || _leftPage) {
      // Kapanmış ekran adisyon AÇMAZ (masada hayalet adisyon kalmasın).
      return Future<String>.error(
        const OrderException('Adisyon ekranı kapandı; işlem yapılmadı.'),
      );
    }
    final id = _orderId;
    if (id != null) return Future<String>.value(id);
    if (_explicitOrderId != null) {
      return Future<String>.error(
        const OrderException(
          'Bu adisyon artık açık değil. Yeni sipariş için masalar ekranından '
          'masayı seçin.',
        ),
      );
    }
    return _creating ??= _createOrder();
  }

  /// Masaya açık adisyon bulur ya da açar. ensureOpenOrder sorguyu ve
  /// oluşturmayı SUNUCUDA yapar; bağlantı yoksa hemen hata verir (çevrimdışı
  /// kuyruğa boş adisyon bırakmaz). Hata [_onOpFailed]'da gösterilir; bekleyen
  /// işlemler düşer ve `_whenIdle` bekleyenleri çözülür.
  Future<String> _createOrder() async {
    try {
      final id = await _repo.ensureOpenOrder(
        _tenantId!,
        tableId: _tableId,
        isPackage: _isPackage,
      );
      // Sunucu sorgusu / transaction ile bulundu ya da açıldı: açık olduğu
      // doğrulandı (ayrıca sunucu okumasına gerek yok).
      _verifiedOrders.add(id);
      if (!_disposed && _orderId != id) _attach(id);
      return id;
    } finally {
      _creating = null;
      _refresh();
    }
  }

  /// Yazma başlarken: hedef adisyon, başlangıç zamanı, yazma sırası ve
  /// işlemin yazılacağı `rev` için alt sınır (yalnızca taşma yedek kuralı
  /// için; bkz. [_overflowCovered]).
  void _beginWrite(_PendingOp op, String orderId) {
    op.orderId = orderId;
    op.startedAtMs = _nowMs();
    op.writeSeq = ++_writeSeq;
    // Bu adisyonun görülmüş en yeni durumu işlemi içermiyor (henüz
    // gönderilmedi): işlemin rev'i bundan büyük olacak.
    final s = _serverOrder;
    final seen =
        (s != null && s.id == orderId)
            ? s
            : _openOrders?.where((o) => o.id == orderId).firstOrNull;
    op.revFloor = seen == null ? null : seen.rev + 1;
  }

  /// Ürün ekleme. Kayda verilmeden ÖNCEKİ her beklemeden (adisyon açılması,
  /// kapanan adisyonun sunucu okuması) sonra sayfadan çıkılıp çıkılmadığına
  /// bakılır: çıkıldıysa işlem hiç gönderilmez (çıkışta ürün adıyla
  /// "kaydedilmedi" denildi; yeni ekran onu bilmez, garson yeniden ekler).
  Future<void> _writeAdd(_PendingOp op, String tenantId) async {
    var orderId = await _ensureOrder();
    if (_dropIfAbandoned(op)) return;
    _beginWrite(op, orderId);
    var outcome = await _submit(op, tenantId, orderId);
    if (outcome is WriteRejected &&
        outcome.error is OrderException &&
        _mayReopen(op, outcome)) {
      final closed = await _reopenableAfter(orderId, tenantId);
      if (_dropIfAbandoned(op)) return;
      if (closed != null) {
        // İşlem eski adisyona KESİNLİKLE yazılmadı (transaction belgeyi
        // okudu, kimlik yoktu, adisyon açık değildi): ancak bundan sonra
        // yeni adisyona yazılabilir.
        final closedId = orderId;
        // "Adisyon kapatıldı" özetinde sonucunun ayrıca bildirileceği
        // söylendiyse yeni adisyona yazıldığı da söylenir.
        final announced = op.write?.reportOutcome ?? false;
        _detach(closedId);
        _writes.orderGone(tenantId, closedId);
        _ops.removeWhere(
          (o) => o.state == _OpState.written && o.orderId == closedId,
        );
        // Yeni adisyon açılırken hata olursa "adisyon açılamadı" sayılsın.
        op.startedAtMs = null;
        op.revFloor = null;
        orderId = await _ensureOrder();
        if (_dropIfAbandoned(op)) return;
        // Aynı işlem kimliği aynı belgeye ikinci kez gönderilmez (yalnızca
        // FARKLI, yeni açılan adisyona yazılır).
        if (orderId == closedId) throw outcome.error;
        if (announced) op.announceReopenFrom = closed.status;
        _beginWrite(op, orderId);
        outcome = await _submit(op, tenantId, orderId);
      }
    }
    _finishWrite(op, outcome);
  }

  /// Sayfadan çıkıldı ve işlem henüz kayda verilmedi: gönderilmez, ekrandan
  /// çıkar. (Normalde çıkışta [_dropUnsentOps] onu ürün adıyla bildirmiştir;
  /// bildirilmediyse burada bildirilir.) Dönen değer: işlem düşüldü mü.
  bool _dropIfAbandoned(_PendingOp op) {
    if (!op.abandoned && !_disposed && !_leftPage) return false;
    _ops.remove(op);
    if (!op.abandoned) {
      op.abandoned = true;
      _showMessage(
        'Adisyon ekranından çıkıldı; ${_lostLabels([op]) ?? ''} Masayı '
        'tekrar açıp ekleyin.',
        replace: false,
      );
    }
    return true;
  }

  /// "Adisyon açık değil" reddinden sonra masaya yeni adisyon açılıp ürün
  /// oraya yazılabilir mi? Yalnızca açık ekranda, İLK denemede ve dokunuştan
  /// kısa süre ([_reopenWindow]) sonra gelen redde: kural, garson dokunduğu
  /// anda adisyonun zaten kapalı olduğu (bayat önbellek) ya da garsonun kendi
  /// '-' dokunuşuyla boş kalıp iptal olduğu durum içindir. Yeniden denemeler
  /// ya da kayıt sırası yüzünden dakikalar sonra gelen red, dokunuştan SONRA
  /// kapatılmış bir hesaba aittir: ürün kapanmış ekrandan sessizce yeni (ya
  /// da sonraki müşterinin) adisyonuna yazılmaz; ürün adıyla hata gösterilir.
  bool _mayReopen(_PendingOp op, WriteRejected outcome) {
    if (_disposed || _leftPage || outcome.attempts != 1) return false;
    final tapped = op.createdAtTick;
    return tapped != null &&
        _clock.elapsedMilliseconds - tapped < _reopenWindow.inMilliseconds;
  }

  /// Yazmayı [PendingOrderWrites] kaydına verir: aynı adisyona önceki
  /// yazmalar (başka ekranınkiler dahil) bitince çalışır; belirsiz hatada
  /// AYNI kimlik / satır id'si / adisyonla yeniden denenir. Sayfa kapansa da
  /// sürer.
  Future<WriteOutcome> _submit(
    _PendingOp op,
    String tenantId,
    String orderId,
  ) async {
    final opId = op.opId!;
    final w =
        op.kind == _OpKind.add
            ? PendingWrite.add(
              tenantId: tenantId,
              orderId: orderId,
              opId: opId,
              productId: op.productId,
              productName: op.productName,
              unitPrice: op.unitPrice,
              quantity: op.amount,
              lineId: op.lineId ??= OrderRepository.newLineId(op.productId),
              tableId: _tableId,
              isPackage: _isPackage,
              revFloor: op.revFloor,
            )
            : PendingWrite.delta(
              tenantId: tenantId,
              orderId: orderId,
              opId: opId,
              productId: op.productId,
              productName: op.productName,
              unitPrice: op.unitPrice,
              delta: op.amount,
              itemId: op.itemId,
              tableId: _tableId,
              isPackage: _isPackage,
              revFloor: op.revFloor,
            );
    op.write = w;
    op.inRegistry = true;
    try {
      return await _writes.write(w);
    } finally {
      op.inRegistry = false;
    }
  }

  /// Kayıttan gelen sonuç: uygulandı → yazıldı; kalıcı hata → hata
  /// ([_onOpFailed]); doğrulanamadı → [_onOpUnverified].
  void _finishWrite(_PendingOp op, WriteOutcome outcome) {
    switch (outcome) {
      case WriteApplied():
        _markWritten(op);
      case WriteRejected(:final error):
        throw error;
      case WriteUnverified():
        throw const _UnverifiedWrite();
    }
  }

  /// Ekleme "adisyon açık değil" hatası verdiyse (bkz. [_mayReopen]):
  /// adisyon boş kaldığı için iptal olduysa ('empty') ya da bayat önbellekten
  /// bağlanılmışsa masaya yeni adisyon açılıp tekrar denenir; dönen değer
  /// sunucudaki kapalı adisyon. Başka cihaz kapattıysa null (hata
  /// gösterilir). (Açık ama "kalemsiz + tahsilatlı" adisyonda hata olduğu
  /// gibi gösterilir.)
  Future<OrderModel?> _reopenableAfter(String orderId, String tenantId) async {
    if (_explicitOrderId != null) return null;
    final OrderModel? fresh;
    try {
      // Karar sunucudaki duruma göre verilir (önbellek bayat olabilir).
      fresh = await _repo.getOrder(tenantId, orderId, serverOnly: true);
    } catch (_) {
      return null;
    }
    if (fresh == null || fresh.isOpen) return null;
    if (fresh.status == OrderStatus.cancelled &&
        fresh.cancelReason == 'empty') {
      return fresh;
    }
    return _verifiedOrders.contains(orderId) ? null : fresh;
  }

  Future<void> _writeDelta(_PendingOp op, String tenantId) async {
    final String orderId;
    final target = op.targetOrderId;
    if (target != null) {
      if (target != _orderId) {
        throw const OrderException(
          'Kalem bulunamadı; adisyon değişmiş olabilir.',
        );
      }
      orderId = target;
    } else {
      // Geçici satır: önündeki ekleme (seri kuyruk) adisyonu zaten açtı.
      final current = _orderId;
      if (current == null) {
        throw const OrderException(
          'Kalem bulunamadı (başka bir cihazda silinmiş olabilir).',
        );
      }
      orderId = current;
    }
    if (op.amount < 0) _negativeDeltaOrders.add(orderId);
    _beginWrite(op, orderId);
    // Geçici satır (itemId yok): satır, sunucuda transaction İÇİNDE ürün +
    // fiyat (+ notsuz) ile bulunur; addProduct'ın birleştirme kuralı. Ekrandan
    // ya da ayrı bir okumayla çözülmez: aktif dinleyici varken okuma, önündeki
    // eklemenin az önce açtığı satırı henüz göstermeyebilir ("Kalem
    // bulunamadı" hatasıyla dokunuş kaybolurdu). Kayıt, aynı adisyona
    // yazmaları seri çalıştırır: önündeki ekleme (başka ekranınki olsa da)
    // bitmeden başlamaz.
    _finishWrite(op, await _submit(op, tenantId, orderId));
  }

  Future<void> _writeNote(_PendingOp op, String tenantId) async {
    final text = (op.note ?? '').trim();
    var orderId = _orderId;
    if (orderId == null) {
      // Not silinecekse ve adisyon yoksa yapılacak bir şey yok.
      if (text.isEmpty) {
        _ops.remove(op);
        return;
      }
      orderId = await _ensureOrder();
    }
    op.orderId = orderId;
    final started = _nowMs();
    op.startedAtMs = started;
    await _repo.updateCustomerNote(tenantId, orderId, text);
    _ops.remove(op);
    if (_orderId == orderId) {
      _noteOverride = text;
      _noteOverrideSince = started;
    }
  }

  void _markWritten(_PendingOp op) {
    op.writtenAtTick = _clock.elapsedMilliseconds;
    op.state = _OpState.written;
    final w = op.write;
    final reopenedFrom = op.announceReopenFrom;
    if (reopenedFrom != null) {
      // Özette "sonucu ayrıca bildirilecek" denmişti; ürün kapanan adisyona
      // değil, masada yeni açılan adisyona yazıldı.
      _showMessage(
        '"${op.productName}" önceki adisyon '
        '${reopenedFrom == OrderStatus.cancelled ? 'iptal edildiği' : 'kapandığı'} '
        'için masada açılan yeni adisyona kaydedildi.',
        replace: false,
      );
    } else if (w != null && w.reportOutcome) {
      // "Adisyon kapatıldı / iptal edildi" özetinde sonucu ayrıca
      // bildirileceği söylenmişti. Yalnızca KAPATILAN adisyon hesaptadır.
      _showMessage(_goneOutcomeMessage(op, w.goneStatus), replace: false);
    }
    // rev alt sınırı: onay anında elimizdeki durum (onaydan ÖNCE gelmiş)
    // işlemi içermiyorsa işlemin rev'i ondan büyüktür. (Sınırı yükseltmek
    // güvenli yöndür: taşma yedek kuralı yalnızca daha geç devreye girer.)
    final s = _boundServerOrder;
    if (s != null && s.id == op.orderId && !s.appliedOps.contains(op.opId)) {
      final floor = s.rev + 1;
      final cur = op.revFloor;
      if (cur == null || cur < floor) op.revFloor = floor;
    }
    w?.revFloor = op.revFloor;
    // Yazma başarılı: adisyon sunucuda açıktı.
    final id = op.orderId;
    if (id != null) _verifiedOrders.add(id);
    _dropCoveredOps();
    _armConfirm();
  }

  /// Kapanan / iptal edilen / silinen adisyona yazılmış işlemin sonucu.
  static String _goneOutcomeMessage(_PendingOp op, OrderStatus? status) {
    final name = '"${op.productName}"';
    final add = op.kind == _OpKind.add;
    return switch (status) {
      OrderStatus.closed =>
        add
            ? '$name kapanan adisyona kaydedilmişti; hesapta yer alıyor.'
            : '$name adet değişikliği kapanan adisyona kaydedilmişti.',
      OrderStatus.cancelled =>
        add
            ? '$name iptal edilen adisyona yazılmıştı; hiçbir hesapta yok. '
                'Gerekiyorsa masayı açıp yeniden ekleyin.'
            : '$name adet değişikliği iptal edilen adisyona yazılmıştı; '
                'hiçbir hesapta yok.',
      _ =>
        add
            ? '$name silinen adisyona yazılmıştı; hiçbir hesapta yok. '
                'Gerekiyorsa masayı açıp yeniden ekleyin.'
            : '$name adet değişikliği silinen adisyona yazılmıştı; hiçbir '
                'hesapta yok.',
    };
  }

  /// Ekrandaki sunucu durumunun (bağlı adisyonun son snapshot'ı) İÇERDİĞİ
  /// işlemler. Tek kanıt belgenin `appliedOps` listesidir:
  /// * Kimliği listede olan (çalışan ya da yazılmış) işlem o durumdadır.
  /// * Bu cihazın aynı adisyona SONRA yazdığı bir işlem listedeyse, ondan
  ///   önce yazılanlar da o durumdadır (kuyruk seri: sonraki yazma, öncekinin
  ///   commit onayından sonra başladı ve onu içeren belgeyi okuyup yazdı).
  /// * Liste taşması (bkz. [_overflowCovered]).
  /// Saat, `updatedAt` ya da içerik tahmini kullanılmaz; kanıt yoksa işlem
  /// gösterilmeye devam eder (kısa süre fazla göstermek, gizleyip garsona
  /// tekrar girdirmekten güvenlidir).
  Set<_PendingOp> _coveredOps() {
    final s = _boundServerOrder;
    if (s == null || _ops.isEmpty) return const {};
    final applied = s.appliedOps.toSet();
    var lastSeen = -1;
    for (final o in _ops) {
      final seq = o.writeSeq;
      if (seq == null || o.state == _OpState.queued || o.orderId != s.id) {
        continue;
      }
      if (applied.contains(o.opId) && seq > lastSeen) lastSeen = seq;
    }
    final full = s.appliedOps.length >= OrderMutations.appliedOpsLimit;
    final covered = <_PendingOp>{};
    for (final o in _ops) {
      if (o.opId == null || o.state == _OpState.queued) continue;
      if (applied.contains(o.opId)) {
        covered.add(o);
        continue;
      }
      if (o.state != _OpState.written || o.orderId != s.id) continue;
      final seq = o.writeSeq;
      if ((seq != null && seq < lastSeen) || (full && _overflowCovered(o, s))) {
        covered.add(o);
      }
    }
    return covered;
  }

  /// Taşma yedek kuralı: liste dolu ([OrderMutations.appliedOpsLimit]) ve
  /// yazılmış işlemin kimliği listede yoksa, kimlik sonradan yazılan işlemler
  /// yüzünden listeden düşmüş olabilir. Bunun için işlemden sonra en az liste
  /// boyu kadar yazma (her biri `rev`'i 1 artırır) gerekir. Kapsanmış
  /// sayılması için snapshot yazma onayından SONRA canlı dinleyiciden gelmiş
  /// olmalı ve:
  /// * işlemin `rev` alt sınırı biliniyorsa: snapshot'ın `rev`'i bu sınırı
  ///   en az liste boyu kadar geçmiş ve yazmanın üzerinden [_overflowGrace]
  ///   geçmiş olmalı (işlemi içermeyen, yazmadan önceki bir durumun `rev`'i
  ///   sınırın altında kalır);
  /// * bilinmiyorsa: snapshot yazmadan en az [_overflowBlindAfter] sonra
  ///   gelmiş olmalı.
  bool _overflowCovered(_PendingOp o, OrderModel s) {
    final written = o.writtenAtTick;
    final received = _serverOrderTick;
    if (written == null || received == null || received < written) {
      return false;
    }
    final floor = o.revFloor;
    if (floor != null) {
      return s.rev >= floor + OrderMutations.appliedOpsLimit &&
          _clock.elapsedMilliseconds - written >= _overflowGrace.inMilliseconds;
    }
    return received - written >= _overflowBlindAfter.inMilliseconds;
  }

  /// [s] bir işlemi içermiyorsa (liste dolu değilken kimlik yok) o işlemin
  /// `rev`'i [s]'ninkinden büyük olacak: alt sınır güncellenir.
  void _refineRevFloors(OrderModel s) {
    if (s.appliedOps.length >= OrderMutations.appliedOpsLimit) return;
    final floor = s.rev + 1;
    for (final o in _ops) {
      if (o.opId == null ||
          o.state == _OpState.queued ||
          o.orderId != s.id ||
          s.appliedOps.contains(o.opId)) {
        continue;
      }
      final cur = o.revFloor;
      if (cur == null || cur < floor) {
        o.revFloor = floor;
        o.write?.revFloor = floor;
      }
    }
  }

  /// Ekrandaki sunucu durumunun içerdiği yazılmış işlemleri (ve başka
  /// adisyona ait yazılmışları) düşer. Kanıt yoksa düşmez; [_confirmWrites]
  /// "sunucu onayı bekleniyor" işaretini gösterip yeniden dener.
  ///
  /// Kanıtla düşen işlemler kayıttan da ([PendingOrderWrites]) silinir.
  /// Başka adisyona ait yazılmışlar yalnızca bu ekrandan çıkar: kayıtta
  /// onaylanmamış olarak yaşar (o adisyon yeniden açılınca gösterilir).
  void _dropCoveredOps() {
    final covered = _coveredOps();
    final confirmed = <String>[];
    _ops.removeWhere((o) {
      if (o.state != _OpState.written) return false;
      if (covered.contains(o)) {
        final id = o.opId;
        if (id != null) confirmed.add(id);
        return true;
      }
      return o.orderId != _orderId;
    });
    if (!_hasUnconfirmed) {
      _confirmTimer?.cancel();
      _confirmTimer = null;
      _confirmFailures = 0;
    }
    _settleConfirmWaiters();
    if (confirmed.isNotEmpty) _writes.confirm(confirmed);
  }

  /// Kayıttaki, bağlı adisyona ait (bu ekranın kuyruğunda olmayan)
  /// yazılıyor / onay bekleyen yazmaları devralır: kanıt gelene kadar
  /// gösterilir, YAZILMAZ. Sıradaki (henüz gönderilmemiş) işlemlerin önüne
  /// konur: onlardan önce yazıldılar (kayıt aynı adisyona yazmaları seri
  /// çalıştırır). Dönen değer: yeni işlem devralındı mı.
  bool _adoptPendingWrites() {
    final id = _orderId;
    final tenantId = _tenantId;
    if (id == null || tenantId == null || _disposed) return false;
    final known = {
      for (final o in _ops)
        if (o.opId != null) o.opId!,
    };
    var added = false;
    for (final w in _writes.entriesFor(tenantId, id)) {
      if (w.status == PendingWriteStatus.uncertain || known.contains(w.opId)) {
        continue;
      }
      final op = _PendingOp.adopted(w, seq: ++_seq);
      // Seri kuyruk kuralı (bkz. [_coveredOps]): devralınan yazma, bu
      // ekranın bundan sonra başlatacaklarından önce yazılır.
      op.writeSeq = ++_writeSeq;
      if (op.state == _OpState.written) {
        // Gerçek yazma anı bilinmiyor; şimdiki an güvenli yöndür (taşma
        // yedek kuralı yalnızca daha geç devreye girer).
        op.writtenAtTick = _clock.elapsedMilliseconds;
      }
      final firstQueued = _ops.indexWhere((o) => o.state == _OpState.queued);
      if (firstQueued < 0) {
        _ops.add(op);
      } else {
        _ops.insert(firstQueued, op);
      }
      added = true;
    }
    return added;
  }

  /// Kayıt değişti: devralınan işlemlerin durumu güncellenir (yazıldı /
  /// sonuçlandı), bağlı adisyona yeni yazmalar (başka ekrandan) devralınır.
  ///
  /// Devralınan işlem başarısız biterse bu ekranın kendi işlemindeki gibi
  /// sayılır (`_failureCount`): bekleyen "Hesabı Kapat" / Geri durur, garson
  /// ekranda görür. Doğrulanamadı → bantta gösterilir; kalıcı hata → ürün
  /// adıyla burada bildirilir (kapanmış başlatan ekran tekrarlamaz). Kanıt,
  /// adisyonun kapanması ya da sürenin dolması başarısızlık sayılmaz.
  void _onPendingWritesChanged() {
    if (_disposed) return;
    var changed = false;
    final rejected = <(_PendingOp, Object)>[];
    for (final op in _ops.where((o) => o.adopted).toList()) {
      final mine = op.write!;
      final w = _writes.entry(op.opId!);
      final replaced = w != null && !identical(w, mine);
      if (w == null || replaced || w.status == PendingWriteStatus.uncertain) {
        // Kanıt geldi, kalıcı hata, adisyon kapandı ya da doğrulanamadı
        // (belirsizler bantta gösterilir): ekrandan çıkar.
        _ops.remove(op);
        changed = true;
        if (w != null && !replaced) {
          // Doğrulanamadı (bantta gösterilir).
          _failureCount++;
        } else if (w == null) {
          if (mine.outcome case WriteRejected(:final error)) {
            rejected.add((op, error));
          }
        }
      } else if (w.status == PendingWriteStatus.written &&
          op.state == _OpState.running) {
        op.state = _OpState.written;
        op.writtenAtTick = _clock.elapsedMilliseconds;
        op.revFloor ??= w.revFloor;
        changed = true;
      }
    }
    if (_adoptPendingWrites()) changed = true;
    for (final (op, error) in rejected) {
      // Kesinlikle yazılmadı: ürün adıyla bildirilir, sayılır.
      _onOpFailed(op, error);
      op.write?.outcomeReported = true;
    }
    if (changed) {
      _dropCoveredOps();
      _armConfirm();
      _checkIdle();
      _maybeAutoAttach();
    }
    _refresh();
  }

  void _armConfirm([Duration delay = _confirmAfter]) {
    if (_disposed || _confirmTimer != null || !_hasUnconfirmed) return;
    _confirmTimer = Timer(delay, () {
      _confirmTimer = null;
      unawaited(_confirmWrites());
    });
  }

  /// Yazılmış ama canlı snapshot'ta henüz görünmeyen değişiklikler: adisyon
  /// sunucudan bir kez daha okunur (dinleyici güncel değilse yeni durumu
  /// getirir; kapanmışsa fark edilir). Okumadan sonra da kanıt yoksa
  /// değişiklikler ekranda kalır, "sunucu onayı bekleniyor" işareti
  /// gösterilir ve artan aralıklarla yeniden denenir.
  Future<void> _confirmWrites() async {
    if (_disposed) return;
    _dropCoveredOps();
    if (!_hasUnconfirmed) {
      _refresh();
      return;
    }
    await _syncFromServer();
    if (_disposed) return;
    _dropCoveredOps();
    if (_hasUnconfirmed) {
      // Okuma başarısız ya da canlı görünüm bu yazmaları hâlâ içermiyor.
      _confirmFailures++;
      final secs = math.min(
        _confirmRetryMax.inSeconds,
        1 << math.min(_confirmFailures, 5),
      );
      _armConfirm(Duration(seconds: secs));
    }
    _refresh();
  }

  /// Bağlı adisyona yazılmış işlemlerin canlı snapshot'ta görünmesini en
  /// fazla [timeout] kadar bekler (bu arada sunucudan bir kez okunur).
  /// [timeout] null: süresiz (adisyon değişince / sayfa kapanınca da biter).
  /// Dönen değer: onay bekleyen yazma kalmadı mı.
  Future<bool> _waitConfirmed([Duration? timeout = _confirmWaitMax]) async {
    if (_disposed) return false;
    if (!_hasUnconfirmed) return true;
    final c = Completer<void>();
    _confirmWaiters.add(c);
    unawaited(_syncFromServer());
    try {
      // timeout: kaynak tamamlanınca zamanlayıcısı iptal edilir.
      await (timeout == null ? c.future : c.future.timeout(timeout));
    } on TimeoutException {
      // Süre doldu; aşağıda durum kontrol edilir.
    } finally {
      _confirmWaiters.remove(c);
    }
    return !_disposed && !_hasUnconfirmed;
  }

  /// [_waitConfirmed] DÖNDÜKTEN sonra (bekleme `_seq` == [seqBefore] iken,
  /// kaydedilmemiş işlem yokken başladı): hâlâ kaydedilen ya da canlı
  /// snapshot'ta görünmeyen değişiklik varsa uygun mesajı gösterir ve true
  /// döner (hesap ekranına / diğer adisyona geçilmez).
  /// Bekleme sürerken ürün paneli açıktır; garsonun bu arada girdiği ürün /
  /// adet değişikliği, bekleme tamamlandığında hâlâ yazılıyor olabilir:
  /// geçilseydi hesap ekranı kayıtlı toplamdan farklı (henüz commit olmamış
  /// ürünü içeren) toplamla açılır, kasiyer o ürün yazılmadan kapatırsa ürün
  /// hesaba girmezdi.
  bool _unsettledAfterConfirmWait(int seqBefore) {
    if (_hasUnsaved) {
      _showMessage('Kaydediliyor, lütfen birkaç saniye sonra tekrar deneyin.');
      return true;
    }
    if (!_hasUnconfirmed) return false;
    // Beklemeden ÖNCE yazılmış bir değişiklik hâlâ görünmüyorsa bağlantı
    // sorunu olabilir; yalnızca bekleme sırasında girilenler onay bekliyorsa
    // kayıt henüz sürüyor demektir (bağlantı uyarısı yanıltıcı olurdu).
    final stale = _ops.any(
      (o) =>
          o.state == _OpState.written &&
          o.orderId == _orderId &&
          o.seq <= seqBefore,
    );
    _showMessage(
      stale
          ? 'Eklenen ürünler sunucuda henüz doğrulanamadı; bağlantıyı kontrol '
              'edip birkaç saniye sonra tekrar deneyin.'
          : 'Kaydediliyor, lütfen birkaç saniye sonra tekrar deneyin.',
    );
    return true;
  }

  /// [_waitConfirmed] bekleyenlerini çözer: onay bekleyen yazma kalmadıysa
  /// ya da [force] (adisyon değişti / sayfa kapandı).
  void _settleConfirmWaiters({bool force = false}) {
    if (_confirmWaiters.isEmpty) return;
    if (!force && _hasUnconfirmed) return;
    final waiters = List<Completer<void>>.of(_confirmWaiters);
    _confirmWaiters.clear();
    for (final c in waiters) {
      if (!c.isCompleted) c.complete();
    }
  }

  // ── Ekranda gösterilen durum ───────────────────────────────────────────

  bool _opVisible(_PendingOp op, Set<_PendingOp> covered) {
    if (op.kind == _OpKind.note) return false;
    if (op.kind == _OpKind.delta &&
        op.targetOrderId != null &&
        op.targetOrderId != _orderId) {
      return false;
    }
    // Sunucu durumu bu işlemi zaten içeriyor: iki kez sayılmaz. (Çalışan
    // işlem commit olduysa snapshot onu içerir, olmadıysa içermez; iki
    // durumda da tam bir kez sayılır.)
    if (covered.contains(op)) return false;
    return switch (op.state) {
      _OpState.queued => true,
      _OpState.written => op.orderId == _orderId,
      _OpState.running => true,
    };
  }

  List<OrderItemModel> _displayItems() {
    var items = _serverOrder?.items ?? const <OrderItemModel>[];
    if (_ops.isEmpty) return items;
    final covered = _coveredOps();
    for (final op in _ops) {
      if (!_opVisible(op, covered)) continue;
      items = _applyOp(items, op);
    }
    return items;
  }

  /// Kaydediliyor (ya da sunucu onayı bekleyen) satırlar. Devralınan
  /// (başka ekranın) yazmalar onay gelene kadar hep işaretlidir.
  Set<String> _pendingLineIds(List<OrderItemModel> items) {
    final awaiting = _awaitingConfirm;
    final unsaved =
        _ops
            .where(
              (o) =>
                  o.kind != _OpKind.note &&
                  (o.state != _OpState.written ||
                      ((awaiting || o.adopted) && o.orderId == _orderId)),
            )
            .toList();
    if (unsaved.isEmpty) return const <String>{};
    return {
      for (final line in items)
        if (unsaved.any(
          (o) =>
              o.kind == _OpKind.add ? o.matchesLine(line) : o.targetsLine(line),
        ))
          line.id,
    };
  }

  /// Bağlı adisyonun kayıttaki "doğrulanamadı" girdileri (toplama
  /// katılmaz; bantta gösterilir, kanıt gelirse sessizce düşer).
  List<PendingWrite> _uncertainWrites() {
    final id = _orderId;
    final tenantId = _tenantId;
    if (id == null || tenantId == null) return const [];
    return [
      for (final w in _writes.entriesFor(tenantId, id))
        if (w.status == PendingWriteStatus.uncertain) w,
    ];
  }

  String? get _displayNote {
    final pending = _ops.where((o) => o.kind == _OpKind.note).lastOrNull;
    final n =
        pending != null
            ? pending.note
            : (_noteOverride ?? _serverOrder?.customerNote);
    return (n == null || n.trim().isEmpty) ? null : n.trim();
  }

  // ── Kullanıcı aksiyonları ──────────────────────────────────────────────

  bool _guardEditable() {
    if (_cancelling) return false;
    if (_explicitClosed) {
      _showMessage(
        'Bu adisyon artık açık değil. Yeni sipariş için masalar '
        'ekranından masayı seçin.',
      );
      return false;
    }
    return true;
  }

  /// Kalemsiz ama tahsilatlı ya da tahsilatı kalem toplamını aşan (eski
  /// sürüm) adisyona ürün eklenmez / '+' yapılmaz: sunucu da reddeder
  /// (OrderMutations.ensureNoCarryOver); burada beklemeden aynı mesaj
  /// gösterilir, dokunuş kuyruğa girmez.
  bool _blockedByLeftover() {
    final leftover = _leftoverKurus;
    if (leftover > 0) {
      _showMessage(OrderMutations.leftoverPayment(leftover).message);
      return true;
    }
    final excess = _excessKurus;
    if (excess > 0) {
      _showMessage(OrderMutations.excessPayment(excess).message);
      return true;
    }
    return false;
  }

  void _addOp({
    required String productId,
    required String productName,
    required double unitPrice,
    required int amount,
  }) {
    final seq = ++_seq;
    _ops.add(
      _PendingOp.add(
        seq: seq,
        opId: _nextOpId(seq),
        productId: productId,
        productName: productName,
        unitPrice: unitPrice,
        amount: amount,
      )..createdAtTick = _clock.elapsedMilliseconds,
    );
  }

  void _onProductTap(ProductModel p) {
    if (!_guardEditable()) return;
    if (_blockedByLeftover()) return;
    HapticFeedback.selectionClick();
    final priceKurus = toKurus(p.price);
    // Yalnızca HENÜZ GÖNDERİLMEMİŞ işleme birleştirilir (kimliği aynı kalır);
    // çalışan işlemin adedi değişmez.
    final queued =
        _ops
            .where(
              (o) =>
                  o.state == _OpState.queued &&
                  o.kind == _OpKind.add &&
                  o.productId == p.id &&
                  o.unitPriceKurus == priceKurus,
            )
            .firstOrNull;
    if (queued != null) {
      queued.amount += 1;
    } else {
      _addOp(
        productId: p.id,
        productName: p.name,
        unitPrice: p.price,
        amount: 1,
      );
    }
    _leaveRequested = false;
    _kick();
    _refresh();
  }

  void _onLineDelta(OrderItemModel line, int delta) {
    if (!_guardEditable()) return;
    if (delta > 0 && _blockedByLeftover()) return;
    if (delta < 0) {
      if (line.quantity <= line.paidQuantity) {
        _showMessage(
          '"${line.productName}" kaleminden ${line.paidQuantity} '
          'adet tahsil edildi; bunun altına düşürülemez.',
        );
        return;
      }
      final paid = _serverOrder?.paidKurus ?? 0;
      if (paid > 0 &&
          _totalKurus(_displayItems()) - line.unitPriceKurus < paid) {
        _showMessage(
          'Bu adisyonda ${formatKurus(paid)} tahsil edildi; hesap '
          'toplamı bunun altına düşürülemez.',
        );
        return;
      }
    }
    HapticFeedback.selectionClick();

    final isLocal = line.id.startsWith(_localLinePrefix);
    final queuedAdd =
        _ops
            .where(
              (o) =>
                  o.state == _OpState.queued &&
                  o.kind == _OpKind.add &&
                  o.matchesLine(line),
            )
            .lastOrNull;

    if (delta > 0 && isLocal) {
      // Henüz sunucuda olmayan satır: aynı ürünü bir daha ekle.
      if (queuedAdd != null) {
        queuedAdd.amount += delta;
      } else {
        _addOp(
          productId: line.productId,
          productName: line.productName,
          unitPrice: line.unitPrice,
          amount: delta,
        );
      }
    } else if (delta < 0 && queuedAdd != null) {
      // Henüz gönderilmemiş eklemeyi geri al (sunucuya hiç gitmez).
      queuedAdd.amount += delta;
      if (queuedAdd.amount <= 0) _ops.remove(queuedAdd);
    } else {
      final last = _ops.where((o) => o.state == _OpState.queued).lastOrNull;
      final sameTarget =
          last != null &&
          last.kind == _OpKind.delta &&
          (isLocal
              ? last.itemId == null && last.matchesLine(line)
              : last.itemId == line.id);
      if (sameTarget) {
        last.amount += delta;
        if (last.amount == 0) _ops.remove(last);
      } else {
        final seq = ++_seq;
        _ops.add(
          _PendingOp.delta(
            seq: seq,
            opId: _nextOpId(seq),
            productId: line.productId,
            productName: line.productName,
            unitPrice: line.unitPrice,
            amount: delta,
            itemId: isLocal ? null : line.id,
            targetOrderId: isLocal ? null : _orderId,
          ),
        );
      }
    }
    _leaveRequested = false;
    _kick();
    _refresh();
  }

  /// Geri: kaydedilmemiş işlemler bitene, ardından yazılmış ürünler canlı
  /// snapshot'ta görünene kadar (≤ [_confirmWaitMax]) beklenir; sonra çıkılır.
  /// (Hemen çıkılsaydı masa yeniden açılınca önbellekteki bayat kopya
  /// görünür, garson ürünü tekrar girerdi.) Onay hâlâ yoksa garson
  /// KİLİTLENMEZ: bant "Yine de çık" ile kalır, onay gelince kendiliğinden
  /// çıkılır; "Yine de çık" denirse yazmalar [PendingOrderWrites] kaydında
  /// doğrulanmaya devam eder ve masa yeniden açılınca gösterilir.
  Future<void> _requestLeave() async {
    if (_sheetOpen) {
      _sheetOpen = false;
      _refresh();
      return;
    }
    if (!_hasUnsaved && !_hasUnconfirmed) {
      _popNow();
      return;
    }
    if (_leaveRequested) return;
    _leaveRequested = true;
    _refresh();
    final failuresBefore = _failureCount;
    if (_hasUnsaved) {
      await _whenIdle();
      if (!mounted || !_leaveRequested) return;
      if (_failureCount != failuresBefore) {
        // Bir kayıt başarısız oldu: kullanıcı ekranda görsün, çıkma.
        _leaveRequested = false;
        _refresh();
        return;
      }
    }
    if (_hasUnconfirmed) {
      final from = _orderId;
      final confirmed = await _waitConfirmed();
      if (!mounted || !_leaveRequested) return;
      if (!confirmed && _orderId == from && !_hasUnsaved) {
        // Hâlâ onay yok: bant "Yine de çık" ile kalır; onay gelince çıkılır.
        _refresh();
        await _waitConfirmed(null);
        if (!mounted || !_leaveRequested) return;
      }
      if (_hasUnsaved ||
          _hasUnconfirmed ||
          (_orderId != from && _orderId != null) ||
          _failureCount != failuresBefore) {
        // Beklerken yeni dokunuş / hata / BAŞKA adisyona geçiş: çıkılmaz.
        // Adisyon kapandı / boş kalıp iptal oldu (_orderId == null): kayıp
        // varsa _handleOrderGone çıkışı zaten iptal etti; yoksa çıkılır.
        _leaveRequested = false;
        _refresh();
        return;
      }
    }
    _leaveRequested = false;
    _popNow();
  }

  /// "Yine de çık": henüz sunucuya gönderilmemiş işlemler (sıradakiler ve
  /// adisyon açılırken bekleyen ekleme) düşülür ve ürün adlarıyla hemen
  /// bildirilir. (Arka planda sonradan yazılsalardı, masa yeniden açılınca
  /// yeni ekran onları bilmez, garson aynı ürünleri tekrar girer, ikisi
  /// birden hesaba geçerdi.) Kayıtta çalışan ve yazılmış ama onaylanmamış
  /// işlemler [PendingOrderWrites] kaydında sürer (yeniden deneme /
  /// doğrulama); masa yeniden açılınca gösterilir. Sonuçları ürün adıyla
  /// bildirilir.
  void _forceLeave() {
    _leaveRequested = false;
    _leftPage = true;
    final lost = _dropUnsentOps();
    if (lost != null) {
      _showMessage('Çıkıldı; $lost Masayı tekrar açıp ekleyin.');
    }
    _checkIdle();
    _popNow();
  }

  /// Çalışıyor ama kayıtta değil: sunucuya henüz gönderilmedi (adisyon
  /// açılıyor ya da kapanan adisyondan yenisine geçiliyor). Bkz.
  /// [_PendingOp.inRegistry].
  bool _isUnsent(_PendingOp o) =>
      o.state == _OpState.running &&
      !o.adopted &&
      o.kind != _OpKind.note &&
      !o.inRegistry;

  /// Henüz gönderilmemiş (sıradaki ve [_isUnsent]) işlemleri düşer; ürün
  /// adlarıyla kayıp özetini döner. Çalışan akış bunları göndermez
  /// ([_dropIfAbandoned]).
  String? _dropUnsentOps() {
    final dropped =
        _ops.where((o) => o.state == _OpState.queued || _isUnsent(o)).toList();
    if (dropped.isEmpty) return null;
    for (final o in dropped) {
      o.abandoned = true;
    }
    _ops.removeWhere(dropped.contains);
    return _lostLabels(dropped);
  }

  void _popNow() {
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRouter.home);
    }
  }

  Future<void> _openCloseCheck() async {
    if (_closeRequested || _closePushed || _cancelling) return;
    if (_hasUnsaved || _hasUnconfirmed) {
      _closeRequested = true;
      _refresh();
      // Bekleme boyunca bir kayıt başarısız olursa hesap ekranı açılmaz:
      // garson hatayı ekranda görsün (gerekirse ürünü tekrar eklesin).
      final failuresBefore = _failureCount;
      try {
        if (_hasUnsaved) {
          await _whenIdle();
          if (!mounted || _failureCount != failuresBefore) return;
        }
        if (_hasUnconfirmed) {
          // Yazılan ürünler canlı snapshot'ta henüz görünmedi: hesap ekranı
          // eksik toplamla açılmasın (orada "hesap değişmiş olabilir" diye
          // yanlış uyarı çıkardı). Snapshot'ın bunları içermesi (appliedOps)
          // kısa süre beklenir. "Sunucu okuması" kanıt sayılmaz: aktif
          // dinleyici varken bayat görünüm döndürebilir.
          final from = _orderId;
          final seqBefore = _seq;
          await _waitConfirmed();
          if (!mounted || _orderId != from) return;
          if (_failureCount != failuresBefore) return;
          // Beklerken girilen ürün / adet değişikliği hâlâ yazılıyorsa
          // (ya da doğrulanamadıysa) hesap ekranı açılmaz: toplamı kayıtlı
          // hesaptan farklı olur, kasiyer o ürün yazılmadan kapatırsa ürün
          // hesaba girmezdi.
          if (_unsettledAfterConfirmWait(seqBefore)) return;
        }
      } finally {
        _closeRequested = false;
        _refresh();
      }
    }
    if (!mounted) return;
    // Doğrulanamayan (belki yazılmış, belki yazılmamış) ürün varken hesap
    // ekranı açılmaz: garson adisyonu kontrol edip uyarıyı "Tamam" ile
    // onaylamalı (ürün yazılmadıysa ücretlendirilmeden kapanırdı).
    final uncertain = _uncertainWrites();
    if (uncertain.isNotEmpty) {
      _showMessage(
        '${uncertain.map((w) => w.label).join(', ')} kaydı doğrulanamadı. '
        'Adisyonu kontrol edin (görünmüyorsa ekleyin), sonra uyarıdaki '
        '"Tamam"a basıp hesabı kapatın.',
      );
      return;
    }
    final id = _orderId;
    final items = _displayItems();
    // Kalemsiz ama tahsilatlı (eski sürüm) adisyon da kapatma ekranına
    // gider: yeni tahsilat alınmadan kapatılır, tutar raporda görünür.
    if (id == null || (items.isEmpty && _leftoverKurus <= 0)) return;
    _selfClosedOrders.add(id);
    _closePushed = true;
    context
        .push(
          AppRouter.closeCheck,
          extra: {
            'orderId': id,
            'total': fromKurus(_totalKurus(items)),
            'tableName': _title,
          },
        )
        .whenComplete(() {
          _closePushed = false;
          // Hesap ekranından KAPATMADAN geri dönüldü (kapatınca ekran masalara
          // gider, bu sayfa da kapanır). Bundan sonra başka cihazın yapacağı
          // kapatma "bu cihaz kapattı" sayılıp sessizce geçilmesin.
          if (!_disposed) _selfClosedOrders.remove(id);
        });
  }

  Future<void> _confirmCancel() async {
    final id = _orderId;
    if (id == null || !_canCancel) return;
    final hasItems = _displayItems().isNotEmpty;
    final ok = await showDialog<bool>(
      context: context,
      builder:
          (ctx) => AlertDialog(
            title: const Text('Adisyonu iptal et'),
            content: Text(
              hasItems
                  ? 'Bu adisyondaki tüm kalemler iptal edilecek. Devam etmek '
                      'istiyor musunuz?'
                  : 'Boş adisyon kapatılacak. Devam etmek istiyor musunuz?',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Vazgeç'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.error,
                  foregroundColor: AppColors.white,
                ),
                child: const Text('İptal Et'),
              ),
            ],
          ),
    );
    if (ok != true || !mounted) return;
    _cancelling = true;
    _refresh();
    try {
      await _whenIdle();
      final target = _orderId;
      final tenantId = _tenantId;
      if (target == null || target != id || tenantId == null) {
        _showMessage('Adisyon değişti; iptal yapılmadı.');
        return;
      }
      _selfClosedOrders.add(target);
      await _repo.cancelOrder(tenantId, target);
      if (mounted) context.go(AppRouter.home);
    } catch (e) {
      _selfClosedOrders.remove(id);
      _showMessage(userMessage(e));
    } finally {
      _cancelling = false;
      _refresh();
    }
  }

  Future<void> _editCustomerNote() async {
    if (!_guardEditable()) return;
    final current = _displayNote ?? '';
    final saved = await showDialog<String>(
      context: context,
      builder: (_) => _NoteDialog(initial: current),
    );
    if (saved == null || !mounted) return;
    final text = saved.trim();
    if (text == current.trim()) return;
    final queued =
        _ops
            .where((o) => o.state == _OpState.queued && o.kind == _OpKind.note)
            .firstOrNull;
    final inFlight = _ops.any(
      (o) => o.kind == _OpKind.note && o.state == _OpState.running,
    );
    if (_orderId == null && text.isEmpty && !inFlight) {
      // Sipariş YALNIZCA dolu bir not kaydedilince oluşturulur. Henüz
      // gönderilmemiş bir not silindiyse o kayıt iptal edilir (aksi halde
      // eski not / adres yazılırdı).
      if (queued != null) {
        _ops.remove(queued);
        _refresh();
      }
      return;
    }
    if (queued != null) {
      queued.note = text;
    } else {
      // Yazılmakta olan bir not varsa, silme / düzeltme onun ARDINDAN yazılır.
      _ops.add(_PendingOp.note(seq: ++_seq, text: text));
    }
    _kick();
    _refresh();
  }

  // ── Build ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (_tenantId == null) {
      return const Scaffold(body: SizedBox.shrink());
    }
    final hasTarget =
        _explicitOrderId != null ||
        (widget.tableId != null && widget.tableId!.isNotEmpty) ||
        widget.isPackage;
    if (!hasTarget) {
      return Scaffold(
        appBar: AppBar(title: Text(_title)),
        body: const _MessageState(
          icon: Icons.error_outline,
          title: 'Masa bilgisi eksik',
          message: 'Masalar ekranına dönüp masayı yeniden seçin.',
        ),
      );
    }

    final categoriesAsync = ref.watch(categoriesStreamProvider);
    final productsAsync = ref.watch(productsStreamProvider);
    final categories = categoriesAsync.valueOrNull ?? const <CategoryModel>[];
    final products =
        (productsAsync.valueOrNull ?? const <ProductModel>[])
            .where((p) => !p.isDeleted)
            .toList();
    final catalogError =
        !productsAsync.hasValue && productsAsync.hasError
            ? productsAsync.error
            : (!categoriesAsync.hasValue && categoriesAsync.hasError
                ? categoriesAsync.error
                : null);
    final catalogLoading =
        catalogError == null &&
        (!productsAsync.hasValue || !categoriesAsync.hasValue);
    final groups = _buildGroups(categories, products);

    final items = _displayItems();
    final totalKurus = _totalKurus(items);
    final paidKurus = _serverOrder?.paidKurus ?? 0;
    final hasPayments = _serverOrder?.hasPayments ?? false;
    final itemCount = items.fold<int>(0, (s, i) => s + i.quantity);
    final counts = <String, int>{};
    for (final i in items) {
      counts[i.productId] = (counts[i.productId] ?? 0) + i.quantity;
    }
    final pendingIds = _pendingLineIds(items);
    final saving = _hasUnsaved;
    final unconfirmed = _hasUnconfirmed;
    final adoptedOps =
        _ops.where((o) => o.adopted && o.orderId == _orderId).toList();
    final uncertainWrites = _uncertainWrites();
    final siblings =
        _orderId == null
            ? const <OrderModel>[]
            : (_openOrders ?? const <OrderModel>[])
                .where(
                  (o) =>
                      o.isOpen &&
                      o.id != _orderId &&
                      !_deadOrders.contains(o.id) &&
                      _belongsHere(o),
                )
                .toList();
    final checkLoading =
        items.isEmpty &&
        (_loadingOrder || (_orderId != null && _serverOrder == null));
    final leftoverKurus = _leftoverKurus;
    final excessKurus = _excessKurus;
    // Kalemsiz ama tahsilatlı (eski sürüm) adisyon da kapatılabilmeli; aksi
    // halde masada sonsuza dek açık kalır, sonraki müşterinin hesabına karışır.
    // (Fazla tahsilatlı kalemli adisyonda kalem olduğu için zaten kapatılır.)
    final canClose =
        (items.isNotEmpty || leftoverKurus > 0) &&
        !_cancelling &&
        !_explicitClosed &&
        (_orderId != null || saving);

    Widget buildCheck({ScrollController? controller, VoidCallback? onDismiss}) {
      return _CheckPane(
        items: items,
        pendingLineIds: pendingIds,
        itemCount: itemCount,
        totalKurus: totalKurus,
        paidKurus: paidKurus,
        hasPayments: hasPayments,
        leftoverKurus: leftoverKurus,
        loading: checkLoading,
        closeBusy: _closeRequested,
        canClose: canClose,
        onIncrease: (item) => _onLineDelta(item, 1),
        onDecrease: (item) => _onLineDelta(item, -1),
        onCloseCheck: _openCloseCheck,
        scrollController: controller,
        onDismiss: onDismiss,
      );
    }

    Widget buildProducts({required bool allowColumns, bool compact = false}) {
      return _ProductsPane(
        groups: groups,
        counts: counts,
        onTap: _onProductTap,
        allowColumns: allowColumns,
        compact: compact,
        loading: catalogLoading,
        error: catalogError == null ? null : userMessage(catalogError),
        onRetry: () {
          ref.invalidate(productsStreamProvider);
          ref.invalidate(categoriesStreamProvider);
        },
      );
    }

    final banners = <Widget>[
      if (_leaveRequested)
        _InlineBanner(
          icon: Icons.cloud_upload_outlined,
          tone: _BannerTone.warning,
          text:
              saving
                  ? 'Kaydediliyor… Kayıt bitince otomatik çıkılacak. '
                      '"Yine de çık" derseniz henüz sunucuya gönderilmemiş '
                      'ürünler (sırada bekleyenler, adisyon açılırken '
                      'eklenenler) kaydedilmez ve adlarıyla bildirilir; '
                      'gönderilmiş olanlar arka planda tamamlanır.'
                  : 'Ürünler kaydedildi; sunucu onayı bekleniyor. Onay '
                      'gelince otomatik çıkılacak. "Yine de çık" derseniz '
                      'doğrulama arka planda sürer; masayı tekrar açınca aynı '
                      'ürünü yeniden eklemeyin.',
          actionLabel: 'Yine de çık',
          onAction: _forceLeave,
        ),
      if (leftoverKurus > 0 || excessKurus > 0)
        _InlineBanner(
          icon: Icons.warning_amber_rounded,
          tone: _BannerTone.warning,
          text:
              leftoverKurus > 0
                  ? 'Önceki müşteriden ${formatKurus(leftoverKurus)} tahsilat '
                      'kalmış (kalemleri eski sürümde silinmiş). Yeni ürün '
                      'eklemeden önce adisyonu kapatın.'
                  : 'Bu adisyonda tahsilat, hesap toplamını '
                      '${formatKurus(excessKurus)} aşıyor (eski sürüm kaydı). '
                      'Yeni ürün eklemeden önce adisyonu kapatın; fark raporda '
                      'Mutabakat altında görünür.',
          actionLabel: 'Hesabı Kapat',
          onAction: canClose && !_closeRequested ? _openCloseCheck : null,
        ),
      if (adoptedOps.isNotEmpty)
        _InlineBanner(
          icon: Icons.cloud_sync_outlined,
          tone: _BannerTone.info,
          text:
              'Önceki girişler kaydediliyor / doğrulanıyor: '
              '${adoptedOps.map((o) => o.label).join(', ')}. Hesapta '
              'gösteriliyor; tekrar eklemeyin.',
        ),
      if (uncertainWrites.isNotEmpty)
        _InlineBanner(
          icon: Icons.help_outline,
          tone: _BannerTone.warning,
          text:
              '${uncertainWrites.map((w) => w.label).join(', ')} kaydı '
              'doğrulanamadı (hesaba katılmadı). Bağlantı gelince adisyonu '
              'kontrol edin — görünmüyorsa ekleyin.',
          actionLabel: 'Tamam',
          onAction:
              () => _writes.dismiss([for (final w in uncertainWrites) w.opId]),
        ),
      // Devralınan yazmalar yukarıdaki bantta anlatılır.
      if (_awaitingConfirm &&
          _ops.any(
            (o) =>
                !o.adopted &&
                o.state == _OpState.written &&
                o.orderId == _orderId,
          ))
        const _InlineBanner(
          icon: Icons.cloud_sync_outlined,
          tone: _BannerTone.info,
          text:
              'Ürünler kaydedildi; sunucu onayı bekleniyor (bağlantı '
              'yavaş). Aynı ürünü tekrar eklemeyin.',
        ),
      if ((_streamError ?? _loadError) != null)
        _InlineBanner(
          icon: Icons.cloud_off_outlined,
          tone: _BannerTone.error,
          text: _streamError ?? _loadError!,
          actionLabel: 'Tekrar Dene',
          onAction: _retry,
        ),
      if (_explicitClosed)
        _InlineBanner(
          icon: Icons.info_outline,
          tone: _BannerTone.info,
          text: 'Bu adisyon artık açık değil.',
          actionLabel: 'Masalara dön',
          onAction: _popNow,
        ),
      if (siblings.isNotEmpty)
        _InlineBanner(
          icon: Icons.warning_amber_rounded,
          tone: _BannerTone.warning,
          text:
              '${_isPackage ? 'Bu pakette' : 'Bu masada'} '
              '${siblings.length + 1} açık adisyon var. Diğeri: '
              '${formatKurus(siblings.first.totalKurus)}'
              '${siblings.first.items.isEmpty ? ' (boş)' : ''}',
          actionLabel: 'Diğerine geç',
          onAction: () => _switchTo(siblings.first),
        ),
      if (_isPackage)
        _CustomerNoteBar(note: _displayNote, onTap: _editCustomerNote),
    ];

    return PopScope(
      canPop: !saving && !unconfirmed && !_sheetOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _requestLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: 'Geri',
            icon: const Icon(Icons.arrow_back),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
          title: Row(
            children: [
              Flexible(child: Text(_title, overflow: TextOverflow.ellipsis)),
              if (_isPackage) ...[
                const SizedBox(width: 10),
                const _PackageBadge(),
              ],
            ],
          ),
          actions: [
            if (saving) const _SavingChip(),
            IconButton(
              tooltip: 'Yenile',
              icon: const Icon(Icons.refresh),
              onPressed: _retry,
            ),
            if (_canCancel)
              IconButton(
                tooltip: 'Adisyonu iptal et',
                icon: const Icon(Icons.delete_outline),
                onPressed: _confirmCancel,
              ),
            const SizedBox(width: 4),
          ],
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(1),
            child: Divider(
              height: 1,
              thickness: 1,
              color: AppColors.outlineSoft,
            ),
          ),
        ),
        // SafeArea(top: false): landscape'te Android gezinme çubuğu "Hesabı
        // Kapat" butonunu örtmesin.
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              ...banners,
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final cls = screenClassForWidth(constraints.maxWidth);

                    if (cls.isPhone) {
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          Column(
                            children: [
                              Expanded(
                                child: buildProducts(
                                  allowColumns: false,
                                  compact: true,
                                ),
                              ),
                              _PhoneSummaryBar(
                                itemCount: itemCount,
                                totalKurus: totalKurus,
                                paidKurus: paidKurus,
                                hasPayments: hasPayments,
                                saving: saving,
                                onOpen: () => setState(() => _sheetOpen = true),
                              ),
                            ],
                          ),
                          if (_sheetOpen) ...[
                            Positioned.fill(
                              child: GestureDetector(
                                onTap: () => setState(() => _sheetOpen = false),
                                child: const ColoredBox(color: AppColors.scrim),
                              ),
                            ),
                            DraggableScrollableSheet(
                              initialChildSize: 0.85,
                              minChildSize: 0.4,
                              maxChildSize: 0.95,
                              builder:
                                  (context, controller) => Material(
                                    color: AppColors.surface,
                                    elevation: 8,
                                    borderRadius: const BorderRadius.vertical(
                                      top: Radius.circular(20),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: Column(
                                      children: [
                                        const _SheetHandle(),
                                        Expanded(
                                          child: buildCheck(
                                            controller: controller,
                                            onDismiss:
                                                () => setState(
                                                  () => _sheetOpen = false,
                                                ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                            ),
                          ],
                        ],
                      );
                    }

                    if (_sheetOpen) {
                      // Ekran döndü / genişledi: telefon sayfası kapansın.
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && _sheetOpen) {
                          setState(() => _sheetOpen = false);
                        }
                      });
                    }

                    // Tablet dikey: ürünler (kategori çipleri + ızgara) solda,
                    // hesap sağda %40 — "Hesabı Kapat" her zaman görünür.
                    // Tablet yatay: ürünler %62 | hesap %38.
                    final portrait = cls.isTabletPortrait;
                    return Row(
                      children: [
                        Expanded(
                          flex: portrait ? 60 : 62,
                          child: buildProducts(allowColumns: !portrait),
                        ),
                        const VerticalDivider(
                          width: 1,
                          thickness: 1,
                          color: AppColors.outlineSoft,
                        ),
                        Expanded(flex: portrait ? 40 : 38, child: buildCheck()),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Ürünler
// ═══════════════════════════════════════════════════════════════════════════

class _ProductGroup {
  const _ProductGroup({
    required this.id,
    required this.name,
    required this.products,
  });

  final String id;
  final String name;
  final List<ProductModel> products;
}

/// Kategorilere göre gruplar. Kategorisi bulunamayan (ör. silinmiş kategori)
/// ürünler en sona "Diğer" grubunda gösterilir; böylece satılamaz hale
/// gelmezler.
List<_ProductGroup> _buildGroups(
  List<CategoryModel> categories,
  List<ProductModel> products,
) {
  final known = {for (final c in categories) c.id};
  final groups = <_ProductGroup>[
    for (final c in categories)
      _ProductGroup(
        id: c.id,
        name: c.name,
        products: [
          for (final p in products)
            if (p.categoryId == c.id) p,
        ],
      ),
  ];
  final orphans = [
    for (final p in products)
      if (!known.contains(p.categoryId)) p,
  ];
  if (orphans.isNotEmpty) {
    groups.add(
      _ProductGroup(id: _otherGroupId, name: 'Diğer', products: orphans),
    );
  }
  return groups.where((g) => g.products.isNotEmpty).toList();
}

class _ProductsPane extends StatefulWidget {
  const _ProductsPane({
    required this.groups,
    required this.counts,
    required this.onTap,
    required this.allowColumns,
    required this.loading,
    this.compact = false,
    this.error,
    this.onRetry,
  });

  final List<_ProductGroup> groups;
  final Map<String, int> counts;
  final void Function(ProductModel product) onTap;
  final bool allowColumns;
  final bool loading;
  final bool compact;
  final String? error;
  final VoidCallback? onRetry;

  @override
  State<_ProductsPane> createState() => _ProductsPaneState();
}

class _ProductsPaneState extends State<_ProductsPane> {
  String? _selectedId;

  @override
  Widget build(BuildContext context) {
    final groups = widget.groups;
    if (groups.isEmpty) {
      if (widget.loading) {
        return const Center(child: CircularProgressIndicator());
      }
      if (widget.error != null) {
        return _MessageState(
          icon: Icons.cloud_off_outlined,
          title: 'Menü yüklenemedi',
          message: widget.error!,
          actionLabel: 'Tekrar Dene',
          onAction: widget.onRetry,
        );
      }
      return const _MessageState(
        icon: Icons.restaurant_menu,
        title: 'Henüz ürün yok',
        message: 'Ürünler yönetim panelinden eklenir.',
      );
    }

    // Az kategori (≤ 4): yan yana sütunlar — tek bakışta tüm menü. Sütunlar
    // ürün adlarını okunur gösteremeyecek kadar darsa (ör. 1024 px'te 4
    // kategori) çipler + ızgara kullanılır.
    if (widget.allowColumns && groups.length <= 4) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final n = groups.length;
          final columnWidth = (constraints.maxWidth - 24 - 10 * (n - 1)) / n;
          final scale = MediaQuery.textScalerOf(context).scale(1);
          final minWidth =
              _minColumnWidth +
              _columnWidthPerScale * (scale - 1).clamp(0.0, 1.0);
          if (columnWidth < minWidth) return _buildTabbed(groups);
          return Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < n; i++) ...[
                  Expanded(
                    child: _CategoryColumn(
                      group: groups[i],
                      counts: widget.counts,
                      onTap: widget.onTap,
                    ),
                  ),
                  if (i != n - 1) const SizedBox(width: 10),
                ],
              ],
            ),
          );
        },
      );
    }
    return _buildTabbed(groups);
  }

  /// Çok kategori / dar ekran: kategori çipleri + ürün ızgarası.
  Widget _buildTabbed(List<_ProductGroup> groups) {
    final selected = groups.firstWhere(
      (g) => g.id == _selectedId,
      orElse: () => groups.first,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CategoryChips(
          groups: groups,
          selectedId: selected.id,
          counts: widget.counts,
          onSelect: (id) => setState(() => _selectedId = id),
        ),
        const Divider(height: 1, thickness: 1, color: AppColors.outlineSoft),
        Expanded(
          child: GridView.builder(
            padding: const EdgeInsets.all(12),
            gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: widget.compact ? 180 : 220,
              mainAxisExtent: 76,
              crossAxisSpacing: 10,
              mainAxisSpacing: 10,
            ),
            itemCount: selected.products.length,
            itemBuilder: (_, index) {
              final p = selected.products[index];
              return _ProductCard(
                product: p,
                count: widget.counts[p.id] ?? 0,
                onTap: () => widget.onTap(p),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _CategoryChips extends StatelessWidget {
  const _CategoryChips({
    required this.groups,
    required this.selectedId,
    required this.counts,
    required this.onSelect,
  });

  final List<_ProductGroup> groups;
  final String selectedId;
  final Map<String, int> counts;
  final void Function(String id) onSelect;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 68,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        itemCount: groups.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final g = groups[index];
          final selected = g.id == selectedId;
          final inCheck = g.products.fold<int>(
            0,
            (s, p) => s + (counts[p.id] ?? 0),
          );
          return Material(
            color: selected ? AppColors.ink : AppColors.surface,
            shape: StadiumBorder(
              side: BorderSide(
                color: selected ? AppColors.ink : AppColors.outline,
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () => onSelect(g.id),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        g.name,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: selected ? AppColors.onDark : AppColors.ink,
                        ),
                      ),
                      if (inCheck > 0) ...[
                        const SizedBox(width: 8),
                        _CountBadge(count: inCheck, size: 22),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _CategoryColumn extends StatelessWidget {
  const _CategoryColumn({
    required this.group,
    required this.counts,
    required this.onTap,
  });

  final _ProductGroup group;
  final Map<String, int> counts;
  final void Function(ProductModel product) onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Siyah bölüm başlığı, turuncu ürün sayısı.
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.ink,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _trUpper(group.name),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppColors.onDark,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                    fontSize: 14,
                  ),
                ),
              ),
              Text(
                '${group.products.length}',
                style: const TextStyle(
                  color: AppColors.brandOrange,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.only(bottom: 4),
            itemCount: group.products.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (_, index) {
              final p = group.products[index];
              return SizedBox(
                height: 64,
                child: _ProductCard(
                  product: p,
                  count: counts[p.id] ?? 0,
                  onTap: () => onTap(p),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Tek dokunuşla hesaba ekleyen ürün kartı: ad + turuncu fiyat; hesapta
/// varsa adet rozeti. Basılınca hafifçe küçülür.
class _ProductCard extends StatefulWidget {
  const _ProductCard({
    required this.product,
    required this.count,
    required this.onTap,
  });

  final ProductModel product;
  final int count;
  final VoidCallback onTap;

  @override
  State<_ProductCard> createState() => _ProductCardState();
}

class _ProductCardState extends State<_ProductCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final inCheck = widget.count > 0;
    return AnimatedScale(
      scale: _pressed ? 0.96 : 1,
      duration: const Duration(milliseconds: 90),
      child: Material(
        color: inCheck ? AppColors.primarySoft : AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: inCheck ? AppColors.primary : AppColors.outline,
            width: inCheck ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          onHighlightChanged: (v) {
            if (mounted) setState(() => _pressed = v);
          },
          splashColor: AppColors.primaryContainer,
          highlightColor: AppColors.primarySoft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: AppConstants.minTouchTarget,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              // Adet rozeti fiyatın ÜSTÜNDE: ürün adından genişlik çalmaz
              // (dar sütunlarda ad iki satır okunur kalsın; "Yarım" /
              // "Yarım Çeyrek" gibi benzer ürünler karışmasın).
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.product.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.ink,
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        height: 1.15,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (inCheck) ...[
                        _CountBadge(count: widget.count, size: 20),
                        const SizedBox(height: 2),
                      ],
                      Text(
                        formatTL(widget.product.price),
                        style: const TextStyle(
                          color: AppColors.primaryText,
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                          // Rozet + fiyat 64 px kartta (yazı ölçeği 1.2)
                          // taşmasın.
                          height: 1.1,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count, this.size = 26});

  final int count;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(minWidth: size, minHeight: size),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: BorderRadius.circular(size / 2),
      ),
      child: Text(
        '$count',
        style: TextStyle(
          color: AppColors.white,
          fontWeight: FontWeight.w800,
          fontSize: size * 0.5,
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Hesap
// ═══════════════════════════════════════════════════════════════════════════

class _CheckPane extends StatelessWidget {
  const _CheckPane({
    required this.items,
    required this.pendingLineIds,
    required this.itemCount,
    required this.totalKurus,
    required this.paidKurus,
    required this.hasPayments,
    this.leftoverKurus = 0,
    required this.loading,
    required this.closeBusy,
    required this.canClose,
    required this.onIncrease,
    required this.onDecrease,
    required this.onCloseCheck,
    this.scrollController,
    this.onDismiss,
  });

  final List<OrderItemModel> items;
  final Set<String> pendingLineIds;
  final int itemCount;
  final int totalKurus;
  final int paidKurus;
  final bool hasPayments;

  /// Kalemsiz ama tahsilatlı (eski sürüm) adisyonda kayıtlı tahsilat.
  final int leftoverKurus;
  final bool loading;
  final bool closeBusy;
  final bool canClose;
  final void Function(OrderItemModel item) onIncrease;
  final void Function(OrderItemModel item) onDecrease;
  final VoidCallback onCloseCheck;
  final ScrollController? scrollController;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final remaining = math.max(0, totalKurus - paidKurus);

    Widget list;
    if (items.isEmpty) {
      list = ListView(
        controller: scrollController,
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 24),
          if (loading)
            const Center(child: CircularProgressIndicator())
          else ...[
            const Icon(
              Icons.receipt_long_outlined,
              size: 40,
              color: AppColors.textMuted,
            ),
            const SizedBox(height: 12),
            Text(
              leftoverKurus > 0
                  ? 'Bu adisyonda kalem yok ama önceki müşteriden '
                      '${formatKurus(leftoverKurus)} tahsilat kayıtlı.\n'
                      'Önce "Hesabı Kapat" ile bu adisyonu kapatın.'
                  : 'Henüz ürün eklenmedi.\nEklemek için bir ürüne dokunun.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ],
        ],
      );
    } else {
      list = ListView.separated(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 8),
        itemBuilder: (_, index) {
          final item = items[index];
          return _CheckRow(
            item: item,
            pending: pendingLineIds.contains(item.id),
            onIncrease: () => onIncrease(item),
            onDecrease: () => onDecrease(item),
          );
        },
      );
    }

    return ColoredBox(
      color: AppColors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              12,
              onDismiss != null ? 4 : 16,
              10,
            ),
            child: Row(
              children: [
                Text(
                  'Hesap',
                  style: theme.textTheme.titleLarge?.copyWith(
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(width: 10),
                if (itemCount > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceMuted,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '$itemCount ürün',
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                const Spacer(),
                if (onDismiss != null)
                  IconButton(
                    tooltip: 'Kapat',
                    icon: const Icon(Icons.close),
                    onPressed: onDismiss,
                  ),
              ],
            ),
          ),
          const Divider(height: 1, thickness: 1, color: AppColors.outlineSoft),
          Expanded(child: list),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border: Border(top: BorderSide(color: AppColors.outlineSoft)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      'Toplam',
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const Spacer(),
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerRight,
                        child: Text(
                          formatKurus(totalKurus),
                          style: theme.textTheme.headlineMedium?.copyWith(
                            color: AppColors.ink,
                            fontSize: 32,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (hasPayments) ...[
                  const SizedBox(height: 6),
                  _AmountLine(
                    label: 'Ödenen',
                    value: formatKurus(paidKurus),
                    color: AppColors.success,
                  ),
                  const SizedBox(height: 2),
                  _AmountLine(
                    label: 'Kalan',
                    value: formatKurus(remaining),
                    color: AppColors.primaryText,
                    emphasize: true,
                  ),
                ],
                const SizedBox(height: 12),
                SizedBox(
                  height: AppConstants.minTouchTarget,
                  child: ElevatedButton.icon(
                    onPressed: canClose ? onCloseCheck : null,
                    icon:
                        closeBusy
                            ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.4,
                                color: AppColors.white,
                              ),
                            )
                            : const Icon(Icons.receipt_long),
                    label: Text(closeBusy ? 'Kaydediliyor…' : 'Hesabı Kapat'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _AmountLine extends StatelessWidget {
  const _AmountLine({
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
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: emphasize ? 16 : 15,
            fontWeight: emphasize ? FontWeight.w700 : FontWeight.w600,
          ),
        ),
        const Spacer(),
        Text(
          value,
          style: TextStyle(
            color: color,
            fontSize: emphasize ? 20 : 16,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }
}

/// Hesap kalemi: ad, birim fiyat, ödenen adet, − adet +, satır tutarı.
/// Dar bölmede (tablet dikey) iki satıra yerleşir.
class _CheckRow extends StatelessWidget {
  const _CheckRow({
    required this.item,
    required this.pending,
    required this.onIncrease,
    required this.onDecrease,
  });

  final OrderItemModel item;
  final bool pending;
  final VoidCallback onIncrease;
  final VoidCallback onDecrease;

  @override
  Widget build(BuildContext context) {
    final canDecrease = item.quantity > item.paidQuantity;

    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                item.productName,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: AppColors.ink,
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                  height: 1.2,
                ),
              ),
            ),
            if (pending) ...[
              const SizedBox(width: 6),
              const Tooltip(
                message: 'Kaydediliyor',
                child: Icon(
                  Icons.schedule,
                  size: 15,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '${formatTL(item.unitPrice)} / adet',
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (item.paidQuantity > 0) _PaidChip(item: item),
          ],
        ),
      ],
    );

    final stepper = _QuantityStepper(
      quantity: item.quantity,
      onDecrease: canDecrease ? onDecrease : null,
      onIncrease: onIncrease,
    );

    final subtotal = Text(
      formatKurus(item.subtotalKurus),
      textAlign: TextAlign.right,
      style: const TextStyle(
        color: AppColors.ink,
        fontSize: 18,
        fontWeight: FontWeight.w800,
      ),
    );

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: pending ? AppColors.primaryContainer : AppColors.outlineSoft,
          width: pending ? 1.5 : 1,
        ),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          if (c.maxWidth < 380) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: info),
                    const SizedBox(width: 8),
                    Padding(
                      padding: const EdgeInsets.only(right: 4, top: 2),
                      child: subtotal,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Align(alignment: Alignment.centerRight, child: stepper),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: info),
              const SizedBox(width: 8),
              stepper,
              const SizedBox(width: 10),
              SizedBox(width: 92, child: subtotal),
              const SizedBox(width: 4),
            ],
          );
        },
      ),
    );
  }
}

class _PaidChip extends StatelessWidget {
  const _PaidChip({required this.item});

  final OrderItemModel item;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: AppColors.successContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        item.isFullyPaid ? 'Ödendi' : '${item.paidQuantity} ödendi',
        style: const TextStyle(
          color: AppColors.onSuccessContainer,
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class _QuantityStepper extends StatelessWidget {
  const _QuantityStepper({
    required this.quantity,
    required this.onIncrease,
    required this.onDecrease,
  });

  final int quantity;
  final VoidCallback onIncrease;

  /// null → pasif (ödenmiş adedin altına inilemez).
  final VoidCallback? onDecrease;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.primarySoft,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: AppColors.primaryContainer),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _StepperButton(
            icon: Icons.remove,
            tooltip: 'Azalt',
            onPressed: onDecrease,
          ),
          SizedBox(
            width: 40,
            child: Text(
              '$quantity',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.ink,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          _StepperButton(
            icon: Icons.add,
            tooltip: 'Artır',
            onPressed: onIncrease,
            filled: true,
          ),
        ],
      ),
    );
  }
}

class _StepperButton extends StatelessWidget {
  const _StepperButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.filled = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    final bg =
        !enabled
            ? AppColors.surfaceMuted
            : (filled ? AppColors.primary : AppColors.surface);
    final fg =
        !enabled
            ? AppColors.textMuted
            : (filled ? AppColors.white : AppColors.primaryText);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: bg,
        shape: CircleBorder(
          side:
              filled && enabled
                  ? BorderSide.none
                  : const BorderSide(color: AppColors.outline),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Icon(icon, size: 22, color: fg),
          ),
        ),
      ),
    );
  }
}

/// Telefon: altta yapışık özet çubuğu "N ürün · ₺X  [Hesabı Gör]".
class _PhoneSummaryBar extends StatelessWidget {
  const _PhoneSummaryBar({
    required this.itemCount,
    required this.totalKurus,
    required this.paidKurus,
    required this.hasPayments,
    required this.saving,
    required this.onOpen,
  });

  final int itemCount;
  final int totalKurus;
  final int paidKurus;
  final bool hasPayments;
  final bool saving;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final remaining = math.max(0, totalKurus - paidKurus);
    final String? sub =
        hasPayments
            ? 'Kalan ${formatKurus(remaining)}'
            : (saving ? 'Kaydediliyor…' : null);
    return Material(
      color: AppColors.ink,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    itemCount == 0
                        ? 'Hesap boş'
                        : '$itemCount ürün · ${formatKurus(totalKurus)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.onDark,
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (sub != null)
                    Text(
                      sub,
                      style: TextStyle(
                        color:
                            hasPayments
                                ? AppColors.brandOrange
                                : AppColors.onDarkMuted,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.icon(
              onPressed: onOpen,
              icon: const Icon(Icons.receipt_long),
              label: const Text('Hesabı Gör'),
            ),
          ],
        ),
      ),
    );
  }
}

class _SheetHandle extends StatelessWidget {
  const _SheetHandle();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 2),
      child: Center(
        child: Container(
          width: 44,
          height: 5,
          decoration: BoxDecoration(
            color: AppColors.outline,
            borderRadius: BorderRadius.circular(999),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
// Küçük parçalar
// ═══════════════════════════════════════════════════════════════════════════

class _PackageBadge extends StatelessWidget {
  const _PackageBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.ink,
        borderRadius: BorderRadius.circular(999),
      ),
      child: const Text(
        'PAKET',
        style: TextStyle(
          color: AppColors.brandOrange,
          fontSize: 13,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}

class _SavingChip extends StatelessWidget {
  const _SavingChip();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 4),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: AppColors.primarySoft,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: AppColors.primaryContainer),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 8),
            Text(
              'Kaydediliyor…',
              style: TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _BannerTone { info, warning, error }

class _InlineBanner extends StatelessWidget {
  const _InlineBanner({
    required this.icon,
    required this.text,
    required this.tone,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String text;
  final _BannerTone tone;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (tone) {
      _BannerTone.info => (AppColors.primarySoft, AppColors.ink),
      _BannerTone.warning => (
        AppColors.warningContainer,
        AppColors.onWarningContainer,
      ),
      _BannerTone.error => (
        AppColors.errorContainer,
        AppColors.onErrorContainer,
      ),
    };
    return Material(
      color: bg,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
        constraints: const BoxConstraints(minHeight: 52),
        decoration: const BoxDecoration(
          border: Border(bottom: BorderSide(color: AppColors.outlineSoft)),
        ),
        child: Row(
          children: [
            Icon(icon, color: fg, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  color: fg,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (actionLabel != null)
              TextButton(
                onPressed: onAction,
                style: TextButton.styleFrom(foregroundColor: fg),
                child: Text(actionLabel!),
              ),
          ],
        ),
      ),
    );
  }
}

class _MessageState extends StatelessWidget {
  const _MessageState({
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: AppColors.textMuted),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
            if (actionLabel != null) ...[
              const SizedBox(height: 16),
              ElevatedButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}

/// Paket adisyonun üstünde müşteri / adres bilgisini gösteren bant.
class _CustomerNoteBar extends StatelessWidget {
  const _CustomerNoteBar({required this.note, required this.onTap});

  final String? note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hasNote = note != null && note!.isNotEmpty;
    return Material(
      color: hasNote ? AppColors.primarySoft : AppColors.surfaceMuted,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(
            minHeight: AppConstants.minTouchTarget,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          decoration: const BoxDecoration(
            border: Border(bottom: BorderSide(color: AppColors.outlineSoft)),
          ),
          child: Row(
            children: [
              Icon(
                Icons.place_outlined,
                color: hasNote ? AppColors.primaryText : AppColors.textMuted,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  hasNote ? note! : 'Müşteri / adres bilgisi ekle (opsiyonel)',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: hasNote ? AppColors.ink : AppColors.textSecondary,
                    fontSize: 15,
                    fontWeight: hasNote ? FontWeight.w600 : FontWeight.w500,
                    fontStyle: hasNote ? FontStyle.normal : FontStyle.italic,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                hasNote ? Icons.edit_outlined : Icons.add,
                color: AppColors.primaryText,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Not düzenleme dialog'u. Dönen değer: null → vazgeç, '' → sil, metin → kaydet.
class _NoteDialog extends StatefulWidget {
  const _NoteDialog({required this.initial});

  final String initial;

  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Müşteri / Adres Bilgisi'),
      content: SizedBox(
        width: 440,
        child: TextField(
          controller: _controller,
          autofocus: true,
          minLines: 3,
          maxLines: 5,
          textInputAction: TextInputAction.newline,
          decoration: const InputDecoration(
            hintText: 'Ad, telefon, adres, not...',
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Vazgeç'),
        ),
        if (widget.initial.isNotEmpty)
          TextButton(
            onPressed: () => Navigator.pop(context, ''),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Notu Sil'),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('Kaydet'),
        ),
      ],
    );
  }
}
