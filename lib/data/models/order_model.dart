import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;

import 'order_item_model.dart';
import 'order_payment_model.dart';

/// Firestore'da 'open' | 'closed' | 'cancelled' değerleri bulunur.
/// (Önceden enum'da 'cancelled' yoktu; iptal edilmiş bir siparişi okuyan
/// stream `byName` hatasıyla çöküyordu.)
enum OrderStatus { open, closed, cancelled }

enum PaymentType { cash, card }

OrderStatus parseOrderStatus(Object? raw) {
  switch (raw) {
    case 'closed':
      return OrderStatus.closed;
    case 'cancelled':
      return OrderStatus.cancelled;
    case 'open':
    default:
      return OrderStatus.open;
  }
}

PaymentType? parsePaymentType(Object? raw) {
  switch (raw) {
    case 'cash':
      return PaymentType.cash;
    case 'card':
      return PaymentType.card;
    default:
      return null;
  }
}

/// Sayı (ms) ya da Firestore Timestamp → ms.
int? _asInt(Object? v) {
  if (v is num) return v.toInt();
  if (v is Timestamp) return v.millisecondsSinceEpoch;
  return null;
}

class OrderModel {
  final String id;
  final String? tableId; // paket slotlarında sentinel id
  final bool isPackage;
  final OrderStatus status;
  final List<OrderItemModel> items;
  final DateTime createdAt;
  final DateTime? closedAt;
  // Geriye dönük uyumluluk: tek seferde kapatılan eski siparişlerde dolu.
  // Parçalı ödemede son tahsilatın tipini tutar.
  final PaymentType? paymentType;
  final List<OrderPaymentModel> payments;
  // Paket siparişler için opsiyonel müşteri / adres / telefon notu.
  final String? customerNote;
  // Son yazma zamanı (iyimser ekran durumunu sunucuyla eşlemek için).
  final DateTime? updatedAt;
  // İptal nedeni: 'empty' (son kalem silindi), 'duplicate' (çift açılış) vb.
  final String? cancelReason;
  // Sunucu commit zamanı (ms). Aynı masada iki açık adisyon oluşursa hangisinin
  // asıl olduğu buna göre seçilir (cihaz saatinden bağımsız). Eski kayıtlarda
  // yok → createdAt kullanılır.
  final int? openedAtMs;
  // Her yazımda 1 artan sayaç (eski sürüm kayıtlarında 0).
  final int rev;
  // Bu adisyona uygulanmış son işlem kimlikleri (ürün ekleme / adet
  // değiştirme). Ekran, bekleyen bir dokunuşun sunucuya ulaştığını buradan
  // kesin olarak anlar.
  final List<String> appliedOps;

  const OrderModel({
    required this.id,
    this.tableId,
    this.isPackage = false,
    required this.status,
    this.items = const [],
    required this.createdAt,
    this.closedAt,
    this.paymentType,
    this.payments = const [],
    this.customerNote,
    this.updatedAt,
    this.cancelReason,
    this.openedAtMs,
    this.rev = 0,
    this.appliedOps = const [],
  });

  bool get isOpen => status == OrderStatus.open;
  bool get isClosed => status == OrderStatus.closed;

  /// Kalemlerin (satışın) toplamı, kuruş. Tüm para hesapları buna dayanır.
  int get totalKurus => items.fold(0, (s, i) => s + i.subtotalKurus);

  /// Kayıtlı tahsilatların toplamı, kuruş (payments listesi).
  int get paymentsKurus => payments.fold(0, (s, p) => s + p.amountKurus);

  /// Satış toplamı (TL).
  double get total => totalKurus / 100.0;

  /// Bu adisyona kadar yapılmış toplam tahsilat (TL).
  /// payments listesi varsa onları toplar; yoksa eski şema için
  /// kapanmış+paymentType dolu sipariş = total ödenmiş kabul edilir.
  double get totalPaid => paidKurus / 100.0;

  int get paidKurus {
    if (payments.isNotEmpty) return paymentsKurus;
    if (status == OrderStatus.closed && paymentType != null) return totalKurus;
    return 0;
  }

  /// Kalan tutar (kuruş). Fazla ödeme varsa 0.
  int get remainingKurus {
    final r = totalKurus - paidKurus;
    return r < 0 ? 0 : r;
  }

  double get remainingAmount => remainingKurus / 100.0;

  bool get hasPayments => payments.isNotEmpty;

  bool get isFullyPaid => items.isNotEmpty && remainingKurus == 0;

  /// Toplam ürün adedi.
  int get itemCount => items.fold(0, (s, i) => s + i.quantity);

  Map<String, dynamic> toMap() => {
    'tableId': tableId,
    'isPackage': isPackage,
    'status': status.name,
    'createdAt': createdAt.millisecondsSinceEpoch,
    if (closedAt != null) 'closedAt': closedAt!.millisecondsSinceEpoch,
    if (paymentType != null) 'paymentType': paymentType!.name,
    'payments': payments.map((p) => p.toMap()).toList(),
    if (customerNote != null) 'customerNote': customerNote,
  };

