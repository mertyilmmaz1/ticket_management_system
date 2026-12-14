import 'dart:async';

import 'package:firebase_core/firebase_core.dart';

import '../../data/repositories/order_mutations.dart';
import '../../data/repositories/product_repository.dart';
import '../logger.dart';

/// Bilinmeyen / iç hatalarda kullanıcıya gösterilen genel mesaj.
const String genericErrorMessage =
    'Beklenmeyen bir hata oluştu. Lütfen tekrar deneyin.';

/// Hata nesnesini kullanıcıya gösterilecek Türkçe mesaja çevirir.
/// Ekranlarda `e.toString()` yerine bunu kullanın.
///
///  - [OrderException] / [CatalogException]: uygulamanın kendi Türkçe
///    mesajları AYNEN gösterilir.
///  - [FirebaseException]: koda göre anlamlı Türkçe mesaj.
///  - StateError, ArgumentError, TypeError ve diğer her şey: iç metin
///    (çoğunlukla İngilizce: "Bad state: No element" gibi) kullanıcıya
///    GÖSTERİLMEZ; genel Türkçe mesaj verilir, ham hata log'a yazılır.
String userMessage(Object error) {
  if (error is OrderException) return error.message;
  if (error is CatalogException) return error.message;
  if (error is FirebaseException) return _firebaseMessage(error);
  if (error is TimeoutException) {
    return 'Sunucu zamanında yanıt vermedi. İnternet bağlantısını kontrol '
        'edip tekrar deneyin.';
  }
  AppLogger.error(
    'Kullanıcıya genel hata mesajı gösterildi',
    error: error,
    tag: 'userMessage',
  );
  return genericErrorMessage;
}

/// Sunucu (Firestore kuralları) erişimi reddetti mi? Ekranlar Firebase'e
/// doğrudan bağımlı olmadan "şube yetkisi yok" durumunu ayırt edebilsin.
bool isPermissionDenied(Object error) =>
    error is FirebaseException && error.code == 'permission-denied';

String _firebaseMessage(FirebaseException error) {
  switch (error.code) {
    case 'permission-denied':
      // Firestore kuralları: şube üyeliği yoksa ya da tahsilatı olan adisyon
      // iptal edilmek istenirse sunucu reddeder.
      return 'Bu işlem için yetkiniz yok ya da adisyonda tahsilat olduğu '
          'için işlem engellendi.';
    case 'unavailable':
    case 'network-request-failed': // FirebaseAuth
      return 'Sunucuya ulaşılamadı. İnternet bağlantısını kontrol edip '
          'tekrar deneyin.';
    case 'deadline-exceeded':
      // Yazım sunucuya ulaşmış olabilir: körlemesine tekrar denenmesin.
      return 'Sunucu zamanında yanıt vermedi. İşlem tamamlanmış olabilir; '
          'ekrandaki güncel durumu kontrol edip gerekirse tekrar deneyin.';
    case 'aborted':
      // NOT: "başka bir cihazda değişti" ifadesi Hesap Kapat ekranında
      // çakışma penceresini açar; metinden çıkarmayın.
      return 'Kayıt aynı anda başka bir cihazda değişti. Güncel hâlini '
          'kontrol edip tekrar deneyin.';
    case 'failed-precondition':
      final raw = error.message?.toLowerCase() ?? '';
      if (raw.contains('index')) {
        return 'Bu liste için veritabanı dizini henüz hazır değil. Birkaç '
            'dakika sonra tekrar deneyin; sürerse yöneticiye bildirin.';
      }
      return 'Kayıt aynı anda başka bir cihazda değişti. Güncel hâlini '
          'kontrol edip tekrar deneyin.';
    case 'not-found':
      return 'Kayıt bulunamadı (silinmiş olabilir).';
    case 'already-exists':
      return 'Bu kayıt zaten var.';
    case 'unauthenticated':
    case 'user-token-expired':
    case 'requires-recent-login':
      return 'Oturumunuz kapanmış. Lütfen tekrar giriş yapın.';
    case 'resource-exhausted':
    case 'too-many-requests':
      return 'Çok fazla istek yapıldı. Biraz bekleyip tekrar deneyin.';
    case 'cancelled':
      return 'İşlem iptal edildi. Tekrar deneyin.';
    case 'invalid-argument':
    case 'out-of-range':
      return 'Geçersiz veri gönderildi. Bilgileri kontrol edip tekrar '
          'deneyin.';
    default:
      AppLogger.error(
        'Eşlenmemiş Firebase hata kodu',
        error: error,
        tag: 'userMessage',
      );
      return 'İşlem tamamlanamadı. Tekrar deneyin. (Kod: ${error.code})';
  }
}
