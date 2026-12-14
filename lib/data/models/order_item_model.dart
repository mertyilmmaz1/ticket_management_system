int _toKurus(num v) => (v * 100).round();

class OrderItemModel {
  final String id;
  final String productId;
  final String productName;
  final double unitPrice;
  final int quantity;
  final int paidQuantity;
  final String? note;

  const OrderItemModel({
    required this.id,
    required this.productId,
    required this.productName,
    required this.unitPrice,
    required this.quantity,
    this.paidQuantity = 0,
    this.note,
  });

  int get unitPriceKurus => _toKurus(unitPrice);

  /// Satır tutarı (kuruş): birim fiyat kuruşa çevrilip adetle çarpılır;
  /// böylece double toplama hatası birikmez.
  int get subtotalKurus => unitPriceKurus * quantity;

  double get subtotal => subtotalKurus / 100.0;

  int get remainingQuantity {
    final r = quantity - paidQuantity;
    return r < 0 ? 0 : r;
  }

  double get remainingAmount => unitPriceKurus * remainingQuantity / 100.0;

  double get paidAmount => unitPriceKurus * paidQuantity / 100.0;

  bool get isFullyPaid => paidQuantity >= quantity;

  Map<String, dynamic> toMap() => {
    'productId': productId,
    'productName': productName,
    'unitPrice': unitPrice,
    'quantity': quantity,
    'paidQuantity': paidQuantity,
    if (note != null) 'note': note,
  };

  factory OrderItemModel.fromMap(Map<String, dynamic> map, [String? id]) =>
      OrderItemModel(
        id: id ?? map['id'] as String? ?? '',
        productId: map['productId'] as String? ?? '',
        productName: map['productName'] as String? ?? '',
        unitPrice: (map['unitPrice'] as num? ?? 0).toDouble(),
        quantity: (map['quantity'] as num? ?? 1).toInt(),
        paidQuantity: (map['paidQuantity'] as num? ?? 0).toInt(),
        note: map['note'] as String?,
      );

  OrderItemModel copyWith({
    String? id,
    String? productId,
    String? productName,
    double? unitPrice,
    int? quantity,
    int? paidQuantity,
    String? note,
  }) => OrderItemModel(
    id: id ?? this.id,
    productId: productId ?? this.productId,
    productName: productName ?? this.productName,
    unitPrice: unitPrice ?? this.unitPrice,
    quantity: quantity ?? this.quantity,
    paidQuantity: paidQuantity ?? this.paidQuantity,
    note: note ?? this.note,
  );
}
