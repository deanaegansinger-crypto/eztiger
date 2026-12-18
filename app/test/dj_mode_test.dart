import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:eztiger/app_state.dart';
import 'package:eztiger/edition.dart';
import 'package:eztiger/player.dart';
import 'package:eztiger/preview.dart';
import 'package:eztiger/ui/app.dart';
import 'package:eztiger/ui/columns.dart';
import 'package:eztiger_core/eztiger_core.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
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

  // Menus open and close with an animation; the app's timers keep pumpAndSettle from ever settling.
  Future<void> menuPump(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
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
    expect(find.descendant(of: find.byKey(const Key('dj-header')), matching: find.text('BPM')), findsOneWidget);
    // Up next lists them too.
    expect(find.descendant(of: find.byKey(const Key('queue-header')), matching: find.text('BPM')), findsOneWidget);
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
    expect(cell('bpm-${waterloo.id}'), '147');
    expect(cell('key-${waterloo.id}'), 'D');
    expect(cell('bpm-${prayer.id}'), '123');
    expect(cell('key-${prayer.id}'), 'Em');
    expect(cell('bpm-${queen.id}'), '–', reason: 'not worked out yet');
    expect(cell('played-${prayer.id}'), startsWith('Tonight'));
    expect(cell('played-${waterloo.id}'), '');
    expect(find.text('02:45'), findsOneWidget);

    // Click BPM: slowest first, songs not worked out last.
    await tester.tap(find.byKey(const Key('sort-dj-bpm')));
    await settle(tester);
    expect(state.results.map((g) => g.primary.title).toList(), ['Livin On A Prayer', 'Waterloo', 'Bohemian Rhapsody']);
    // Click Title: back to A to Z.
    await tester.tap(find.descendant(of: find.byKey(const Key('dj-header')), matching: find.text('TITLE')));
    await settle(tester);
    expect(state.columnSort, isNull);
    expect(state.results.first.primary.title, 'Bohemian Rhapsody');
  });

  testWidgets('any song list can show BPM, Key, Length and Last played, picked from the columns button', (tester) async {
    await pumpApp(tester);
    final tracks = {for (final g in state.results) g.primary.title: g.primary};
    final waterloo = tracks['Waterloo']!, prayer = tracks['Livin On A Prayer']!;
    await tester.runAsync(() async {
      await db.analysis.save(waterloo, const TrackAnalysis(pitchClass: 2, minor: false, bpm: 147.4));
      await db.analysis.save(prayer, const TrackAnalysis(pitchClass: 4, minor: true, bpm: 122.6));
      await state.refreshResults();
    });
    await settle(tester);
    // Karaoke starts with the usual columns.
    expect(find.byKey(Key('bpm-${waterloo.id}')), findsNothing);

    // The columns button: tick BPM and Key.
    await tester.tap(find.byKey(const Key('columns-results')));
    await menuPump(tester);
    await tester.tap(find.byKey(const Key('col-results-bpm')));
    await menuPump(tester);
    await tester.tap(find.byKey(const Key('columns-results')));
    await menuPump(tester);
    await tester.tap(find.byKey(const Key('col-results-key')));
    await menuPump(tester);
    expect(tester.widget<Text>(find.byKey(Key('bpm-${waterloo.id}'))).data, '147');
    expect(tester.widget<Text>(find.byKey(Key('key-${prayer.id}'))).data, 'Em');
    expect(state.hiddenColumns, containsAll(['results.bpm', 'results.key']), reason: 'remembered');

    // Click BPM: slowest first; again: fastest first; again: back to normal.
    await tester.tap(find.byKey(const Key('sort-results-bpm')));
    await settle(tester);
    expect(state.results.take(2).map((g) => g.primary.title).toList(), ['Livin On A Prayer', 'Waterloo']);
    await tester.tap(find.byKey(const Key('sort-results-bpm')));
    await settle(tester);
    expect(state.results.take(2).map((g) => g.primary.title).toList(), ['Waterloo', 'Livin On A Prayer']);
    expect(state.results.last.primary.title, 'Bohemian Rhapsody', reason: 'not worked out: last either way');
    await tester.tap(find.byKey(const Key('sort-results-bpm')));
    await settle(tester);
    expect(state.columnSort, isNull);

    // Untick BPM again: it goes.
    await tester.tap(find.byKey(const Key('columns-results')));
    await menuPump(tester);
    await tester.tap(find.byKey(const Key('col-results-bpm')));
    await menuPump(tester);
    expect(find.byKey(Key('bpm-${waterloo.id}')), findsNothing);
    expect(state.hiddenColumns, isNot(contains('results.bpm')));
  });

  testWidgets("Tonight's playlist can show BPM and Key too", (tester) async {
    await pumpApp(tester);
    final waterloo = state.results.firstWhere((g) => g.primary.title == 'Waterloo').primary;
    await tester.runAsync(() async {
      await db.analysis.save(waterloo, const TrackAnalysis(pitchClass: 2, minor: false, bpm: 147.4));
      await state.enqueue(waterloo);
    });
    await settle(tester);
    await tester.tap(find.byKey(const Key('columns-queue')));
    await menuPump(tester);
    await tester.tap(find.byKey(const Key('col-queue-bpm')));
    await menuPump(tester);
    final inQueue = find.descendant(of: find.byType(ListView).last, matching: find.byKey(Key('bpm-${waterloo.id}')));
    expect(tester.widget<Text>(inQueue).data, '147');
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
    expect(tester.widget<Text>(find.byKey(Key('bpm-${t.id}'))).data, '–');
    await tester.runAsync(() => state.keyAndTempo(t, t.path, Directory.systemTemp.path));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(Key('bpm-${t.id}'))).data, '100');
    expect(tester.widget<Text>(find.byKey(Key('key-${t.id}'))).data, 'G');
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

  group('Phase 2 on the decks', () {
    late FakeBackend backA, backB;
    var waveformsMade = 0;

    setUp(() {
      backA = FakeBackend();
      backB = FakeBackend();
      waveformsMade = 0;
      state = AppState(
        db,
        KaraokeEngine(backA, scanEdges: (_) async => null),
        deckB: KaraokeEngine(backB, scanEdges: (_) async => null),
        waveformMedia: (media, tempDir) async {
          waveformsMade++;
          return Uint8List.fromList(List.generate(200, (i) => (i * 7) % 256));
        },
      );
    });

    Future<Track> loadOn(WidgetTester tester, int deck, int song) async {
      final t = state.results[song].primary;
      await tester.runAsync(() async {
        await state.decks[deck].load(t, autostart: false);
        await Future<void>.delayed(const Duration(milliseconds: 60));
      });
      await tester.pump();
      return t;
    }

    testWidgets('the tempo slider plays faster or slower, keeping the key; karaoke puts it back', (tester) async {
      await pumpApp(tester);
      await tester.runAsync(() => state.setDjMode(true));
      await settle(tester);
      await loadOn(tester, 0, 0);
      final a = state.decks[0];
      for (var i = 0; i < 3; i++) {
        await tester.tap(find.byKey(const Key('deck-A-tempo-up')));
        await settle(tester);
      }
      expect(a.tempo, closeTo(1.003, 1e-9));
      expect(backA.tempo, closeTo(1.003, 1e-9));
      expect(backA.pitch, 1, reason: 'the key stays');
      expect(tester.widget<Text>(find.byKey(const Key('deck-A-tempo-text'))).textSpan!.toPlainText(), startsWith('+0.3%'));
      await tester.tap(find.byKey(const Key('deck-A-tempo-down')));
      await settle(tester);
      expect(a.tempo, closeTo(1.002, 1e-9));
      // Click the % to go back to the song's own speed.
      await tester.tap(find.byKey(const Key('deck-A-tempo-reset')));
      await settle(tester);
      expect(a.tempo, 1);
      await a.setTempo(2);
      expect(a.tempo, KaraokeEngine.maxTempo, reason: 'no further than 16%');
      // Back to karaoke: every song at its own speed.
      await tester.runAsync(() => state.setDjMode(false));
      await settle(tester);
      expect(a.tempo, 1);
      expect(backA.tempo, 1);
    });

    testWidgets('Sync matches the other deck’s BPM, at half or double time too', (tester) async {
      await pumpApp(tester);
      await tester.runAsync(() => state.setDjMode(true));
      await settle(tester);
      await loadOn(tester, 0, 0);
      await loadOn(tester, 1, 1);
      final a = state.decks[0], b = state.decks[1];
      a.analysis = const TrackAnalysis(pitchClass: 0, minor: false, bpm: 120);
      b.analysis = const TrackAnalysis(pitchClass: 0, minor: false, bpm: 126);
      await tester.tap(find.byKey(const Key('deck-B-sync')));
      await settle(tester);
      expect(b.tempo, closeTo(0.952, 0.0006));
      expect(b.playingBpm, closeTo(120, 0.1));
      // With deck A sped up, B follows A as it plays now.
      await a.setTempo(1.05);
      expect(await state.syncTempo(1), isTrue);
      expect(b.playingBpm, closeTo(126, 0.1));
      // Half time: 65 BPM against 128 comes up to 64, not 128.
      a.analysis = const TrackAnalysis(pitchClass: 0, minor: false, bpm: 128);
      await a.setTempo(1);
      b.analysis = const TrackAnalysis(pitchClass: 0, minor: false, bpm: 65);
      expect(await state.syncTempo(1), isTrue);
      expect(b.tempo, closeTo(64 / 65, 0.0006));
      // Too far apart for the slider: left as it is.
      b.analysis = const TrackAnalysis(pitchClass: 0, minor: false, bpm: 94);
      final before = b.tempo;
      expect(await state.syncTempo(1), isFalse);
      expect(b.tempo, before);
    });

    testWidgets('hot cues: set where the song is, jump back, clear, and remembered for the song', (tester) async {
      await pumpApp(tester);
      await tester.runAsync(() => state.setDjMode(true));
      await settle(tester);
      final t = await loadOn(tester, 0, 0);
      final a = state.decks[0];
      backA.at(const Duration(seconds: 42));
      await tester.pump();
      await tester.tap(find.byKey(const Key('deck-A-hotcue-1')));
      await settle(tester);
      expect(a.hotCues, {0: const Duration(seconds: 42)});
      backA.at(const Duration(seconds: 90));
      await tester.pump();
      await tester.tap(find.byKey(const Key('deck-A-hotcue-1')));
      await settle(tester);
      expect(backA.seeks.last, const Duration(seconds: 42), reason: 'a set cue jumps there');
      await tester.runAsync(() async {
        await a.hotCue(2);
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      expect(await tester.runAsync(() => db.analysis.hotCues(t.path)), {0: const Duration(seconds: 42), 2: const Duration(seconds: 42)});

      // Right-click clears it.
      await tester.tap(find.byKey(const Key('deck-A-hotcue-3')), buttons: kSecondaryButton);
      await settle(tester);
      expect(a.hotCues.keys, [0]);

      // The song again, on the other deck: its cue is still there.
      await loadOn(tester, 1, 0);
      await settle(tester);
      expect(state.decks[1].hotCues, {0: const Duration(seconds: 42)});
    });

    testWidgets('the DJ screen fits a small 1024 x 700 window', (tester) async {
      await pumpApp(tester);
      tester.view.physicalSize = const Size(1024, 700);
      await tester.runAsync(() => state.setDjMode(true));
      await settle(tester);
      await loadOn(tester, 0, 0);
      await loadOn(tester, 1, 1);
      await settle(tester);
      expect(find.byKey(const Key('deck-B-sync')), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'nothing overflows');
    });

    testWidgets('the deck shows the song’s waveform, made once and kept', (tester) async {
      await pumpApp(tester);
      // Not in karaoke.
      await loadOn(tester, 0, 0);
      expect(state.decks[0].waveform, isNull);
      expect(find.byKey(const Key('deck-A-wave')), findsNothing);
      // DJ mode makes it for the song already loaded.
      await tester.runAsync(() async {
        await state.setDjMode(true);
        await Future<void>.delayed(const Duration(milliseconds: 60));
      });
      await settle(tester);
      expect(state.decks[0].waveform, hasLength(200));
      expect(find.byKey(const Key('deck-A-wave')), findsOneWidget);
      expect(waveformsMade, 1);
      // The same song again: from the database, not made again.
      await loadOn(tester, 1, 0);
      await settle(tester);
      expect(state.decks[1].waveform, hasLength(200));
      expect(waveformsMade, 1);
    });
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
