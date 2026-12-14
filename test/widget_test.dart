import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ticket_management_system/core/shell/app_shell.dart';
import 'package:ticket_management_system/core/theme/app_theme.dart';

// Firebase gerektirmeyen duman testi: tema ve marka bileşeni hatasız çizilir.
// (App kökü Firebase.initializeApp olmadan pump edilemez.)
void main() {
  testWidgets('Marka işareti ve tema hatasız çizilir', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: const Scaffold(
          body: Center(child: BrandMark(subtitle: 'Şube 1')),
        ),
      ),
    );
    expect(find.text('Adisyon'), findsOneWidget);
    expect(find.text('Şube 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
