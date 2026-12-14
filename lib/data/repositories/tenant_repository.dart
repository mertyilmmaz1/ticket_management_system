import 'package:firebase_auth/firebase_auth.dart';

import '../firebase/firestore_paths.dart';
import '../firebase/firestore_service.dart';
import '../models/tenant.dart';
import 'seed_repository.dart';

class TenantRepository {
  TenantRepository(this._firestore);
  final FirestoreService _firestore;

  String? get _currentUid => FirebaseAuth.instance.currentUser?.uid;

  Future<List<Tenant>> getTenants() async {
    final uid = _currentUid;
    if (uid == null) return [];
    final list = await _firestore.getCollection(
      FirestorePaths.tenants(),
      whereFilters: [
        QueryFilter(
          field: 'memberUids',
          value: uid,
          type: QueryFilterType.arrayContains,
        ),
      ],
    );
    return list.map((m) => Tenant.fromMap(m, m['id']?.toString())).toList();
  }

  Stream<List<Tenant>> streamTenants() {
    final uid = _currentUid;
    if (uid == null) return const Stream.empty();
    return _firestore
        .streamCollection(
          FirestorePaths.tenants(),
          whereFilters: [
            QueryFilter(
              field: 'memberUids',
              value: uid,
              type: QueryFilterType.arrayContains,
            ),
          ],
        )
        .map(
          (list) =>
              list.map((m) => Tenant.fromMap(m, m['id']?.toString())).toList(),
        );
  }

  Future<Tenant?> getTenant(String id) async {
    final m = await _firestore.getDocument(FirestorePaths.tenant(id));
    if (m == null) return null;
    return Tenant.fromMap(m, m['id']?.toString());
  }

  /// Yeni şube ekler ve varsayılan masaları (SeedRepository.defaultTableCount) + tantunici menüsünü seed eder.
  /// Kullanıcı içeri girdiği anda masaları ve hazır ürünleri tıklayıp
  /// kullanmaya başlayabilsin. Sonradan fazlası silinip değiştirilebilir.
  Future<Tenant> addTenant(String name, {bool seedAll = true}) async {
    final uid = _currentUid ?? '';
    final tenant = Tenant(id: '', name: name, ownerUid: uid, memberUids: [uid]);
    final id = await _firestore.addDocument(
      FirestorePaths.tenants(),
      tenant.toMap(),
    );
    if (seedAll) {
      try {
        await SeedRepository(_firestore).seedAll(id);
      } catch (_) {
        // Seed başarısız olursa tenant zaten oluştu; kullanıcı manuel ekler.
      }
    }
    return Tenant(id: id, name: name, ownerUid: uid, memberUids: [uid]);
  }
}