  factory OrderModel.fromMap(Map<String, dynamic> map, [String? id]) {
    final itemsList = map['items'] as List<dynamic>? ?? const [];
    final items =
        itemsList.whereType<Map>().map((e) {
          final m = Map<String, dynamic>.from(e);
          return OrderItemModel.fromMap(m, m['id'] as String?);
        }).toList();
    final paymentsList = map['payments'] as List<dynamic>? ?? const [];
    final payments =
        paymentsList
            .whereType<Map>()
            .map((e) => OrderPaymentModel.fromMap(Map<String, dynamic>.from(e)))
            .toList();
    final closedAtMs = _asInt(map['closedAt']);
    final updatedAtMs = _asInt(map['updatedAt']);
    final note = (map['customerNote'] as String?)?.trim();
    final rawOps = map['appliedOps'];
    return OrderModel(
      id: id ?? map['id'] as String? ?? '',
      tableId: map['tableId'] as String?,
      isPackage: map['isPackage'] == true,
      status: parseOrderStatus(map['status']),
      items: items,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        _asInt(map['createdAt']) ?? 0,
      ),
      closedAt:
          closedAtMs != null
              ? DateTime.fromMillisecondsSinceEpoch(closedAtMs)
              : null,
      paymentType: parsePaymentType(map['paymentType']),
      payments: payments,
      customerNote: (note == null || note.isEmpty) ? null : note,
      updatedAt:
          updatedAtMs != null
              ? DateTime.fromMillisecondsSinceEpoch(updatedAtMs)
              : null,
      cancelReason: map['cancelReason'] as String?,
      openedAtMs: _asInt(map['openedAt']),
      rev: _asInt(map['rev']) ?? 0,
      appliedOps:
          rawOps is List
              ? List<String>.unmodifiable(rawOps.whereType<String>())
              : const [],
    );
  }

  /// Asıl adisyon seçiminde kullanılan sıralama anahtarı (ms).
  int get canonicalKeyMs => openedAtMs ?? createdAt.millisecondsSinceEpoch;

  OrderModel copyWith({
    String? id,
    String? tableId,
    bool? isPackage,
    OrderStatus? status,
    List<OrderItemModel>? items,
    DateTime? createdAt,
    DateTime? closedAt,
    PaymentType? paymentType,
    List<OrderPaymentModel>? payments,
    String? customerNote,
  }) => OrderModel(
    id: id ?? this.id,
    tableId: tableId ?? this.tableId,
    isPackage: isPackage ?? this.isPackage,
    status: status ?? this.status,
    items: items ?? this.items,
    createdAt: createdAt ?? this.createdAt,
    closedAt: closedAt ?? this.closedAt,
    paymentType: paymentType ?? this.paymentType,
    payments: payments ?? this.payments,
    customerNote: customerNote ?? this.customerNote,
    updatedAt: updatedAt,
    cancelReason: cancelReason,
    openedAtMs: openedAtMs,
    rev: rev,
    appliedOps: appliedOps,
  );

  /// Bir masa/paket slotu için birden fazla açık sipariş varsa (iki cihaz
  /// aynı anda ilk ürünü eklediğinde) TÜM cihazların aynı siparişi seçmesi
  /// için belirleyici kural: en eski SUNUCU açılış zamanı (openedAt; eski
  /// kayıtlarda createdAt), eşitse en küçük id.
  ///
  /// Neden sunucu zamanı: sonra yazan cihaz, kendi yazımından sonra yaptığı
  /// sorguda öncekini her zaman görür ve kendi boş kopyasını iptal eder.
  /// Cihaz saatine (createdAt) göre seçilseydi saati geride olan, sonra
  /// yazan cihaz kendi kopyasını asıl sayabilir, masada iki dolu adisyon
  /// kalabilirdi.
  static OrderModel? pickCanonical(Iterable<OrderModel> candidates) {
    OrderModel? best;
    for (final o in candidates) {
      if (best == null) {
        best = o;
        continue;
      }
      final c = o.canonicalKeyMs.compareTo(best.canonicalKeyMs);
      if (c < 0 || (c == 0 && o.id.compareTo(best.id) < 0)) best = o;
    }
    return best;
  }

  /// Açık siparişler içinden bu masaya/pakete ait olanı seçer.
  static OrderModel? openOrderFor(
    Iterable<OrderModel> openOrders, {
    required String? tableId,
    required bool isPackage,
  }) {
    return pickCanonical(
      openOrders.where((o) {
        if (!o.isOpen) return false;
        if (tableId != null) {
          return o.tableId == tableId && o.isPackage == isPackage;
        }
        // Eski tek-paket akışı: tableId yok, sadece isPackage.
        return isPackage && o.isPackage && o.tableId == null;
      }),
    );
  }
}
