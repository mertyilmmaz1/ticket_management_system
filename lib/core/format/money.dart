/// Para ve sayı biçimlendirme (Türkçe).
///
/// Tüm tutarlar ekranda bu fonksiyonlarla gösterilir. Kuruş varsa iki hane
/// gösterilir; yoksa tam sayı. Böylece "Nakit + Kart = Toplam" ekranda da
/// birebir toplanır (ayrı ayrı yuvarlanıp 1 TL fark çıkmaz).
library;

/// Tutarı kuruşa (int) çevirir. Tüm toplama işlemleri kuruş üzerinden yapılır.
int toKurus(num value) => (value * 100).round();

/// Kuruştan TL'ye.
double fromKurus(int kurus) => kurus / 100.0;

/// ₺1.234 veya ₺1.234,50
String formatTL(num value, {bool alwaysDecimals = false}) {
  return formatKurus(toKurus(value), alwaysDecimals: alwaysDecimals);
}

/// Kuruş cinsinden tutarı biçimlendirir.
String formatKurus(int kurus, {bool alwaysDecimals = false}) {
  final negative = kurus < 0;
  final abs = kurus.abs();
  final lira = abs ~/ 100;
  final cents = abs % 100;
  final grouped = formatInt(lira);
  final showCents = alwaysDecimals || cents != 0;
  final body =
      showCents ? '$grouped,${cents.toString().padLeft(2, '0')}' : grouped;
  return '${negative ? '-' : ''}₺$body';
}

/// Grafik ekseni gibi dar alanlar için kısa gösterim: ₺12,5B / ₺1,2M.
String formatTLCompact(num value) {
  final v = value.abs();
  final sign = value < 0 ? '-' : '';
  if (v >= 1000000) {
    return '$sign₺${_oneDecimal(v / 1000000)}M';
  }
  if (v >= 10000) {
    return '$sign₺${_oneDecimal(v / 1000)}B';
  }
  return '$sign₺${formatInt(v.round())}';
}

/// 12345 -> "12.345"
String formatInt(int value) {
  final negative = value < 0;
  final s = value.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    final fromEnd = s.length - i;
    buf.write(s[i]);
    if (fromEnd > 1 && fromEnd % 3 == 1) buf.write('.');
  }
  return '${negative ? '-' : ''}$buf';
}

/// Yüzde: 0.256 -> "%25,6" ; tam sayıysa "%25".
String formatPercent(double ratio) {
  final p = ratio * 100;
  final rounded = (p * 10).round() / 10;
  if (rounded == rounded.roundToDouble()) {
    return '%${rounded.round()}';
  }
  return '%${rounded.toStringAsFixed(1).replaceAll('.', ',')}';
}

String _oneDecimal(double v) {
  final r = (v * 10).round() / 10;
  if (r == r.roundToDouble()) return r.round().toString();
  return r.toStringAsFixed(1).replaceAll('.', ',');
}

/// Kullanıcının yazdığı tutarı ayrıştırır (Türkçe alışkanlıklarıyla).
///
///  "250"        → 250
///  "1.250"      → 1250     (nokta + tam 3 haneli gruplar = binlik ayırıcı)
///  "1.250,50"   → 1250.5
///  "1250,5"     → 1250.5
///  "12.5"       → 12.5     (noktadan sonra 3'lü grup değilse ondalık)
///  "1250.50"    → 1250.5
///  "1,250.75"   → 1250.75  (iki ayırıcı varsa SONDAKİ ondalıktır)
///  "₺ 1 250"    → 1250
///  "12," / "12." → 12      (yazılırken sondaki ayırıcı; kuruş girilmemiş)
///
/// Hatalı girdi sessizce yorumlanmaz, `null` döner (ekran "Geçersiz tutar"
/// gösterir): harf, eksi işareti, birden çok ondalık ayırıcı, 3. ondalık hane
/// ("12,345", "0,005"), bozuk binlik grubu ("1.2,5", "1,2.3", "1.,2"),
/// sıfırla başlayan binlik grubu ("0.500"), tam kısmı olmayan ",5".
/// Not: yalnız virgüllü "1,250" ondalık sayılır ve 3 hane olduğu için
/// reddedilir (₺1,25 mi ₺1.250 mi belirsiz).
///
/// Hesap tam sayı (kuruş) üzerinden yapılır; kayan nokta yuvarlaması yoktur.
double? parseTL(String input) {
  final s = input
      .trim()
      .replaceAll('₺', '')
      .replaceAll(RegExp(r'[\s\u00A0\u202F]'), '');
  if (s.isEmpty) return null;
  // Yalnızca rakam ve ayırıcılar (eksi, artı, harf vb. → geçersiz).
  if (!RegExp(r'^[0-9.,]+$').hasMatch(s)) return null;

  final lastComma = s.lastIndexOf(',');
  final lastDot = s.lastIndexOf('.');

  String intPart;
  String fracPart;
  String? groupSep; // tam kısımdaki binlik ayırıcı (varsa)

  if (lastComma >= 0 && lastDot >= 0) {
    // İki ayırıcı da var: sondaki ondalık, diğeri binliktir.
    final decimalSep = lastComma > lastDot ? ',' : '.';
    groupSep = decimalSep == ',' ? '.' : ',';
    final idx = s.lastIndexOf(decimalSep);
    intPart = s.substring(0, idx);
    fracPart = s.substring(idx + 1);
    // Ondalık ayırıcı tek olmalı; binlik ayırıcı ondalıktan sonra gelemez.
    if (intPart.contains(decimalSep) || fracPart.contains(groupSep)) {
      return null;
    }
  } else if (lastComma >= 0) {
    // Yalnız virgül: Türkçe ondalık ayırıcı (tek olmalı).
    if (','.allMatches(s).length > 1) return null;
    intPart = s.substring(0, lastComma);
    fracPart = s.substring(lastComma + 1);
  } else if (lastDot >= 0) {
    // Yalnız nokta: tam 3'lü gruplarsa binlik, değilse tek ondalık ayırıcı.
    if (RegExp(r'^[1-9]\d{0,2}(\.\d{3})+$').hasMatch(s)) {
      intPart = s;
      fracPart = '';
      groupSep = '.';
    } else {
      if ('.'.allMatches(s).length > 1) return null;
      intPart = s.substring(0, lastDot);
      fracPart = s.substring(lastDot + 1);
    }
  } else {
    intPart = s;
    fracPart = '';
  }

  if (intPart.isEmpty) return null; // ",5" / ".5"
  if (fracPart.length > 2) return null; // 3. ondalık hane yuvarlanmaz

  final String digits;
  if (groupSep != null && intPart.contains(groupSep)) {
    // Binlik grupları: ilk grup 1-3 hane (sıfırla başlamaz), sonrakiler 3.
    final sep = RegExp.escape(groupSep);
    if (!RegExp('^[1-9]\\d{0,2}($sep\\d{3})+\$').hasMatch(intPart)) {
      return null;
    }
    digits = intPart.replaceAll(groupSep, '');
  } else {
    if (!RegExp(r'^\d+$').hasMatch(intPart)) return null;
    digits = intPart;
  }
  if (fracPart.isNotEmpty && !RegExp(r'^\d{1,2}$').hasMatch(fracPart)) {
    return null;
  }
  // ₺999 milyar üstü anlamsız; int taşmasını da önler.
  if (digits.length > 12) return null;

  final kurus =
      int.parse(digits) * 100 +
      (fracPart.isEmpty ? 0 : int.parse(fracPart.padRight(2, '0')));
  return kurus / 100.0;
}
