import '../firebase/firestore_paths.dart';
import '../firebase/firestore_service.dart';
import '../models/order_model.dart';
import '../models/table_model.dart';
import 'product_repository.dart' show CatalogException;

class TableRepository {
  TableRepository(this._firestore);
  final FirestoreService _firestore;

  static String _validName(String name) {
    final n = name.trim();
    if (n.isEmpty) throw const CatalogException('Masa adı boş olamaz.');
    return n;
  }

  Future<List<TableModel>> getTables(String tenantId) async {
    final list = await _firestore.getCollection(
      FirestorePaths.tables(tenantId),
      orderBy: 'sortOrder',
    );
    return list.map((m) => TableModel.fromMap(m, m['id'] as String?)).toList();
  }

  Stream<List<TableModel>> streamTables(String tenantId) {
    return _firestore
        .streamCollection(FirestorePaths.tables(tenantId), orderBy: 'sortOrder')
        .map(
          (list) =>
              list
                  .map((m) => TableModel.fromMap(m, m['id'] as String?))
                  .toList(),
        );
  }

  Future<void> addTable(String tenantId, TableModel table) async {
    await _firestore.addDocument(FirestorePaths.tables(tenantId), {
      'name': _validName(table.name),
      'sortOrder': table.sortOrder,
    });
  }

  /// Birden fazla masayı tek batch ile (ya hepsi ya hiçbiri) ekler.
  Future<void> addTables(String tenantId, List<TableModel> tables) async {
    if (tables.isEmpty) return;
    final db = _firestore.db;
    final coll = db.collection(FirestorePaths.tables(tenantId));
    const chunk = 400;
    for (var i = 0; i < tables.length; i += chunk) {
      final batch = db.batch();
      for (final t in tables.skip(i).take(chunk)) {
        batch.set(coll.doc(), {
          'name': _validName(t.name),
          'sortOrder': t.sortOrder,
        });
      }
      await batch.commit();
    }
  }

  Future<void> updateTable(String tenantId, TableModel table) async {
    await _firestore.updateDocument(FirestorePaths.table(tenantId, table.id), {
      'name': _validName(table.name),
      'sortOrder': table.sortOrder,
    });
  }

  /// Yalnızca adı yazar. Masa silinmişse `not-found` hatası döner.
  Future<void> renameTable(String tenantId, String tableId, String name) async {
    await _firestore.updateDocument(FirestorePaths.table(tenantId, tableId), {
      'name': _validName(name),
    });
  }

  /// Masayı siler. Masada kalemli ya da tahsilatlı AÇIK adisyon varsa
  /// silmez: aksi halde adisyon yetim kalır (tablette görünmez, kapatılamaz,
  /// ciroya girmez). Kontrol SUNUCUDAN yapılır; çevrimdışıyken silinmez.
  Future<void> deleteTable(String tenantId, String tableId) async {
    final list = await _firestore.getCollection(
      FirestorePaths.orders(tenantId),
      whereFilters: [
        const QueryFilter(field: 'status', value: 'open'),
        QueryFilter(field: 'tableId', value: tableId),
      ],
      serverOnly: true,
    );
    final blocking =
        list
            .map((m) => OrderModel.fromMap(m, m['id'] as String?))
            .where(
              (o) => o.isOpen && (o.items.isNotEmpty || o.payments.isNotEmpty),
            )
            .toList();
    if (blocking.isNotEmpty) {
      throw const CatalogException(
        'Bu masada açık adisyon var. Önce tablette hesabı kapatın, '
        'sonra masayı silin.',
      );
    }
    await _firestore.deleteDocument(FirestorePaths.table(tenantId, tableId));
  }
}
