import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ticket_management_system/core/theme/app_theme.dart';
import 'package:ticket_management_system/data/repositories/order_repository.dart';
import 'package:ticket_management_system/features/adisyon/application/pending_order_writes.dart';
import 'package:ticket_management_system/features/adisyon/presentation/pending_writes_sign_out.dart';

// lc-r5-05: "Çıkış Yap", bekleyen yazımlar kaydında YAZILMAKTA olan ürün
// varken ürün adlarıyla uyarır ve beklemeyi önerir (oturum kapanınca
// yeniden denemeler reddedilir, ürün kaydedilmeyebilirdi).

/// Ürün eklemeyi [gate] tamamlanana kadar bekleten sahte repository.
class _Repo implements OrderRepository {
  Completer<void>? gate;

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
    final g = gate;
    if (g != null) await g.future;
    return 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

PendingWrite _ayran(String opId) => PendingWrite.add(
  tenantId: 'ten',
  orderId: 'o1',
  opId: opId,
  productId: 'p_ayran',
  productName: 'Ayran',
  unitPrice: 40,
  quantity: 1,
  lineId: 'line-$opId',
  tableId: 't5',
);

/// Düğmeye basınca onayı açar; sonucu [onResult]'a yazar.
Future<void> _pump(
  WidgetTester tester,
  PendingOrderWrites? writes,
  void Function(SignOutDecision) onResult,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      home: Builder(
        builder:
            (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () async {
                    onResult(
                      await confirmSignOutWithPendingWrites(context, writes),
                    );
                  },
                  child: const Text('ÇIKIŞ'),
                ),
              ),
            ),
      ),
    ),
  );
  await tester.tap(find.text('ÇIKIŞ'));
  await tester.pumpAndSettle();
}

void main() {
  late _Repo repo;
  late PendingOrderWrites writes;

  setUp(() {
    repo = _Repo();
    writes = PendingOrderWrites(repository: repo);
  });

  // Kayıt test gövdesinde kapatılır (onay bekleyen girdinin süre sayacı
  // test sonunda asılı kalmasın).

  testWidgets('yazılmakta olan ürün yoksa olağan onay', (tester) async {
    SignOutDecision? result;
    await _pump(tester, writes, (r) => result = r);
    expect(find.text('Çıkış yapılsın mı?'), findsOneWidget);
    expect(find.textContaining('Kaydı süren'), findsNothing);
    await tester.tap(find.text('Çıkış Yap'));
    await tester.pumpAndSettle();
    expect(result, SignOutDecision.proceed);
    writes.dispose();
  });

  testWidgets('kayıt hiç oluşturulmamışsa da olağan onay; Vazgeç', (
    tester,
  ) async {
    SignOutDecision? result;
    await _pump(tester, null, (r) => result = r);
    await tester.tap(find.text('Vazgeç'));
    await tester.pumpAndSettle();
    expect(result, SignOutDecision.cancel);
    writes.dispose();
  });

  testWidgets('yazılmakta olan ürün varsa adıyla uyarır; "Bekle ve çık" '
      'yazma bitince çıkar', (tester) async {
    repo.gate = Completer<void>();
    final out = writes.write(_ayran('a'));
    SignOutDecision? result;
    await _pump(tester, writes, (r) => result = r);
    expect(
      find.textContaining(
        'Kaydı süren ürünler var: "Ayran" ×1. Şimdi çıkarsanız '
        'kaydedilmeyebilir.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Bekle ve çık'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Kaydediliyor…'), findsOneWidget);
    expect(find.textContaining('"Ayran" ×1 kaydediliyor'), findsOneWidget);
    expect(result, isNull);

    // Yazma bitti (oturum açıkken): çıkışa devam edilir.
    repo.gate!.complete();
    expect(await out, isA<WriteApplied>());
    await tester.pumpAndSettle();
    expect(find.text('Kaydediliyor…'), findsNothing);
    expect(result, SignOutDecision.proceed);
    writes.dispose();
  });

  testWidgets('beklerken "Vazgeç": çıkılmaz', (tester) async {
    repo.gate = Completer<void>();
    final out = writes.write(_ayran('a'));
    SignOutDecision? result;
    await _pump(tester, writes, (r) => result = r);
    await tester.tap(find.text('Bekle ve çık'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Kaydediliyor…'), findsOneWidget);
    await tester.tap(find.text('Vazgeç'));
    await tester.pumpAndSettle();
    expect(result, SignOutDecision.cancel);
    repo.gate!.complete();
    await out;
    writes.dispose();
  });

  testWidgets('"Yine de çık" ve "Vazgeç" seçenekleri', (tester) async {
    repo.gate = Completer<void>();
    final out = writes.write(_ayran('a'));
    SignOutDecision? result;
    await _pump(tester, writes, (r) => result = r);
    await tester.tap(find.text('Yine de çık'));
    await tester.pumpAndSettle();
    expect(result, SignOutDecision.proceedAnyway);

    result = null;
    await tester.tap(find.text('ÇIKIŞ'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Vazgeç'));
    await tester.pumpAndSettle();
    expect(result, SignOutDecision.cancel);
    repo.gate!.complete();
    await out;
    writes.dispose();
  });

  testWidgets('yalnızca yazılmış (onay bekleyen) girdi varsa uyarmaz', (
    tester,
  ) async {
    await writes.write(_ayran('a'));
    expect(writes.entry('a')?.status, PendingWriteStatus.written);
    SignOutDecision? result;
    await _pump(tester, writes, (r) => result = r);
    expect(find.textContaining('Kaydı süren'), findsNothing);
    await tester.tap(find.text('Çıkış Yap'));
    await tester.pumpAndSettle();
    expect(result, SignOutDecision.proceed);
    writes.dispose();
  });
}
