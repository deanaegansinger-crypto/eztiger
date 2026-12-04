import 'dart:convert';
import 'dart:io';

import 'package:eztiger/promos.dart';
import 'package:eztiger/ui/interval_check.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  setUp(() => root = Directory.systemTemp.createTempSync('ezinterval'));
  tearDown(() => root.deleteSync(recursive: true));

  void write(String rel, Object json) {
    final f = File('${root.path}${Platform.pathSeparator}$rel')..createSync(recursive: true);
    f.writeAsStringSync(jsonEncode(json));
  }

  Map<String, dynamic> promosJson() =>
      jsonDecode(File('${root.path}${Platform.pathSeparator}_promos${Platform.pathSeparator}promos.json').readAsStringSync())
          as Map<String, dynamic>;

  void setUpSlides({bool on = true}) {
    write('_promos/promos.json', {
      'on': on, 'seconds': 8, 'mix': 'turns',
      'slides': [
        {'id': 'a', 'kind': 'text', 'on': true, 'top': 'Happy Hour', 'main': '2 for 1 Cocktails', 'theme': 'cocktails'},
        {'id': 'b', 'kind': 'text', 'on': false, 'main': 'Pizza Night', 'theme': 'food'},
      ],
    });
    write('ticker.json', {'on': true, 'items': [{'id': 't', 'text': 'Happy Birthday Sarah!'}]});
  }

  test('lists every slide, shown or hidden, and saves a choice for every app', () {
    setUpSlides();
    final list = readPromoList(root.path);
    expect(list.on, isTrue);
    expect(list.slides.map((s) => s['id']), ['a', 'b']);
    expect(savePromoChoice(id: 'a', shown: false, venues: root.path), isTrue);
    expect(savePromoChoice(id: 'b', shown: true, venues: root.path), isTrue);
    final j = promosJson();
    expect((j['slides'] as List).map((s) => s['on']), [false, true]);
    expect(j['seconds'], 8); // everything else kept
    expect(readPromos(root.path).slides.map((s) => s.id), ['b']);
  });

  testWidgets('the pop-up shows the slides and ticker, and Start returns true', (tester) async {
    setUpSlides();
    bool? result;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => result = await showDialog<bool>(
              context: context,
              builder: (_) => IntervalCheck(venues: root.path),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('interval-check')), findsOneWidget);
    expect(find.text('SLIDESHOW (1 OF 2 SHOWING)'), findsOneWidget);
    expect(find.text('Happy Birthday Sarah!'), findsOneWidget);
    // hide the cocktails slide
    await tester.tap(find.byKey(const Key('interval-slide-a')));
    await tester.pumpAndSettle();
    expect(find.text('SLIDESHOW (0 OF 2 SHOWING)'), findsOneWidget);
    expect((promosJson()['slides'] as List).first['on'], isFalse);
    await tester.tap(find.byKey(const Key('interval-start')));
    await tester.pumpAndSettle();
    expect(result, isTrue);
  });

  testWidgets('promos switched off: the pop-up offers to switch them on', (tester) async {
    setUpSlides(on: false);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: IntervalCheck(venues: root.path))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('interval-promos-on')));
    await tester.pumpAndSettle();
    expect(promosJson()['on'], isTrue);
    expect(find.byKey(const Key('interval-promos-on')), findsNothing);
  });
}
