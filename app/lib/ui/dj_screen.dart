import 'package:flutter/material.dart';

import '../preview.dart';
import '../theme.dart';
import 'common.dart';
import 'pro_sound.dart';
import 'rack.dart';
import 'twin_decks.dart';

/// EZTiger Pro's DJ mode (on the PC), for music nights without karaoke:
/// the two decks big across the top with the crossfade, volume and sound
/// under them; the library full height on the left with BPM, key, length
/// and when each song last played; and Up next with the picture on the
/// right ([stage]). The song waiting on the other deck can be heard in
/// headphones first.
class DjScreen extends StatelessWidget {
  const DjScreen({super.key, required this.stage});

  /// The right-hand side: Up next, and the picture going to the screens.
  final Widget stage;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('dj-screen'),
      color: context.ez.panel,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const BrandRow(),
          const SizedBox(height: 8),
          const TwinDecks(scale: 1.4),
          const SizedBox(height: 6),
          const _MixControls(),
          const SizedBox(height: 8),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ListText(child: LibraryTabs()),
                      SizedBox(height: 8),
                      ListText(key: Key('search-box'), child: SearchBox()),
                      SizedBox(height: 6),
                      Expanded(child: ListText(child: ResultsTable())),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  flex: 2,
                  child: ClipRRect(borderRadius: BorderRadius.circular(8), child: stage),
                ),
              ],
            ),
          ),
          const StatusLine(),
        ],
      ),
    );
  }
}

/// The crossfade, the volume, the Pro sound options and the headphones
/// output, in a row on a wide screen and stacked on a narrower one.
class _MixControls extends StatelessWidget {
  const _MixControls();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        if (c.maxWidth >= 1000) {
          return const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: CrossfadeRow()),
                  SizedBox(width: 16),
                  Expanded(flex: 2, child: VolumeRow()),
                ],
              ),
              Row(
                children: [
                  Expanded(child: ProSoundRow()),
                  SizedBox(width: 16),
                  CueOutput(),
                ],
              ),
            ],
          );
        }
        return const Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CrossfadeRow(),
            Row(
              children: [
                Expanded(child: VolumeRow()),
                SizedBox(width: 12),
                CueOutput(),
              ],
            ),
            ProSoundRow(),
          ],
        );
      },
    );
  }
}

/// Where the headphones cue plays: the preview output (the same one the
/// show planner uses). Nothing when there's no preview player.
class CueOutput extends StatefulWidget {
  const CueOutput({super.key});
  @override
  State<CueOutput> createState() => _CueOutputState();
}

class _CueOutputState extends State<CueOutput> {
  List<PreviewDevice> devices = const [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final d = await AppScope.of(context).previewDevices();
      if (mounted) setState(() => devices = d);
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    if (s.preview == null) return const SizedBox.shrink();
    return Tooltip(
      message: 'Headphones: where the 🎧 on the waiting deck plays, while the room hears the deck on air',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.headphones, size: 18, color: EzColors.cyan),
          const SizedBox(width: 6),
          DropdownButton<String>(
            key: const Key('dj-cue-output'),
            isDense: true,
            underline: const SizedBox.shrink(),
            hint: const Text('Headphones', style: TextStyle(fontSize: 12)),
            value: devices.any((d) => d.id == s.previewDevice) ? s.previewDevice : null,
            items: [
              for (final d in devices)
                DropdownMenuItem(
                  value: d.id,
                  child: SizedBox(
                    width: 180,
                    child: Text(d.name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12)),
                  ),
                ),
            ],
            onChanged: (id) {
              if (id != null) s.setPreviewDevice(id);
            },
          ),
        ],
      ),
    );
  }
}
