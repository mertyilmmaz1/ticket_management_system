import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/models/order_model.dart';
import '../../../data/repositories/order_repository.dart';
import '../../../data/repositories/write_retry.dart';

export '../../../data/repositories/write_retry.dart'
    show
        WriteApplied,
        WriteOutcome,
        WriteRejected,
        WriteRetryPolicy,
        WriteUnverified;

// ═══════════════════════════════════════════════════════════════════════════
// Bekleyen yazımlar kaydı (sayfa ömründen bağımsız)
// ═══════════════════════════════════════════════════════════════════════════
//
// Adisyon ekranındaki her ürün ekleme / adet değiştirme yazması burada
// kaydedilir ve burada (yeniden denemeleriyle) çalışır. Ekran kapansa da
// (Geri, "Yine de çık", masa değiştirme) yazma DURMAZ, sonucu kaybolmaz:
//
//  * running   — yazılıyor (belirsiz hatada AYNI işlem kimliği, aynı satır
//                id'si ve AYNI adisyon belgesiyle yeniden deneniyor).
//  * written   — sunucu yazmayı onayladı ama canlı snapshot henüz göstermedi
//                (`appliedOps` kanıtı yok).
//  * uncertain — yeniden denemeler tükendi; yazılıp yazılmadığı bilinmiyor.
//
// Aynı adisyon yeniden açılınca yeni ekran bu girdileri (kanıt gelene kadar)
// gösterir ama YENİDEN YAZMAZ. Girdi kanıt gelince, kalıcı hatada, adisyon
// kapanınca / iptal olunca ya da [PendingOrderWrites.retention] sonra silinir.
//
// Aynı adisyona yazmalar, sayfalar arasında da SERİ çalışır (FIFO): ekranın
// "sonra yazılan işlem snapshot'ta ise öncekiler de oradadır" çıkarımı ve
// yeni satıra bağlı '-' işlemleri buna dayanır.

enum PendingWriteKind { add, delta }

enum PendingWriteStatus { running, written, uncertain }

/// Kayıttaki tek yazma (ürün ekleme ya da adet değişikliği).
class PendingWrite {
  PendingWrite.add({
    required this.tenantId,
    required this.orderId,
    required this.opId,
    required this.productId,
    required this.productName,
    required this.unitPrice,
    required int quantity,
    required String this.lineId,
    this.tableId,
    this.isPackage = false,
    this.revFloor,
  }) : kind = PendingWriteKind.add,
       amount = quantity,
       itemId = null;

  PendingWrite.delta({
    required this.tenantId,
    required this.orderId,
    required this.opId,
    required this.productId,
    required this.productName,
    required this.unitPrice,
    required int delta,
    this.itemId,
    this.tableId,
    this.isPackage = false,
    this.revFloor,
  }) : kind = PendingWriteKind.delta,
       amount = delta,
       lineId = null;

  final String tenantId;

  /// Yazmanın SABİTLENDİĞİ adisyon: yeniden denemeler hep bu belgeye gider
  /// (başka belgeye giderse işlem kimliği orada tanınmaz, iki kez yazılırdı).
  final String orderId;
  final String opId;
  final PendingWriteKind kind;
  final String productId;
  final String productName;
  final double unitPrice;

  /// add: adet; delta: adet farkı.
  final int amount;

  /// delta: sunucu satır id'si (null: satır ürün + fiyatla bulunur).
  final String? itemId;

  /// add: açılacak satırın id'si (yeniden denemelerde aynı).
  final String? lineId;

  /// Adisyonun masası / paketi (masa yeniden açılınca, açık adisyonlar
  /// listesi henüz yetişmemişse adisyonu bulmak için).
  final String? tableId;
  final bool isPackage;

  /// İşlemin belgeye yazılacağı `rev` için alt sınır (ekranın `appliedOps`
  /// taşma kuralı için; bkz. AdisyonPage).
  int? revFloor;

  PendingWriteStatus _status = PendingWriteStatus.running;
  PendingWriteStatus get status => _status;

  /// Kayıt sırası (aynı adisyonda yazma sırası).
  int _seq = 0;
  int get seq => _seq;

  late DateTime _createdAt;
  late DateTime _updatedAt;
  DateTime get createdAt => _createdAt;
  DateTime get updatedAt => _updatedAt;

  /// "Adisyon kapatıldı" özetinde bu işlemin sonucunun ayrıca bildirileceği
  /// söylendi: başarı da bildirilmeli.
  bool reportOutcome = false;

  /// [reportOutcome] iken adisyonun son durumu: kapatıldı (hesapta) ya da
  /// iptal edildi (hiçbir hesapta değil). null: belge silindi.
  OrderStatus? goneStatus;

