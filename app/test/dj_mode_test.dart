import 'dart:async';
import 'dart:io';

import 'package:eztiger/app_state.dart';
import 'package:eztiger/edition.dart';
import 'package:eztiger/player.dart';
import 'package:eztiger/preview.dart';
import 'package:eztiger/ui/app.dart';
import 'package:eztiger/ui/rack.dart';
import 'package:eztiger_core/eztiger_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'fakes.dart';

/// The headphones player, without sound.
class FakePreview implements PreviewOutput {
  final played = <String>[];
  String device = 'auto';
  int stops = 0;
  final _dur = StreamController<Duration>.broadcast();
  final _playing = StreamController<bool>.broadcast();

  @override
  Future<List<PreviewDevice>> devices() async =>
      const [(id: 'auto', name: 'Windows sound output'), (id: 'wasapi/phones', name: 'Headphones')];
  @override
  Future<void> setDevice(String id) async => device = id;
  @override
  Future<void> play(String path, {int key = 0, Duration start = Duration.zero}) async {
    played.add(p.basename(path));
    _playing.add(true);
  }

  @override
  Future<void> stop() async {
    stops++;
    _playing.add(false);
  }

  @override
  Stream<Duration> get duration => _dur.stream;
  @override
  Stream<bool> get playing => _playing.stream;
  @override
  Future<void> dispose() async {}
}

