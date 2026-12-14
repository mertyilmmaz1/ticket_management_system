import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/firebase/firestore_paths.dart';
import '../../data/firebase/firestore_service.dart';
import '../../data/models/category_model.dart';
import '../../data/models/order_model.dart';
import '../../data/models/product_model.dart';
import '../../data/models/table_model.dart';
import '../../data/models/tenant.dart';
import '../../data/repositories/category_repository.dart';
import '../../data/repositories/order_repository.dart';
import '../../data/repositories/product_repository.dart';
import '../../data/repositories/seed_repository.dart';
import '../../data/repositories/table_repository.dart';
import '../../data/repositories/tenant_repository.dart';
import '../../features/adisyon/application/pending_order_writes.dart';
import '../logger.dart';

final firestoreServiceProvider = Provider<FirestoreService>((ref) {
  return FirestoreService();
});

final tenantRepositoryProvider = Provider<TenantRepository>((ref) {
  return TenantRepository(ref.read(firestoreServiceProvider));
});

final tableRepositoryProvider = Provider<TableRepository>((ref) {
  return TableRepository(ref.read(firestoreServiceProvider));
});

final categoryRepositoryProvider = Provider<CategoryRepository>((ref) {
  return CategoryRepository(ref.read(firestoreServiceProvider));
});

final productRepositoryProvider = Provider<ProductRepository>((ref) {
  return ProductRepository(ref.read(firestoreServiceProvider));
});

final orderRepositoryProvider = Provider<OrderRepository>((ref) {
  return OrderRepository(ref.read(firestoreServiceProvider));
});

final seedRepositoryProvider = Provider<SeedRepository>((ref) {
  return SeedRepository(ref.read(firestoreServiceProvider));
});

/// Current Firebase user (null if not logged in).
final currentUserProvider = StreamProvider<User?>((ref) {
  return FirebaseAuth.instance.authStateChanges();
});

/// Selected tenant ID. Set after login + tenant selection.
final tenantIdProvider = StateProvider<String?>((ref) => null);

/// Selected tenant name for display.
final tenantNameProvider = StateProvider<String?>((ref) => null);

// ============================================================================
// Canlı veri stream'leri — sayfalar arası paylaşılır, kalıcı önbellekten
// (IndexedDB) anında gelir; yeniden açılışta spinner olmaz.
//
// NOT: openOrders ve tables stream'leri **autoDispose DEĞİL**. Navigation
// sırasında (Tables → Adisyon → Tables) provider'ın kısa süreliğine dispose
// edilip yeniden subscribe olması veri kaybına yol açıyordu. Bu iki stream
// her zaman canlı kalır.
//
// ŞUBE DEĞİŞİMİ: Riverpod, tenantIdProvider değişince provider'ı yeniden
// kurar ama yeni şubenin ilk verisi gelene kadar (ve yeni stream hata
// verirse hatayla birlikte) ÖNCEKİ şubenin listesini `valueOrNull` olarak
// taşımaya devam eder. Paket slot id'leri ('__package_n__') şubeler arasında
// ortak olduğundan bu, Şube 1'in paketlerinin Şube 2'de görünmesine ve
// yanlış şubenin adisyonuna bağlanmaya yol açabilirdi. Bu yüzden her liste
// hangi şubeden geldiğiyle işaretlenir; ekranlar veriyi [tenantScoped] ile
// okur (şube eşleşmiyorsa null → "yükleniyor").
// ============================================================================

/// Stream'den gelen listenin hangi şubeye ait olduğu (listenin kendisi
/// değişmez; etiket nesneye iliştirilir).
final Expando<String> _listTenant = Expando<String>('tenantId');

Stream<List<T>> _tagTenant<T>(String tenantId, Stream<List<T>> source) {
  return source.map((list) {
    _listTenant[list] = tenantId;
    return list;
  });
}

/// [async] içindeki listeyi YALNIZCA seçili şubeye ([tenantId]) aitse
/// döndürür. Şube değişiminden sonra yeni şubenin verisi henüz gelmediyse
/// (ya da yeni stream hata verip eski veri asılı kaldıysa) null döner;
/// ekran bu durumda yükleniyor / hata göstermelidir, önceki şubenin
/// verisini DEĞİL.
List<T>? tenantScoped<T>(AsyncValue<List<T>> async, String? tenantId) {
  if (tenantId == null) return null;
  final list = async.valueOrNull;
  if (list == null) return null;
  return _listTenant[list] == tenantId ? list : null;
}

final tablesStreamProvider = StreamProvider<List<TableModel>>((ref) {
  final tenantId = ref.watch(tenantIdProvider);
  if (tenantId == null) return const Stream.empty();
  return _tagTenant(
    tenantId,
    ref.read(tableRepositoryProvider).streamTables(tenantId),
  );
});