  /// Sonuç (kalıcı hata) yazmayı başlatan ekrandan BAŞKA, açık bir ekran
  /// tarafından (devralan ekran) ürün adıyla bildirildi: başlatan (kapanmış)
  /// ekran aynı mesajı ikinci kez göstermez.
  bool outcomeReported = false;

  WriteOutcome? _outcome;

  /// Yazma döngüsünün son sonucu (null: sürüyor). Girdi kayıttan silinse de
  /// okunabilir: devralan ekran neden silindiğini (kanıt / kalıcı hata /
  /// doğrulanamadı) buradan anlar.
  WriteOutcome? get outcome => _outcome;

  /// Kısa etiket: '"Ayran" ×2' / '"Ayran" adet değişikliği'.
  String get label =>
      kind == PendingWriteKind.add
          ? '"$productName" ×$amount'
          : '"$productName" adet değişikliği';

  /// Snapshot `appliedOps` kanıtı geldi (işlem belgede).
  bool _evidence = false;
  Completer<void>? _wake;
  Timer? _expiry;
}

/// Sayfadan bağımsız (uygulama boyunca yaşayan) bekleyen yazımlar kaydı.
/// Bkz. dosya başı.
class PendingOrderWrites extends ChangeNotifier {
  PendingOrderWrites({
    required OrderRepository repository,
    this.policy = const WriteRetryPolicy(),
    this.retention = const Duration(minutes: 10),
    DateTime Function()? now,
    Future<void> Function(Duration delay)? sleep,
  }) : _repo = repository,
       _now = now ?? DateTime.now,
       _sleepOverride = sleep;

  final OrderRepository _repo;
  final WriteRetryPolicy policy;

  /// Onaylanmış (written) ya da belirsiz (uncertain) girdinin, kanıt
  /// gelmezse kayıtta kalacağı en uzun süre (sızma olmasın).
  final Duration retention;
  final DateTime Function() _now;
  final Future<void> Function(Duration delay)? _sleepOverride;

  /// opId → girdi (ekleme sırasıyla).
  final Map<String, PendingWrite> _entries = {};

  /// Adisyon başına son yazmanın bitişi (FIFO kilit).
  final Map<String, Future<void>> _orderTails = {};

  /// Şube başına son açık adisyonlar listesindeki id'ler (adisyon listeden
  /// çıkınca kapanmış / iptal olmuş demektir).
  final Map<String, Set<String>> _lastOpenIds = {};

  /// Kapandığı / iptal edildiği bilinen adisyonlar ('şube/adisyon'):
  /// sonradan biten yazmaları kayıtta tutulmaz (kapanan hesaptadır ya da
  /// hiç yazılmadı; o adisyon bir daha açılmaz).
  final Set<String> _goneOrders = {};

  /// "Adisyon açık değil" ile reddedilen yazması olan adisyonlar
  /// ('şube/adisyon' → zaman). Ekranlar arası: o hatanın (ürün adıyla)
  /// mesajı, başka bir ekranın "adisyon kapatıldı" özetiyle silinmesin.
  final Map<String, DateTime> _notOpenRejected = {};

  static String _key(String tenantId, String orderId) => '$tenantId/$orderId';

  final Set<Timer> _sleepTimers = {};
  int _seq = 0;
  bool _disposed = false;

  bool get isEmpty => _entries.isEmpty;

  PendingWrite? entry(String opId) => _entries[opId];

  List<PendingWrite> get entries => List.unmodifiable(_entries.values);

  /// Yazılmakta olan girdiler (sonucu henüz belli değil).
  List<PendingWrite> get running => [
    for (final e in _entries.values)
      if (e.status == PendingWriteStatus.running) e,
  ];

  /// Bu adisyona yazılan bir işlem "adisyon açık değil" hatasıyla reddedildi
  /// mi (son [retention] içinde)? Bkz. [_notOpenRejected].
  bool notOpenRejected(String tenantId, String orderId) {
    _pruneNotOpen();
    return _notOpenRejected.containsKey(_key(tenantId, orderId));
  }

  void _pruneNotOpen() {
    if (_notOpenRejected.isEmpty) return;
    final limit = _now().subtract(retention);
    _notOpenRejected.removeWhere((_, at) => at.isBefore(limit));
  }

  /// Bu adisyona ait girdiler (kayıt sırasıyla).
  List<PendingWrite> entriesFor(String tenantId, String orderId) => [
    for (final e in _entries.values)
      if (e.tenantId == tenantId && e.orderId == orderId) e,
  ];

