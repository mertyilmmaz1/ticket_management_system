import '../firebase/firestore_paths.dart';
import '../firebase/firestore_service.dart';
import '../models/product_model.dart';

/// Ürün / kategori / masa yönetiminde kullanıcıya gösterilecek Türkçe hata.
///
/// `toString()` Dart'ın `Exception('...')` biçimindedir; `userMessage(e)`
/// "Exception: " önekini atıp yalnızca Türkçe mesajı gösterir.
class CatalogException implements Exception {
  const CatalogException(this.message);
  final String message;

  @override
  String toString() => 'Exception: $message';
}

enum _WriteOutcome { ok, missing, deleted, categoryMissing }

class ProductRepository {
  ProductRepository(this._firestore);
  final FirestoreService _firestore;

  /// Yazım hatalarını yakalamak için üst sınır (₺100.000).
  static const double maxPrice = 100000;

  /// Fiyatı doğrular ve kuruşa yuvarlar. Geçersizse [CatalogException].
  static double normalizePrice(double price) {
    if (price.isNaN || price.isInfinite) {
      throw const CatalogException('Geçerli bir fiyat girin (örn. 12,50).');
    }
    if (price < 0) {
      throw const CatalogException('Fiyat negatif olamaz.');
    }
    if (price > maxPrice) {
      throw const CatalogException(
        'Fiyat çok yüksek görünüyor (en fazla ₺100.000).',
      );
    }
    return (price * 100).round() / 100;
  }

  static String _validName(String name) {
    final n = name.trim();
    if (n.isEmpty) throw const CatalogException('Ürün adı boş olamaz.');
    return n;
  }

  Future<List<ProductModel>> getProducts(String tenantId) async {
    final list = await _firestore.getCollection(
      FirestorePaths.products(tenantId),
    );
    return list
        .map((m) => ProductModel.fromMap(m, m['id'] as String?))
        .where((p) => !p.isDeleted)
        .toList();
  }

  Stream<List<ProductModel>> streamProducts(String tenantId) {
    return _firestore
        .streamCollection(FirestorePaths.products(tenantId))
        .map(
          (list) =>
              list
                  .map((m) => ProductModel.fromMap(m, m['id'] as String?))
                  .where((p) => !p.isDeleted)
                  .toList(),
        );
  }

  Future<String> addProduct(String tenantId, ProductModel product) async {
    final name = _validName(product.name);
    final price = normalizePrice(product.price);
    if (product.categoryId.isEmpty) {
      throw const CatalogException('Bir kategori seçin.');
    }
    return _firestore.addDocument(FirestorePaths.products(tenantId), {
      'name': name,
      'categoryId': product.categoryId,
      'price': price,
      'unit': product.unit,
      'isDeleted': false,
    });
  }

  /// Yalnızca verilen (düzenlenen) alanları yazar; `isDeleted` asla yazılmaz.
  ///
  /// Transaction içinde ürün okunur: başka sekmede / cihazda silinmişse
  /// değişiklik yazılmaz ve Türkçe hata fırlatılır (silinmiş ürün düzenleme
  /// ile geri gelmez). [categoryId] verilirse kategorinin hâlâ var olduğu da
  /// kontrol edilir.
  Future<void> updateProduct(
    String tenantId,
    String productId, {
    String? name,
    String? categoryId,
    double? price,
    String? unit,
  }) async {
    final updates = <String, dynamic>{
      if (name != null) 'name': _validName(name),
      if (categoryId != null) 'categoryId': categoryId,
      if (price != null) 'price': normalizePrice(price),
      if (unit != null) 'unit': unit,
    };
    if (updates.isEmpty) return;
    if (categoryId != null && categoryId.isEmpty) {
      throw const CatalogException('Bir kategori seçin.');
    }

    final db = _firestore.db;
    final productRef = db.doc(FirestorePaths.product(tenantId, productId));
    final categoryRef =
        categoryId == null
            ? null
            : db.doc(FirestorePaths.category(tenantId, categoryId));

    // Hata transaction DIŞINDA fırlatılır: web'de transaction içinden atılan
    // Dart istisnaları FirebaseException'a sarılabiliyor.
    final outcome = await _firestore.runTransaction<_WriteOutcome>((tx) async {
      final snap = await tx.get(productRef);
      if (!snap.exists) return _WriteOutcome.missing;
      if (snap.data()?['isDeleted'] == true) return _WriteOutcome.deleted;
      if (categoryRef != null) {
        final cat = await tx.get(categoryRef);
        if (!cat.exists) return _WriteOutcome.categoryMissing;
      }
      tx.update(productRef, updates);
      return _WriteOutcome.ok;
    });

    switch (outcome) {
      case _WriteOutcome.ok:
        return;
      case _WriteOutcome.missing:
      case _WriteOutcome.deleted:
        throw const CatalogException(
          'Bu ürün başka bir yerde silinmiş; değişiklik kaydedilmedi.',
        );
      case _WriteOutcome.categoryMissing:
        throw const CatalogException(
          'Seçilen kategori silinmiş. Başka bir kategori seçin.',
        );
    }
  }

  /// Yumuşak silme (isDeleted: true). Geçmiş adisyon / raporlar ürün
  /// adını kalemde taşıdığı için etkilenmez.
  Future<void> deleteProduct(String tenantId, String productId) async {
    final doc = await _firestore.getDocument(
      FirestorePaths.product(tenantId, productId),
    );
    if (doc != null) {
      await _firestore.updateDocument(
        FirestorePaths.product(tenantId, productId),
        {'isDeleted': true},
      );
    }
  }

  /// [fromCategoryId] içindeki aktif (silinmemiş) ürünleri [toCategoryId]
  /// kategorisine taşır. Sunucudan okur (önbellek değil). Taşınan ürün
  /// sayısını döner.
  Future<int> moveProducts(
    String tenantId, {
    required String fromCategoryId,
    required String toCategoryId,
  }) async {
    if (fromCategoryId == toCategoryId) return 0;
    final target = await _firestore.getDocument(
      FirestorePaths.category(tenantId, toCategoryId),
    );
    if (target == null) {
      throw const CatalogException(
        'Hedef kategori bulunamadı (silinmiş olabilir).',
      );
    }
    final list = await _firestore.getCollection(
      FirestorePaths.products(tenantId),
      whereFilters: [QueryFilter(field: 'categoryId', value: fromCategoryId)],
      serverOnly: true,
    );
    final ids = [
      for (final m in list)
        if (m['isDeleted'] != true) m['id'] as String,
    ];
    if (ids.isEmpty) return 0;

    // Batch sınırı 500 işlem; güvenli pay bırakılır.
    const chunk = 400;
    for (var i = 0; i < ids.length; i += chunk) {
      final batch = _firestore.db.batch();
      for (final id in ids.skip(i).take(chunk)) {
        batch.update(_firestore.db.doc(FirestorePaths.product(tenantId, id)), {
          'categoryId': toCategoryId,
        });
      }
      await batch.commit();
    }
    return ids.length;
  }
}