final openOrdersStreamProvider = StreamProvider<List<OrderModel>>((ref) {
  final tenantId = ref.watch(tenantIdProvider);
  if (tenantId == null) return const Stream.empty();
  return _tagTenant(
    tenantId,
    ref.read(orderRepositoryProvider).streamOpenOrders(tenantId),
  );
});

/// Adisyon ekranının bekleyen yazımları (ürün ekleme / adet değiştirme):
/// yazılıyor, yazıldı-onay bekliyor ya da doğrulanamadı. Sayfa ömründen
/// BAĞIMSIZDIR (autoDispose değil): adisyon ekranı kapansa da yazma ve
/// yeniden denemeleri sürer; masa yeniden açılınca yeni ekran bunları
/// gösterir (yeniden yazmaz). Açık adisyonlar listesi `appliedOps` kanıtı ve
/// kapanan adisyonlar için izlenir. Bkz. [PendingOrderWrites].
final pendingOrderWritesProvider = Provider<PendingOrderWrites>((ref) {
  final writes = PendingOrderWrites(
    repository: ref.read(orderRepositoryProvider),
  );
  ref.listen<AsyncValue<List<OrderModel>>>(openOrdersStreamProvider, (_, next) {
    final tenantId = ref.read(tenantIdProvider);
    final list = tenantScoped(next, tenantId);
    if (tenantId != null && list != null) {
      writes.observeOpenOrders(tenantId, list);
    }
  }, fireImmediately: true);
  ref.onDispose(writes.dispose);
  return writes;
});

// Bu ikisi sayfada gerektiğinde tekrar açılır; autoDispose ile bellek yumuşar.
final categoriesStreamProvider =
    StreamProvider.autoDispose<List<CategoryModel>>((ref) {
      final tenantId = ref.watch(tenantIdProvider);
      if (tenantId == null) return const Stream.empty();
      return _tagTenant(
        tenantId,
        ref.read(categoryRepositoryProvider).streamCategories(tenantId),
      );
    });

final productsStreamProvider = StreamProvider.autoDispose<List<ProductModel>>((
  ref,
) {
  final tenantId = ref.watch(tenantIdProvider);
  if (tenantId == null) return const Stream.empty();
  return _tagTenant(
    tenantId,
    ref.read(productRepositoryProvider).streamProducts(tenantId),
  );
});

// ============================================================================
// Açık adisyon özeti — TEK TANIM.
//
// Masalar (tablet), Canlı Masalar (salt-okunur, web) ve Raporlar "Şu an"
// kartı aynı veriden AYNI sayıları göstermek için yalnızca bunu kullanır.
//
//  - "Açık tutar"   = Σ adisyon başına max(0, kalemler − tahsilat).
//                     Tahsil edilecek kalan para. Fazla tahsilatlı bir
//                     adisyon toplamı AZALTMAZ (o adisyonun kalanı 0'dır).
//  - "Hesap toplamı" = Σ kalemler.   "Alınan" = Σ tahsilat.
//    Fazla tahsilat yoksa: Açık tutar = Hesap toplamı − Alınan.
//    Varsa: Açık tutar = Hesap toplamı − Alınan + Fazla tahsilat.
// ============================================================================

/// İçinde ne kalem ne tahsilat olan açık adisyon "boş" sayılır (ör. yalnızca
/// paket notu yazılmış kayıt). Masa / paket "dolu" görünmez.
bool isEmptyOpenOrder(OrderModel o) => o.items.isEmpty && o.payments.isEmpty;

/// Kapatılması gereken sorunlu açık adisyon: kalemsiz ama tahsilatlı (eski
/// sürümde kalemleri silinmiş) ya da tahsilatı hesap toplamını aşan.
/// Ekranda düz "Kalan ₺0" kartı gibi görünmemeli; yeni müşterinin ürünleri
/// buna eklenemez, önce "Hesabı Kapat" ile kapatılmalıdır.
bool orderNeedsClosing(OrderModel o) =>
    o.payments.isNotEmpty &&
    (o.items.isEmpty || o.paymentsKurus > o.totalKurus);

/// Adisyonun tahsil edilecek kalanı (kuruş); 0'ın altına inmez.
int openRemainingKurus(OrderModel o) {
  final r = o.totalKurus - o.paidKurus;
  return r < 0 ? 0 : r;
}

/// Tahsilatın hesap toplamını aştığı kısım (kuruş); yoksa 0.
int excessPaidKurus(OrderModel o) {
  final r = o.paidKurus - o.totalKurus;
  return r > 0 ? r : 0;
}