  /// Masa / paket için yazılıyor ya da onay bekleyen girdisi olan en son
  /// adisyon (açık adisyonlar listesi henüz yetişmemiş olabilir).
  String? pendingOrderFor(
    String tenantId, {
    required String? tableId,
    required bool isPackage,
    Set<String> exclude = const {},
  }) {
    String? found;
    for (final e in _entries.values) {
      if (e.tenantId != tenantId ||
          e.status == PendingWriteStatus.uncertain ||
          e.tableId != tableId ||
          e.isPackage != isPackage ||
          exclude.contains(e.orderId) ||
          _goneOrders.contains(_key(e.tenantId, e.orderId))) {
        continue;
      }
      found = e.orderId;
    }
    return found;
  }

  // ── Yazma ──────────────────────────────────────────────────────────────

  /// Girdiyi kaydeder (hemen, "running") ve yazmayı çalıştırır. Aynı
  /// adisyona önceki yazmalar (başka sayfanınkiler dahil) bitmeden
  /// başlamaz. Belirsiz hatalar [policy] ile AYNI kimliklerle yeniden
  /// denenir; çağıran sayfa kapansa da sürer.
  Future<WriteOutcome> write(PendingWrite w) {
    if (_disposed) {
      return Future<WriteOutcome>.value(
        const WriteRejected(0, OrderException('Kayıt durduruldu.')),
      );
    }
    final previous = _entries[w.opId];
    if (previous != null) _remove(previous);
    w._seq = ++_seq;
    w._createdAt = w._updatedAt = _now();
    _entries[w.opId] = w;
    _notify();

    final prev = _orderTails[w.orderId] ?? Future<void>.value();
    final done = Completer<void>();
    _orderTails[w.orderId] = done.future;
    return () async {
      try {
        await prev;
        return await _run(w);
      } finally {
        done.complete();
        if (identical(_orderTails[w.orderId], done.future)) {
          _orderTails.remove(w.orderId);
        }
      }
    }();
  }

  Future<WriteOutcome> _run(PendingWrite w) async {
    var outcome = await runWriteWithRetry(
      () => _attempt(w),
      policy: policy,
      sleep: (d) => _sleep(w, d),
      settled: () => w._evidence,
      stopped: () => _disposed,
    );
    // Kanıt her şeyden üstün: işlem belgede.
    if (w._evidence && outcome is! WriteApplied) {
      outcome = WriteApplied(outcome.attempts);
    }
    // Dinleyiciler (devralan ekranlar) bildirimden ÖNCE sonucu görebilsin.
    w._outcome = outcome;
    if (_disposed || !identical(_entries[w.opId], w)) return outcome;
    final gone = _goneOrders.contains(_key(w.tenantId, w.orderId));
    switch (outcome) {
      case WriteApplied():
        if (w._evidence || gone) {
          _remove(w);
        } else {
          _setStatus(w, PendingWriteStatus.written);
        }
      case WriteRejected(:final error):
        // Kesinlikle uygulanmadı.
        if (error is OrderNotOpenException) {
          _pruneNotOpen();
          _notOpenRejected[_key(w.tenantId, w.orderId)] = _now();
        }
        _remove(w);
      case WriteUnverified():
        if (gone) {
          _remove(w);
        } else {
          _setStatus(w, PendingWriteStatus.uncertain);
        }
    }
    _notify();
    return outcome;
  }

  Future<void> _attempt(PendingWrite w) async {
    switch (w.kind) {
      case PendingWriteKind.add:
        await _repo.addProduct(
          w.tenantId,
          w.orderId,
          productId: w.productId,
          productName: w.productName,
          unitPrice: w.unitPrice,
          quantity: w.amount,
          opId: w.opId,
          lineId: w.lineId,
        );
      case PendingWriteKind.delta:
        final itemId = w.itemId;
        await _repo.changeItemQuantity(
          w.tenantId,
          w.orderId,
          itemId: itemId,
          productId: itemId == null ? w.productId : null,
          unitPrice: itemId == null ? w.unitPrice : null,
          delta: w.amount,
          opId: w.opId,
        );
    }
  }

  /// Yeniden deneme beklemesi: kanıt gelirse ya da kayıt kapanırsa erken
  /// biter.
  Future<void> _sleep(PendingWrite w, Duration d) {
    final override = _sleepOverride;
    if (override != null) return override(d);
    final c = Completer<void>();
    final t = Timer(d, () {
      if (!c.isCompleted) c.complete();
    });
    _sleepTimers.add(t);
    w._wake = c;
    return c.future.whenComplete(() {
      t.cancel();
      _sleepTimers.remove(t);
      if (identical(w._wake, c)) w._wake = null;
    });
  }

  void _wakeUp(PendingWrite w) {
    final c = w._wake;
    if (c != null && !c.isCompleted) c.complete();
  }

  // ── Kanıt ve temizlik ──────────────────────────────────────────────────

