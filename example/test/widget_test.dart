import 'package:flutter_test/flutter_test.dart';
import 'package:smart_doc_scanner_example/main.dart';

void main() {
  testWidgets('Demo home page renders scanner preset controls', (tester) async {
    await tester.pumpWidget(const SmartDocScannerDemoApp());
    expect(find.text('smart_doc_scanner'), findsOneWidget);
    expect(find.text('Auto Scan'), findsOneWidget);
    expect(find.text('ID Card'), findsOneWidget);
    expect(find.text('Passport'), findsOneWidget);
  });
}
