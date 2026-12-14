import 'dart:async';

import 'package:firebase_core/firebase_core.dart' show FirebaseException;

import 'order_mutations.dart' show OrderException;

/// Belirsiz (geçici) yazma hatası kodları: istek sunucuya ulaşmış ve commit
/// UYGULANMIŞ olabilir (yanıt kaybolmuş). Bu hatalarda işlem AYNI kimlikle
/// yeniden denenir; ilk deneme yazılmışsa tekrar gönderim hiçbir şey yazmaz
/// (OrderMutations.opApplied, adisyonun açık olup olmadığından ÖNCE bakar).
const Set<String> transientWriteErrorCodes = {
  'unavailable',
  'deadline-exceeded',
  'aborted',
  'internal',
  'unknown',
  'cancelled',
  'resource-exhausted',
};

/// Hata geçici (belirsiz) mi? Geçici: yukarıdaki Firestore kodları ve
/// [TimeoutException]. Diğer her şey kalıcıdır: [OrderException] (iş kuralı;
/// transaction belgeyi okudu ve işlemi uygulamadı), permission-denied,
/// invalid-argument, not-found, failed-precondition vb.
bool isTransientWriteError(Object error) {
  if (error is TimeoutException) return true;
  if (error is FirebaseException) {
    return transientWriteErrorCodes.contains(error.code);
  }
  return false;
}

/// Yeniden deneme aralıkları: [backoff] sırayla (1 → 2 → 4 → 8 sn), sonra
/// her seferinde [maxDelay] (15 sn). Toplam süre (bekleme + denemeler)
/// [maxTotal]'ı (3 dk) aşacaksa durulur. Sınır şart: belgede saklanan işlem
/// kimliği listesi sınırlıdır (OrderMutations.appliedOpsLimit); çok sonra
/// gönderilen bir tekrar, listeden düşmüş bir kimliği tanımayabilirdi.
class WriteRetryPolicy {
  const WriteRetryPolicy({
    this.backoff = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
    ],
    this.maxDelay = const Duration(seconds: 15),
    this.maxTotal = const Duration(minutes: 3),
  });

  final List<Duration> backoff;
  final Duration maxDelay;
  final Duration maxTotal;

  /// [retry]. yeniden denemeden (0'dan başlar) önce beklenecek süre.
  Duration delayBefore(int retry) =>
      retry < backoff.length ? backoff[retry] : maxDelay;
}

/// [runWriteWithRetry] sonucu.
sealed class WriteOutcome {
  const WriteOutcome(this.attempts);

  /// Yapılan deneme sayısı (yeniden denemeler dahil).
  final int attempts;
}

/// Yazma uygulandı (bir deneme başarılı oldu ya da kanıt geldi).
final class WriteApplied extends WriteOutcome {
  const WriteApplied(super.attempts);
}

/// Kalıcı hata: işlem KESİNLİKLE uygulanmadı.
final class WriteRejected extends WriteOutcome {
  const WriteRejected(super.attempts, this.error);
  final Object error;
}

/// Uygulanıp uygulanmadığı bilinmiyor: yeniden denemeler tükendi ya da
/// önceki bir belirsiz denemeden sonra iş kuralı dışı kalıcı bir hata geldi
/// (o hata önceki denemenin yazılmadığını kanıtlamaz).
final class WriteUnverified extends WriteOutcome {
  const WriteUnverified(super.attempts, this.error);
  final Object? error;
}

/// [attempt]'i belirsiz (geçici) hatalarda [policy] aralıklarıyla yeniden
/// çalıştırır. [attempt] her seferinde AYNI işlemi (aynı kimlikler, aynı
/// belge) göndermelidir; çağıran yeni kimlik üretmez.
///
/// * Başarı → [WriteApplied].
/// * Kalıcı hata → [WriteRejected] (ilk denemede ya da [OrderException]:
///   transaction belgeyi okudu, işlem kimliği yoktu, hiçbir şey yazmadı).
///   Önceki deneme belirsiz bittiyse ve hata [OrderException] DEĞİLSE
///   (ör. permission-denied) → [WriteUnverified].
/// * Süre doldu → [WriteUnverified].
///
/// [sleep] ve [elapsed] test için enjekte edilebilir. Süre, [elapsed] ile
/// toplam beklemenin büyüğüne göre ölçülür (saat ilerlemese de döngü
/// sınırlıdır). [settled] true dönerse (ör. canlı snapshot işlemi içeriyor)
/// yeniden denenmeden [WriteApplied] döner. [stopped] true dönerse (kayıt
/// kapatıldı) yeniden denenmez.
Future<WriteOutcome> runWriteWithRetry(
  Future<void> Function() attempt, {
  WriteRetryPolicy policy = const WriteRetryPolicy(),
  Future<void> Function(Duration delay)? sleep,
  Duration Function()? elapsed,
  bool Function()? settled,
  bool Function()? stopped,
  bool Function(Object error) isTransient = isTransientWriteError,
  void Function(Object error, Duration nextDelay)? onRetry,
}) async {
  final doSleep = sleep ?? (Duration d) => Future<void>.delayed(d);
  final Duration Function() clock;
  if (elapsed != null) {
    clock = elapsed;
  } else {
    final watch = Stopwatch()..start();
    clock = () => watch.elapsed;
  }
  var attempts = 0;
  var waited = Duration.zero;
  Object? lastTransient;
  while (true) {
    attempts++;
    final Object failure;
    try {
      await attempt();
      return WriteApplied(attempts);
    } catch (e) {
      failure = e;
    }
    if (!isTransient(failure)) {
      if (lastTransient == null || failure is OrderException) {
        return WriteRejected(attempts, failure);
      }
      return WriteUnverified(attempts, failure);
    }
    lastTransient = failure;
    if (settled?.call() ?? false) return WriteApplied(attempts);
    if (stopped?.call() ?? false) return WriteUnverified(attempts, failure);
    final next = policy.delayBefore(attempts - 1);
    final spentByClock = clock();
    final spent = spentByClock > waited ? spentByClock : waited;
    if (spent + next > policy.maxTotal) {
      return WriteUnverified(attempts, failure);
    }
    onRetry?.call(failure, next);
    await doSleep(next);
    waited += next;
    if (settled?.call() ?? false) return WriteApplied(attempts);
    if (stopped?.call() ?? false) return WriteUnverified(attempts, failure);
  }
}