  /// Adisyonun bir sunucu durumu (canlı snapshot, sunucu okuması): belgenin
  /// `appliedOps` listesindeki işlemler belgededir. Aynı adisyona daha SONRA
  /// yazılmış bir işlem listedeyse ondan önce yazılmış (written) olanlar da
  /// belgededir (yazmalar adisyon başına seri).
  void observeOrder(String tenantId, OrderModel order) {
    if (_applyEvidence(tenantId, order)) _notify();
  }

  /// Açık adisyonlar listesi (canlı): her adisyonun `appliedOps` kanıtı ve
  /// önceki listede olup bu listede olmayan adisyonlar (kapandı / iptal).
  void observeOpenOrders(String tenantId, List<OrderModel> orders) {
    final ids = {for (final o in orders) o.id};
    final prev = _lastOpenIds[tenantId];
    _lastOpenIds
      ..removeWhere((t, _) => t != tenantId)
      ..[tenantId] = ids;
    if (_entries.isEmpty) return;
    var changed = false;
    for (final o in orders) {
      if (_applyEvidence(tenantId, o)) changed = true;
    }
    if (prev != null) {
      final gone = {
        for (final e in _entries.values)
          if (e.tenantId == tenantId &&
              prev.contains(e.orderId) &&
              !ids.contains(e.orderId))
            e.orderId,
      };
      for (final id in gone) {
        _goneOrders.add(_key(tenantId, id));
        if (_removeSettled(tenantId, id)) changed = true;
      }
    }
    if (changed) _notify();
  }

  bool _applyEvidence(String tenantId, OrderModel order) {
    final list = entriesFor(tenantId, order.id);
    if (list.isEmpty) return false;
    final applied = order.appliedOps.toSet();
    var lastSeq = -1;
    for (final e in list) {
      if (applied.contains(e.opId)) {
        e._evidence = true;
        if (e.seq > lastSeq) lastSeq = e.seq;
      }
    }
    var changed = false;
    for (final e in list) {
      if (e._evidence) {
        if (e.status == PendingWriteStatus.running) {
          // Döngü uyanır ve "uygulandı" diye biter.
          _wakeUp(e);
        } else {
          _remove(e);
          changed = true;
        }
      } else if (e.status == PendingWriteStatus.written && e.seq < lastSeq) {
        _remove(e);
        changed = true;
      }
    }
    return changed;
  }

  /// Ekranın kendi çıkarımıyla (bkz. AdisyonPage._coveredOps) belgede
  /// olduğu anlaşılan işlemler.
  void confirm(Iterable<String> opIds) {
    var changed = false;
    for (final id in opIds) {
      final e = _entries[id];
      if (e == null) continue;
      e._evidence = true;
      if (e.status == PendingWriteStatus.running) {
        _wakeUp(e);
      } else {
        _remove(e);
        changed = true;
      }
    }
    if (changed) _notify();
  }

  /// Adisyon kapandı / iptal edildi / silindi: yazılmış (kapanan hesapta) ve
  /// belirsiz girdiler silinir. Yazılmakta olanlar sürer; sonuçları
  /// (uygulandı ya da "adisyon açık değil") yazma döngüsünden gelir.
  void orderGone(String tenantId, String orderId) {
    _goneOrders.add(_key(tenantId, orderId));
    if (_removeSettled(tenantId, orderId)) _notify();
  }

  /// Garson belirsiz girdiyi gördü ("Tamam"): kayıttan silinir.
  void dismiss(Iterable<String> opIds) {
    var changed = false;
    for (final id in opIds) {
      final e = _entries[id];
      if (e == null || e.status != PendingWriteStatus.uncertain) continue;
      _remove(e);
      changed = true;
    }
    if (changed) _notify();
  }

  bool _removeSettled(String tenantId, String orderId) {
    var changed = false;
    for (final e in entriesFor(tenantId, orderId)) {
      if (e.status == PendingWriteStatus.running) continue;
      _remove(e);
      changed = true;
    }
    return changed;
  }

  void _setStatus(PendingWrite w, PendingWriteStatus status) {
    w._status = status;
    w._updatedAt = _now();
    w._expiry?.cancel();
    w._expiry = null;
    if (status == PendingWriteStatus.running) return;
    w._expiry = Timer(retention, () {
      w._expiry = null;
      if (_disposed || !identical(_entries[w.opId], w)) return;
      if (w.status == PendingWriteStatus.running) return;
      _remove(w);
      _notify();
    });
  }

  void _remove(PendingWrite w) {
    if (identical(_entries[w.opId], w)) _entries.remove(w.opId);
    w._expiry?.cancel();
    w._expiry = null;
    _wakeUp(w);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final e in _entries.values) {
      e._expiry?.cancel();
      e._expiry = null;
      _wakeUp(e);
    }
    for (final t in _sleepTimers) {
      t.cancel();
    }
    _sleepTimers.clear();
    super.dispose();
  }
}
