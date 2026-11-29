import 'dart:convert';
import 'dart:io';

import 'package:eztiger/ticker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('ezticker'));
  tearDown(() => root.deleteSync(recursive: true));

  void write(Object json) =>
      File('${root.path}${Platform.pathSeparator}ticker.json').writeAsStringSync(jsonEncode(json));

  test('no file, or switched off: nothing to show', () {
    expect(readTicker(root.path), isNull);
    write({'on': false, 'items': [{'id': 'a', 'text': 'Hello'}]});
    expect(readTicker(root.path), isNull);
  });

  test('shows live messages only, skipping hidden and expired ones', () {
    final now = DateTime(2026, 11, 29, 21);
    final t = now.millisecondsSinceEpoch / 1000;
    write({
      'on': true,
      'speed': 'fast',
      'items': [
        {'id': 'a', 'text': 'Happy Birthday Sarah!', 'until': t + 3600},
        {'id': 'b', 'text': 'Hidden', 'on': false},
        {'id': 'c', 'text': 'Yesterday', 'until': t - 60},
        {'id': 'd', 'text': '2-for-1 cocktails till 9pm', 'until': null},
        {'id': 'e', 'text': '   '},
      ],
    });
    final f = readTicker(root.path, now)!;
    expect(f.items, ['Happy Birthday Sarah!', '2-for-1 cocktails till 9pm']);
    expect(f.speed, 'fast');
    expect(f.factor, .2);
  });

  test('switched on with nothing live shows nothing; an unknown speed is normal', () {
    write({'on': true, 'items': [{'id': 'b', 'text': 'Hidden', 'on': false}]});
    expect(readTicker(root.path), isNull);
    write({'on': true, 'speed': 'warp', 'items': [{'id': 'a', 'text': 'Quiz at 8'}]});
    expect(readTicker(root.path)!.speed, 'normal');
  });

  testWidgets('the strip draws the label and scrolls', (tester) async {
    const feed = TickerFeed(speed: 'normal', items: ['Kitchen open till 9pm']);
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Align(alignment: Alignment.bottomCenter, child: TickerStrip(feed: feed, screenHeight: 720))),
    ));
    expect(find.text('★ NEWS ★'), findsOneWidget);
    expect(tester.getSize(find.byType(TickerStrip)).height, closeTo(54, .01));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull);
  });
}
