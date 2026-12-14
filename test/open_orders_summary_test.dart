import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ticket_management_system/core/providers/app_providers.dart';
import 'package:ticket_management_system/data/models/order_model.dart';
import 'package:ticket_management_system/data/models/table_model.dart';
import 'package:ticket_management_system/data/repositories/table_repository.dart';

OrderModel _open(
  String id, {
  String? tableId = 't1',
  bool isPackage = false,
  List<Map<String, dynamic>> items = const [],
  List<num> payments = const [],
  String status = 'open',
  int createdAt = 1000,
}) => OrderModel.fromMap({
  'status': status,
  'isPackage': isPackage,
  'tableId': tableId,
  'createdAt': createdAt,
  'items': items,
  'payments': [
    for (var i = 0; i < payments.length; i++)
      {
        'id': '$id-pay$i',
        'type': 'cash',
        'amount': payments[i],
        'paidAt': createdAt + i + 1,
        'lines': const [],
      },
  ],
}, id);

Map<String, dynamic> _item(num price, int qty, {int paid = 0}) => {
  'id': 'i-$price-$qty',
  'productId': 'p-$price',
  'productName': 'Ürün $price',
  'unitPrice': price,
  'quantity': qty,
  'paidQuantity': paid,
};

const _tables = [
  TableModel(id: 't1', name: 'Masa 1'),
  TableModel(id: 't2', name: 'Masa 2'),
  TableModel(id: 't3', name: 'Masa 3'),
];

/// Firestore'a dokunmayan sahte masa deposu (yalnızca streamTables).
class _FakeTableRepository implements TableRepository {
  final controllers = <String, StreamController<List<TableModel>>>{};

  StreamController<List<TableModel>> of(String tenantId) =>
      controllers.putIfAbsent(tenantId, StreamController.broadcast);

  @override
  Stream<List<TableModel>> streamTables(String tenantId) => of(tenantId).stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('OpenOrdersSummary — tek "Açık tutar" tanımı', () {
    test('kısmi ödeme: Açık tutar = kalan, toplam ve alınan ayrı', () {
      final s = OpenOrdersSummary.of([
        _open('a', items: [_item(1000, 1)], payments: [400]),
      ], tables: _tables);
      expect(s.openAmountKurus, 60000);
      expect(s.totalKurus, 100000);
      expect(s.paidKurus, 40000);
      expect(s.occupiedTables, 1);
      expect(s.needsClosing, 0);
    });

    test('fazla tahsilat açık tutarı azaltmaz, kapatılmalı sayılır', () {
      final s = OpenOrdersSummary.of([
        _open('a', tableId: 't1', items: [_item(100, 1)], payments: [150]),
        _open('b', tableId: 't2', items: [_item(200, 1)]),
      ], tables: _tables);
      // a: kalan 0 (−50 değil), b: kalan 200.
      expect(s.openAmountKurus, 20000);
      expect(s.excessKurus, 5000);
      expect(s.needsClosing, 1);
      // Açık tutar = Hesap toplamı − Alınan + Fazla tahsilat.
      expect(s.openAmountKurus, s.totalKurus - s.paidKurus + s.excessKurus);
    });

    test('kalemsiz ama tahsilatlı eski kayıt: dolu ve kapatılmalı', () {
      final leftover = _open('a', tableId: 't1', payments: [200]);
      expect(orderNeedsClosing(leftover), isTrue);
      expect(isEmptyOpenOrder(leftover), isFalse);
      expect(openRemainingKurus(leftover), 0);
      final s = OpenOrdersSummary.of([leftover], tables: _tables);
      expect(s.occupiedTables, 1);
      expect(s.openOrders, 1);
      expect(s.needsClosing, 1);
      expect(s.openAmountKurus, 0);
      expect(s.excessKurus, 20000);
    });

    test('boş adisyon sayılmaz; kapalı adisyon yok sayılır', () {
      final s = OpenOrdersSummary.of([
        _open('empty', tableId: 't1'),
        _open('closed', tableId: 't2', items: [_item(50, 2)], status: 'closed'),
      ], tables: _tables);
      expect(s.occupiedTables, 0);
      expect(s.openOrders, 0);
      expect(s.openAmountKurus, 0);
    });

    test('paket ve silinmiş masa: para sayılır, masa sayısına girmez', () {
      final s = OpenOrdersSummary.of([
        _open(
          'p1',
          tableId: '__package_1__',
          isPackage: true,
          items: [_item(80, 1)],
        ),
        _open(
          'p2',
          tableId: '__package_1__',
          isPackage: true,
          items: [_item(20, 1)],
          createdAt: 2000,
        ),
        _open('gone', tableId: 'deleted', items: [_item(300, 1)]),
        _open('t1', tableId: 't1', items: [_item(100, 1)]),
      ], tables: _tables);
      expect(s.occupiedTables, 1); // yalnızca planda olan t1
      expect(s.openPackages, 2); // masalar ekranındaki "Paket" ile aynı
      expect(s.openOrders, 4);
      expect(s.openAmountKurus, 50000);
    });

    test('masada iki açık adisyon: masa bir kez, tutar ikisinin toplamı', () {
      final s = OpenOrdersSummary.of([
        _open('x', tableId: 't1', items: [_item(100, 1)], createdAt: 1),
        _open('y', tableId: 't1', items: [_item(50, 1)], createdAt: 2),
      ], tables: _tables);
      expect(s.occupiedTables, 1);
      expect(s.openAmountKurus, 15000);
    });
  });

