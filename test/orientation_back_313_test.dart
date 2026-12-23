import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/features/player/presentation/player_platform_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('force landscape re-asserts after external portrait override',
      (tester) async {
    final requests = <List<DeviceOrientation>>[];
    final service = PlayerPlatformService(
      targetPlatform: () => TargetPlatform.android,
      setPreferredOrientations: (o) async => requests.add(List.of(o)),
    );
    service.applyLandscapeOrientation();
    await tester.pump();
    await tester.pump();
    // Idempotent tick does not re-queue.
    service.applyLandscapeOrientation();
    await tester.pump();
    expect(requests.length, 1);
    // Force (window still portrait) re-asserts despite pin flag.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
    service.applyLandscapeOrientation(force: true);
    await tester.pump();
    await tester.pump();
    expect(requests.length, 2);
    expect(requests.last, contains(DeviceOrientation.landscapeLeft));
    // Released is still terminal even for force.
    service.restoreOrientation(PlayerFormFactor.phone);
    await tester.pump();
    await tester.pump();
    service.applyLandscapeOrientation(force: true);
    await tester.pump();
    expect(requests.last, [DeviceOrientation.portraitUp]);
  });

  testWidgets('assertPhonePortrait no-op under pushed route / when portrait',
      (tester) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        calls.add(call);
        return null;
      },
    );
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    tester.view.physicalSize = const Size(800, 360); // landscape phone
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext detailsContext;
    await tester.pumpWidget(MaterialApp(
      home: Builder(builder: (context) {
        detailsContext = context;
        return const SizedBox();
      }),
    ));
    // Current + landscape: asserts.
    assertPhonePortrait(detailsContext);
    await tester.pump();
    final afterCurrent = calls
        .where((c) => c.method == 'SystemChrome.setPreferredOrientations')
        .length;
    expect(afterCurrent, greaterThan(0));
    // Push player-like route over it: details assert must be silent.
    Navigator.of(detailsContext).push(
      MaterialPageRoute<void>(builder: (_) => const SizedBox()),
    );
    await tester.pumpAndSettle();
    assertPhonePortrait(detailsContext);
    await tester.pump();
    expect(
      calls
          .where((c) => c.method == 'SystemChrome.setPreferredOrientations')
          .length,
      afterCurrent,
    );
  });
}
