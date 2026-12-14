import 'report_formatting.dart';

enum ReportPeriod { daily, weekly, monthly }

extension ReportPeriodX on ReportPeriod {
  String get label {
    switch (this) {
      case ReportPeriod.daily:
        return 'Günlük';
      case ReportPeriod.weekly:
        return 'Haftalık';
      case ReportPeriod.monthly:
        return 'Aylık';
    }
  }
}

/// Raporun tarih aralığı: [start, end).
///
/// Tüm kaydırmalar takvim aritmetiğiyle yapılır (Duration eklemek yerine
/// DateTime(y, m, d + n)); aylık kaydırma her zaman ayın 1'ine sabitlenir
/// (money-10: 31 Ocak + 1 ay → 3 Mart olmasın, Şubat atlanmasın).
class ReportRange {
  const ReportRange._(this.period, this.start, this.end);

  factory ReportRange.of(ReportPeriod period, DateTime anchor) {
    final day = DateTime(anchor.year, anchor.month, anchor.day);
    switch (period) {
      case ReportPeriod.daily:
        return ReportRange._(
          period,
          day,
          DateTime(day.year, day.month, day.day + 1),
        );
      case ReportPeriod.weekly:
        final monday = DateTime(
          day.year,
          day.month,
          day.day - (day.weekday - 1),
        );
        return ReportRange._(
          period,
          monday,
          DateTime(monday.year, monday.month, monday.day + 7),
        );
      case ReportPeriod.monthly:
        final first = DateTime(day.year, day.month, 1);
        return ReportRange._(
          period,
          first,
          DateTime(first.year, first.month + 1, 1),
        );
    }
  }

  final ReportPeriod period;
  final DateTime start;
  final DateTime end;

  /// Bir dönem ileri/geri. Aylıkta gün 1'e sabit.
  ReportRange shift(int direction) {
    switch (period) {
      case ReportPeriod.daily:
        return ReportRange.of(
          period,
          DateTime(start.year, start.month, start.day + direction),
        );
      case ReportPeriod.weekly:
        return ReportRange.of(
          period,
          DateTime(start.year, start.month, start.day + 7 * direction),
        );
      case ReportPeriod.monthly:
        return ReportRange.of(
          period,
          DateTime(start.year, start.month + direction, 1),
        );
    }
  }

  /// Karşılaştırma için bir önceki eşdeğer dönem.
  ReportRange get previous => shift(-1);

  /// Son gün (dahil).
  DateTime get lastDay => DateTime(end.year, end.month, end.day - 1);

  bool contains(DateTime t) => !t.isBefore(start) && t.isBefore(end);

  /// Dönem hâlâ sürüyor mu (bugünü içeriyor mu)?
  bool isInProgress(DateTime now) => contains(now);

  /// Dönemin tamamı gelecekte mi?
  bool isFuture(DateTime now) => start.isAfter(now);

  /// Üst başlık: "13 Aralık 2026" / "8–14 Aralık 2026" / "Aralık 2026".
  String get title {
    switch (period) {
      case ReportPeriod.daily:
        return formatDayLong(start);
      case ReportPeriod.weekly:
        final last = lastDay;
        if (start.year != last.year) {
          return '${formatDayMonth(start)} ${start.year} – ${formatDayLong(last)}';
        }
        if (start.month != last.month) {
          return '${formatDayMonth(start)} – ${formatDayLong(last)}';
        }
        return '${start.day}–${last.day} ${trMonths[start.month - 1]} ${start.year}';
      case ReportPeriod.monthly:
        return '${trMonths[start.month - 1]} ${start.year}';
    }
  }

  /// Alt satır: "Pazar · Bugün", "Bu hafta", "Geçen ay" vb.
  String caption(DateTime now) {
    final today = dateOnly(now);
    switch (period) {
      case ReportPeriod.daily:
        final wd = weekdayName(start);
        if (isSameDay(start, today)) return '$wd · Bugün';
        if (isSameDay(
          start,
          DateTime(today.year, today.month, today.day - 1),
        )) {
          return '$wd · Dün';
        }
        return wd;
      case ReportPeriod.weekly:
        final current = ReportRange.of(period, now);
        if (current == this) return 'Bu hafta';
        if (current.previous == this) return 'Geçen hafta';
        return 'Haftalık';
      case ReportPeriod.monthly:
        final current = ReportRange.of(period, now);
        if (current == this) return 'Bu ay';
        if (current.previous == this) return 'Geçen ay';
        return 'Aylık';
    }
  }

  /// "önceki döneme göre" metni. Dönem sürüyorsa karşılaştırma, önceki
  /// dönemin AYNI ANINA kadar olan kısmıyla yapılır.
  String comparisonLabel({required bool partial}) {
    switch (period) {
      case ReportPeriod.daily:
        return partial ? 'dünün aynı saatine göre' : 'önceki güne göre';
      case ReportPeriod.weekly:
        return partial
            ? 'geçen haftanın aynı anına göre'
            : 'önceki haftaya göre';
      case ReportPeriod.monthly:
        return partial ? 'geçen ayın aynı gününe göre' : 'önceki aya göre';
    }
  }

  /// Grafik efsanesi için kısa önceki dönem adı.
  String get previousShortLabel {
    switch (period) {
      case ReportPeriod.daily:
        return 'Önceki gün';
      case ReportPeriod.weekly:
        return 'Önceki hafta';
      case ReportPeriod.monthly:
        return 'Önceki ay';
    }
  }

  @override
  bool operator ==(Object other) =>
      other is ReportRange &&
      other.period == period &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(period, start, end);
}