class OpenOrdersSummary {
  const OpenOrdersSummary({
    required this.planTables,
    required this.occupiedTables,
    required this.openPackages,
    required this.openOrders,
    required this.totalKurus,
    required this.paidKurus,
    required this.openAmountKurus,
    required this.needsClosing,
    required this.excessKurus,
  });

  /// Masa planındaki masa sayısı.
  final int planTables;

  /// Masa planında, kendi adisyonu (OrderModel.openOrderFor) boş olmayan
  /// masa sayısı. Masa başına bir kez; silinmiş masadaki adisyon sayılmaz
  /// (masalar ekranında "Diğer açık adisyonlar" altında görünür).
  final int occupiedTables;

  /// Boş olmayan açık paket adisyonu sayısı.
  final int openPackages;

  /// Boş olmayan tüm açık adisyonlar (masa planı dışındakiler dahil).
  final int openOrders;

  /// Hesap toplamı (Σ kalemler).
  final int totalKurus;

  /// Alınan (Σ tahsilat).
  final int paidKurus;

  /// Açık tutar: Σ max(0, kalemler − tahsilat).
  final int openAmountKurus;

  /// Kapatılması gereken sorunlu adisyon sayısı ([orderNeedsClosing]).
  final int needsClosing;

  /// Bu adisyonlardaki fazla tahsilat toplamı.
  final int excessKurus;

  factory OpenOrdersSummary.of(
    Iterable<OrderModel> orders, {
    required Iterable<TableModel> tables,
  }) {
    final open = [
      for (final o in orders)
        if (o.isOpen) o,
    ];
    var planTables = 0, occupiedTables = 0;
    for (final t in tables) {
      planTables++;
      final o = OrderModel.openOrderFor(open, tableId: t.id, isPackage: false);
      if (o != null && !isEmptyOpenOrder(o)) occupiedTables++;
    }
    var packages = 0, nonEmpty = 0, attention = 0;
    var total = 0, paid = 0, remaining = 0, excess = 0;
    for (final o in open) {
      total += o.totalKurus;
      paid += o.paidKurus;
      remaining += openRemainingKurus(o);
      excess += excessPaidKurus(o);
      if (isEmptyOpenOrder(o)) continue;
      nonEmpty++;
      if (o.isPackage) packages++;
      if (orderNeedsClosing(o)) attention++;
    }
    return OpenOrdersSummary(
      planTables: planTables,
      occupiedTables: occupiedTables,
      openPackages: packages,
      openOrders: nonEmpty,
      totalKurus: total,
      paidKurus: paid,
      openAmountKurus: remaining,
      needsClosing: attention,
      excessKurus: excess,
    );
  }
}

// ============================================================================
// Seçili işletmenin cihazda hatırlanması (shared_preferences).
//
// Patron raporlara telefondan bakıyor; her yenilemede şube sorulmasın.
//  - Seçimde [TenantSelectionStore.save] çağrılır.
//  - Açılışta (splash / işletme seçimi) [TenantSelectionStore.restore]
//    kayıtlı şubeyi, kullanıcı HÂLÂ üye ise geri döndürür.
//  - "İşletme Değiştir" ve "Çıkış" [TenantSelectionStore.clear] çağırır.
// ============================================================================

class TenantSelectionStore {
  TenantSelectionStore._();

  static const String _idKey = 'adisyon.selectedTenant.id';
  static const String _nameKey = 'adisyon.selectedTenant.name';
  static const String _uidKey = 'adisyon.selectedTenant.uid';

  /// Bu uygulama oturumunda geri yükleme denendi mi? Splash denediyse
  /// işletme seçim sayfası aynı (belki yavaş) denemeyi tekrar yapmaz.
  static bool _restoreAttempted = false;
  static bool get restoreAttempted => _restoreAttempted;

