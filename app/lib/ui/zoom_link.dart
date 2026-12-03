import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../platform.dart';
import '../theme.dart';

/// Zoom Entertainments' downloadable karaoke albums: our recommended place to
/// buy new songs and keep the collection up to date.
const zoomAlbumsUrl = 'https://zoom-entertainments.co.uk/downloadable-karaoke-albums';

/// Opens [url] in the default web browser. Returns false if it couldn't.
Future<bool> openWebLink(String url) async {
  try {
    if (Platform.isAndroid) {
      return await const MethodChannel('eztiger/storage').invokeMethod<bool>('openUrl', {'url': url}) ?? false;
    }
    if (Platform.isWindows) {
      // The shell's own URL handler: no console window, no quoting trouble with "&".
      await Process.run('rundll32', ['url.dll,FileProtocolHandler', url]);
      return true;
    }
    final r = await Process.run(Platform.isMacOS ? 'open' : 'xdg-open', [url]);
    return r.exitCode == 0;
  } catch (_) {
    return false;
  }
}

/// Opens Zoom's downloadable albums page, or shows the address if no browser
/// could be opened.
Future<void> openZoomAlbums(BuildContext context) async {
  if (await openWebLink(zoomAlbumsUrl) || !context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    const SnackBar(content: Text('Couldn\'t open a web browser. The address is $zoomAlbumsUrl')),
  );
}

/// "ZOOM KARAOKE" in Zoom's yellow on black, standing in for their logo.
class ZoomBadge extends StatelessWidget {
  const ZoomBadge({super.key, this.size = 10});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.symmetric(horizontal: size * 0.6, vertical: size * 0.2),
    decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.circular(4)),
    child: Text(
      'ZOOM KARAOKE',
      style: TextStyle(fontSize: size, fontWeight: FontWeight.w900, color: const Color(0xFFF5C400), letterSpacing: 1),
    ),
  );
}

/// A slim strip under the library: "Keeping your collection up to date",
/// with a link to Zoom's downloadable albums.
class ZoomAlbumsLink extends StatelessWidget {
  const ZoomAlbumsLink({super.key});
  @override
  Widget build(BuildContext context) => Tooltip(
    message: 'Opens $zoomAlbumsUrl in your web browser',
    child: InkWell(
      key: const Key('zoom-albums'),
      onTap: () => openZoomAlbums(context),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 6, vertical: touchUi ? 8 : 4),
        child: Row(
          children: [
            const ZoomBadge(),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Keeping your collection up to date? New karaoke albums from Zoom',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: context.ez.textDim),
              ),
            ),
            const SizedBox(width: 4),
            Icon(Icons.open_in_new, size: 14, color: EzColors.brass),
          ],
        ),
      ),
    ),
  );
}
