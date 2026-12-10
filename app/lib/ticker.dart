import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import 'promos.dart' show venuesFolder;

/// The ticker tape: short messages (drinks offers, birthdays, what's on)
/// scrolling across the bottom of the second screen.
///
/// The messages are set in EZTiger Home or EZTiger Bar, where every change
/// needs a 4-digit PIN and is written to an activity log. They are kept in
/// Documents\EZTiger Venues\ticker.json, which Music Bingo, EZTiger Games and
/// EZTiger Pro Karaoke all read, so every big screen shows the same strip.
class TickerFeed {
  const TickerFeed({required this.speed, required this.items});
  final String speed;
  final List<String> items;

  String get key => '$speed|${items.join('\u0001')}';

  /// How far it scrolls each second, as a share of the screen's height.
  double get factor => switch (speed) {
    'slow' => .08,
    'fast' => .2,
    _ => .13,
  };
}

/// What the screen shows now: null when the ticker is switched off or has no
/// live messages (hidden, or past the time they were set to stop).
TickerFeed? readTicker([String? venues, DateTime? now]) {
  final root = venues ?? venuesFolder();
  if (root == null) return null;
  Object? j;
  try {
    j = jsonDecode(File('$root${Platform.pathSeparator}ticker.json').readAsStringSync());
  } catch (_) {
    return null;
  }
  if (j is! Map || j['on'] != true) return null;
  final t = (now ?? DateTime.now()).millisecondsSinceEpoch / 1000;
  final items = <String>[];
  for (final i in (j['items'] is List ? j['items'] as List : const [])) {
    if (i is! Map || i['on'] == false) continue;
    final text = '${i['text'] ?? ''}'.trim();
    final until = i['until'];
    if (text.isEmpty || (until is num && until > 0 && until <= t)) continue;
    items.add(text.length > 120 ? text.substring(0, 120) : text);
  }
  if (items.isEmpty) return null;
  final s = j['speed'];
  return TickerFeed(speed: s == 'slow' || s == 'fast' ? s as String : 'normal', items: items);
}

/// The strip itself: a "★ NEWS ★" label and the messages looping right to
/// left at a steady speed, in the same look as the other apps' screens.
class TickerStrip extends StatefulWidget {
  const TickerStrip({super.key, required this.feed, required this.screenHeight});
  final TickerFeed feed;

  /// The whole screen's height: the strip, its text and its speed scale with it.
  final double screenHeight;

  @override
  State<TickerStrip> createState() => _TickerStripState();
}

class _TickerStripState extends State<TickerStrip> with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  final ValueNotifier<double> _x = ValueNotifier(0);
  Duration _last = Duration.zero;
  TextPainter? _cycle;
  String _cycleKey = '';

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick)..start();
  }

  void _tick(Duration elapsed) {
    final dt = ((elapsed - _last).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _last = elapsed;
    final w = _cycle?.width ?? 0;
    if (w <= 0) return;
    var x = _x.value - widget.screenHeight * widget.feed.factor * dt;
    if (x <= -w) x += w;
    _x.value = x;
  }

  /// One pass of every message, each followed by a gold star; drawn repeatedly to fill the strip.
  TextPainter _painter(double fontSize) {
    final key = '${widget.feed.items.join('\u0001')}|$fontSize';
    if (key == _cycleKey && _cycle != null) return _cycle!;
    _cycleKey = key;
    _cycle?.dispose();
    final text = TextStyle(fontSize: fontSize, fontWeight: FontWeight.w700, color: const Color(0xFFFFF7E8), fontFamily: 'Segoe UI');
    final star = text.copyWith(color: const Color(0xFFE8B34A));
    const gap = '  ';
    _cycle = TextPainter(
      textDirection: TextDirection.ltr,
      maxLines: 1,
      text: TextSpan(children: [
        for (final m in widget.feed.items) ...[TextSpan(text: '$gap$m$gap', style: text), TextSpan(text: '★', style: star)],
      ]),
    )..layout();
    if (_x.value < -_cycle!.width) _x.value = 0;
    return _cycle!;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _cycle?.dispose();
    _x.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sh = widget.screenHeight;
    final cycle = _painter(sh * .04);
    return SizedBox(
      height: sh * .075,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xF01A0D06), Color(0xF70C0603)],
          ),
          border: Border(top: BorderSide(color: const Color(0xFFF57C1F), width: sh * .0035)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ClipPath(
              clipper: _Slant(),
              child: Container(
                alignment: Alignment.center,
                padding: EdgeInsets.only(left: sh * .039, right: sh * .06),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFFFFB35C), Color(0xFFF57C1F)],
                  ),
                ),
                child: Text(
                  '★ NEWS ★',
                  style: TextStyle(
                    fontSize: sh * .03,
                    fontWeight: FontWeight.w900,
                    fontStyle: FontStyle.italic,
                    letterSpacing: sh * .003,
                    color: const Color(0xFF1A0D02),
                  ),
                ),
              ),
            ),
            Expanded(
              child: ClipRect(child: CustomPaint(painter: _StripPainter(cycle, _x))),
            ),
          ],
        ),
      ),
    );
  }
}

class _Slant extends CustomClipper<Path> {
  @override
  Path getClip(Size s) => Path()
    ..moveTo(0, 0)
    ..lineTo(s.width, 0)
    ..lineTo(s.width * .88, s.height)
    ..lineTo(0, s.height)
    ..close();

  @override
  bool shouldReclip(_Slant old) => false;
}

class _StripPainter extends CustomPainter {
  _StripPainter(this.cycle, this.x) : super(repaint: x);
  final TextPainter cycle;
  final ValueNotifier<double> x;

  @override
  void paint(Canvas canvas, Size size) {
    final w = cycle.width;
    if (w <= 0) return;
    final y = (size.height - cycle.height) / 2;
    for (var at = x.value; at < size.width; at += w) {
      cycle.paint(canvas, Offset(at, y));
    }
  }

  @override
  bool shouldRepaint(_StripPainter old) => !identical(old.cycle, cycle);
}