  group('tenantScoped — şube değişiminde önceki şubenin verisi', () {
    test('yeni şubenin verisi gelene kadar ve hata verirse null', () async {
      final repo = _FakeTableRepository();
      final container = ProviderContainer(
        overrides: [tableRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);
      final sub = container.listen(tablesStreamProvider, (_, __) {});
      addTearDown(sub.close);

      container.read(tenantIdProvider.notifier).state = 'A';
      container.read(tablesStreamProvider); // stream'e abone ol
      await Future<void>.delayed(Duration.zero);
      repo.of('A').add(const [TableModel(id: 'a1', name: 'A Masa 1')]);
      await Future<void>.delayed(Duration.zero);
      expect(
        tenantScoped(container.read(tablesStreamProvider), 'A')?.single.id,
        'a1',
      );

      // Şube değişti; B henüz veri göndermedi.
      container.read(tenantIdProvider.notifier).state = 'B';
      final during = container.read(tablesStreamProvider);
      await Future<void>.delayed(Duration.zero);
      // Riverpod önceki şubenin listesini taşır…
      expect(during.valueOrNull?.single.id, 'a1');
      // …ama ekranlar onu görmez.
      expect(tenantScoped(during, 'B'), isNull);
      expect(tenantScoped(container.read(tablesStreamProvider), 'B'), isNull);

      // B'nin stream'i hata verirse de eski liste gösterilmez.
      repo.of('B').addError(StateError('izin yok'));
      await Future<void>.delayed(Duration.zero);
      final failed = container.read(tablesStreamProvider);
      expect(failed.hasError, isTrue);
      expect(tenantScoped(failed, 'B'), isNull);
    });

    test('aynı şubede yeni veri doğrudan gösterilir', () async {
      final repo = _FakeTableRepository();
      final container = ProviderContainer(
        overrides: [tableRepositoryProvider.overrideWithValue(repo)],
      );
      addTearDown(container.dispose);
      final sub = container.listen(tablesStreamProvider, (_, __) {});
      addTearDown(sub.close);

      container.read(tenantIdProvider.notifier).state = 'B';
      container.read(tablesStreamProvider);
      await Future<void>.delayed(Duration.zero);
      repo.of('B').add(const [TableModel(id: 'b1', name: 'B Masa 1')]);
      await Future<void>.delayed(Duration.zero);
      expect(
        tenantScoped(container.read(tablesStreamProvider), 'B')?.single.id,
        'b1',
      );
      expect(tenantScoped(container.read(tablesStreamProvider), null), isNull);
    });
  });
}
