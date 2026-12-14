import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ticket_management_system/core/app_version.dart';

void main() {
  test('web/flutter_bootstrap.js derleme numarası AppVersion ile aynı', () {
    // Web'de main.dart.js?v=<BUILD> adresiyle yüklenir; numara güncellenmezse
    // tarayıcı eski sürümü önbellekten çalıştırabilir.
    final js = File('web/flutter_bootstrap.js').readAsStringSync();
    expect(js, contains("var BUILD = '${AppVersion.appBuildNumber}';"));
  });
}
