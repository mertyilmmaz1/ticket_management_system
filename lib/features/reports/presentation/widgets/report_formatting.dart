import '../../../../core/constants.dart';
import '../../../../core/format/money.dart';

/// Rapor ekranı için Türkçe tarih/süre biçimleri ve ad çözümleme.
///
/// Para biçimlendirme `core/format/money.dart` içinde; burada yalnızca
/// tarih, saat ve süre metinleri var.

const List<String> trMonths = [
  'Ocak',
  'Şubat',
  'Mart',
  'Nisan',
  'Mayıs',
  'Haziran',
  'Temmuz',
  'Ağustos',
  'Eylül',
  'Ekim',
  'Kasım',
  'Aralık',
];

const List<String> trMonthsShort = [
  'Oca',
  'Şub',
  'Mar',
  'Nis',
  'May',
  'Haz',
  'Tem',
  'Ağu',
  'Eyl',
  'Eki',
  'Kas',
  'Ara',
];

/// Pazartesi = 0.
const List<String> trWeekdays = [
  'Pazartesi',
  'Salı',
  'Çarşamba',
  'Perşembe',
  'Cuma',
  'Cumartesi',
  'Pazar',
];

/// Pazartesi = 0.
const List<String> trWeekdaysShort = [
  'Pzt',
  'Sal',
  'Çar',
  'Per',
  'Cum',
  'Cmt',
  'Paz',
];

String twoDigits(int v) => v.toString().padLeft(2, '0');

/// "13 Aralık 2026"
String formatDayLong(DateTime d) =>
    '${d.day} ${trMonths[d.month - 1]} ${d.year}';

/// "13 Aralık"
String formatDayMonth(DateTime d) => '${d.day} ${trMonths[d.month - 1]}';

/// "13 Ara"
String formatDayMonthShort(DateTime d) =>
    '${d.day} ${trMonthsShort[d.month - 1]}';

/// "Pazar"
String weekdayName(DateTime d) => trWeekdays[d.weekday - 1];

/// "14:05"
String formatHm(DateTime d) => '${twoDigits(d.hour)}:${twoDigits(d.minute)}';

/// "20:00"
String hourLabel(int hour) => '${twoDigits(hour)}:00';

/// "20:00–21:00"
String hourRangeLabel(int hour) =>
    '${hourLabel(hour)}–${hourLabel((hour + 1) % 24)}';

/// "13.12.2026"
String formatDateNumeric(DateTime d) =>
    '${twoDigits(d.day)}.${twoDigits(d.month)}.${d.year}';

/// 38 dk / 1 sa 12 dk / 2 sa
String formatStay(Duration d) {
  final minutes = d.inMinutes;
  if (minutes < 60) return '$minutes dk';
  final h = minutes ~/ 60;
  final m = minutes % 60;
  return m == 0 ? '$h sa' : '$h sa $m dk';
}

/// İşaretli tutar: "+₺200", "-₺200", "₺0".
String formatSignedKurus(int kurus) {
  if (kurus > 0) return '+${formatKurus(kurus)}';
  return formatKurus(kurus);
}

bool isSameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

/// Masa / paket / kategori adlarını çözümler.
///
/// [tableNames] null ise masalar henüz yüklenmedi demektir; bu durumda
/// "Silinmiş masa" yerine nötr "Masa" yazılır (yanlış alarm olmasın).
class ReportNames {
  const ReportNames({this.tableNames, this.productCategory});

  final Map<String, String>? tableNames;

  /// productId → kategori adı. null ise ürün/kategori listesi yükleniyor.
  final Map<String, String>? productCategory;

  bool get categoriesReady => productCategory != null;

  String tableName(String? tableId, {required bool isPackage}) {
    if (isPackage) {
      for (final slot in PackageSlots.all) {
        if (slot.id == tableId) return slot.name;
      }
      return 'Paket';
    }
    if (tableId == null || tableId.isEmpty) return 'Masa (kayıtsız)';
    final names = tableNames;
    if (names == null) return 'Masa';
    return names[tableId] ?? 'Silinmiş masa';
  }

  String? categoryOf(String productId) => productCategory?[productId];
}
