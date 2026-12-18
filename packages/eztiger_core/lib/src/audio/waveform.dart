import 'dart:math' as math;
import 'dart:typed_data';

/// A song's waveform for DJ mode's decks: how loud each moment is, as one
/// byte (0 silent – 255 the loudest moment of the song) for every
/// 1/[waveformPerSecond] of a second.
const int waveformPerSecond = 20;

/// The waveform of mono 16-bit audio at [sampleRate]: the loudest sample in
/// each 1/[perSecond] of a second, scaled so the song's loudest moment is
/// 255. Silence stays 0.
Uint8List waveformPeaks(Int16List pcm, int sampleRate, {int perSecond = waveformPerSecond}) {
  final step = math.max(1, sampleRate ~/ perSecond);
  final n = (pcm.length + step - 1) ~/ step;
  final raw = Int32List(n);
  var loudest = 0;
  for (var b = 0; b < n; b++) {
    final end = math.min(pcm.length, (b + 1) * step);
    var peak = 0;
    for (var i = b * step; i < end; i++) {
      final v = pcm[i].abs();
      if (v > peak) peak = v;
    }
    raw[b] = peak;
    if (peak > loudest) loudest = peak;
  }
  final out = Uint8List(n);
  if (loudest == 0) return out;
  for (var b = 0; b < n; b++) {
    out[b] = (raw[b] * 255 / loudest).round();
  }
  return out;
}
