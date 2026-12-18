import 'dart:typed_data';

import 'package:eztiger_core/eztiger_core.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  late TestLibrary lib;
  late List<int> ids;
  setUp(() async {
    lib = await TestLibrary.create();
    for (final n in ['Toto - Africa', 'Billy Joel - Piano Man', 'Lady Gaga - Shallow']) {
      lib.touch('a/$n.mp3');
    }
    await lib.scan();
    ids = [
      for (final n in ['Toto - Africa', 'Billy Joel - Piano Man', 'Lady Gaga - Shallow'])
        (await lib.track('a/$n.mp3')).id
    ];
  });
  tearDown(() async => lib.dispose());

  test('queue: add, reorder, remove, and mark sung into history', () async {
    final q1 = await lib.db.queue.add(ids[0], singer: 'Dave M.');
    await lib.db.queue.add(ids[1], singer: 'Steph K.');
    final q3 = await lib.db.queue.add(ids[2], singer: 'Rich T.');
    await lib.db.queue.move(q3, 0);
    expect((await lib.db.queue.all()).map((e) => e.singer), ['Rich T.', 'Dave M.', 'Steph K.']);
    await lib.db.queue.markSung(q3, at: DateTime(2026, 11, 4, 20, 51));
    await lib.db.queue.remove(q1);
    var q = await lib.db.queue.all();
    // A sung song stays in the queue, marked played.
    expect(q.map((e) => '${e.position}:${e.singer}:${e.played}'), ['0:Rich T.:true', '1:Steph K.:false']);
    expect(q.first.playedAt, DateTime(2026, 11, 4, 20, 51));
    expect(q.first.lastSung, DateTime(2026, 11, 4, 20, 51));
    await lib.db.queue.clearPlayed();
    q = await lib.db.queue.all();
    expect(q.map((e) => '${e.position}:${e.singer}'), ['0:Steph K.']);
    final h = await lib.db.history.recent();
    expect(h.single.singer, 'Rich T.');
    expect(h.single.track.title, 'Shallow');
    expect(await lib.db.history.singers(), ['Rich T.']);
  });

  test('playlists: create, add, reorder, remove, save the queue', () async {
    final pl = await lib.db.playlists.create('80s Rock Set');
    await lib.db.playlists.add(pl, ids[0]);
    await lib.db.playlists.add(pl, ids[1]);
    await lib.db.playlists.add(pl, ids[2]);
    await lib.db.playlists.move(pl, 2, 0);
    expect((await lib.db.playlists.tracks(pl)).map((t) => t.title), ['Shallow', 'Africa', 'Piano Man']);
    await lib.db.playlists.removeAt(pl, 1);
    expect((await lib.db.playlists.tracks(pl)).map((t) => t.title), ['Shallow', 'Piano Man']);

    await lib.db.queue.add(ids[0]);
    final saved = await lib.db.playlists.create('Friday Night Regulars');
    await lib.db.playlists.addQueue(saved);
    final all = await lib.db.playlists.all();
    expect(all.map((p) => '${p.name}:${p.trackCount}'), ['80s Rock Set:2', 'Friday Night Regulars:1']);
    await lib.db.playlists.delete(pl);
    expect(await lib.db.playlists.all(), hasLength(1));
  });

  test('the same song can appear twice in a playlist', () async {
    final pl = await lib.db.playlists.create('Encores');
    await lib.db.playlists.add(pl, ids[0]);
    await lib.db.playlists.add(pl, ids[0]);
    expect(await lib.db.playlists.tracks(pl), hasLength(2));
  });

  test('playlists: add a block of songs, remove several at once', () async {
    final pl = await lib.db.playlists.create('Block');
    await lib.db.playlists.add(pl, ids[2]);
    await lib.db.playlists.addAll(pl, [ids[0], ids[1], ids[2]]);
    expect((await lib.db.playlists.tracks(pl)).map((t) => t.title), ['Shallow', 'Africa', 'Piano Man', 'Shallow']);
    await lib.db.playlists.removePositions(pl, [0, 2]);
    expect((await lib.db.playlists.tracks(pl)).map((t) => t.title), ['Africa', 'Shallow']);
    await lib.db.playlists.add(pl, ids[1]);
    expect((await lib.db.playlists.tracks(pl)).last.title, 'Piano Man');
  });

  test('a song is found by its folder and file name, wherever the library is', () async {
    final t = await lib.db.tracks.byPathEnding(r'A\toto - AFRICA.mp3');
    expect(t?.title, 'Africa');
    expect((await lib.db.tracks.byPathEnding('a/Billy Joel - Piano Man.mp3'))?.title, 'Piano Man');
    // The whole folder name must match, not just the end of it.
    expect(await lib.db.tracks.byPathEnding('xa/Toto - Africa.mp3'), isNull);
    expect(await lib.db.tracks.byPathEnding('b/Toto - Africa.mp3'), isNull);
    expect(await lib.db.tracks.byPathEnding(''), isNull);
  });

  test('a pasted song list is matched line by line', () async {
    final m = await lib.db.search.matchList('''
1. Africa - Toto
02 - Billy Joel\tPiano Man

• shallow.mp3
Nothing Like This At All
''');
    expect(m.map((e) => '${e.$1} => ${e.$2?.title}'), [
      'Africa - Toto => Africa',
      'Billy Joel - Piano Man => Piano Man',
      'shallow => Shallow',
      'Nothing Like This At All => null',
    ]);
  });

  test('songs drop in at any spot, and blocks move', () async {
    final pl = await lib.db.playlists.create('Order');
    await lib.db.playlists.addAll(pl, [ids[0], ids[1]]);
    await lib.db.playlists.insertAll(pl, [ids[2]], at: 1);
    expect((await lib.db.playlists.tracks(pl)).map((t) => t.title), ['Africa', 'Shallow', 'Piano Man']);
    await lib.db.playlists.moveBlock(pl, [0, 1], 3);
    expect((await lib.db.playlists.tracks(pl)).map((t) => t.title), ['Piano Man', 'Africa', 'Shallow']);
    await lib.db.playlists.moveBlock(pl, [2], 0);
    expect((await lib.db.playlists.tracks(pl)).map((t) => t.title), ['Shallow', 'Piano Man', 'Africa']);

    await lib.db.queue.add(ids[0]);
    await lib.db.queue.add(ids[1]);
    await lib.db.queue.insertAll([ids[2]], at: 0);
    var q = await lib.db.queue.all();
    expect(q.map((e) => e.track.title), ['Shallow', 'Africa', 'Piano Man']);
    expect(q.map((e) => e.position), [0, 1, 2]);
    await lib.db.queue.moveBlock([q[0].id, q[1].id], 3);
    q = await lib.db.queue.all();
    expect(q.map((e) => e.track.title), ['Piano Man', 'Shallow', 'Africa']);
  });

  test('an older database gets the played column when opened', () async {
    final path = p.join(lib.dir.path, 'old.db');
    await (await EztigerDatabase.open(databaseFactoryFfiNoIsolate, path)).close();
    final raw = await databaseFactoryFfiNoIsolate.openDatabase(path);
    await raw.execute('ALTER TABLE queue DROP COLUMN played_at');
    await raw.setVersion(1);
    await raw.close();
    final db = await EztigerDatabase.open(databaseFactoryFfiNoIsolate, path);
    final cols = (await db.db.rawQuery('PRAGMA table_info(queue)')).map((r) => r['name']);
    expect(cols, contains('played_at'));
    await db.close();
  });

  test('key and tempo: saved per song, forgotten when the file changes', () async {
    final t = await lib.track('a/Toto - Africa.mp3');
    expect(await lib.db.analysis.forTrack(t), isNull);
    await lib.db.analysis.save(t, const TrackAnalysis(pitchClass: 11, minor: false, bpm: 92.4));
    final saved = (await lib.db.analysis.forTrack(t))!.result!;
    expect(saved.key, 'B');
    expect(saved.bpm, 92.4);
    // Saved again (a re-analysis) replaces it.
    await lib.db.analysis.save(t, const TrackAnalysis(pitchClass: 9, minor: true, bpm: 93));
    expect((await lib.db.analysis.forTrack(t))!.result!.key, 'Am');
    // A changed file is analysed again.
    lib.touch('a/Toto - Africa.mp3', bytes: 20, mtime: DateTime(2026, 1, 2));
    await lib.scan();
    expect(await lib.db.analysis.forTrack(await lib.track('a/Toto - Africa.mp3')), isNull);
  });

  test('DJ mode: key and tempo for a list of songs at once, leaving out the unknown and the changed', () async {
    final africa = await lib.track('a/Toto - Africa.mp3');
    final piano = await lib.track('a/Billy Joel - Piano Man.mp3');
    final shallow = await lib.track('a/Lady Gaga - Shallow.mp3');
    await lib.db.analysis.save(africa, const TrackAnalysis(pitchClass: 11, minor: false, bpm: 92.4));
    await lib.db.analysis.save(piano, const TrackAnalysis(pitchClass: 0, minor: false, bpm: 179));
    await lib.db.analysis.save(shallow, null); // couldn't tell
    var got = await lib.db.analysis.forTracks([africa, piano, shallow]);
    expect(got.keys, unorderedEquals([africa.path, piano.path]));
    expect(got[africa.path]!.key, 'B');
    expect(got[piano.path]!.bpmRounded, 179);
    // A changed file is left out until it's worked out again.
    lib.touch('a/Billy Joel - Piano Man.mp3', bytes: 20, mtime: DateTime(2026, 1, 2));
    await lib.scan();
    got = await lib.db.analysis.forTracks([africa, await lib.track('a/Billy Joel - Piano Man.mp3'), shallow]);
    expect(got.keys, [africa.path]);
    expect(await lib.db.analysis.forTracks([]), isEmpty);
  });

  test('DJ mode: when each song last played', () async {
    await lib.db.history.log(ids[0], at: DateTime(2026, 12, 1, 21));
    await lib.db.history.log(ids[0], at: DateTime(2026, 12, 12, 22, 30));
    await lib.db.history.log(ids[1], at: DateTime(2026, 11, 3, 20));
    final last = await lib.db.history.lastPlayed([ids[0], ids[1], ids[2]]);
    expect(last, {ids[0]: DateTime(2026, 12, 12, 22, 30), ids[1]: DateTime(2026, 11, 3, 20)});
    expect(await lib.db.history.lastPlayed([]), isEmpty);
  });

  test('DJ mode: a waveform is kept until the file changes', () async {
    final t = await lib.track('a/Lady Gaga - Shallow.mp3');
    expect(await lib.db.analysis.waveform(t), isNull);
    await lib.db.analysis.saveWaveform(t, Uint8List.fromList([0, 128, 255]));
    expect(await lib.db.analysis.waveform(t), [0, 128, 255]);
    // The file changed since (another size).
    await lib.db.db.update('track_waveform', {'size': t.size + 1}, where: 'path = ?', whereArgs: [t.path]);
    expect(await lib.db.analysis.waveform(t), isNull);
  });

  test('DJ mode: hot cues are set, moved and cleared', () async {
    const path = r'C:\music\song.mp3';
    await lib.db.analysis.setHotCue(path, 0, const Duration(seconds: 12));
    await lib.db.analysis.setHotCue(path, 2, const Duration(milliseconds: 61500));
    await lib.db.analysis.setHotCue(path, 0, const Duration(seconds: 14));
    expect(await lib.db.analysis.hotCues(path), {0: const Duration(seconds: 14), 2: const Duration(milliseconds: 61500)});
    await lib.db.analysis.setHotCue(path, 2, null);
    expect(await lib.db.analysis.hotCues(path), {0: const Duration(seconds: 14)});
    expect(await lib.db.analysis.hotCues('other.mp3'), isEmpty);
  });

  test('waveform peaks: the loudest moment is 255, silence 0', () {
    // 1 s of silence then 1 s at half level then a full-scale click, at 100 Hz.
    final pcm = Int16List(250);
    for (var i = 100; i < 200; i++) {
      pcm[i] = i.isEven ? 8000 : -8000;
    }
    pcm[220] = -16000;
    final w = waveformPeaks(pcm, 100, perSecond: 2);
    expect(w, [0, 0, 128, 128, 255]);
  });

  test("key and tempo: a song it couldn't tell is remembered as that", () async {
    final t = await lib.track('a/Lady Gaga - Shallow.mp3');
    await lib.db.analysis.save(t, null);
    final saved = await lib.db.analysis.forTrack(t);
    expect(saved, isNotNull);
    expect(saved!.result, isNull);
  });

  test('an older database gets the key and tempo table when opened', () async {
    final path = p.join(lib.dir.path, 'old2.db');
    await (await EztigerDatabase.open(databaseFactoryFfiNoIsolate, path)).close();
    final raw = await databaseFactoryFfiNoIsolate.openDatabase(path);
    await raw.execute('DROP TABLE track_analysis');
    await raw.setVersion(2);
    await raw.close();
    final db = await EztigerDatabase.open(databaseFactoryFfiNoIsolate, path);
    final tables = (await db.db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")).map((r) => r['name']);
    expect(tables, contains('track_analysis'));
    await db.close();
  });
}