  /// Seçimi cihaza yazar. Hata olursa sessizce geçer (seçim yine çalışır).
  static Future<void> save(Tenant tenant) async {
    if (tenant.id.isEmpty) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_idKey, tenant.id);
      await prefs.setString(_nameKey, tenant.name);
      if (uid != null) {
        await prefs.setString(_uidKey, uid);
      } else {
        await prefs.remove(_uidKey);
      }
    } catch (e, st) {
      AppLogger.error(
        'Tenant seçimi kaydedilemedi',
        error: e,
        stackTrace: st,
        tag: 'TenantStore',
      );
    }
  }

  /// Kayıtlı seçimi siler ("İşletme Değiştir" / "Çıkış").
  static Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_idKey);
      await prefs.remove(_nameKey);
      await prefs.remove(_uidKey);
    } catch (e, st) {
      AppLogger.error(
        'Tenant seçimi silinemedi',
        error: e,
        stackTrace: st,
        tag: 'TenantStore',
      );
    }
  }

  /// Kayıtlı işletmeyi döndürür; yalnızca oturumdaki kullanıcı o işletmenin
  /// üyesiyse (memberUids) ve kayıt aynı kullanıcıya aitse. Aksi halde,
  /// kayıt yoksa, doğrulanamazsa `null` → işletme seçimi.
  ///
  /// Üyelik ÖNCE SUNUCUDAN doğrulanır (çevrimdışı önbellek, patron kişiyi
  /// şubeden çıkardıktan ya da şubeyi sildikten sonra da "üye" diyebilirdi;
  /// kiosk tablet her açılışta yetkisiz şubeye girip hata ekranında
  /// kalıyordu). Sunucu kesin "hayır" derse (belge yok / üye değil /
  /// permission-denied) kayıt silinir. Sunucuya ulaşılamazsa (tablet
  /// çevrimdışı açıldı) önbellekteki üyelik listesine düşülür; uygulama
  /// kilitlenmez.
  static Future<Tenant?> restore(
    TenantRepository repository, {
    FirestoreService? firestore,
    Duration serverTimeout = const Duration(seconds: 5),
    Duration timeout = const Duration(seconds: 8),
  }) async {
    _restoreAttempted = true;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return null;

    final String? savedId;
    final String savedName;
    final String? savedUid;
    try {
      final prefs = await SharedPreferences.getInstance();
      savedId = prefs.getString(_idKey);
      savedName = prefs.getString(_nameKey) ?? '';
      savedUid = prefs.getString(_uidKey);
    } catch (e, st) {
      AppLogger.error(
        'Tenant seçimi okunamadı',
        error: e,
        stackTrace: st,
        tag: 'TenantStore',
      );
      return null;
    }
    if (savedId == null || savedId.isEmpty) return null;
    // Başka bir kullanıcının seçimi bu kullanıcıya taşınmasın.
    if (savedUid != null && savedUid != uid) return null;

    Future<Tenant> resolve(Tenant t) async {
      final resolved = Tenant(
        id: t.id,
        name: t.name.isNotEmpty ? t.name : savedName,
        ownerUid: t.ownerUid,
        memberUids: t.memberUids,
      );
      // İsim değiştiyse kaydı güncelle.
      if (resolved.name != savedName) await save(resolved);
      return resolved;
    }

    // 1) Sunucu: şube belgesi + memberUids (önbelleğe düşmeden).
    try {
      final service = firestore ?? FirestoreService();
      final map = await service
          .getDocument(FirestorePaths.tenant(savedId), serverOnly: true)
          .timeout(serverTimeout);
      final tenant = map == null ? null : Tenant.fromMap(map, savedId);
      if (tenant == null || !tenant.memberUids.contains(uid)) {
        AppLogger.warning(
          'Kayıtlı şube artık erişilebilir değil (silinmiş / üyelik yok)',
          tag: 'TenantStore',
        );
        await clear();
        return null;
      }
      return await resolve(tenant);
    } on FirebaseException catch (e, st) {
      if (e.code == 'permission-denied' || e.code == 'not-found') {
        // Kurallar: üye olmayan (ya da silinmiş şube) okuyamaz → kesin hayır.
        AppLogger.warning(
          'Kayıtlı şubeye erişim reddedildi (${e.code}); seçim siliniyor',
          tag: 'TenantStore',
        );
        await clear();
        return null;
      }
      // unavailable / deadline-exceeded vb.: sunucuya ulaşılamadı →
      // önbellekle devam (aşağıda).
      AppLogger.error(
        'Şube üyeliği sunucudan doğrulanamadı; önbelleğe düşülüyor',
        error: e,
        stackTrace: st,
        tag: 'TenantStore',
      );
    } on TimeoutException catch (e) {
      AppLogger.error(
        'Şube üyeliği sunucudan zamanında doğrulanamadı; önbelleğe düşülüyor',
        error: e,
        tag: 'TenantStore',
      );
    } catch (e, st) {
      AppLogger.error(
        'Şube üyeliği sunucudan doğrulanamadı; önbelleğe düşülüyor',
        error: e,
        stackTrace: st,
        tag: 'TenantStore',
      );
    }

    // 2) Sunucuya ulaşılamadı: kullanıcının işletme listesi (memberUids
    // sorgusu; kalıcı önbellekten gelir). Çevrimdışı açılan tablet kayıtlı
    // şubesiyle çalışmaya devam eder; bağlantı gelince kurallar zaten
    // yetkisiz okumayı reddeder.
    try {
      final tenants = await repository.streamTenants().first.timeout(timeout);
      for (final t in tenants) {
        if (t.id == savedId) return await resolve(t);
      }
      return null;
    } catch (e, st) {
      AppLogger.error(
        'Kayıtlı işletme doğrulanamadı',
        error: e,
        stackTrace: st,
        tag: 'TenantStore',
      );
      return null;
    }
  }
}
