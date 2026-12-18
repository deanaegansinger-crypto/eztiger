import 'dart:math' as math;
import 'dart:typed_data';

import 'package:eztiger_core/eztiger_core.dart' show waveformPerSecond;
import 'package:flutter/material.dart';

import '../player.dart';
import '../theme.dart';
import 'common.dart';

/// The colours of hot cues 1 to 4, on the buttons and on the waveform.
const hotCueColours = [Color(0xFFE5484D), Color(0xFF3DD68C), Color(0xFF5EB1EF), Color(0xFFFFC53D)];

/// DJ mode: the song's waveform across the deck, the part played dimmed,
/// with the hot cues marked. Click it to skip there. Until the waveform has
/// been made (a second or two the first time a song loads) it's a plain bar.
class DjWaveform extends StatelessWidget {
  const DjWaveform({super.key, required this.engine, this.z = 1});
  final KaraokeEngine engine;
  final double z;

  @override
  Widget build(BuildContext context) {
    final e = engine;
    final total = e.duration.inMilliseconds;
    return LayoutBuilder(
      builder: (context, c) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: total <= 0
            ? null
            : (d) => e.seek(Duration(milliseconds: (total * (d.localPosition.dx / c.maxWidth).clamp(0.0, 1.0)).round())),
        child: SizedBox(
          height: 34 * z,
          width: double.infinity,
          child: CustomPaint(
            painter: _WavePainter(
              peaks: e.waveform,
              position: e.position,
              duration: e.duration,
              cues: e.hotCues,
            ),
          ),
        ),
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter({required this.peaks, required this.position, required this.duration, required this.cues});
  final Uint8List? peaks;
  final Duration position, duration;
  final Map<int, Duration> cues;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height, mid = h / 2;
    final total = duration.inMilliseconds;
    final at = total <= 0 ? 0.0 : (position.inMilliseconds / total).clamp(0.0, 1.0);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(3)),
      Paint()..color = const Color(0xFF071818),
    );
    final p = peaks;
    final played = Paint()..color = EzColors.brass.withValues(alpha: 0.45);
    final ahead = Paint()..color = EzColors.cyan;
    if (p == null || p.isEmpty || total <= 0) {
      // No waveform yet: a thin bar, like the karaoke decks'.
      canvas.drawRect(Rect.fromLTWH(0, mid - 1.5, w, 3), Paint()..color = const Color(0xFF0E2A2A));
      canvas.drawRect(Rect.fromLTWH(0, mid - 1.5, w * at, 3), ahead);
    } else {
      // The waveform covers its own length, which can differ a little from
      // the player's: each column shows the loudest moment in its slice of
      // the song.
      final secondsShown = total / 1000;
      final perPx = secondsShown * waveformPerSecond / w;
      for (var x = 0; x < w.floor(); x++) {
        final from = (x * perPx).floor(), to = math.max(from + 1, ((x + 1) * perPx).floor());
        if (from >= p.length) break;
        var peak = 0;
        for (var i = from; i < to && i < p.length; i++) {
          if (p[i] > peak) peak = p[i];
        }
        final bar = math.max(1.0, (peak / 255) * (h - 4) / 2);
        canvas.drawRect(Rect.fromLTRB(x.toDouble(), mid - bar, x + 1.0, mid + bar), x < w * at ? played : ahead);
      }
    }
    // The hot cues.
    for (final e in cues.entries) {
      if (total <= 0) break;
      final x = w * (e.value.inMilliseconds / total).clamp(0.0, 1.0);
      final paint = Paint()..color = hotCueColours[e.key % hotCueColours.length];
      canvas.drawRect(Rect.fromLTWH(x - 0.75, 0, 1.5, h), paint);
      canvas.drawPath(Path()..moveTo(x - 4, 0)..lineTo(x + 4, 0)..lineTo(x, 5)..close(), paint);
    }
    // Where the song is now.
    final x = w * at;
    canvas.drawRect(Rect.fromLTWH(x - 1, 0, 2, h), Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.peaks != peaks || old.position != position || old.duration != duration || old.cues != cues;
}

/// DJ mode, under each deck's waveform: hot cues 1 to 4 (click an empty one
/// to set it where the song is; click a set one to jump there; right-click,
/// or press and hold, to clear it), then the tempo: − slider +, how far from
/// the song's own speed and its BPM now, and SYNC to match the other deck.
class DjDeckControls extends StatelessWidget {
  const DjDeckControls({super.key, required this.engine, required this.index, this.z = 1});
  final KaraokeEngine engine;
  final int index;
  final double z;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final e = engine;
    final name = index == 0 ? 'A' : 'B';
    final loaded = e.current != null;
    final pct = (e.tempo - 1) * 100;
    final bpm = e.playingBpm;
    final small = TextStyle(fontFamily: vfdFont, fontSize: 9 * z, color: EzColors.vfdSub);
    return Row(
      children: [
        for (var i = 0; i < KaraokeEngine.hotCueSlots; i++) _HotCue(engine: e, slot: i, name: name, z: z, enabled: loaded),
        SizedBox(width: 6 * z),
        _Step(
          key: Key('deck-$name-tempo-down'),
          icon: Icons.remove,
          tip: 'Slower (0.1%)',
          z: z,
          onTap: () => e.setTempo(e.tempo - 0.001),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2 * z,
              thumbShape: RoundSliderThumbShape(enabledThumbRadius: 5 * z),
              overlayShape: RoundSliderOverlayShape(overlayRadius: 10 * z),
              activeTrackColor: EzColors.cyan,
              inactiveTrackColor: const Color(0xFF0E2A2A),
              thumbColor: e.tempo == 1 ? EzColors.vfdSub : EzColors.brass,
            ),
            child: Slider(
              key: Key('deck-$name-tempo'),
              min: KaraokeEngine.minTempo,
              max: KaraokeEngine.maxTempo,
              value: e.tempo.clamp(KaraokeEngine.minTempo, KaraokeEngine.maxTempo),
              onChanged: (v) => e.setTempo(v),
            ),
          ),
        ),
        _Step(
          key: Key('deck-$name-tempo-up'),
          icon: Icons.add,
          tip: 'Faster (0.1%)',
          z: z,
          onTap: () => e.setTempo(e.tempo + 0.001),
        ),
        Tooltip(
          message: 'Back to the song’s own speed',
          child: InkWell(
            key: Key('deck-$name-tempo-reset'),
            onTap: () => e.setTempo(1),
            child: SizedBox(
              width: 92 * z,
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: e.tempo == 1 ? '±0.0%' : '${pct > 0 ? '+' : '−'}${pct.abs().toStringAsFixed(1)}%',
                      style: TextStyle(color: e.tempo == 1 ? EzColors.vfdSub : EzColors.brass),
                    ),
                    if (bpm != null) TextSpan(text: '  ${bpm.toStringAsFixed(1)}', style: const TextStyle(color: Colors.white)),
                  ],
                ),
                key: Key('deck-$name-tempo-text'),
                textAlign: TextAlign.center,
                style: small.copyWith(fontSize: 10 * z, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ),
        Tooltip(
          message: 'Match the other deck’s BPM',
          child: InkWell(
            key: Key('deck-$name-sync'),
            onTap: () async {
              final ok = await s.syncTempo(index);
              if (!ok && context.mounted) {
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Sync needs both songs’ BPM (they show once a song has loaded), '
                      'within 16% of each other.',
                    ),
                    duration: Duration(seconds: 3),
                  ),
                );
              }
            },
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: 6 * z, vertical: 2 * z),
              decoration: BoxDecoration(
                border: Border.all(color: EzColors.cyan),
                borderRadius: BorderRadius.circular(3 * z),
              ),
              child: Text('SYNC', style: small.copyWith(color: EzColors.cyan, fontWeight: FontWeight.w800)),
            ),
          ),
        ),
      ],
    );
  }
}

