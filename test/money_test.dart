import 'package:flutter_test/flutter_test.dart';
import 'package:ticket_management_system/core/format/money.dart';

void main() {
  test('formatTL', () {
    expect(formatTL(1234), '₺1.234');
    expect(formatTL(1234.5), '₺1.234,50');
    expect(formatTL(0), '₺0');
    expect(formatTL(1234567.89), '₺1.234.567,89');
    expect(formatTL(-12), '-₺12');
    expect(formatKurus(5), '₺0,05');
  });

  group('parseTL geçerli Türkçe girişler', () {
    test('tam sayı ve binlik ayırıcı', () {
      expect(parseTL('250'), 250);
      expect(parseTL('1250'), 1250);
      expect(parseTL('0'), 0);
      expect(parseTL('1.250'), 1250);
      expect(parseTL('100.000'), 100000);
      expect(parseTL('12.345.678'), 12345678);
    });

    test('virgül ondalık', () {
      expect(parseTL('12,5'), 12.5);
      expect(parseTL('1250,5'), 1250.5);
      expect(parseTL('1250,50'), 1250.5);
      expect(parseTL('0,5'), 0.5);
      expect(parseTL('0,05'), 0.05);
    });

    test('nokta ondalık', () {
      expect(parseTL('12.5'), 12.5);
      expect(parseTL('12.50'), 12.5);
      expect(parseTL('1250.50'), 1250.5);
      expect(parseTL('1.25'), 1.25);
    });

    test('iki ayırıcı: sondaki ondalık', () {
      expect(parseTL('1.250,50'), 1250.5);
      expect(parseTL('1.250,5'), 1250.5);
      expect(parseTL('12.345.678,90'), 12345678.9);
      expect(parseTL('1,250.75'), 1250.75);
    });

    test('₺ ve boşluklar', () {
      expect(parseTL('₺ 300'), 300);
      expect(parseTL(' ₺1 250 '), 1250);
      expect(parseTL('₺ 12'), 12);
      expect(parseTL('1 250,50'), 1250.5);
    });

    test('yazılırken sondaki ayırıcı → kuruşsuz tutar', () {
      expect(parseTL('12,'), 12);
      expect(parseTL('12.'), 12);
      expect(parseTL('1.250,'), 1250);
    });

    test('kuruş hassasiyeti (kayan nokta hatası yok)', () {
      expect(parseTL('0,01'), 0.01);
      expect(parseTL('19,99'), 19.99);
      expect(toKurus(parseTL('1.234,56')!), 123456);
      expect(toKurus(parseTL('0,29')!), 29);
    });
  });

  group('parseTL hatalı girdiyi reddeder (null)', () {
    test('boş, harf, işaret', () {
      expect(parseTL(''), isNull);
      expect(parseTL('   '), isNull);
      expect(parseTL('₺'), isNull);
      expect(parseTL('abc'), isNull);
      expect(parseTL('12a'), isNull);
      expect(parseTL('1e3'), isNull);
      expect(parseTL('-5'), isNull);
      expect(parseTL('+5'), isNull);
    });

    test('3. ondalık hane yuvarlanmaz', () {
      expect(parseTL('0,005'), isNull);
      expect(parseTL('12,345'), isNull);
      expect(parseTL('12,3456'), isNull);
      expect(parseTL('1.250,505'), isNull);
      expect(parseTL('1250.505'), isNull);
    });

    test('belirsiz "1,250" (₺1,25 mi ₺1.250 mi) kabul edilmez', () {
      expect(parseTL('1,250'), isNull);
    });

    test('birden çok ondalık ayırıcı', () {
      expect(parseTL('1,2,3'), isNull);
      expect(parseTL('1.2.3'), isNull);
      expect(parseTL('12,5,0'), isNull);
      expect(parseTL('1.250.'), isNull);
      expect(parseTL('1,250,50'), isNull);
    });

    test('bozuk binlik grubu', () {
      expect(parseTL('1.2,5'), isNull);
      expect(parseTL('1,2.3'), isNull);
      expect(parseTL('1.,2'), isNull);
      expect(parseTL('12.34,5'), isNull);
      expect(parseTL('1234.567,8'), isNull);
      expect(parseTL('.250,5'), isNull);
      expect(parseTL('1,250.5,0'), isNull);
    });

    test('sıfırla başlayan "binlik" grubu ondalık sayılır → 3 hane red', () {
      expect(parseTL('0.500'), isNull);
      expect(parseTL('0.500,5'), isNull);
    });

    test('tam kısmı olmayan', () {
      expect(parseTL(',5'), isNull);
      expect(parseTL('.5'), isNull);
      expect(parseTL(','), isNull);
      expect(parseTL('.'), isNull);
    });

    test('anlamsız büyüklük', () {
      expect(parseTL('1234567890123'), isNull);
    });
  });

  test('formatPercent / compact', () {
    expect(formatPercent(0.25), '%25');
    expect(formatPercent(0.256), '%25,6');
    expect(formatTLCompact(12500), '₺12,5B');
    expect(formatTLCompact(9500), '₺9.500');
  });
}
