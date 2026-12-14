import '../firebase/firestore_paths.dart';
import '../firebase/firestore_service.dart';
import '../models/category_model.dart';
import 'product_repository.dart' show CatalogException;

class CategoryRepository {
  CategoryRepository(this._firestore);
  final FirestoreService _firestore;

  static String _validName(String name) {
    final n = name.trim();
    if (n.isEmpty) throw const CatalogException('Kategori adı boş olamaz.');
    return n;
  }

  Future<List<CategoryModel>> getCategories(String tenantId) async {
    final list = await _firestore.getCollection(
      FirestorePaths.categories(tenantId),
      orderBy: 'sortOrder',
    );
    return list
        .map((m) => CategoryModel.fromMap(m, m['id'] as String?))
        .toList();
  }

  Stream<List<CategoryModel>> streamCategories(String tenantId) {
    return _firestore
        .streamCollection(
          FirestorePaths.categories(tenantId),
          orderBy: 'sortOrder',
        )
        .map(
          (list) =>
              list
                  .map((m) => CategoryModel.fromMap(m, m['id'] as String?))
                  .toList(),
        );
  }

  Future<String> addCategory(String tenantId, CategoryModel category) async {
    return _firestore.addDocument(FirestorePaths.categories(tenantId), {
      'name': _validName(category.name),
      'sortOrder': category.sortOrder,
    });
  }

  Future<void> updateCategory(String tenantId, CategoryModel category) async {
    await _firestore.updateDocument(
      FirestorePaths.category(tenantId, category.id),
      {'name': _validName(category.name), 'sortOrder': category.sortOrder},
    );
  }

  /// Yalnızca adı yazar (sıralama başka cihazda değiştiyse ezilmez).
  /// Kategori silinmişse `not-found` hatası döner.
  Future<void> renameCategory(
    String tenantId,
    String categoryId,
    String name,
  ) async {
    await _firestore.updateDocument(
      FirestorePaths.category(tenantId, categoryId),
      {'name': _validName(name)},
    );
  }

  /// Kategorideki aktif (silinmemiş) ürün sayısı — SUNUCUDAN okunur.
  Future<int> countActiveProducts(String tenantId, String categoryId) async {
    final list = await _firestore.getCollection(
      FirestorePaths.products(tenantId),
      whereFilters: [QueryFilter(field: 'categoryId', value: categoryId)],
      serverOnly: true,
    );
    return list.where((m) => m['isDeleted'] != true).length;
  }

  /// Kategoriyi siler. İçinde aktif ürün varsa silmez: aksi halde o ürünler
  /// tablet adisyon ekranında görünmez olur (satılamaz).
  Future<void> deleteCategory(String tenantId, String categoryId) async {
    final count = await countActiveProducts(tenantId, categoryId);
    if (count > 0) {
      throw CatalogException(
        'Bu kategoride $count ürün var; önce ürünleri taşıyın veya silin.',
      );
    }
    await _firestore.deleteDocument(
      FirestorePaths.category(tenantId, categoryId),
    );
  }
}
