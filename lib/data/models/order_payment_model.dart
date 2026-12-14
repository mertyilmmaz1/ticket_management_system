import 'order_model.dart';

/// Bir adisyon için tahsilat (parça veya tüm hesap) kaydı.
/// Bir adisyonda birden fazla payment olabilir (ör. yarısı nakit yarısı kart).
class OrderPaymentModel {
  final String id;
  final PaymentType type;
  final double amount;
  final DateTime paidAt;
  final List<PaymentLine> lines;

  const OrderPaymentModel({
    required this.id,
    required this.type,
    required this.amount,
    required this.paidAt,
    this.lines = const [],
  });

  int get amountKurus => (amount * 100).round();

  /// Kalem seçmeden, elle girilen tutarla alınan tahsilat mı?
  bool get isAmountOnly => lines.isEmpty;

  Map<String, dynamic> toMap() => {
    'id': id,
    'type': type.name,
    'amount': amount,
    'paidAt': paidAt.millisecondsSinceEpoch,
    'lines': lines.map((l) => l.toMap()).toList(),
  };

  factory OrderPaymentModel.fromMap(Map<String, dynamic> map) {
    final rawLines =
        (map['lines'] as List<dynamic>? ?? const [])
            .whereType<Map>()
            .map((e) => PaymentLine.fromMap(Map<String, dynamic>.from(e)))
            .toList();
    return OrderPaymentModel(
      id: map['id'] as String? ?? '',
      type: parsePaymentType(map['type']) ?? PaymentType.cash,
      amount: (map['amount'] as num? ?? 0).toDouble(),
      paidAt: DateTime.fromMillisecondsSinceEpoch(
        (map['paidAt'] as num?)?.toInt() ?? 0,
      ),
      lines: rawLines,
    );
  }
}

/// Bir tahsilatta hangi kalemin kaç adetinin ödendiği.
class PaymentLine {
  final String itemId;
  final int quantity;
  final double unitPrice;

  const PaymentLine({
    required this.itemId,
    required this.quantity,
    required this.unitPrice,
  });

  double get amount => (unitPrice * 100).round() * quantity / 100.0;

  Map<String, dynamic> toMap() => {
    'itemId': itemId,
    'quantity': quantity,
    'unitPrice': unitPrice,
  };

  factory PaymentLine.fromMap(Map<String, dynamic> map) => PaymentLine(
    itemId: map['itemId'] as String? ?? '',
    quantity: ((map['quantity'] ?? 0) as num).toInt(),
    unitPrice: (map['unitPrice'] as num? ?? 0).toDouble(),
  );
}