void main() {
  sqfliteFfiInit();
  late Directory lib;
  late EztigerDatabase db;
  late AppState state;

  setUp(() async {
    isPro = true;
    AppState.defaultSearchStyle = 'list';
    lib = makeLibrary();
    db = await EztigerDatabase.open(databaseFactoryFfiNoIsolate, inMemoryDatabasePath);
    state = AppState(db, KaraokeEngine(FakeBackend()), deckB: KaraokeEngine(FakeBackend()));
  });

  tearDown(() async {
    djModeOn = false;
    await db.close();
    lib.deleteSync(recursive: true);
  });

  Future<void> pumpApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 860);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await state.init();
      await state.addRootFolder(lib.path);
    });
    await tester.pumpWidget(EztigerApp(state: state));
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
  }

  testWidgets('the DJ switch lays out the decks across the top, and Karaoke puts it back', (tester) async {
    await pumpApp(tester);
    expect(find.byKey(const Key('dj-switch')), findsOneWidget);
    expect(find.byKey(const Key('dj-screen')), findsNothing);
    expect(state.twoDecks, isFalse);

    await tester.tap(find.byKey(const Key('dj-switch')));
    await settle(tester);
    expect(state.djOn, isTrue);
    expect(find.byKey(const Key('dj-screen')), findsOneWidget);
    // Both decks, side by side and full width, with the crossfade under them.
    expect(state.twoDecks, isTrue);
    final a = tester.getRect(find.byKey(const Key('deck-A')));
    final b = tester.getRect(find.byKey(const Key('deck-B')));
    expect(a.top, b.top);
    expect(b.right - a.left, greaterThan(1300), reason: 'across the whole screen');
    expect(find.byKey(const Key('xfade-time')), findsOneWidget);
    // The library lists BPM and key; the Stage button and the Songbook view are for karaoke.
    expect(find.byKey(const Key('dj-header')), findsOneWidget);
    expect(find.text('BPM'), findsOneWidget);
    expect(find.byKey(const Key('stage-view')), findsNothing);
    expect(find.byKey(const Key('search-style')), findsNothing);
    // Tonight's playlist is Up next.
    expect(find.textContaining(RegExp('up next ·', caseSensitive: false)), findsOneWidget);

    await tester.tap(find.byKey(const Key('dj-switch')));
    await settle(tester);
    expect(state.djOn, isFalse);
    expect(find.byKey(const Key('dj-screen')), findsNothing);
    expect(state.twoDecks, isFalse, reason: 'DJ mode turned 2 decks on, so it turns them off again');
    expect(find.byKey(const Key('stage-view')), findsOneWidget);
    expect(find.textContaining(RegExp("tonight's playlist ·", caseSensitive: false)), findsOneWidget);
  });

  testWidgets('DJ mode is remembered for next time', (tester) async {
    await pumpApp(tester);
    await tester.runAsync(() => state.setDjMode(true));
    await settle(tester);
    final again = AppState(db, KaraokeEngine(FakeBackend()), deckB: KaraokeEngine(FakeBackend()));
    await tester.runAsync(again.init);
    expect(again.djOn, isTrue);
    expect(again.twoDecks, isTrue);
  });

  testWidgets('Basic has no DJ mode', (tester) async {
    isPro = false;
    await pumpApp(tester);
    expect(find.byKey(const Key('dj-switch')), findsNothing);
    expect(state.canDj, isFalse);
  });

  testWidgets('the library shows BPM, key, length and when each song last played; BPM sorts', (tester) async {
    await pumpApp(tester);
    final tracks = {for (final g in state.results) g.primary.title: g.primary};
    final waterloo = tracks['Waterloo']!, prayer = tracks['Livin On A Prayer']!, queen = tracks['Bohemian Rhapsody']!;
    await tester.runAsync(() async {
      await db.analysis.save(waterloo, const TrackAnalysis(pitchClass: 2, minor: false, bpm: 147.4));
      await db.analysis.save(prayer, const TrackAnalysis(pitchClass: 4, minor: true, bpm: 122.6));
      await db.history.log(prayer.id, at: DateTime.now().subtract(const Duration(hours: 1)));
      state.rememberLength(waterloo.path, const Duration(minutes: 2, seconds: 45));
      await state.setDjMode(true);
    });
    await settle(tester);

    String cell(String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
    expect(cell('dj-bpm-${waterloo.id}'), '147');
    expect(cell('dj-key-${waterloo.id}'), 'D');
    expect(cell('dj-bpm-${prayer.id}'), '123');
    expect(cell('dj-key-${prayer.id}'), 'Em');
    expect(cell('dj-bpm-${queen.id}'), '–', reason: 'not worked out yet');
    expect(cell('dj-played-${prayer.id}'), startsWith('Tonight'));
    expect(cell('dj-played-${waterloo.id}'), '');
    expect(find.text('02:45'), findsOneWidget);

    // Click BPM: slowest first, songs not worked out last.
    await tester.tap(find.byKey(const Key('dj-sort-bpm')));
    await settle(tester);
    expect(state.results.map((g) => g.primary.title).toList(), ['Livin On A Prayer', 'Waterloo', 'Bohemian Rhapsody']);
    // Click Title: back to A to Z.
    await tester.tap(find.descendant(of: find.byKey(const Key('dj-header')), matching: find.text('TITLE')));
    await settle(tester);
    expect(state.djSortBpm, isFalse);
    expect(state.results.first.primary.title, 'Bohemian Rhapsody');
  });

  testWidgets('a song worked out while DJing shows its BPM in the library straight away', (tester) async {
    state = AppState(
      db,
      KaraokeEngine(FakeBackend()),
      deckB: KaraokeEngine(FakeBackend()),
      analyseMedia: (media, tempDir) async => const TrackAnalysis(pitchClass: 7, minor: false, bpm: 100.2),
    );
    await pumpApp(tester);
    await tester.runAsync(() => state.setDjMode(true));
    await settle(tester);
    final t = state.results.first.primary;
    expect(tester.widget<Text>(find.byKey(Key('dj-bpm-${t.id}'))).data, '–');
    await tester.runAsync(() => state.keyAndTempo(t, t.path, Directory.systemTemp.path));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(Key('dj-bpm-${t.id}'))).data, '100');
    expect(tester.widget<Text>(find.byKey(Key('dj-key-${t.id}'))).data, 'G');
  });

  testWidgets('the waiting deck plays in the headphones, and the output can be picked', (tester) async {
    final phones = FakePreview();
    state.attachPreview(phones);
    await pumpApp(tester);
    await tester.runAsync(() => state.setDjMode(true));
    final tracks = state.results.map((g) => g.primary).toList();
    await tester.runAsync(() async {
      await state.enqueue(tracks[0]);
      await state.enqueue(tracks[1]);
      await state.playEntry(state.queue.first);
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    final waiting = state.standby!.current!;
    final name = state.liveDeck == 0 ? 'B' : 'A';
    final onAir = state.liveDeck == 0 ? 'A' : 'B';
    expect(find.byKey(Key('deck-$onAir-cue')), findsNothing, reason: 'only the deck waiting to come in');

    await tester.tap(find.byKey(Key('deck-$name-cue')));
    await settle(tester);
    expect(phones.played, [p.basename(waiting.path)]);
    expect(state.previewing, waiting.path);
    expect(state.engine.playing, isTrue, reason: 'the room still hears the deck on air');

    await tester.tap(find.byKey(Key('deck-$name-cue')));
    await settle(tester);
    expect(state.previewing, isNull);
    expect(phones.stops, greaterThan(0));

    // The headphones output.
    await tester.tap(find.byKey(const Key('dj-cue-output')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Headphones').last);
    await settle(tester);
    expect(phones.device, 'wasapi/phones');
    expect(state.previewDevice, 'wasapi/phones');
  });

  test('last played reads as tonight, yesterday, days ago or a date', () {
    final now = DateTime(2026, 12, 18, 1, 30);
    expect(lastPlayedText(DateTime(2026, 12, 17, 22, 5), now: now), 'Tonight 22:05');
    expect(lastPlayedText(DateTime(2026, 12, 17, 8, 0), now: now), 'Yesterday');
    expect(lastPlayedText(DateTime(2026, 12, 16, 22, 5), now: now), '2 days ago');
    expect(lastPlayedText(DateTime(2026, 12, 13, 20, 0), now: now), '5 days ago');
    expect(lastPlayedText(DateTime(2026, 10, 2, 20, 0), now: now), '2 Oct');
    expect(lastPlayedText(DateTime(2025, 10, 2, 20, 0), now: now), '2 Oct 2025');
  });
}
