import 'package:flutter/material.dart';

import '../promos.dart';
import '../theme.dart';
import '../ticker.dart';

/// Before an interval's adverts reach the second screen, the host sees every
/// promo slide and ticker message that will run, hides any that are wrong for
/// tonight, then starts the interval. The same check as in Music Bingo,
/// EZTiger Games and EZTiger Music, on the same shared slides.
///
/// Returns true when the host starts the interval.
Future<bool> showIntervalCheck(BuildContext context, {String? venues}) async =>
    await showDialog<bool>(context: context, builder: (_) => IntervalCheck(venues: venues)) ?? false;

class IntervalCheck extends StatefulWidget {
  const IntervalCheck({super.key, this.venues});

  /// The venues folder (tests); the usual Documents\EZTiger Venues when null.
  final String? venues;

  @override
  State<IntervalCheck> createState() => _IntervalCheckState();
}

class _IntervalCheckState extends State<IntervalCheck> {
  bool _on = false;
  List<Map<String, dynamic>> _slides = const [];
  String _folder = '';
  TickerFeed? _ticker;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    final p = readPromoList(widget.venues);
    _on = p.on;
    _slides = p.slides;
    _folder = p.folder;
    _ticker = readTicker(widget.venues);
  }

  void _show(Map<String, dynamic> s, bool shown) {
    savePromoChoice(id: '${s['id']}', shown: shown, venues: widget.venues);
    setState(_load);
  }

  @override
  Widget build(BuildContext context) {
    final shown = _slides.where((s) => s['on'] != false).length;
    final head = TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 1.2, color: EzColors.brass);
    return AlertDialog(
      key: const Key('interval-check'),
      title: const Text('Interval: check the adverts'),
      content: SizedBox(
        width: 760,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('These go on the second screen during the interval. Untick anything that is wrong for tonight, '
                  'then start the interval. During the show the screen stays on the lyrics and "up next".'),
              if (!_on) ...[
                const SizedBox(height: 10),
                CheckboxListTile(
                  key: const Key('interval-promos-on'),
                  contentPadding: EdgeInsets.zero,
                  value: false,
                  title: const Text('Promo slides are switched off: switch them on for the interval'),
                  onChanged: (_) {
                    savePromoChoice(promosOn: true, venues: widget.venues);
                    setState(_load);
                  },
                ),
              ],
              const SizedBox(height: 14),
              Text('SLIDESHOW ($shown OF ${_slides.length} SHOWING)', style: head),
              const SizedBox(height: 8),
              if (_slides.isEmpty)
                const Text('No promo slides yet. Add them in ☰ Menu → Venue branding & promos, or in EZTiger Home.')
              else
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [for (final s in _slides) _card(s)],
                ),
              const SizedBox(height: 16),
              Text('TICKER TAPE', style: head),
              const SizedBox(height: 8),
              if (_ticker == null)
                const Text('No ticker messages on at the moment.')
              else ...[
                for (final m in _ticker!.items)
                  Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(color: Colors.white10, borderRadius: BorderRadius.circular(8)),
                    child: Text(m),
                  ),
                const Text('Ticker messages are changed in EZTiger Home or EZTiger Bar (with a PIN).',
                    style: TextStyle(fontSize: 12)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(key: const Key('interval-not-now'), onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
        FilledButton.icon(
          key: const Key('interval-start'),
          autofocus: true,
          onPressed: () => Navigator.pop(context, true),
          icon: const Icon(Icons.play_arrow),
          label: const Text('Start the interval'),
        ),
      ],
    );
  }

  Widget _card(Map<String, dynamic> s) {
    final on = s['on'] != false;
    final slide = PromoSlide.fromJson({...s, 'on': true});
    final label = '${s['main'] ?? ''}'.trim();
    return SizedBox(
      width: 200,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Opacity(
            opacity: on ? 1 : .35,
            child: Container(
              width: 200,
              height: 112.5,
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                border: Border.all(color: on ? Colors.green : Colors.grey, width: 2),
                borderRadius: BorderRadius.circular(8),
              ),
              child: slide == null ? const ColoredBox(color: Colors.black) : PromoSlideView(slide: slide, folder: _folder),
            ),
          ),
          CheckboxListTile(
            key: Key('interval-slide-${s['id']}'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: on,
            title: Text(on ? 'Show${label.isEmpty ? '' : ': $label'}' : 'Hidden', maxLines: 2, overflow: TextOverflow.ellipsis),
            onChanged: (v) => _show(s, v ?? false),
          ),
        ],
      ),
    );
  }
}
