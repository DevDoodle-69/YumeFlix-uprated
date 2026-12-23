import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/widgets/app_error_boundary.dart';

void main() {
  testWidgets('release error view never shows raw exception text',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AppErrorView(
            details: FlutterErrorDetails(
              exception: StateError('Too many elements'),
            ),
            showDiagnostics: false,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('Bad state'), findsNothing);
    expect(find.textContaining('Too many elements'), findsNothing);
    expect(find.textContaining('Something went wrong'), findsOneWidget);
  });
}
