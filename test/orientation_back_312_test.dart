import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/theme/design_tokens.dart';
import 'package:yumeflix/features/player/presentation/player_platform_service.dart';
import 'package:yumeflix/shared/widgets/custom_bottom_nav.dart';
import 'package:yumeflix/shared/widgets/glass_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('force restore re-issues portrait after delivered restore',
      (tester) async {
    final requests = <List<DeviceOrientation>>[];
    final service = PlayerPlatformService(
      targetPlatform: () => TargetPlatform.android,
      setPreferredOrientations: (o) async => requests.add(List.of(o)),
    );
    service.applyLandscapeOrientation();
    await tester.pump();
    await tester.pump();
    service.restoreOrientation(PlayerFormFactor.phone);
    await tester.pump();
    await tester.pump();
    service.restoreOrientation(PlayerFormFactor.phone, force: true);
    await tester.pump();
    await tester.pump();
    const portrait = [DeviceOrientation.portraitUp];
    expect(requests.where((r) => r.toString() == portrait.toString()).length,
        greaterThanOrEqualTo(2));
    expect(requests.last, portrait);
  });

  testWidgets('contentBottomPadding reserves dock on phone', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late double pad;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            pad = CustomBottomNavBar.contentBottomPadding(context);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(pad, greaterThanOrEqualTo(CustomBottomNavBar.height + 32));
  });

  testWidgets('MOVIE accent chip readable in light theme', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        home: Scaffold(body: GlassChip.accent('MOVIE')),
      ),
    );
    final text = tester.widget<Text>(find.text('MOVIE'));
    expect(text.style!.color, YumeDesign.accent);
  });
}
