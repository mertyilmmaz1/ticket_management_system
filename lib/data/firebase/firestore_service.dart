import 'package:cloud_firestore/cloud_firestore.dart';

enum QueryFilterType {
  isEqualTo,
  arrayContains,
  isGreaterThanOrEqualTo,
  isLessThan,
}

class QueryFilter {
  const QueryFilter({
    required this.field,
    required this.value,
    this.type = QueryFilterType.isEqualTo,
  });
  final String field;
  final dynamic value;
  final QueryFilterType type;
}

class FirestoreService {
  FirestoreService() : _db = FirebaseFirestore.instance;
  final FirebaseFirestore _db;

  FirebaseFirestore get db => _db;

  Future<void> setDocument(String path, Map<String, dynamic> data) async {
    await _db.doc(path).set(data, SetOptions(merge: true));
  }

  /// [serverOnly] true ise önbelleğe düşmeden sunucudan okur (bağlantı
  /// yoksa hata verir).
  Future<Map<String, dynamic>?> getDocument(
    String path, {
    bool serverOnly = false,
  }) async {
    final snap = await _db
        .doc(path)
        .get(serverOnly ? const GetOptions(source: Source.server) : null);
    if (!snap.exists) return null;
    final data = snap.data();
    if (data == null) return null;
    return {...data, 'id': snap.id};
  }

  /// Belge bazlı canlı stream. Belge yoksa null yayar.
  Stream<Map<String, dynamic>?> streamDocument(String path) {
    return _db.doc(path).snapshots().map((snap) {
      if (!snap.exists) return null;
      final data = snap.data();
      if (data == null) return null;
      return {...data, 'id': snap.id};
    });
  }

  /// Koleksiyonu bir kez okur.
  ///
  /// [serverOnly] true ise önbelleğe (offline cache) HİÇ düşmeden sunucudan
  /// okur; sunucuya ulaşılamazsa `unavailable` FirebaseException fırlatır.
  /// "Boş mu?" gibi karar veren kontrollerde (seed, silme engeli) kullanılır.
  /// Varsayılan (false) davranış değişmedi.
  Future<List<Map<String, dynamic>>> getCollection(
    String path, {
    String? orderBy,
    bool descending = false,
    List<QueryFilter>? whereFilters,
    bool serverOnly = false,
  }) async {
    Query<Map<String, dynamic>> q = _db.collection(path);
    for (final f in whereFilters ?? []) {
      switch (f.type) {
        case QueryFilterType.arrayContains:
          q = q.where(f.field, arrayContains: f.value);
        case QueryFilterType.isEqualTo:
          q = q.where(f.field, isEqualTo: f.value);
        case QueryFilterType.isGreaterThanOrEqualTo:
          q = q.where(f.field, isGreaterThanOrEqualTo: f.value);
        case QueryFilterType.isLessThan:
          q = q.where(f.field, isLessThan: f.value);
      }
    }
    if (orderBy != null) q = q.orderBy(orderBy, descending: descending);
    final snap = await q.get(
      serverOnly ? const GetOptions(source: Source.server) : null,
    );
    return snap.docs.map((d) => {...d.data(), 'id': d.id}).toList();
  }

  Stream<List<Map<String, dynamic>>> streamCollection(
    String path, {
    String? orderBy,
    bool descending = false,
    List<QueryFilter>? whereFilters,
  }) {
    Query<Map<String, dynamic>> q = _db.collection(path);
    for (final f in whereFilters ?? []) {
      switch (f.type) {
        case QueryFilterType.arrayContains:
          q = q.where(f.field, arrayContains: f.value);
        case QueryFilterType.isEqualTo:
          q = q.where(f.field, isEqualTo: f.value);
        case QueryFilterType.isGreaterThanOrEqualTo:
          q = q.where(f.field, isGreaterThanOrEqualTo: f.value);
        case QueryFilterType.isLessThan:
          q = q.where(f.field, isLessThan: f.value);
      }
    }
    if (orderBy != null) q = q.orderBy(orderBy, descending: descending);
    return q.snapshots().map(
      (snap) => snap.docs.map((d) => {...d.data(), 'id': d.id}).toList(),
    );
  }

  Future<String> addDocument(String path, Map<String, dynamic> data) async {
    final ref = await _db.collection(path).add(data);
    return ref.id;
  }

  Future<void> updateDocument(String path, Map<String, dynamic> data) async {
    await _db.doc(path).update(data);
  }

  Future<void> deleteDocument(String path) async {
    await _db.doc(path).delete();
  }

  /// Transaction helper. İşlemi atomik yapar; sıralı güncellemeleri & yarış
  /// koşullarını önler.
  Future<T> runTransaction<T>(
    Future<T> Function(Transaction tx) action, {
    int maxAttempts = 5,
  }) {
    return _db.runTransaction<T>(action, maxAttempts: maxAttempts);
  }
}

/// Sentinel iş zamanı (server timestamp) yardımcısı.
class ServerTime {
  static FieldValue get value => FieldValue.serverTimestamp();
}
