import 'dart:async';

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';
import 'package:ticket_management_system/data/repositories/order_mutations.dart';
import 'package:ticket_management_system/data/repositories/write_retry.dart';

// Belirsiz yazma hatalarında yeniden deneme yardımcısı (runWriteWithRetry):
// geçici hata → aynı işlem tekrar; kalıcı hata → dur; süre sınırlı.
// Bekleme fonksiyonu ve saat enjekte edilir; gerçek zaman beklenmez.

FirebaseException _fx(String code) =>
    FirebaseException(plugin: 'cloud_firestore', code: code);

/// Enjekte edilen bekleme: süreleri kaydeder, hemen döner.
class _Sleeps {
  final List<Duration> log = [];
  Duration get total => log.fold(Duration.zero, (s, d) => s + d);
  Future<void> call(Duration d) async => log.add(d);
}

/// Sırayla sonuç veren deneme (null: başarılı).
class _Attempts {
  _Attempts(this.results);
  final List<Object?> results;
  int calls = 0;

  Future<void> call() async {
    final i = calls++;
    final r = i < results.length ? results[i] : null;
    if (r != null) throw r;
  }
}

void main() {
  group('isTransientWriteError', () {
    test('geçici: belirsiz Firestore kodları ve zaman aşımı', () {
      for (final code in [
        'unavailable',
        'deadline-exceeded',
        'aborted',
        'internal',
        'unknown',
        'cancelled',
        'resource-exhausted',
      ]) {
        expect(isTransientWriteError(_fx(code)), isTrue, reason: code);
      }
      expect(isTransientWriteError(TimeoutException('x')), isTrue);
    });

    test('kalıcı: iş kuralı ve kesin ret kodları', () {
      for (final code in [
        'permission-denied',
        'invalid-argument',
        'not-found',
        'failed-precondition',
        'unauthenticated',
      ]) {
        expect(isTransientWriteError(_fx(code)), isFalse, reason: code);
      }
      expect(isTransientWriteError(const OrderException('x')), isFalse);
      expect(isTransientWriteError(const OrderNotOpenException('x')), isFalse);
      expect(isTransientWriteError(StateError('x')), isFalse);
    });
  });

  test('politika: 1 → 2 → 4 → 8 → 15 sn', () {
    const p = WriteRetryPolicy();
    expect(
      [for (var i = 0; i < 7; i++) p.delayBefore(i).inSeconds],
      [1, 2, 4, 8, 15, 15, 15],
    );
  });

  test('geçici hata → aynı işlem tekrar denenir, başarı → uygulandı', () async {
    final sleeps = _Sleeps();
    final attempt = _Attempts([_fx('unavailable'), _fx('deadline-exceeded')]);
    final retries = <Duration>[];
    final out = await runWriteWithRetry(
      attempt.call,
      sleep: sleeps.call,
      elapsed: () => Duration.zero,
      onRetry: (_, d) => retries.add(d),
    );
    expect(out, isA<WriteApplied>());
    expect(out.attempts, 3);
    expect(attempt.calls, 3);
    expect(sleeps.log, const [Duration(seconds: 1), Duration(seconds: 2)]);
    expect(retries, sleeps.log);
  });

  test('ilk denemede kalıcı hata → kesin uygulanmadı, beklenmez', () async {
    final sleeps = _Sleeps();
    final attempt = _Attempts([_fx('permission-denied')]);
    final out = await runWriteWithRetry(attempt.call, sleep: sleeps.call);
    expect(out, isA<WriteRejected>());
    expect((out as WriteRejected).error, isA<FirebaseException>());
    expect(attempt.calls, 1);
    expect(sleeps.log, isEmpty);
  });

  test('belirsiz denemeden sonra OrderException → kesin uygulanmadı '
      '(transaction belgeyi okudu, kimlik yoktu)', () async {
    final attempt = _Attempts([
      _fx('unavailable'),
      const OrderNotOpenException('Bu adisyon kapatılmış; ürün eklenemez.'),
    ]);
    final out = await runWriteWithRetry(attempt.call, sleep: _Sleeps().call);
    expect(out, isA<WriteRejected>());
    expect((out as WriteRejected).error, isA<OrderNotOpenException>());
    expect(out.attempts, 2);
  });

  test('belirsiz denemeden sonra iş kuralı DIŞI kalıcı hata → doğrulanamadı '
      '(önceki deneme yazılmış olabilir)', () async {
    final attempt = _Attempts([_fx('unavailable'), _fx('permission-denied')]);
    final out = await runWriteWithRetry(attempt.call, sleep: _Sleeps().call);
    expect(out, isA<WriteUnverified>());
    expect(out.attempts, 2);
  });

  test('hep geçici hata → sınırlı: 16 deneme, toplam 3 dk bekleme, sonra '
      'doğrulanamadı', () async {
    final sleeps = _Sleeps();
    final attempt = _Attempts(List<Object?>.filled(100, _fx('unavailable')));
    final out = await runWriteWithRetry(
      attempt.call,
      sleep: sleeps.call,
      elapsed: () => Duration.zero,
    );
    expect(out, isA<WriteUnverified>());
    expect((out as WriteUnverified).error, isA<FirebaseException>());
    expect(attempt.calls, 16);
    expect(sleeps.log.take(5).map((d) => d.inSeconds), [1, 2, 4, 8, 15]);
    expect(sleeps.log, hasLength(15));
    expect(sleeps.total, const Duration(minutes: 3));
  });

  test(
    'enjekte saat: denemeler uzun sürerse süre sınırı erken dolar',
    () async {
      var now = Duration.zero;
      final sleeps = <Duration>[];
      final out = await runWriteWithRetry(
        () async {
          now += const Duration(seconds: 60); // her deneme 60 sn askıda
          throw TimeoutException('yanıt yok');
        },
        sleep: (d) async {
          sleeps.add(d);
          now += d;
        },
        elapsed: () => now,
      );
      expect(out, isA<WriteUnverified>());
      // 60 → (1 sn) 121 → (2 sn) 183: 3 dk doldu, 4. deneme yapılmaz.
      expect(out.attempts, 3);
      expect(sleeps, const [Duration(seconds: 1), Duration(seconds: 2)]);
    },
  );

  test('kanıt geldi (settled) → yeniden denenmeden uygulandı', () async {
    var evidence = false;
    final sleeps = _Sleeps();
    final attempt = _Attempts([_fx('unavailable'), _fx('unavailable')]);
    final out = await runWriteWithRetry(
      attempt.call,
      sleep: (d) async {
        await sleeps.call(d);
        evidence = true; // beklerken snapshot işlemi içerdi
      },
      settled: () => evidence,
    );
    expect(out, isA<WriteApplied>());
    expect(attempt.calls, 1);
    expect(sleeps.log, hasLength(1));
  });

  test('durduruldu (stopped) → yeniden denenmez', () async {
    final attempt = _Attempts([_fx('unavailable')]);
    final out = await runWriteWithRetry(
      attempt.call,
      sleep: _Sleeps().call,
      stopped: () => true,
    );
    expect(out, isA<WriteUnverified>());
    expect(attempt.calls, 1);
  });

  group('OrderMutations: aynı kimlikle tekrar gönderim', () {
    final closedWithOp = <String, dynamic>{
      'status': 'closed',
      'items': const <Map<String, dynamic>>[],
      'payments': const <Map<String, dynamic>>[],
      'appliedOps': const ['op-1'],
    };

    test('ilk deneme yazılmışsa adisyon sonradan kapansa da tekrar no-op', () {
      final u = OrderMutations.addProduct(
        closedWithOp,
        productId: 'p',
        productName: 'Ayran',
        unitPrice: 40,
        newLineId: 'line-1',
        nowMs: 1,
        opId: 'op-1',
      );
      expect(u, isEmpty);
    });

    test('yazılmamışsa "açık değil" (OrderNotOpenException, bir '
        'OrderException) → kesin uygulanmadı', () {
      expect(
        () => OrderMutations.addProduct(
          closedWithOp,
          productId: 'p',
          productName: 'Ayran',
          unitPrice: 40,
          newLineId: 'line-2',
          nowMs: 1,
          opId: 'op-2',
        ),
        throwsA(
          isA<OrderNotOpenException>().having(
            (e) => e.message,
            'message',
            'Bu adisyon kapatılmış; ürün eklenemez.',
          ),
        ),
      );
      expect(
        () => OrderMutations.changeItemQuantity(
          {...closedWithOp, 'status': 'cancelled'},
          itemId: 'x',
          delta: -1,
          nowMs: 1,
          opId: 'op-3',
        ),
        throwsA(isA<OrderNotOpenException>()),
      );
      expect(const OrderNotOpenException('x'), isA<OrderException>());
    });
  });
}