class _HotCue extends StatelessWidget {
  const _HotCue({required this.engine, required this.slot, required this.name, required this.enabled, this.z = 1});
  final KaraokeEngine engine;
  final int slot;
  final String name;
  final bool enabled;
  final double z;

  @override
  Widget build(BuildContext context) {
    final at = engine.hotCues[slot];
    final colour = hotCueColours[slot];
    final set = at != null;
    return Padding(
      padding: EdgeInsets.only(right: 3 * z),
      child: Tooltip(
        message: set
            ? 'Hot cue ${slot + 1} at ${fmt(at)}: click to jump there; right-click to clear'
            : 'Set hot cue ${slot + 1} here',
        child: MenuArea(
          onMenu: (_) => engine.clearHotCue(slot),
          child: InkWell(
            key: Key('deck-$name-hotcue-${slot + 1}'),
            onTap: enabled ? () => engine.hotCue(slot) : null,
            child: Container(
              width: 22 * z,
              height: 18 * z,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: set ? colour : Colors.transparent,
                border: Border.all(color: enabled ? colour : Colors.white24),
                borderRadius: BorderRadius.circular(3 * z),
              ),
              child: Text(
                '${slot + 1}',
                style: TextStyle(
                  fontFamily: vfdFont,
                  fontSize: 10 * z,
                  fontWeight: FontWeight.w800,
                  color: set ? Colors.black : (enabled ? colour : Colors.white24),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  const _Step({super.key, required this.icon, required this.tip, required this.onTap, this.z = 1});
  final IconData icon;
  final String tip;
  final VoidCallback onTap;
  final double z;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tip,
    child: InkWell(
      customBorder: const CircleBorder(),
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.all(2 * z),
        child: Icon(icon, size: 13 * z, color: EzColors.cyan),
      ),
    ),
  );
}
