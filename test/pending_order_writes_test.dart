import 'dart:async';

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';
import 'package:ticket_management_system/data/models/order_model.dart';
import 'package:ticket_management_system/data/repositories/order_repository.dart';
import 'package:ticket_management_system/features/adisyon/application/pending_order_writes.dart';

// Sayfadan bağımsız bekleyen yazımlar kaydı (PendingOrderWrites):
// yeniden deneme aynı kimlik / satır / adisyonla, durumlar, kanıt, temizlik,
// adisyon başına seri yazma. Firebase gerektirmez.

FirebaseException _fx(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

/// Çağrıları kaydeden sahte repository. [results] sırayla tüketilir
/// (null: başarılı); [gates] adisyon başına yazmayı bekletir.
class _Repo implements OrderRepository {
  final List<Map<String, Object?>> calls = [];
  final List<Object?> results = [];
  final Map<String, Completer<void>> gates = {};

  Future<void> _finish(String orderId) async {
    final gate = gates[orderId];
    if (gate != null) await gate.future;
    if (results.isNotEmpty) {
      final r = results.removeAt(0);
      if (r != null) throw r;
    }
  }

  @override
  Future<int> addProduct(
    String tenantId,
    String orderId, {
    required String productId,
    required String productName,
    required double unitPrice,
    int quantity = 1,
    String? opId,
    String? lineId,
  }) async {
    calls.add({
      'op': 'add',
      'orderId': orderId,
      'opId': opId,
      'lineId': lineId,
      'quantity': quantity,
    });
    await _finish(orderId);
    return 0;
  }

  @override
  Future<int> changeItemQuantity(
    String tenantId,
    String orderId, {
    String? itemId,
    String? productId,
    double? unitPrice,
    required int delta,
    String? opId,
  }) async {
    calls.add({
      'op': 'change',
      'orderId': orderId,
      'opId': opId,
      'itemId': itemId,
      'productId': productId,
      'unitPrice': unitPrice,
      'delta': delta,
    });
    await _finish(orderId);
    return 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PendingWrite _add(String opId, {String orderId = 'o1', String? tableId}) =>
    PendingWrite.add(
      tenantId: 'ten',
      orderId: orderId,
      opId: opId,
      productId: 'p_ayran',
      productName: 'Ayran',
      unitPrice: 40,
      quantity: 2,
      lineId: 'line-$opId',
      tableId: tableId ?? 't5',
    );

OrderModel _order(
  String id,
  List<String> appliedOps, {
  OrderStatus status = OrderStatus.open,
}) => OrderModel(
  id: id,
  tableId: 't5',
  status: status,
  items: const [],
  payments: const [],
  createdAt: DateTime(2026, 12, 13),
  updatedAt: DateTime(2026, 12, 13),
  rev: appliedOps.length,
  appliedOps: appliedOps,
);

/// Anında dönen bekleme (yeniden denemeler hemen yapılır).
Future<void> _noSleep(Duration _) async {}

void main() {
  late _Repo repo;
  late PendingOrderWrites writes;
  late List<String> notes;

  setUp(() {
    repo = _Repo();
    writes = PendingOrderWrites(repository: repo, sleep: _noSleep);
    notes = [];
    writes.addListener(() {
      notes.add(
        writes.entries.map((e) => '${e.opId}:${e.status.name}').join(','),
      );
    });
  });

  tearDown(() => writes.dispose());

  test('belirsiz hata: AYNI opId + lineId + adisyonla yeniden denenir; '
      'başarı → written, kanıt → silinir', () async {
    repo.results.addAll([_fx('unavailable'), TimeoutException('x')]);
    final w = _add('op1');
    final future = writes.write(w);
    // Hemen kayıtta: "yazılıyor".
    expect(writes.entry('op1')?.status, PendingWriteStatus.running);
    final out = await future;
    expect(out, isA<WriteApplied>());
    expect(repo.calls, hasLength(3));
    for (final c in repo.calls) {
      expect(c['opId'], 'op1');
      expect(c['lineId'], 'line-op1');
      expect(c['orderId'], 'o1');
      expect(c['quantity'], 2);
    }
    expect(writes.entry('op1')?.status, PendingWriteStatus.written);
    expect(notes.first, 'op1:running');
    expect(notes.last, 'op1:written');

    // Kanıtsız snapshot girdiyi düşürmez.
    writes.observeOrder('ten', _order('o1', const ['baska']));
    expect(writes.entry('op1'), isNotNull);
    writes.observeOrder('ten', _order('o1', const ['op1']));
    expect(writes.isEmpty, isTrue);
  });

  test('adet değişikliği: satır id ile ya da ürün + fiyatla yazılır', () async {
    await writes.write(
      PendingWrite.delta(
        tenantId: 'ten',
        orderId: 'o1',
        opId: 'd1',
        productId: 'p_ayran',
        productName: 'Ayran',
        unitPrice: 40,
        delta: -1,
        itemId: 'line-9',
      ),
    );
    await writes.write(
      PendingWrite.delta(
        tenantId: 'ten',
        orderId: 'o1',
        opId: 'd2',
        productId: 'p_ayran',
        productName: 'Ayran',
        unitPrice: 40,
        delta: -1,
      ),
    );
    expect(repo.calls[0]['itemId'], 'line-9');
    expect(repo.calls[0]['productId'], isNull);
    expect(repo.calls[1]['itemId'], isNull);
    expect(repo.calls[1]['productId'], 'p_ayran');
    expect(repo.calls[1]['unitPrice'], 40.0);
  });

  test('kalıcı hata → kesin uygulanmadı, kayıttan silinir', () async {
    repo.results.add(const OrderNotOpenException('Bu adisyon kapatılmış.'));
    final out = await writes.write(_add('op1'));
    expect(out, isA<WriteRejected>());
    expect((out as WriteRejected).error, isA<OrderNotOpenException>());
    expect(repo.calls, hasLength(1));
    expect(writes.isEmpty, isTrue);
  });

  test('yeniden denemeler tükenir → uncertain kalır; kanıt gelince sessizce '
      'düşer; "Tamam" ile silinebilir', () async {
    writes.dispose();
    writes = PendingOrderWrites(
      repository: repo,
      sleep: _noSleep,
      policy: const WriteRetryPolicy(
        backoff: [],
        maxDelay: Duration(seconds: 1),
        maxTotal: Duration(seconds: 2),
      ),
    );
    repo.results.addAll(List<Object?>.filled(10, _fx('unavailable')));
    final out = await writes.write(_add('op1'));
    expect(out, isA<WriteUnverified>());
    expect(repo.calls, hasLength(3));
    expect(writes.entry('op1')?.status, PendingWriteStatus.uncertain);
    // Belirsiz girdi adisyonu "bekleyen" saymaz (yeniden açılışta bağlanmaz).
    expect(
      writes.pendingOrderFor('ten', tableId: 't5', isPackage: false),
      isNull,
    );
    writes.observeOrder('ten', _order('o1', const ['op1']));
    expect(writes.isEmpty, isTrue);

    final out2 = await writes.write(_add('op2'));
    expect(out2, isA<WriteUnverified>());
    writes.dismiss(const ['op2']);
    expect(writes.isEmpty, isTrue);
  });

  test('aynı adisyona yazmalar sayfalar arasında da seri (FIFO); başka '
      'adisyon beklemez', () async {
    final gate = Completer<void>();
    repo.gates['o1'] = gate;
    final first = writes.write(_add('a'));
    final second = writes.write(_add('b'));
    final other = writes.write(_add('c', orderId: 'o2'));
    await pumpEventQueue();
    expect(repo.calls.map((c) => c['opId']), ['a', 'c']);
    expect(await other, isA<WriteApplied>());
    expect(writes.entry('b')?.status, PendingWriteStatus.running);

    gate.complete();
    expect(await first, isA<WriteApplied>());
    expect(await second, isA<WriteApplied>());
    expect(repo.calls.map((c) => c['opId']), ['a', 'c', 'b']);
    expect(writes.entry('a')!.seq, lessThan(writes.entry('b')!.seq));
  });

  test('sonra yazılan işlemin kanıtı öncekini (written) de kapsar; belirsiz '
      'olanı kapsamaz', () async {
    writes.dispose();
    writes = PendingOrderWrites(
      repository: repo,
      sleep: _noSleep,
      policy: const WriteRetryPolicy(backoff: [], maxTotal: Duration.zero),
    );
    repo.results.addAll([null, _fx('unavailable'), null]);
    await writes.write(_add('a'));
    await writes.write(_add('u'));
    await writes.write(_add('b'));
    expect(writes.entry('a')?.status, PendingWriteStatus.written);
    expect(writes.entry('u')?.status, PendingWriteStatus.uncertain);
    writes.observeOrder('ten', _order('o1', const ['b']));
    expect(writes.entry('a'), isNull);
    expect(writes.entry('b'), isNull);
    expect(writes.entry('u')?.status, PendingWriteStatus.uncertain);
  });

  test('adisyon kapanınca: yazılmış / belirsiz silinir, yazılmakta olan '
      'sürer ve bitince kayıtta kalmaz', () async {
    await writes.write(_add('done'));
    final gate = Completer<void>();
    repo.gates['o1'] = gate;
    final running = writes.write(_add('run'));
    await pumpEventQueue();
    expect(
      writes.pendingOrderFor('ten', tableId: 't5', isPackage: false),
      'o1',
    );

    writes.orderGone('ten', 'o1');
    expect(writes.entry('done'), isNull);
    expect(writes.entry('run')?.status, PendingWriteStatus.running);
    expect(
      writes.pendingOrderFor('ten', tableId: 't5', isPackage: false),
      isNull,
    );

    gate.complete();
    expect(await running, isA<WriteApplied>());
    expect(writes.isEmpty, isTrue);
  });

  test('açık adisyonlar listesi: kanıt; görülmüş adisyon listeden çıkınca '
      'kapanmış sayılır, hiç görülmemiş sayılmaz', () async {
    await writes.write(_add('a'));
    await writes.write(_add('n', orderId: 'yeni'));
    // Liste yeni açılan adisyonu henüz içermiyor: silinmez.
    writes.observeOpenOrders('ten', [_order('o1', const [])]);
    writes.observeOpenOrders('ten', [_order('o1', const [])]);
    expect(writes.entry('n'), isNotNull);
    expect(writes.entry('a'), isNotNull);
    // o1 listeden çıktı (kapandı): yazılmış girdisi silinir.
    writes.observeOpenOrders('ten', [_order('yeni', const [])]);
    expect(writes.entry('a'), isNull);
    expect(writes.entry('n'), isNotNull);
    // Kanıt listeden de gelir.
    writes.observeOpenOrders('ten', [
      _order('yeni', const ['n']),
    ]);
    expect(writes.isEmpty, isTrue);
  });

  test('ekranın çıkarımıyla onay (confirm) girdiyi siler', () async {
    await writes.write(_add('a'));
    writes.confirm(const ['a', 'yok']);
    expect(writes.isEmpty, isTrue);
  });

  test('onaysız girdi süre sonunda temizlenir (sızma yok)', () async {
    writes.dispose();
    writes = PendingOrderWrites(
      repository: repo,
      sleep: _noSleep,
      retention: const Duration(milliseconds: 30),
    );
    await writes.write(_add('a'));
    expect(writes.entry('a'), isNotNull);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(writes.isEmpty, isTrue);
  });

  test(
    'beklerken kanıt gelirse yeniden denenmeden "uygulandı" biter',
    () async {
      writes.dispose();
      writes = PendingOrderWrites(
        repository: repo,
        policy: const WriteRetryPolicy(
          backoff: [Duration(seconds: 5)],
          maxTotal: Duration(minutes: 1),
        ),
      );
      repo.results.add(_fx('unavailable'));
      final out = writes.write(_add('a'));
      await pumpEventQueue();
      expect(repo.calls, hasLength(1));
      // İlk deneme aslında yazılmıştı; canlı snapshot gösterdi.
      writes.observeOrder('ten', _order('o1', const ['a']));
      expect(
        await out.timeout(const Duration(seconds: 1)),
        isA<WriteApplied>(),
      );
      expect(repo.calls, hasLength(1));
      expect(writes.isEmpty, isTrue);
    },
  );

  test('kayıt kapanınca (uygulama kapanışı) yeniden deneme durur', () async {
    final w = PendingOrderWrites(
      repository: repo,
      policy: const WriteRetryPolicy(
        backoff: [Duration(seconds: 5)],
        maxTotal: Duration(minutes: 1),
      ),
    );
    repo.results.add(_fx('unavailable'));
    final out = w.write(_add('a'));
    await pumpEventQueue();
    w.dispose();
    expect(
      await out.timeout(const Duration(seconds: 1)),
      isA<WriteUnverified>(),
    );
    expect(repo.calls, hasLength(1));
  });

  test('sonuç (outcome) dinleyiciye bildirimden ÖNCE verilir; girdi '
      'silinse de okunur', () async {
    repo.results.addAll([
      _fx('unavailable'),
      const OrderNotOpenException('Bu adisyon kapatılmış.'),
    ]);
    final w = _add('op1');
    final seen = <String>[];
    void listener() {
      final e = writes.entry('op1');
      seen.add('${e?.status.name ?? 'yok'}/${w.outcome.runtimeType}');
    }

    writes.addListener(listener);
    expect(w.label, '"Ayran" ×2');
    final future = writes.write(w);
    expect(w.outcome, isNull);
    expect(writes.running, [w]);
    final out = await future;
    writes.removeListener(listener);
    expect(out, isA<WriteRejected>());
    expect(identical(w.outcome, out), isTrue);
    // Silindiği bildirimde sonuç zaten okunabiliyordu (devralan ekran
    // kalıcı hatayı buradan anlar).
    expect(seen.last, 'yok/WriteRejected');
    expect(writes.running, isEmpty);
  });

  test('"adisyon açık değil" reddi adisyon için işaretlenir; başka kalıcı '
      'hata işaretlenmez; işaret süre sonunda düşer', () async {
    var now = DateTime(2026, 12, 13, 12);
    writes.dispose();
    writes = PendingOrderWrites(
      repository: repo,
      sleep: _noSleep,
      now: () => now,
      retention: const Duration(minutes: 10),
    );
    repo.results.addAll([
      _fx('permission-denied'),
      const OrderNotOpenException('Bu adisyon kapatılmış.'),
    ]);
    await writes.write(_add('a', orderId: 'o1'));
    expect(writes.notOpenRejected('ten', 'o1'), isFalse);
    await writes.write(_add('b', orderId: 'o2'));
    expect(writes.notOpenRejected('ten', 'o2'), isTrue);
    expect(writes.notOpenRejected('baska', 'o2'), isFalse);
    now = now.add(const Duration(minutes: 11));
    expect(writes.notOpenRejected('ten', 'o2'), isFalse);
  });

  test('adet değişikliği etiketi', () {
    final d = PendingWrite.delta(
      tenantId: 'ten',
      orderId: 'o1',
      opId: 'd1',
      productId: 'p_ayran',
      productName: 'Ayran',
      unitPrice: 40,
      delta: -1,
    );
    expect(d.label, '"Ayran" adet değişikliği');
  });
}
