import 'package:cloud_firestore/cloud_firestore.dart';

import '../firebase/firestore_paths.dart';
import '../firebase/firestore_service.dart';
import 'product_repository.dart' show CatalogException;

/// Hızlı kurulum verileri. Yeni bir tenant açıldığında veya kullanıcı
/// "Hızlı kurulum" derse [SeedRepository.defaultTableCount] masa + tantunici
/// menüsünü tek atışta yazar. Varlık kontrolleri her zaman sunucudan yapılır.
class SeedRepository {
  SeedRepository(this._firestore);
  final FirestoreService _firestore;

  /// Tantunici örnek menü.
  static const List<String> defaultCategories = ['Et', 'Tavuk', 'İçecekler'];

  static const List<({String name, String category, double price})>
  defaultProducts = [
    // Et
    (name: 'Et Yoğurtlu', category: 'Et', price: 580),
    (name: 'Ekmek Arası Et', category: 'Et', price: 320),
    (name: 'Lavaş Et', category: 'Et', price: 320),
    (name: 'Yarım Çeyrek Et', category: 'Et', price: 480),
    (name: 'Tüm Et', category: 'Et', price: 640),

    // Tavuk
    (name: 'Tavuk Yoğurtlu', category: 'Tavuk', price: 370),
    (name: 'Ekmek Arası Tavuk', category: 'Tavuk', price: 170),
    (name: 'Lavaş Tavuk', category: 'Tavuk', price: 170),
    (name: 'Yarım Çeyrek Tavuk', category: 'Tavuk', price: 250),
    (name: 'Tüm Tavuk', category: 'Tavuk', price: 340),

    // İçecekler
    (name: 'Kola', category: 'İçecekler', price: 80),
    (name: 'Şişe Kola', category: 'İçecekler', price: 60),
    (name: 'Küçük Ayran', category: 'İçecekler', price: 30),
    (name: 'Büyük Ayran', category: 'İçecekler', price: 50),
    (name: 'Şalgam', category: 'İçecekler', price: 60),
    (name: 'Su', category: 'İçecekler', price: 20),
  ];

  /// Hızlı kurulumda oluşturulan varsayılan masa sayısı.
  static const int defaultTableCount = 9;

  /// Varlık kontrolü için SUNUCUDAN okur (önbelleğe düşmez). Önbellekten
  /// gelen boş bir sonuç canlı şubeye yinelenen masa / ürün yazdırabilirdi.
  /// Sunucuya ulaşılamazsa seed yapılmaz, Türkçe hata fırlatılır.
  Future<List<Map<String, dynamic>>> _serverRead(String path) async {
    try {
      return await _firestore.getCollection(path, serverOnly: true);
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied' || e.code == 'unauthenticated') {
        rethrow;
      }
      throw const CatalogException(
        'Sunucuya ulaşılamadı; hızlı kurulum yapılmadı. '
        'İnternet bağlantısını kontrol edip tekrar deneyin.',
      );
    }
  }

  /// Tek atışta varsayılan [defaultTableCount] masa oluşturur. Sunucuda en az
  /// bir masa varsa hiçbir şey yapmaz ve 0 döner.
  Future<int> seedDefaultTables(
    String tenantId, {
    int count = defaultTableCount,
  }) async {
    final existing = await _serverRead(FirestorePaths.tables(tenantId));
    if (existing.isNotEmpty || count <= 0) return 0;

    final batch = _firestore.db.batch();
    final ref = _firestore.db.collection(FirestorePaths.tables(tenantId));
    for (var i = 0; i < count; i++) {
      batch.set(ref.doc(), {'name': 'Masa ${i + 1}', 'sortOrder': i});
    }
    await batch.commit();
    return count;
  }

  /// Varsayılan tantunici kategorileri + ürünlerini tek batch ile oluşturur.
  ///
  /// - Aynı isimde AKTİF ürün varsa o ürün atlanır (silinmiş ürünler engel
  ///   değildir).
  /// - Aynı isimde kategori varsa yeniden kullanılır; yoksa yalnızca içine en
  ///   az bir ürün eklenecekse oluşturulur.
  /// - Dönen sayılar gerçekten OLUŞTURULAN kategori / ürün sayısıdır.
  Future<({int categories, int products})> seedDefaultMenu(
    String tenantId,
  ) async {
    final existingCats = await _serverRead(FirestorePaths.categories(tenantId));
    final existingProducts = await _serverRead(
      FirestorePaths.products(tenantId),
    );

    final categoryIdByName = <String, String>{};
    var maxSort = -1;
    for (final c in existingCats) {
      final key = _key(c['name']);
      final id = c['id'] as String?;
      if (key.isNotEmpty && id != null) {
        categoryIdByName.putIfAbsent(key, () => id);
      }
      final sort = c['sortOrder'];
      if (sort is num && sort.toInt() > maxSort) maxSort = sort.toInt();
    }
    final activeProductNames = {
      for (final p in existingProducts)
        if (p['isDeleted'] != true) _key(p['name']),
    };

    final toAdd =
        defaultProducts
            .where((p) => !activeProductNames.contains(_key(p.name)))
            .toList();
    if (toAdd.isEmpty) return (categories: 0, products: 0);

    final db = _firestore.db;
    final batch = db.batch();
    final catColl = db.collection(FirestorePaths.categories(tenantId));
    final prodColl = db.collection(FirestorePaths.products(tenantId));

    var addedCategories = 0;
    final neededCategories = toAdd.map((p) => p.category).toSet();
    for (final name in defaultCategories) {
      if (!neededCategories.contains(name)) continue;
      if (categoryIdByName.containsKey(_key(name))) continue;
      final doc = catColl.doc();
      maxSort++;
      batch.set(doc, {'name': name, 'sortOrder': maxSort});
      categoryIdByName[_key(name)] = doc.id;
      addedCategories++;
    }

    var addedProducts = 0;
    for (final p in toAdd) {
      final catId = categoryIdByName[_key(p.category)];
      if (catId == null) continue;
      batch.set(prodColl.doc(), {
        'name': p.name,
        'categoryId': catId,
        'price': p.price,
        'unit': 'adet',
        'isDeleted': false,
      });
      addedProducts++;
    }

    await batch.commit();
    return (categories: addedCategories, products: addedProducts);
  }

  static String _key(Object? name) =>
      name is String ? name.trim().toLowerCase() : '';

  /// Hem masa hem menü hızlı kurulum.
  Future<({int tables, int categories, int products})> seedAll(
    String tenantId,
  ) async {
    final tables = await seedDefaultTables(tenantId);
    final menu = await seedDefaultMenu(tenantId);
    return (
      tables: tables,
      categories: menu.categories,
      products: menu.products,
    );
  }
}

/// CollectionReference'a ulaşabilmek için.
typedef SeedBatch = WriteBatch;
