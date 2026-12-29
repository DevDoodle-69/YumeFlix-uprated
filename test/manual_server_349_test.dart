import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yumeflix/core/domain/entity/multimedia_item.dart';
import 'package:yumeflix/features/details/presentation/widgets/info_back_button.dart';
import 'package:yumeflix/features/player/domain/source_row_status.dart';
import 'package:yumeflix/features/player/presentation/vlc/player_startup_view.dart';
import 'package:yumeflix/l10n/generated/app_localizations.dart';

// 3.4.9 regressions (Undroid 3.4.8):
// 1. Info back arrow tap never exited (system Back worked).
// 2. Play showed no Select Server list (straight Getting-links error).
class _Info extends StatefulWidget {
  const _Info();
  @override
  State<_Info> createState() => _InfoState();
}

class _InfoState extends State<_Info> {
  bool _allowPop = false;
  bool _leaving = false;
  void _popOnce() {
    if (_leaving) return;
    _leaving = true;
    if (!_allowPop) setState(() => _allowPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).pop();
    });
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: _allowPop,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _popOnce();
    },
    child: Scaffold(
      body: Stack(
        children: [
          // Hero scroll view under the button, like the real screen.
          CustomScrollView(
            slivers: [
              SliverAppBar(
                pinned: true,
                expandedHeight: 300,
                automaticallyImplyLeading: false,
                leadingWidth: 0,
                flexibleSpace: FlexibleSpaceBar(
                  background: Container(color: Colors.blueGrey),
                ),
              ),
              const SliverToBoxAdapter(child: Text('info-body')),
            ],
          ),
          InfoBackButton(onPressed: _popOnce),
        ],
      ),
    ),
  );
}

void main() {
  testWidgets('info back arrow tap exits the info page', (t) async {
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => Scaffold(
            body: ElevatedButton(
              onPressed: () =>
                  Navigator.of(c)
                      .push(MaterialPageRoute<void>(builder: (_) => const _Info())),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.text('info-body'), findsOneWidget);
    // Tap the arrow itself, exactly as on device.
    await t.tap(find.byKey(InfoBackButton.buttonKey));
    await t.pumpAndSettle();
    expect(find.text('open'), findsOneWidget);
    expect(find.text('info-body'), findsNothing);
  });

  testWidgets('Select Server rows are tappable; zero rows shows switch', (
    t,
  ) async {
    int? picked;
    var switched = false;
    Widget app({required bool failed, required List<StartupRow> rows}) =>
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: PlayerStartupView(
              title: 'Title',
              status: failed
                  ? 'No streams found.'
                  : 'Select Server · ${rows.length} found — tap one',
              rows: rows,
              failed: failed,
              onPick: (i) => picked = i,
              onBack: () {},
              onRetry: () {},
              onSwitchSource: () => switched = true,
              switchSourceLabel: 'Switch Source / Provider',
            ),
          ),
        );
    await t.pumpWidget(
      app(
        failed: false,
        rows: const [
          StartupRow(
            id: 'u1|Server 1',
            label: 'Server 1',
            reachability: SourceReachability.notChecked,
          ),
          StartupRow(
            id: 'u2|Server 2',
            label: 'Server 2',
            reachability: SourceReachability.notChecked,
          ),
        ],
      ),
    );
    expect(find.textContaining('Select Server · 2 found'), findsOneWidget);
    await t.tap(find.text('Server 2'));
    expect(picked, 1);

    await t.pumpWidget(app(failed: true, rows: const []));
    expect(find.text('Switch Source / Provider'), findsOneWidget);
    await t.tap(find.text('Switch Source / Provider'));
    expect(switched, isTrue);
  });

  test('UNKNOWN provider is never a badge', () {
    for (final name in ['UNKNOWN', 'unknown', 'Unknown', ' null ', '']) {
      final stream = StreamResult(
        url: 'https://example.com/a.m3u8',
        source: 'Server 1',
        providerName: name,
      );
      expect(sourceProvider(stream), isNull, reason: name);
      expect(sourceRowLabel(stream), 'Server 1');
      expect(stream.displaySource, 'Server 1');
    }
    const named = StreamResult(
      url: 'https://example.com/a.m3u8',
      source: 'Server 1',
      providerName: 'CineJoy',
    );
    expect(sourceRowLabel(named), 'CineJoy · Server 1');
  });

  test('player never auto-opens Source 1 for plugin sources', () {
    final src = File(
      'lib/features/player/presentation/vlc/vlc_player_screen.dart',
    ).readAsStringSync();
    expect(src, contains('manualList'));
    expect(src, contains('resolved.streams.isNotEmpty'));
    expect(
      src,
      isNot(contains('picked == null && resolved.streams.length > 1')),
    );
    // Both info screens use the overlay button, not a leading slot.
    for (final f in [
      'lib/features/details/presentation/details_screen.dart',
      'lib/features/details/presentation/tmdb_movie_details_screen.dart',
    ]) {
      final s = File(f).readAsStringSync();
      expect(s, contains('InfoBackButton(onPressed: _popOnce)'), reason: f);
    }
  });
}
