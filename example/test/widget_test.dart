import 'package:flutter_test/flutter_test.dart';
import 'package:smart_doc_scanner_example/main.dart';

void main() {
  testWidgets('Demo home page renders workflow presets and pipeline flags',
      (tester) async {
    await tester.pumpWidget(const SmartDocScannerDemoApp());
    expect(find.text('smart_doc_scanner'), findsOneWidget);
    expect(find.text('eKYC ID (Direct)'), findsOneWidget);
    expect(find.text('Passport (Direct)'), findsOneWidget);
    expect(find.text('Custom Scan'), findsOneWidget);
    expect(find.text('Auto-Crop Detected Document'), findsOneWidget);
  });
}
