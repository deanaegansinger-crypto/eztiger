/// Which edition this build is: EZTiger Basic or EZTiger Pro. Both are built
/// from the same code, so every fix reaches both; Pro switches on the extra
/// features. Build Pro with `--dart-define=EZ_EDITION=pro`.
library;

import 'platform.dart';

const bool _builtAsPro = String.fromEnvironment('EZ_EDITION') == 'pro';

/// This is the Pro build (the trial, or licensed). The Android singer app is
/// always one app with the Pro singing features, however it was built.
bool get builtAsPro => _builtAsPro || singerApp;

/// True while the Pro features are on: the Pro build on its trial or with a
/// licence key. (Tests switch it on to try the Pro features.)
bool isPro = builtAsPro;

/// The app's name, as shown in the title bar and the Read me.
String get editionName => isPro ? 'EZTiger Pro Karaoke' : 'EZTiger Basic';

/// True while Pro's DJ mode is on (kept up to date by AppState): the list of
/// songs to play is "Up next".
bool djModeOn = false;

/// What the list of songs to sing tonight is called: "the queue" in Basic,
/// "Tonight's playlist" in Pro (Dean's word for it), "Up next" in DJ mode.
String get queueTitle => djModeOn ? 'Up next' : (isPro ? "Tonight's playlist" : 'Queue');

/// The same, inside a sentence: "add to the queue" / "add to Tonight's playlist".
String get theQueue => djModeOn ? 'Up next' : (isPro ? "Tonight's playlist" : 'the queue');

/// Rewrites a Basic sentence about the queue for Pro.
String queueWords(String s) => !isPro
    ? s
    : s
          .replaceAll('the queue', theQueue)
          .replaceAll('The queue', queueTitle)
          .replaceAll('queued song', 'song in $theQueue')
          .replaceAll('Add to queue', 'Add to $theQueue')
          .replaceAll('queue', theQueue);
