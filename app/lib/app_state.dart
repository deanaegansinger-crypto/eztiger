import 'dart:async';
import 'dart:convert';
import 'dart:io' show Directory, File, HttpClient, HttpException, Platform, Process, ProcessStartMode, SocketException;
import 'dart:isolate';

import 'package:eztiger_core/eztiger_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show FocusNode;
import 'package:path/path.dart' as p;

import 'edition.dart';
import 'local_address.dart';
import 'platform.dart';
import 'player.dart';
import 'playlist_transfer.dart';
import 'preview.dart';
import 'request_page.dart';
import 'show_plan.dart';
import 'song_requests.dart';
import 'sync.dart';
import 'venue.dart';
import 'vocal_remover.dart';
import 'ui/common.dart' show SongDrag;

enum PlayMode { single, autoplay }

enum ResultsView { search, playlist, history }

/// Everything the screens show, and every action they can take.
class AppState extends ChangeNotifier {
  /// [deckB] is the second player for Pro's 2-deck mode.
  /// [analyseMedia] works out a song's key and tempo from its file (the
  /// real one decodes it through libmpv, see [analyseInBackground]); without
  /// it the players show no key or tempo.
  /// [waveformMedia] makes a song's waveform for DJ mode's decks (the real
  /// one is [waveformInBackground]); without it the decks show none.
  AppState(this.db, KaraokeEngine deckA, {KaraokeEngine? deckB, this.analyseMedia, this.waveformMedia})
    : decks = [deckA, ?deckB] {
    for (final d in decks) {
      d.onFinished = () {
        if (identical(d, engine)) _onTrackFinished();
      };
      void onChange() {
        // Each song's length, heard as it plays, for the show planner.
        final now = d.current;
        // (Once it has played a little, so the length is this song's.)
        if (now != null && d.position > const Duration(seconds: 2) && d.duration > Duration.zero &&
            songLengths[now.path] != d.duration) {
          rememberLength(now.path, d.duration);
        }
        if (!identical(d, engine)) return;
        _watchForCrossfade();
        _rememberLoaded();
      }

      _deckListeners.add(onChange);
      d.keyShiftFor = (t) => isPro ? keyShifts[t.path] ?? 0 : 0;
      d.instrumentalFor = (t) => isPro ? vocalRemoved[t.path] : null;
      d.onKeyShift = _rememberKey;
      if (analyseMedia != null) d.analyse = (t, media) => keyAndTempo(t, media, d.tempDir);
      // DJ mode's waveform and hot cues (none in karaoke).
      d.waveformOf = (t, media) async => djOn ? songWaveform(t, media, d.tempDir) : null;
      d.hotCuesFor = (t) async => djOn ? db.analysis.hotCues(t.path) : <int, Duration>{};
      d.onHotCue = (t, slot, at) => unawaited(db.analysis.setHotCue(t.path, slot, at).catchError((_) {}));
      d.addListener(onChange);
    }
  }

  final EztigerDatabase db;

  /// The players: one, or two for the 2-deck mode.
  final List<KaraokeEngine> decks;
  final List<VoidCallback> _deckListeners = [];
  int _live = 0;

  /// The player on the screen and in the speakers.
  KaraokeEngine get engine => decks[_live];

  /// 0 for deck A, 1 for deck B.
  int get liveDeck => _live;

  /// 2-deck mode: the queue feeds the two players in turn. While one plays,
  /// the next song waits cued on the other, and a crossfade overlaps them.
  bool twoDecks = false;
  bool get canTwoDecks => decks.length > 1 && isPro;

  /// EZTiger Pro on the PC: DJ mode, for music nights without karaoke. The
  /// decks go across the top, bigger, with the crossfade between them; the
  /// library shows BPM, key, length and when each song last played;
  /// Tonight's playlist becomes Up next; and the song waiting on the other
  /// deck can be heard in headphones first. Remembered.
  bool djMode = false;
  bool get canDj => canTwoDecks && !touchUi;

  /// DJ mode is on (and allowed: the Pro features are on, on the PC).
  bool get djOn => djMode && canDj;

  /// Set when turning DJ mode on switched 2 decks on, so turning it off
  /// puts karaoke back with one deck.
  bool _djTurnedDecksOn = false;

  Future<void> setDjMode(bool v) async {
    if (!canDj || v == djMode) return;
    djMode = v;
    if (v) {
      stageView = false;
      applyOrientation();
    }
    notifyListeners();
    if (v && !twoDecks) {
      _djTurnedDecksOn = true;
      await setTwoDecks(true);
    } else if (!v && _djTurnedDecksOn) {
      _djTurnedDecksOn = false;
      await setTwoDecks(false);
    }
    for (final d in decks) {
      // Karaoke plays every song at its own speed; DJ mode shows the songs
      // already loaded with their waveforms.
      if (!v) await d.setTempo(1);
      if (v) unawaited(d.loadDjExtras());
    }
    await refreshResults();
  }

  /// DJ mode's Sync: sets [deck]'s tempo so its song plays at the same BPM
  /// as the other deck's (or at half or double it, whichever is nearest its
  /// own speed). Does nothing until both songs' BPM are known, or when the
  /// match is beyond the tempo slider's ±16%.
  Future<bool> syncTempo(int deck) async {
    if (decks.length < 2) return false;
    final mine = decks[deck], other = decks[1 - deck];
    final own = mine.analysis?.bpm, target = other.playingBpm;
    if (own == null || target == null || own <= 0) return false;
    var best = 0.0;
    for (final m in const [0.5, 1.0, 2.0]) {
      final r = target * m / own;
      if (best == 0 || (r - 1).abs() < (best - 1).abs()) best = r;
    }
    if (best < KaraokeEngine.minTempo - 0.0005 || best > KaraokeEngine.maxTempo + 0.0005) return false;
    await mine.setTempo(best);
    return true;
  }

  /// The BPM, Key, Length and Last played columns (any song list): the key
  /// and BPM of each song already worked out (by path), and when each last
  /// played (by track id), for the songs in the list and in the queue.
  Map<String, TrackAnalysis> songAnalysis = {};
  Map<int, DateTime> lastPlayed = {};

  /// The search list sorted by one of those columns ('bpm', 'key',
  /// 'length' or 'played'), or null for the usual sort. [columnSortDown]
  /// turns it round. Not saved; a playlist keeps its own order.
  String? columnSort;
  bool columnSortDown = false;
  static const sortableColumns = {'bpm', 'key', 'length', 'played'};

  /// A click on a column heading: sorts by it, then the other way round,
  /// then back to the usual sort.
  Future<void> sortByColumn(String id) async {
    if (!sortableColumns.contains(id)) return;
    if (columnSort != id) {
      columnSort = id;
      columnSortDown = false;
    } else if (!columnSortDown) {
      columnSortDown = true;
    } else {
      columnSort = null;
    }
    await refreshResults();
  }

  Future<void> _loadSongColumns(List<Track> tracks) async {
    if (tracks.isEmpty) return;
    try {
      songAnalysis.addAll(await db.analysis.forTracks(tracks));
      lastPlayed.addAll(await db.history.lastPlayed([for (final t in tracks) t.id]));
    } catch (_) {
      // The columns just stay blank.
    }
  }

  void _sortByColumn() {
    final by = columnSort;
    if (by == null || view == ResultsView.playlist) return;
    // Songs with nothing to sort by go last, whichever way round.
    num? valueOf(Track t) => switch (by) {
      'bpm' => songAnalysis[t.path]?.bpm,
      'key' => switch (songAnalysis[t.path]) { final a? => a.pitchClass * 2 + (a.minor ? 1 : 0), _ => null },
      'length' => lengthOfPath(t.path)?.inMilliseconds,
      // Last played: longest ago first (never played before anything).
      _ => switch (lastPlayed[t.id]) { final d? => d.millisecondsSinceEpoch, _ => 0 },
    };
    final sorted = [...results]..sort((a, b) {
      final x = valueOf(a.primary), y = valueOf(b.primary);
      if (x == null || y == null) return x == null ? (y == null ? 0 : 1) : -1;
      return columnSortDown ? y.compareTo(x) : x.compareTo(y);
    });
    results = sorted;
  }

  /// In 2-deck mode, the deck that isn't playing, where the next song waits.
  KaraokeEngine? get standby => twoDecks && canTwoDecks ? decks[1 - _live] : null;

  /// The queue entry cued on [standby].
  int? standbyQueueId;

  /// Set while the last song fades out on the other deck.
  bool _oldFading = false;
  Future<void> _standbyChain = Future.value();
  late final LibraryScanner scanner = LibraryScanner(db);

  // Settings (top of the rack).
  bool dark = true;

  /// The look of the app (an EzSkin id), picked in ☰ Menu → Skin.
  String skin = 'classic';
  PlayMode mode = PlayMode.single;
  bool crossfade = false;

  /// Text size for the song lists (queue, search results, library and
  /// playlists): 1 is normal. The player and karaoke screen don't change.
  double textScale = 1.0;

  /// The stage view, for performing: big lyrics, big buttons, what's next.
  /// It comes back on at start-up if it was on, ready for the gig.
  bool stageView = false;

  /// In the stage view: the lyrics on the right and the buttons on the
  /// left, instead of the other way round.
  bool stageLyricsRight = false;

  /// The singer app: the tablet turns upright in the Stage view, with the
  /// decks and Up next in the top half and the lyrics filling the bottom.
  bool stagePortrait = false;

  /// Turns the tablet: true for upright (the portrait Stage view), false
  /// for landscape. Set by the Android app; nothing on Windows.
  void Function(bool portrait)? onOrientation;

  /// Asks for the orientation the screen should be in now.
  void applyOrientation() => onOrientation?.call(stageView && stagePortrait);

  void setStagePortrait(bool v) {
    stagePortrait = v;
    applyOrientation();
    notifyListeners();
  }

  /// Up next counts down to this many songs before the Stage view warns
  /// that Tonight's playlist is running out.
  static const lowSongsWarning = 2;

  /// Rescan the library each time EZtiger starts. Off: rescan by hand with
  /// 🔄 Rescan when songs have been added or renamed.
  bool rescanOnStart = false;

  /// Song table columns: widths changed by dragging ("table.column" →
  /// weight) and columns hidden.
  Map<String, double> columnWeights = {};
  Set<String> hiddenColumns = {};

  /// The audience songbook: its heading, where it is online (for the QR
  /// code), and a fingerprint of the song list last saved, to tell when the
  /// library has changed since.
  String songbookTitle = '';
  String songbookUrl = '';
  String songbookSaved = '';

  /// True when songs were added, removed or retitled since the songbook was
  /// last saved (false if it was never saved).
  bool songbookOutOfDate = false;

  /// The Library / Playlists box is folded away, for more room for the songs.
  bool libraryCollapsed = false;

  /// Pro: a double-click on a song in the list adds it to Tonight's
  /// playlist, instead of loading it into the player.
  bool doubleClickToQueue = false;

  void setDoubleClickToQueue(bool v) {
    doubleClickToQueue = v;
    notifyListeners();
  }

  /// A song with other versions (×5), picked in the search, opens its discs
  /// under it. ☰ Menu → Versions: 'all' (Now, Next and Bottom on each disc),
  /// just one of 'now' / 'next' / 'bottom' (a click on the disc does it), or
  /// 'off'. Remembered.
  String discChoice = 'all';
  static const discChoices = {'all': 'All', 'now': 'Now', 'next': 'Next', 'bottom': 'Bottom', 'off': 'Off'};

  bool get showDiscChoices => discChoice != 'off';

  /// The search list: 'songbook' (the usual: bigger rows, title over artist,
  /// a tile for each collection that has the song) or 'list' (one line a
  /// song, more on the screen). Remembered.
  String searchStyle = defaultSearchStyle;

  /// The view a new EZTiger starts in; the older tests use 'list'.
  static String defaultSearchStyle = 'songbook';

  void setSearchStyle(String v) {
    if (v != 'list' && v != 'songbook') return;
    searchStyle = v;
    notifyListeners();
  }

  void setDiscChoice(String v) {
    if (!discChoices.containsKey(v)) return;
    discChoice = v;
    notifyListeners();
  }

  /// The search box, so a key can jump to it.
  final searchFocus = FocusNode(debugLabel: 'search');

  /// Pro: puts [tracks] in Tonight's playlist as the next songs to sing,
  /// ahead of whatever was waiting.
  Future<void> enqueueNext(List<Track> tracks) async {
    if (tracks.isEmpty) return;
    final up = upNext;
    final at = up == null ? queue.length : queue.indexOf(up);
    await db.queue.insertAll(tracks.map((t) => t.id), at: at < 0 ? queue.length : at);
    await _reloadQueue();
    if (standby != null && engine.playing) await _cueStandby();
  }

  /// Pro: the search box is in use, so the controls under the player fold
  /// away to give the results more room. Not saved.
  bool searching = false;

  void setSearching(bool v) {
    if (searching == v) return;
    searching = v;
    notifyListeners();
  }

  /// Pro: the 🔒 screen lock is offered (☰ Menu → Screen lock button).
  bool lockEnabled = true;

  /// The singer app: the songbook (every song on the tablet, by artist,
  /// folder or title) is open in the lyrics' place. It closes when a song
  /// starts. Not saved.
  bool singerSongbook = false;

  void setSingerSongbook(bool v) {
    if (singerSongbook == v) return;
    singerSongbook = v;
    notifyListeners();
  }

  /// Pro: the screen is locked, so a bump on the mic stand can't stop or
  /// skip a song. Press and hold the lock to unlock. Not saved: EZTiger
  /// always starts unlocked.
  bool locked = false;

  void setLockEnabled(bool v) {
    lockEnabled = v;
    if (!v) locked = false;
    notifyListeners();
  }

  void setLocked(bool v) {
    locked = v && lockEnabled && isPro;
    notifyListeners();
  }

  static final textScaleChoices = {1.0: 'Normal', 1.25: 'Large', 1.5: 'Extra large'};

  /// Lyrics delay: holds the lyrics (CDG) and video back behind the sound,
  /// for sound that is heard late, such as over Bluetooth to a mixer. It
  /// switches on and off without losing the time set.
  bool lyricsDelayOn = false;
  int lyricsDelayMs = 200;
  static const maxLyricsDelayMs = 1000;

  /// The delay in use: [lyricsDelayMs] while switched on, otherwise none.
  Duration get lyricsDelay => Duration(milliseconds: lyricsDelayOn ? lyricsDelayMs : 0);

  void setLyricsDelayOn(bool on) {
    lyricsDelayOn = on;
    _applyLyricsDelay();
    notifyListeners();
  }

  /// Sets the time (0 to 1 s, in milliseconds) and switches the delay on.
  void setLyricsDelayMs(int ms) {
    lyricsDelayMs = ms.clamp(0, maxLyricsDelayMs);
    lyricsDelayOn = true;
    _applyLyricsDelay();
    notifyListeners();
  }

  void _applyLyricsDelay() {
    for (final d in decks) {
      unawaited(d.setLyricsDelay(lyricsDelay));
    }
  }
  bool autocue = true;

  // Library tree.
  List<Folder> roots = [];
  final Map<int, List<Folder>> children = {};
  final Set<int> expanded = {};
  int? selectedFolderId;
  Folder? get selectedFolder => _findFolder(selectedFolderId);

  // Results.
  ResultsView view = ResultsView.search;
  String query = '';

  /// Browser filter (null shows every type) and sort order.
  TrackType? typeFilter;
  SearchSort sort = SearchSort.relevance;
  List<SearchGroup> results = [];
  int? selectedPlaylistId;
  List<HistoryEntry> history = [];

  // Queue and playlists.
  List<QueueEntry> queue = [];
  int? nowPlayingQueueId;
  List<Playlist> playlists = [];

  // Selection in the results list (indexes into [results]), and songs
  // copied with Ctrl+C.
  final Set<int> selection = {};
  int? _anchor;
  List<Track> copied = [];
  String _copiedText = '';

  bool scanning = false;
  String status = '';
  Timer? _debounce;

  /// Set while the current song fades out into the next one.
  bool _fading = false;
  int _fadeToken = 0;

  /// A song whose crossfade was stopped by hand, so it is not tried again.
  Track? _noFadeFor;

  /// The crossfade fade-out lengths to choose from, and the one in use: the
  /// end of the music fades down to [fadeLevel], then the next song comes in.
  static const fadeOutChoices = [Duration(seconds: 4), Duration(seconds: 2), Duration(milliseconds: 200)];
  Duration fadeOutTime = fadeOutChoices.first;
  static const fadeLevel = 1 / 3;
  static const fadeInTime = Duration(seconds: 2);

  /// Pro: the crossfade slider goes from 0 (a cut) to 6 seconds.
  static const maxFade = Duration(seconds: 6);

  /// Pro, 2 decks: the next song comes in while this one fades (overlap),
  /// or after it has faded out (back to back).
  bool fadeOverlap = true;

  /// Pro: equal-power fades (smooth) or straight-line ones.
  bool smoothFades = true;

  /// How long the next song takes to come in. Pro mixes over the slider's
  /// time (overlapping), or up to 2 s after a fade out; Basic always 2 s.
  Duration? get fadeInLength {
    if (!isPro) return fadeInTime;
    if (fadeOutTime < const Duration(milliseconds: 300)) return null;
    if (standby != null && fadeOverlap) return fadeOutTime;
    return fadeOutTime < fadeInTime ? fadeOutTime : fadeInTime;
  }

  /// Loads everything saved. [rescanLibrary] is false on Android until the
  /// app is allowed to read the SD card (it rescans once it is).
  /// Song names from the files' title and artist tags (true, the usual; a
  /// blank tag falls back to the file name), or from the file names only.
  /// ☰ Menu → Song names. Kept in the library database.
  bool namesFromTags = true;
  bool renaming = false;

  Future<void> setNamesFromTags(bool v) async {
    if (v == namesFromTags || renaming) return;
    namesFromTags = v;
    renaming = true;
    notifyListeners();
    try {
      await db.setNamesFrom(v ? 'tags' : 'files');
      await refreshResults();
      await _reloadQueue();
    } finally {
      renaming = false;
      notifyListeners();
    }
  }

  /// One folder's own Song names setting ('tags', 'files', or null to follow
  /// the folder above it), from its right-click (press-and-hold) menu.
  Future<void> setFolderNamesFrom(Folder f, String? from) async {
    if (renaming) return;
    renaming = true;
    notifyListeners();
    try {
      await db.setFolderNamesFrom(f.id, from);
      await _reloadFolders();
      await refreshResults();
      await _reloadQueue();
    } finally {
      renaming = false;
      notifyListeners();
    }
  }

  /// "Keep out of the songbook" on a folder: still searchable here, but not
  /// on the audience songbook or the song-request page (the folders inside
  /// it follow). The songbook shows as out of date until it is saved again.
  Future<void> setFolderSongbookPrivate(Folder f, bool private) async {
    await db.folders.setSongbookPrivate(f.id, private);
    await _reloadFolders();
    await checkSongbook();
    status = private
        ? '🔒 ${f.name} is kept out of the songbook and song requests (you can still search it). Save the songbook page again.'
        : '${f.name} is back in the songbook and song requests. Save the songbook page again.';
    notifyListeners();
  }

  Future<void> init({bool rescanLibrary = true}) async {
    namesFromTags = await db.namesFrom() == 'tags';
    await _loadSettings();
    await _loadKeys();
    await _loadVocalRemoved();
    await _loadShows();
    _applyFadeShape();
    await _reloadFolders();
    await _reloadQueue();
    await _reloadPlaylists();
    await refreshResults();
    if (rescanLibrary && rescanOnStart && roots.isNotEmpty) {
      unawaited(rescan());
    } else {
      unawaited(checkSongbook());
    }
  }

  /// Pro was switched on by a licence key: bring back the Pro settings
  /// (skin, 2 decks, fades, Level and Vocal cut) and the song keys.
  Future<void> editionChanged() async {
    if (isPro) {
      await _loadSettings();
      await _loadKeys();
    }
    _applyFadeShape();
    notifyListeners();
  }

  // ------------------------------------------------------------ settings

  /// Settings, the volume and the browser filter come back as they were.
  Future<void> _loadSettings() async {
    try {
      final m = jsonDecode(await db.getMeta('settings') ?? '{}') as Map<String, dynamic>;
      dark = m['dark'] as bool? ?? dark;
      if (isPro) skin = m['skin'] as String? ?? skin;
      mode = PlayMode.values.asNameMap()[m['mode']] ?? mode;
      crossfade = m['crossfade'] as bool? ?? crossfade;
      stageView = m['stage'] as bool? ?? stageView;
      stageLyricsRight = m['stageLyricsRight'] as bool? ?? stageLyricsRight;
      stagePortrait = m['stagePortrait'] as bool? ?? stagePortrait;
      rescanOnStart = m['rescanOnStart'] as bool? ?? rescanOnStart;
      columnWeights = {
        for (final e in ((m['columnWeights'] as Map?) ?? const {}).entries)
          if (e.value is num) e.key as String: (e.value as num).toDouble(),
      };
      hiddenColumns = {...((m['hiddenColumns'] as List?) ?? const []).whereType<String>()};
      songbookTitle = m['songbookTitle'] as String? ?? songbookTitle;
      songbookUrl = fixLocalUrl(m['songbookUrl'] as String? ?? songbookUrl);
      songbookSaved = m['songbookSaved'] as String? ?? songbookSaved;
      requestsLink = m['requestsLink'] as String? ?? requestsLink;
      onlineRequestsLink = m['onlineRequestsLink'] as String? ?? onlineRequestsLink;
      transferHost = m['transferHost'] as String? ?? transferHost;
      previewDevice = m['previewDevice'] as String? ?? previewDevice;
      importsFolder = m['importsFolder'] as String? ?? importsFolder;
      libraryCollapsed = m['libraryCollapsed'] as bool? ?? libraryCollapsed;
      lockEnabled = m['lockEnabled'] as bool? ?? lockEnabled;
      doubleClickToQueue = m['doubleClickToQueue'] as bool? ?? doubleClickToQueue;
      final dc = m['discChoice'] as String?;
      if (dc != null && discChoices.containsKey(dc)) discChoice = dc;
      if (m['searchStyle'] == 'list') searchStyle = 'list';
      twoDecks = canTwoDecks && (m['twoDecks'] as bool? ?? twoDecks);
      djMode = canDj && (m['djMode'] as bool? ?? djMode);
      if (djMode) twoDecks = true;
      final scale = (m['textScale'] as num?)?.toDouble();
      if (textScaleChoices.containsKey(scale)) textScale = scale!;
      autocue = m['autocue'] as bool? ?? autocue;
      lyricsDelayOn = m['lyricsDelayOn'] as bool? ?? lyricsDelayOn;
      final delayMs = m['lyricsDelayMs'] as int?;
      if (delayMs != null && delayMs >= 0 && delayMs <= maxLyricsDelayMs) lyricsDelayMs = delayMs;
      _applyLyricsDelay();
      final fadeMs = m['fadeMs'] as int?;
      fadeOutTime = fadeOutChoices.where((d) => d.inMilliseconds == fadeMs).firstOrNull ?? fadeOutTime;
      if (isPro && fadeMs != null && fadeMs >= 0 && fadeMs <= maxFade.inMilliseconds) {
        fadeOutTime = Duration(milliseconds: fadeMs);
      }
      if (isPro) {
        fadeOverlap = m['fadeOverlap'] as bool? ?? fadeOverlap;
        smoothFades = m['smoothFades'] as bool? ?? smoothFades;
      }
      typeFilter = TrackType.values.asNameMap()[m['type']];
      sort = SearchSort.values.asNameMap()[m['sort']] ?? sort;
      engine.volume = (m['volume'] as num?)?.toDouble() ?? engine.volume;
      engine.muted = m['muted'] as bool? ?? engine.muted;
      if (isPro && audioFilters) {
        final level = m['levelLoudness'] as bool? ?? false, cut = m['vocalCut'] as bool? ?? false;
        for (final d in decks) {
          d.levelLoudness = level;
          d.vocalCut = cut;
        }
      }
    } catch (_) {
      // Unreadable settings: keep the defaults.
    }
    _settingsLoaded = true;
    _tellDesktopIcon();
  }

  String _savedSettings = '';
  String _savedLoaded = '';

  void _saveSettings() {
    if (!_settingsLoaded) return;
    final json = jsonEncode({
      'dark': dark,
      'skin': skin,
      'mode': mode.name,
      'crossfade': crossfade,
      'textScale': textScale,
      'stage': stageView,
      'stageLyricsRight': stageLyricsRight,
      'stagePortrait': stagePortrait,
      'rescanOnStart': rescanOnStart,
      'columnWeights': columnWeights,
      'hiddenColumns': hiddenColumns.toList()..sort(),
      'songbookTitle': songbookTitle,
      'songbookUrl': songbookUrl,
      'songbookSaved': songbookSaved,
      'requestsLink': requestsLink,
      'onlineRequestsLink': onlineRequestsLink,
      'transferHost': transferHost,
      'previewDevice': previewDevice,
      'importsFolder': importsFolder,
      'libraryCollapsed': libraryCollapsed,
      'lockEnabled': lockEnabled,
      'doubleClickToQueue': doubleClickToQueue,
      'discChoice': discChoice,
      'searchStyle': searchStyle,
      'twoDecks': twoDecks,
      'djMode': djMode,
      'autocue': autocue,
      'lyricsDelayOn': lyricsDelayOn,
      'lyricsDelayMs': lyricsDelayMs,
      'fadeMs': fadeOutTime.inMilliseconds,
      'fadeOverlap': fadeOverlap,
      'smoothFades': smoothFades,
      'type': typeFilter?.name,
      'sort': sort.name,
      'volume': engine.volume,
      'muted': engine.muted,
      'levelLoudness': engine.levelLoudness,
      'vocalCut': engine.vocalCut,
    });
    if (json == _savedSettings) return;
    _savedSettings = json;
    unawaited(db.setMeta('settings', json).catchError((_) {}));
  }

  /// Keeps a note of the loaded song and the volume, for next time.
  void _rememberLoaded() {
    if (!_settingsLoaded) return;
    final json = jsonEncode({'track': engine.current?.id, 'queue': nowPlayingQueueId});
    if (json != _savedLoaded) {
      _savedLoaded = json;
      unawaited(db.setMeta('last_loaded', json).catchError((_) {}));
    }
    _saveSettings();
  }

  /// Saving starts only once the saved settings have been read.
  bool _settingsLoaded = false;

  @override
  void notifyListeners() {
    // The queue's name ("Up next" in DJ mode) follows the mode.
    djModeOn = djOn;
    super.notifyListeners();
    _saveSettings();
  }

  void toggleDark() {
    dark = !dark;
    notifyListeners();
  }

  void setSkin(String id) {
    skin = id;
    notifyListeners();
  }

  void setMode(PlayMode m) {
    mode = m;
    notifyListeners();
  }

  void setStageView(bool v) {
    stageView = v;
    applyOrientation();
    notifyListeners();
  }

  // ------------------------------------------------- key and tempo

  /// Decodes a file and works out its key and tempo: (media path, temp dir).
  final Future<TrackAnalysis?> Function(String media, String tempDir)? analyseMedia;
  final Map<String, Future<TrackAnalysis?>> _analysing = {};

  /// A song's key and tempo: saved in the database after the first time it
  /// loads, so later loads show them at once. Both players asking for the
  /// same song share one analysis.
  Future<TrackAnalysis?> keyAndTempo(Track t, String media, String tempDir) {
    final analyse = analyseMedia;
    if (analyse == null) return Future.value(null);
    return _analysing[t.path] ??= () async {
      try {
        final saved = await db.analysis.forTrack(t);
        if (saved != null) return saved.result;
        final r = await analyse(media, tempDir);
        await db.analysis.save(t, r);
        // The BPM and Key columns fill in as songs are worked out.
        if (r != null) {
          songAnalysis[t.path] = r;
          notifyListeners();
        }
        return r;
      } catch (_) {
        return null;
      } finally {
        // Keep it in memory only while it's being worked out; the database
        // has it after that (and notices a changed file).
        unawaited(Future<void>(() => _analysing.remove(t.path)));
      }
    }();
  }

  /// Makes a song's waveform from its file (see [waveformInBackground]).
  final Future<Uint8List?> Function(String media, String tempDir)? waveformMedia;

  /// DJ mode: [t]'s waveform, saved the first time it's made so it shows at
  /// once after that; null if it can't be made.
  Future<Uint8List?> songWaveform(Track t, String media, String tempDir) async {
    try {
      final saved = await db.analysis.waveform(t);
      if (saved != null) return saved;
      final make = waveformMedia;
      if (make == null) return null;
      final w = await make(media, tempDir);
      if (w != null) await db.analysis.saveWaveform(t, w);
      return w;
    } catch (_) {
      return null;
    }
  }

  // ------------------------------------------------- Pro sound options

  /// The key each song was last sung in, by file path (EZTiger Pro).
  Map<String, int> keyShifts = {};

  Future<void> _loadKeys() async {
    try {
      final m = jsonDecode(await db.getMeta('key_shifts') ?? '{}') as Map<String, dynamic>;
      keyShifts = {for (final e in m.entries) e.key: (e.value as num).toInt()};
    } catch (_) {
      keyShifts = {};
    }
  }

  /// The show planner: sets [path]'s key (−3 to +3), as if changed on a
  /// deck, so it plays (and previews, and goes to the tablet) in that key.
  void setKeyForPath(String path, int semitones) {
    final k = semitones.clamp(KaraokeEngine.minKey, KaraokeEngine.maxKey);
    if (k == 0) {
      keyShifts.remove(path);
    } else {
      keyShifts[path] = k;
    }
    unawaited(db.setMeta('key_shifts', jsonEncode(keyShifts)).catchError((_) {}));
    notifyListeners();
  }

  void _rememberKey(Track t, int semitones) {
    if (semitones == 0) {
      keyShifts.remove(t.path);
    } else {
      keyShifts[t.path] = semitones;
    }
    unawaited(db.setMeta('key_shifts', jsonEncode(keyShifts)).catchError((_) {}));
  }

  /// Sync with the tablet (or the PC): playlists and keys, as one file.
  /// On in Pro, and on the tablet so it can swap with the PC.
  bool get canSync => isPro || touchUi;

  Future<String> exportSync() => LibrarySync(db).export(keyShifts: keyShifts);

  Future<SyncResult> importSync(String json) async {
    final r = await LibrarySync(db).import(json, keyShifts: keyShifts);
    await db.setMeta('key_shifts', jsonEncode(keyShifts));
    await _reloadPlaylists();
    return r;
  }

  /// Key up or down a semitone for the song on the player (−3 to +3).
  Future<void> keyUp() => keyUpOn(engine);
  Future<void> keyDown() => keyDownOn(engine);
  Future<void> keyReset() => engine.setKeyShift(0);

  /// Pro, 2 decks: the key of the song on either deck, so the song waiting
  /// on the other deck can be set before it plays. It is remembered too.
  Future<void> keyUpOn(KaraokeEngine deck) => deck.setKeyShift(deck.keyShift + 1);
  Future<void> keyDownOn(KaraokeEngine deck) => deck.setKeyShift(deck.keyShift - 1);

  Future<void> setLevelLoudness(bool on) async {
    for (final d in decks) {
      await d.setLevelLoudness(on);
    }
    notifyListeners();
  }

  Future<void> setVocalCut(bool on) async {
    for (final d in decks) {
      await d.setVocalCut(on);
    }
    notifyListeners();
  }

  void setStageLyricsRight(bool v) {
    stageLyricsRight = v;
    notifyListeners();
  }

  Future<void> setTwoDecks(bool v) async {
    if (!canTwoDecks || v == twoDecks) return;
    final other = decks[1 - _live];
    twoDecks = v;
    _applyFadeShape();
    notifyListeners();
    if (v) {
      await _cueStandby();
    } else {
      standbyQueueId = null;
      _oldFading = false;
      await other.stop();
    }
  }

  /// 2-deck mode: keeps the next song in the queue cued on the other deck.
  Future<void> _cueStandby() {
    if (standby == null) return Future.value();
    _standbyChain = _standbyChain.then((_) => _doCueStandby()).catchError((_) {});
    return _standbyChain;
  }

  Future<void> _doCueStandby() async {
    final sb = standby;
    if (sb == null || _oldFading || holdForReview) return;
    final up = upNext;
    if (up == null) {
      standbyQueueId = null;
      if (sb.current != null) await sb.stop();
      notifyListeners();
      return;
    }
    if (standbyQueueId == up.id && identical(sb.current, up.track)) return;
    if (standbyQueueId == up.id && sb.current?.id == up.track.id) return;
    standbyQueueId = up.id;
    await sb.load(up.track, singer: up.singer, autostart: false, skipSilence: autocue || crossfade);
    notifyListeners();
  }

  void setLibraryCollapsed(bool v) {
    libraryCollapsed = v;
    notifyListeners();
  }

  void setTextScale(double v) {
    textScale = v;
    notifyListeners();
  }

  void toggleCrossfade() {
    crossfade = !crossfade;
    notifyListeners();
  }

  void setFadeOut(Duration d) {
    fadeOutTime = d;
    notifyListeners();
  }

  void setFadeOverlap(bool v) {
    fadeOverlap = v;
    _applyFadeShape();
    notifyListeners();
  }

  void setSmoothFades(bool v) {
    smoothFades = v;
    _applyFadeShape();
    notifyListeners();
  }

  /// Pro: an overlapping mix brings the next song up from silence; a fade
  /// that leaves a gap brings it up from a third, as Basic does.
  void _applyFadeShape() {
    for (final d in decks) {
      d.smoothFades = isPro && smoothFades;
      d.fadeInFrom = isPro && twoDecks && fadeOverlap ? 0 : 1 / 3;
    }
  }

  /// Pro: mixes into the next song now, over the crossfade time.
  /// Pro, 2 decks, before the live deck has started: plays the song waiting
  /// on the other deck first. The decks swap, that song moves up to before
  /// the other in Tonight's playlist, and the other waits as the next song
  /// (it isn't marked sung).
  Future<void> playWaitingFirst() async {
    final sb = standby;
    if (sb == null || engine.playing || _fading || sb.current == null) return;
    await _standbyChain;
    final first = queue.where((e) => e.id == standbyQueueId).firstOrNull;
    final second = queue.where((e) => e.id == nowPlayingQueueId).firstOrNull;
    final old = engine;
    _live = 1 - _live;
    nowPlayingQueueId = first?.id;
    standbyQueueId = second?.id;
    _endFade();
    await engine.matchLevel(old);
    if (first != null && second != null && queue.indexOf(first) > queue.indexOf(second)) {
      await db.queue.move(first.id, queue.indexOf(second));
      await _reloadQueue();
    }
    notifyListeners();
    await engine.play();
    await _cueStandby();
  }

  Future<void> mixNow() async {
    if (_fading || engine.current == null || upNext == null) return;
    if (!engine.playing) return next(fadeIn: null);
    _startCrossfade(fadeOutTime < const Duration(milliseconds: 200) ? const Duration(milliseconds: 200) : fadeOutTime);
  }

  /// Pro, 2 decks: double-click a song (or drop it on the deck that isn't
  /// playing) to put it on that deck. It goes into the queue as the next
  /// song, so whatever was waiting there moves back to second, where it can
  /// stay or be taken off. With no song playing it loads on the live deck.
  Future<void> loadNext(List<Track> tracks, {List<int> queueIds = const []}) async {
    if (standby == null || !engine.playing) {
      return dropOnPlayer(SongDrag(tracks, queueIds: queueIds));
    }
    final up = upNext;
    final at = up == null ? queue.length : queue.indexOf(up);
    if (queueIds.isNotEmpty) {
      await db.queue.moveBlock(queueIds, at);
    } else {
      await db.queue.insertAll(tracks.map((t) => t.id), at: at);
    }
    await _reloadQueue();
    await _cueStandby();
  }

  void toggleAutocue() {
    autocue = !autocue;
    notifyListeners();
    unawaited(_autocue());
  }

  // ------------------------------------------------------------- library

  Future<void> addRootFolder(String path) async {
    await db.folders.addRoot(path);
    await rescan();
  }

  Future<void> removeRootFolder(Folder f) async {
    await db.folders.removeRoot(f.id);
    if (selectedFolderId == f.id) selectedFolderId = null;
    await _reloadFolders();
    await _reloadQueue();
    await refreshResults();
  }

  Future<void> rescan() async {
    if (scanning) return;
    scanning = true;
    status = 'Scanning library…';
    notifyListeners();
    try {
      final report = await scanner.scanAll(
        onProgress: (n, dir) {
          if (n % 20 == 0) {
            status = 'Scanning… $n folders';
            notifyListeners();
          }
        },
      );
      status = report.missingRoots.isNotEmpty
          ? 'Not found: ${report.missingRoots.join(', ')} (nothing changed)'
          : '${report.tracks} tracks'
                '${report.changed ? ' · ${report.added} new, ${report.updated} updated, ${report.removed} removed' : ''}';
    } catch (e) {
      status = 'Scan failed: $e';
    }
    scanning = false;
    await _reloadFolders();
    await refreshResults();
    await checkSongbook();
  }

  // ------------------------------------------------------------ songbook

  /// The songbook web page for the library as it is now. Call
  /// [songbookWasSaved] with its fingerprint once it is saved.
  Future<({String html, String fingerprint, int count})> buildSongbook() async {
    final songs = await db.tracks.songbook();
    final html = songbookHtml(title: songbookTitle, songs: songs);
    return (html: html, fingerprint: _fingerprint(songs), count: songs.length);
  }

  void songbookWasSaved(String fingerprint) {
    songbookSaved = fingerprint;
    songbookOutOfDate = false;
    notifyListeners();
  }

  void setColumnWeights(String table, Map<String, double> weights) {
    for (final e in weights.entries) {
      columnWeights['$table.${e.key}'] = e.value;
    }
    notifyListeners();
  }

  /// Shows or hides a column ("table.column").
  void toggleColumn(String key) {
    if (!hiddenColumns.remove(key)) hiddenColumns.add(key);
    notifyListeners();
  }

  void resetColumns(String table) {
    columnWeights.removeWhere((k, _) => k.startsWith('$table.'));
    hiddenColumns.removeWhere((k) => k.startsWith('$table.'));
    notifyListeners();
  }

  void setRescanOnStart(bool v) {
    rescanOnStart = v;
    notifyListeners();
  }

  void setSongbook({String? title, String? url}) {
    songbookTitle = title ?? songbookTitle;
    songbookUrl = url == null ? songbookUrl : fixLocalUrl(url);
    notifyListeners();
  }

  /// This PC's address on the network it's on now (see [thisPcAddress]),
  /// worked out each time EZTiger starts, as venues and routers change.
  String? pcAddress;

  /// Finds [pcAddress]; replaced in tests.
  Future<String?> Function() findPcAddress = thisPcAddress;

  Future<String?> detectPcAddress() async {
    pcAddress = await findPcAddress();
    notifyListeners();
    return pcAddress;
  }

  /// True when the QR code points at a PC on the local network, and that
  /// isn't this PC's address now (a different venue or router).
  bool get qrLinkOutOfDate {
    final ip = pcAddress;
    if (ip == null || !isLocalNetworkUrl(songbookUrl)) return false;
    return Uri.tryParse(songbookUrl.trim())?.host != ip;
  }

  /// Moves the QR code's link to this PC's address now.
  void useThisPcForQr() {
    final ip = pcAddress;
    if (ip == null) return;
    setSongbook(url: isLocalNetworkUrl(songbookUrl) ? withAddress(songbookUrl, ip) : requestPageUrl(ip));
  }

  /// Compares the library with the songbook last saved.
  Future<void> checkSongbook() async {
    if (songbookSaved.isEmpty) return;
    final now = _fingerprint(await db.tracks.songbook());
    final out = now != songbookSaved;
    if (out != songbookOutOfDate) {
      songbookOutOfDate = out;
      notifyListeners();
    }
  }

  /// A short fingerprint of a song list (FNV-1a), the same from run to run.
  static String _fingerprint(List<SongbookEntry> songs) {
    var h = 0x811c9dc5;
    for (final s in songs) {
      for (final c in '${s.artist}\u0001${s.title}\u0002'.codeUnits) {
        h = ((h ^ c) * 0x01000193) & 0xffffffff;
      }
    }
    return '${songs.length}-${h.toRadixString(16)}';
  }

  Future<void> toggleExpanded(Folder f) async {
    if (expanded.remove(f.id)) {
      notifyListeners();
      return;
    }
    expanded.add(f.id);
    children[f.id] = await db.folders.children(f.id);
    notifyListeners();
  }

  Future<void> selectFolder(int? id) async {
    selectedFolderId = id;
    view = ResultsView.search;
    await refreshResults();
  }

  Future<void> setFolderIncluded(Folder f, bool included) async {
    await db.folders.setIncluded(f.id, included);
    await _reloadFolders();
    await refreshResults();
  }

  Future<void> _reloadFolders() async {
    roots = await db.folders.roots();
    for (final id in expanded.toList()) {
      children[id] = await db.folders.children(id);
    }
    notifyListeners();
  }

  Folder? _findFolder(int? id) {
    if (id == null) return null;
    for (final f in [...roots, ...children.values.expand((c) => c)]) {
      if (f.id == id) return f;
    }
    return null;
  }

  // -------------------------------------------------------------- search

  void setQuery(String q) {
    query = q;
    view = ResultsView.search;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 150), refreshResults);
    notifyListeners();
  }

  Future<void> setTypeFilter(TrackType? t) async {
    typeFilter = t;
    view = ResultsView.search;
    await refreshResults();
  }

  Future<void> setSort(SearchSort s) async {
    sort = s;
    view = ResultsView.search;
    await refreshResults();
  }

  Future<void> refreshResults() async {
    switch (view) {
      case ResultsView.search:
        results = await db.search.search(query, folderId: selectedFolderId, type: typeFilter, sort: sort, limit: 500);
      case ResultsView.playlist:
        final id = selectedPlaylistId;
        results = id == null ? [] : (await db.playlists.tracks(id)).map((t) => SearchGroup([t])).toList();
      case ResultsView.history:
        history = await db.history.recent(limit: 500);
        results = history.map((h) => SearchGroup([h.track])).toList();
    }
    await _loadSongColumns([for (final g in results) g.primary]);
    _sortByColumn();
    selection.clear();
    _anchor = null;
    notifyListeners();
  }

  String get resultsTitle => switch (view) {
    ResultsView.search => selectedFolder?.name ?? 'All folders',
    ResultsView.playlist =>
      playlists.where((p) => p.id == selectedPlaylistId).map((p) => p.name).firstOrNull ?? 'Playlist',
    ResultsView.history => 'History',
  };

  Future<void> editTags(Track t, {required String title, required String artist, required TrackType type}) async {
    await db.tracks.editTags(t.id, title: title, artist: artist, type: type);
    await _reloadQueue();
    await refreshResults();
    await checkSongbook();
  }

  // --------------------------------------------------------------- queue

  /// Adds [t] to the bottom of Tonight's playlist; returns its queue id.
  Future<int> enqueue(Track t, {String? singer}) async {
    final id = await db.queue.add(t.id, singer: singer);
    await _reloadQueue();
    await _autocue();
    return id;
  }

  /// Called once the window is on screen: cues the queue left from last
  /// time. Not part of [init], because loading a song waits for the video
  /// player, which only starts once the window has drawn.
  /// Brings back the song that was loaded last time (paused), or else
  /// cues the top of the queue.
  Future<void> startUp() async {
    try {
      final last = jsonDecode(await db.getMeta('last_loaded') ?? '{}') as Map<String, dynamic>;
      final entry = queue.where((e) => e.id == last['queue']).firstOrNull;
      final track = last['track'] is int ? await db.tracks.byId(last['track'] as int) : null;
      // Tonight's playlist sets the order: the song loaded last time comes
      // back only if it is the first still to sing. (A song cued ahead of its
      // turn used to come back on the live deck, with the one before it
      // waiting on the other deck: the wrong way round.)
      final first = queue.where((e) => !e.played).firstOrNull;
      if (entry != null && identical(entry, first)) {
        await _cue(entry, autostart: false);
      } else if (first == null && track != null) {
        await playNow(track, autostart: false);
      }
    } catch (_) {
      // Nothing usable saved: start empty.
    }
    await _autocue();
  }

  /// Autocue: whenever the player is empty, the top of the queue is loaded
  /// paused, ready to go.
  Future<void> _autocue() async {
    if (holdForReview) return;
    final next = upNext;
    if (autocue && engine.current == null && !_fading && next != null) {
      await _cue(next, autostart: false);
    }
    await _cueStandby();
  }

  /// The song that plays after the current one: the first in the queue not
  /// yet played. Played songs stay in the queue, marked played.
  QueueEntry? get upNext => queue.where((e) => !e.played && e.id != nowPlayingQueueId).firstOrNull;

  int get playedCount => queue.where((e) => e.played).length;

  /// Takes the played songs off the queue.
  Future<void> clearPlayed() async {
    await db.queue.clearPlayed();
    await _reloadQueue();
  }

  Future<void> removeFromQueue(QueueEntry e) async {
    await db.queue.remove(e.id);
    if (e.id == nowPlayingQueueId) {
      nowPlayingQueueId = null;
      await engine.stop();
    }
    await _reloadQueue();
    await _autocue();
  }

  Future<void> moveInQueue(QueueEntry e, int newIndex) async {
    await db.queue.move(e.id, newIndex);
    await _reloadQueue();
    await _cueStandby();
  }

  /// Moves a waiting song one place up (or down) among the songs still to
  /// sing, for the stage view's arrows.
  Future<void> nudgeInQueue(QueueEntry e, {required bool up}) async {
    final waiting = [
      for (final q in queue)
        if (!q.played && q.id != nowPlayingQueueId) q,
    ];
    final i = waiting.indexWhere((q) => q.id == e.id);
    final j = up ? i - 1 : i + 1;
    if (i < 0 || j < 0 || j >= waiting.length) return;
    await moveInQueue(e, queue.indexWhere((q) => q.id == waiting[j].id));
  }

  Future<void> setSinger(QueueEntry e, String singer) async {
    await db.queue.setSinger(e.id, singer.trim().isEmpty ? null : singer.trim());
    await _reloadQueue();
  }

  Future<void> clearQueue() async {
    await db.queue.clear();
    queuePlaylistId = null;
    nowPlayingQueueId = null;
    await engine.stop();
    await _reloadQueue();
    await _cueStandby();
  }

  Future<void> _reloadQueue() async {
    queue = await db.queue.all();
    if (!queue.any((e) => e.id == nowPlayingQueueId)) nowPlayingQueueId = null;
    await _loadSongColumns([
      for (final e in queue)
        if (!songAnalysis.containsKey(e.track.path)) e.track,
    ]);
    notifyListeners();
  }

  // ------------------------------------------- playlists to the tablet

  /// Where imported playlists' songs go: an "EZTiger imports" folder on the
  /// same storage as the library (the SD card), each playlist in a folder of
  /// its own. [importsRootOverride] is for tests.
  String? importsRootOverride;
  String get importsRoot {
    if (importsRootOverride != null) return importsRootOverride!;
    if (importsFolder.isNotEmpty) return importsFolder;
    return defaultImportsRoot;
  }

  /// Where the host chose for received songs ("" for the usual place):
  /// always an "EZTiger imports" folder, inside the folder they picked.
  String importsFolder = '';

  /// Received songs go in an "EZTiger imports" folder inside [chosen] (on
  /// the tablet, an SD card or a USB stick); "" goes back to the usual
  /// place. Returns false, changing nothing, if the songs can't be saved
  /// there (Android keeps some SD cards read-only).
  bool setImportsFolder(String chosen) {
    var folder = chosen.trim();
    if (folder.isNotEmpty && p.basename(folder).toLowerCase() != 'eztiger imports') {
      folder = p.join(folder, 'EZTiger imports');
    }
    if (folder.isNotEmpty) {
      try {
        Directory(folder).createSync(recursive: true);
        final probe = File(p.join(folder, '.eztiger-write-test'));
        probe.writeAsStringSync('ok');
        probe.deleteSync();
      } catch (_) {
        return false;
      }
    }
    importsFolder = folder;
    notifyListeners();
    return true;
  }

  /// The usual place for received songs: beside the library, or Music.
  String get defaultImportsRoot {
    final first = roots.firstOrNull?.path;
    if (first != null) {
      final volume = RegExp(r'^(/storage/[^/]+(?:/0)?)').firstMatch(first)?.group(1);
      return p.join(volume ?? p.dirname(first), 'EZTiger imports');
    }
    return p.join(Platform.isAndroid ? '/storage/emulated/0/Music' : Directory.systemTemp.path, 'EZTiger imports');
  }

  /// True if a playlist called [name] is here already (any capitals).
  bool hasPlaylistNamed(String name) => playlists.any((pl) => pl.name.toLowerCase() == name.trim().toLowerCase());

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// [name] labelled with today's date, for keeping a playlist beside one of
  /// the same name: "Friday Night (16 Nov)", then "(16 Nov 2)" and so on.
  String labelledName(String name, [DateTime? now]) {
    final d = now ?? DateTime.now();
    final day = '${d.day} ${_months[d.month - 1]}';
    var label = '$name ($day)';
    for (var n = 2; hasPlaylistNamed(label); n++) {
      label = '$name ($day $n)';
    }
    return label;
  }

  /// Where an incoming playlist goes. A playlist of the same name already
  /// here is updated, unless [keepBoth]: then this one comes in beside it,
  /// under [labelledName], in a folder of its own.
  ImportPlan importPlan(PlaylistPackage pkg, {bool keepBoth = false, DateTime? now}) {
    final base = pkg.name.trim().isEmpty ? 'Imported' : pkg.name.trim();
    final name = keepBoth ? labelledName(base, now) : base;
    return ImportPlan(name: name, folder: p.join(importsRoot, safeName(name)), update: !keepBoth && hasPlaylistNamed(base));
  }

  /// The address of the PC last received from, for next time.
  String transferHost = '';

  void setTransferHost(String host) {
    transferHost = host.trim();
    notifyListeners();
  }

  /// After an import or a receive: the songs (in the plan's folder) go into
  /// the library, and the playlist is made under the plan's name (replacing
  /// one of that name, for an update), with its keys. Returns a line saying
  /// what happened.
  /// "EZTiger playlists", beside "EZTiger imports": a .m3u file for each
  /// playlist received, so other music players on the tablet can play it in
  /// order.
  String get playlistsRoot => p.join(p.dirname(importsRoot), 'EZTiger playlists');

  /// Writes (or rewrites, on an Update) ★ name's .m3u in [playlistsRoot]:
  /// the songs in running order, by their full path in its imports folder.
  /// Returns the file's path.
  String writePlaylistFile(String name, String folder, PlaylistPackage pkg) {
    final out = File(p.join(playlistsRoot, '${safeName(name)}.m3u'));
    out.parent.createSync(recursive: true);
    final lines = ['#EXTM3U', '#PLAYLIST:$name'];
    for (final s in pkg.songs) {
      final song = File(p.join(folder, songsFolder, s.play));
      if (!song.existsSync()) continue;
      lines
        ..add('#EXTINF:-1,${s.artist != null ? '${s.artist} - ' : ''}${s.title}')
        ..add(song.path);
    }
    out.writeAsStringSync('${lines.join('\n')}\n');
    return out.path;
  }

  Future<String> addImportedPlaylist(ImportResult r) async {
    final pkg = r.pkg, folder = r.plan.folder;
    final rootsNow = await db.folders.roots();
    final holder = rootsNow.where((r) => p.equals(r.path, folder) || p.isWithin(r.path, folder)).firstOrNull;
    if (holder != null) {
      await scanner.scanRoot(holder.id);
    } else {
      await scanner.addAndScan(p.dirname(folder)); // "EZTiger imports" joins the library
    }
    final ids = <int>[];
    final missing = <String>[];
    var keys = 0;
    for (final s in pkg.songs) {
      final t = await db.tracks.byPath(p.join(folder, songsFolder, s.play));
      if (t == null) {
        missing.add(s.title);
        continue;
      }
      ids.add(t.id);
      if (s.key != 0) {
        keyShifts[t.path] = s.key.clamp(KaraokeEngine.minKey, KaraokeEngine.maxKey);
        keys++;
      }
    }
    if (keys > 0) await db.setMeta('key_shifts', jsonEncode(keyShifts));
    final name = r.plan.name;
    for (final old in await db.playlists.all()) {
      if (old.name.toLowerCase() == name.toLowerCase()) {
        await db.playlists.delete(old.id);
        showPlans.remove(old.id);
      }
    }
    final id = await db.playlists.create(name);
    await db.playlists.addAll(id, ids);
    // A planned show: its intervals, break music and notes come too, and
    // the songs' lengths, for the running order's times.
    final show = pkg.show;
    final songsDir = p.join(folder, songsFolder);
    for (final s in pkg.songs) {
      if (s.length != null) songLengths[p.join(songsDir, s.play)] = s.length!;
    }
    if (show != null) {
      final found = [for (final t in await db.playlists.tracks(id)) t.path];
      showPlans[id] = show.toPlan(pkg.songs, songsDir).matchedTo(found);
    }
    await _saveShows();
    _saveLengths();
    // A playlist file for other players (VLC, Poweramp…), in running order.
    // Never a reason for the transfer to fail.
    try {
      writePlaylistFile(name, folder, pkg);
    } catch (_) {}
    await _reloadFolders();
    await _reloadPlaylists();
    await refreshResults();
    final files = r.kept > 0 ? ' · ${r.copied} file${r.copied == 1 ? '' : 's'} copied, ${r.kept} already here' : '';
    status = '✓ ★ $name ${r.plan.update ? 'updated' : 'added'}: ${ids.length} song${ids.length == 1 ? '' : 's'}$files'
        '${missing.isEmpty ? '' : ' (${missing.length} could not be read: ${missing.take(3).join(', ')})'}';
    notifyListeners();
    return status;
  }

  // ------------------------------------------------------- show planner

  /// The show planner's plans, by playlist id (see [ShowPlan]): intervals,
  /// break music, notes and a start time around a playlist's songs.
  Map<int, ShowPlan> showPlans = {};

  /// Songs' lengths as heard when previewed or played (path → length), so
  /// the planner's times are right; others are worked out from the files.
  final Map<String, Duration> songLengths = {};
  final Map<String, Duration?> _estimated = {};

  /// From the plans, for the lists: each song's note, and the interval each
  /// piece of break music belongs to ("Interval · 20 min").
  Map<String, String> showNotes = {}, intervalMusic = {};

  static String _pathKey(String path) => path.replaceAll('\\', '/').toLowerCase();

  /// The planner's note on [t], if any.
  String? noteFor(Track t) => showNotes[_pathKey(t.path)];

  /// The interval [t] is break music for, if it is.
  String? intervalOf(Track t) => intervalMusic[_pathKey(t.path)];

  Future<void> _loadShows() async {
    try {
      final m = jsonDecode(await db.getMeta('show_plans') ?? '{}') as Map<String, dynamic>;
      showPlans = {
        for (final e in m.entries)
          if (int.tryParse(e.key) != null && e.value is Map)
            int.parse(e.key): ShowPlan.fromJson(Map<String, dynamic>.from(e.value as Map)),
      };
    } catch (_) {
      showPlans = {};
    }
    try {
      final m = jsonDecode(await db.getMeta('song_lengths') ?? '{}') as Map<String, dynamic>;
      for (final e in m.entries) {
        if (e.value is num) songLengths[e.key] = Duration(milliseconds: (e.value as num).toInt());
      }
    } catch (_) {}
    _indexShows();
  }

  void _indexShows() {
    final notes = <String, String>{}, music = <String, String>{};
    for (final plan in showPlans.values) {
      for (final i in plan.items) {
        if (i.isBreak) {
          for (final m in i.music) {
            music[_pathKey(m)] = '${i.label} · ${i.minutes} min';
          }
        } else if (i.note.isNotEmpty) {
          notes[_pathKey(i.path!)] = i.note;
        }
      }
    }
    showNotes = notes;
    intervalMusic = music;
  }

  Future<void> _saveShows() async {
    _indexShows();
    await db.setMeta('show_plans', jsonEncode({for (final e in showPlans.entries) '${e.key}': e.value.toJson()}));
  }

  void _saveLengths() {
    final json = jsonEncode({for (final e in songLengths.entries) e.key: e.value.inMilliseconds});
    unawaited(db.setMeta('song_lengths', json).catchError((_) {}));
  }

  /// A song's length: as heard, or worked out from its files, or null.
  Duration? lengthOfPath(String path) => songLengths[path] ?? _estimated.putIfAbsent(path, () => estimateLength(path));

  /// Keeps a song's length as heard, for the planner's times.
  void rememberLength(String path, Duration d) {
    if (d <= Duration.zero || songLengths[path] == d) return;
    songLengths[path] = d;
    _saveLengths();
  }

  /// The show plan for playlist [id], matched to its songs as they are now.
  /// A plain playlist gets a plan with just its songs.
  Future<ShowPlan> planFor(int id) async {
    final tracks = await db.playlists.tracks(id);
    return (showPlans[id] ?? ShowPlan()).matchedTo([for (final t in tracks) t.path]);
  }

  /// Saves the planner's work: the playlist becomes [tracks] (one for each
  /// song in [plan], in order) and the plan is kept with it.
  Future<void> savePlan(int id, ShowPlan plan, List<Track> tracks) async {
    final old = await db.playlists.tracks(id);
    if (old.isNotEmpty) await db.playlists.removePositions(id, List.generate(old.length, (i) => i));
    await db.playlists.addAll(id, tracks.map((t) => t.id));
    if (plan.hasExtras) {
      showPlans[id] = plan.copy();
    } else {
      showPlans.remove(id);
    }
    await _saveShows();
    await _reloadPlaylists();
    if (view == ResultsView.playlist && selectedPlaylistId == id) await refreshResults();
  }

  /// [pl] and its songs, ready for the tablet: with its keys, and its show
  /// plan (intervals, break music, notes, times) when it has one.
  Future<PlaylistPackage> packageFor(Playlist pl) =>
      PlaylistPackage.fromPlaylist(db, pl, keyShifts: keyShifts, plan: showPlans[pl.id], lengthOf: lengthOfPath);

  /// A playlist's songs for the queue. With a planned show, each interval's
  /// break music comes in at its place (the music that's in the library).
  Future<List<Track>> showTracks(int id) async {
    final tracks = await db.playlists.tracks(id);
    final plan = showPlans[id];
    if (plan == null || plan.musicPaths.isEmpty) return tracks;
    final out = <Track>[];
    var next = 0;
    for (final i in plan.matchedTo([for (final t in tracks) t.path]).items) {
      if (!i.isBreak) {
        out.add(tracks[next++]);
        continue;
      }
      for (final m in i.music) {
        final t = await db.tracks.byPath(m);
        if (t != null) out.add(t);
      }
    }
    return out;
  }

  // The preview player (Pro on the PC): a song heard through the output
  // picked for it (headphones), apart from the decks.
  PreviewOutput? preview;

  /// The file being previewed, or null.
  String? previewing;

  /// The sound output previews play through ("auto": Windows' choice).
  String previewDevice = 'auto';
  bool _previewHeard = false;

  /// Plugs in the preview player (Windows, at start-up).
  void attachPreview(PreviewOutput out) {
    preview = out;
    out.playing.listen((on) {
      if (on) {
        _previewHeard = true;
      } else if (_previewHeard && previewing != null) {
        previewing = null; // it finished
        notifyListeners();
      }
    });
    out.duration.listen((d) {
      final path = previewing;
      if (path != null) rememberLength(path, d);
    });
    unawaited(out.setDevice(previewDevice).catchError((_) {}));
  }

  /// Plays [path] in the preview player, in its planned key, or stops it if
  /// it's the one playing.
  Future<void> togglePreview(String path) async {
    final out = preview;
    if (out == null) return;
    if (previewing == path) return stopPreview();
    previewing = path;
    _previewHeard = false;
    notifyListeners();
    try {
      await out.play(path, key: isPro ? keyShifts[path] ?? 0 : 0);
    } catch (e) {
      previewing = null;
      status = "Couldn't preview it: $e";
      notifyListeners();
    }
  }

  Future<void> stopPreview() async {
    previewing = null;
    notifyListeners();
    await preview?.stop();
  }

  Future<List<PreviewDevice>> previewDevices() async => await preview?.devices() ?? const [];

  Future<void> setPreviewDevice(String id) async {
    previewDevice = id;
    notifyListeners();
    await preview?.setDevice(id);
  }

  /// A playlist sent back from the tablet (the list from [playlistBack]):
  /// its songs are found in this library by file name, then by title and
  /// artist, and it replaces the playlist of the same name with the
  /// tablet's running order and keys; or, with [keepBoth], comes in beside
  /// it under a dated name. Returns a line saying what happened.
  Future<String> takePlaylistBack(Map<String, dynamic> list, {bool keepBoth = false}) async {
    final base = '${list['name'] ?? ''}'.trim().isEmpty ? 'From the tablet' : '${list['name']}'.trim();
    final name = keepBoth ? labelledName(base) : base;
    final found = await matchBack(db, [for (final s in (list['songs'] as List? ?? const [])) (s as Map).cast<String, dynamic>()]);
    for (final MapEntry(key: path, value: k) in found.keys.entries) {
      keyShifts[path] = k.clamp(KaraokeEngine.minKey, KaraokeEngine.maxKey);
    }
    if (found.keys.isNotEmpty) await db.setMeta('key_shifts', jsonEncode(keyShifts));
    final had = hasPlaylistNamed(name);
    ShowPlan? plan; // a replaced playlist keeps its show plan (intervals, notes)
    for (final old in await db.playlists.all()) {
      if (old.name.toLowerCase() == name.toLowerCase()) {
        plan ??= showPlans.remove(old.id);
        await db.playlists.delete(old.id);
      }
    }
    final id = await db.playlists.create(name);
    await db.playlists.addAll(id, found.ids);
    if (plan != null) {
      showPlans[id] = plan;
      await _saveShows();
    }
    await _reloadPlaylists();
    final n = found.ids.length;
    status = '✓ ★ $name ${had ? 'updated' : 'added'} from the tablet: $n song${n == 1 ? '' : 's'}'
        '${found.keys.isEmpty ? '' : ', ${found.keys.length} key change${found.keys.length == 1 ? '' : 's'}'}'
        '${found.missing.isEmpty ? '' : '. Not found on this PC: ${found.missing.take(5).join(', ')}'
            '${found.missing.length > 5 ? ' and ${found.missing.length - 5} more' : ''}'}';
    notifyListeners();
    return status;
  }

  // ------------------------------------------------- remove vocals (AI)

  /// Pro on Windows: makes AI instrumentals (see [VocalRemover]); null when
  /// the tools aren't installed (Basic, the tablet, tests).
  VocalRemover? vocalRemover;

  /// Each song's AI instrumental: the song's path → the instrumental's.
  Map<String, String> vocalRemoved = {};

  /// Songs waiting to have their vocals removed, and the one being done.
  final List<Track> vocalJobs = [];
  Track? vocalJob;
  String vocalJobStep = '';
  DateTime? _vocalJobSince;
  Timer? _vocalTicker;

  Future<void> _loadVocalRemoved() async {
    try {
      final m = jsonDecode(await db.getMeta('vocal_removed') ?? '{}') as Map<String, dynamic>;
      vocalRemoved = {for (final e in m.entries) if (e.value is String) e.key: e.value as String};
    } catch (_) {}
  }

  /// True when [t] has an AI instrumental that's still there.
  bool hasInstrumental(Track t) {
    final path = vocalRemoved[t.path];
    return path != null && File(path).existsSync();
  }

  /// Queues [tracks] to have their vocals removed, one at a time in the
  /// background. Instrumentals themselves are skipped.
  void removeVocals(List<Track> tracks) {
    if (vocalRemover == null) return;
    for (final t in tracks) {
      if (VocalRemover.isInstrumental(t.path)) continue;
      if (vocalJob?.path == t.path || vocalJobs.any((j) => j.path == t.path)) continue;
      vocalJobs.add(t);
    }
    notifyListeners();
    if (vocalJob == null) unawaited(_runVocalJobs());
  }

  Future<void> _runVocalJobs() async {
    final remover = vocalRemover;
    if (remover == null) return;
    var made = 0;
    String? lastOut;
    final failed = <String>[];
    while (vocalJobs.isNotEmpty) {
      final t = vocalJob = vocalJobs.removeAt(0);
      _vocalJobSince = DateTime.now();
      vocalJobStep = 'Starting…';
      _vocalTicker?.cancel();
      _vocalTicker = Timer.periodic(const Duration(seconds: 1), (_) => _showVocalJob());
      _showVocalJob();
      try {
        final out = await remover.remove(t, onStep: (s) {
          vocalJobStep = s;
          _showVocalJob();
        });
        vocalRemoved[t.path] = out;
        await db.setMeta('vocal_removed', jsonEncode(vocalRemoved));
        made++;
        lastOut = out;
        for (final d in decks) {
          await d.instrumentalReady(t);
        }
      } catch (e) {
        failed.add('${t.title}: $e');
      }
    }
    _vocalTicker?.cancel();
    vocalJob = null;
    vocalJobStep = '';
    // The instrumentals go into the library, so they can be found and queued.
    if (made > 0) await _scanVocalRemovedFolder(remover.outDir);
    status = [
      if (made > 0) '✓ Vocals removed from $made song${made == 1 ? '' : 's'}: in ${p.basename(p.dirname(lastOut!))}',
      if (failed.isNotEmpty) '⚠ Could not remove vocals: ${failed.join('; ')}',
    ].join('   ');
    notifyListeners();
  }

  void _showVocalJob() {
    final t = vocalJob;
    if (t == null) return;
    final secs = DateTime.now().difference(_vocalJobSince ?? DateTime.now()).inSeconds;
    final left = vocalJobs.isEmpty ? '' : ' (${vocalJobs.length} more waiting)';
    status = '🎤 Removing vocals: ${t.title} – $vocalJobStep ${secs ~/ 60}:${(secs % 60).toString().padLeft(2, '0')}$left';
    notifyListeners();
  }

  Future<void> _scanVocalRemovedFolder(String folder) async {
    try {
      final roots = await db.folders.roots();
      final root = roots.where((r) => p.equals(r.path, folder)).firstOrNull;
      if (root == null) {
        await scanner.addAndScan(folder);
      } else {
        await scanner.scanRoot(root.id);
      }
      await _reloadFolders();
      await refreshResults();
    } catch (_) {
      // The instrumentals are made; they'll be found at the next rescan.
    }
  }

  // ------------------------------------------------------- song requests

  /// The song-request list's link (☰ Menu → Song requests). While EZTiger is
  /// open, each song the DJ adds to the singing queue there comes into
  /// Tonight's playlist with the singer's name. Empty: off. On the PC that
  /// runs the request list ("Start song requests") it is `localhost:8080`;
  /// a tablet uses the DJ link that the request list's window shows.
  String requestsLink = Platform.isWindows ? 'localhost:8080' : '';

  /// The online request list's DJ link, kept while [requestsLink] is switched
  /// to this PC (a venue with no signal), so it is one tap to go back.
  String onlineRequestsLink = '';

  /// True when [requestsLink] is the online request list (singers use their
  /// own mobile data), not this PC or another device on the Wi-Fi.
  bool get requestsOnline => RequestServer.parse(requestsLink)?.online ?? false;

  /// How the link to the request list is doing, for the menu.
  RequestsState requestsState = RequestsState.off;

  Timer? _requestsTimer;
  bool _requestsBusy = false;
  HttpClient? _requestsHttp;

  /// Requests already put in Tonight's playlist (true) or not found (false),
  /// so one is never added twice while the request list is told.
  final Map<String, bool> _requestsTaken = {};

  /// Starts checking the request list every few seconds (or stops, when the
  /// link is empty). Called once EZTiger is on screen.
  void startSongRequests() {
    _requestsTimer?.cancel();
    _requestsTimer = null;
    // The singer app takes no requests.
    if (singerApp || RequestServer.parse(requestsLink) == null) {
      _setRequestsState(RequestsState.off);
      return;
    }
    _setRequestsState(RequestsState.connecting);
    _requestsTimer = Timer.periodic(const Duration(seconds: 3), (_) => checkSongRequests());
    unawaited(checkSongRequests());
  }

  /// Where the request list's files are installed; replaced in tests.
  String Function() requestTools = requestToolsDir;

  /// Starts a program in the background; replaced in tests.
  Future<void> Function(String exe, List<String> args) launch =
      (exe, args) => Process.start(exe, args, mode: ProcessStartMode.detached);

  /// Asks the request list on this PC something ('GET /status',
  /// 'POST /dj/quit'); true when it answered. Replaced in tests.
  Future<bool> Function(String method, String path) askRequestList = _askLocalRequestList;

  static Future<bool> _askLocalRequestList(String method, String path) async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 2);
    try {
      final rq = await http.open(method, 'localhost', 8080, path);
      final rs = await rq.close().timeout(const Duration(seconds: 3));
      await rs.drain<void>();
      return rs.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      http.close(force: true);
    }
  }

  /// How long to wait between checks while the request list starts or stops.
  Duration requestListTick = const Duration(milliseconds: 250);

  Future<bool> _waitForRequestList({required bool up, required int tries}) async {
    for (var i = 0; i < tries; i++) {
      if (await askRequestList('GET', '/status') == up) return true;
      await Future<void>.delayed(requestListTick);
    }
    return false;
  }

  /// ☰ Menu → Start song requests (Windows): builds the singers' page from
  /// this library, stops any request list already running (it may be serving
  /// an older page), starts it again in the background, opens its DJ list in
  /// the browser, connects EZTiger to it, and points the songbook QR code at
  /// the singers' page on this PC. Returns how many songs are on the page.
  Future<int> startRequestList() async {
    final tools = requestTools();
    final template = File(p.join(tools, 'request-template.html'));
    final server = File(p.join(tools, 'request-server.ps1'));
    final online = RequestServer.parse(requestsLink);
    if (!template.existsSync() || (!server.existsSync() && !(online?.online ?? false))) {
      throw StateError("The song-request list isn't installed with this copy of EZTiger. Reinstall EZTiger Pro Karaoke.");
    }
    final logo = File(p.join(tools, 'eztiger-logo.png'));
    final rootPaths = roots.map((r) => r.path).toList();
    final songs = [
      for (final r in await db.tracks.requestSongs())
        (title: r.title, artist: r.artist, brand: brandOf(r.folder, rootPaths), code: p.basename(r.folder)),
    ];
    if (songs.isEmpty) throw StateError('Add your karaoke folder first: the request page lists its songs.');
    var name = songbookTitle.trim().isEmpty ? 'EZTiger Karaoke' : songbookTitle.trim();
    var logoBytes = logo.existsSync() ? logo.readAsBytesSync() : null;
    var logoType = 'image/png';
    // ☰ Menu → Venue branding: the page shows the venue's name and logo, "Powered by EZTiger Entertainments" below.
    Venue? venue;
    try {
      venue = isPro ? VenueStore().active() : null;
    } catch (_) {}
    if (venue != null) {
      name = venue.name;
      if (venue.logoPath case final l?) {
        try {
          logoBytes = File(l).readAsBytesSync();
          final ext = p.extension(l).toLowerCase();
          logoType = ext == '.jpg' || ext == '.jpeg' ? 'image/jpeg' : ext == '.webp' ? 'image/webp' : ext == '.gif' ? 'image/gif' : 'image/png';
        } catch (_) {}
      }
    }
    final page = requestPageHtml(
      template: template.readAsStringSync(),
      name: name,
      logoBase64: logoBytes != null ? base64Encode(logoBytes) : '',
      skin: skin,
      lightScreen: !dark,
      songs: songs,
      venue: venue != null,
      logoType: logoType,
      tagline: venue?.tagline ?? '',
    );
    if (online != null && online.online) {
      // The online request list: put the page with this library's songs on it,
      // open its DJ list, and point the songbook QR code at it.
      final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      try {
        await publishRequestPage(online, http, page.html, name);
      } on RequestServerRefused {
        throw StateError("The online request list didn't accept the DJ link. Copy the DJ link again (☰ Menu → Song requests).");
      } on SocketException {
        throw StateError("Can't reach the online request list. Check this PC is on the internet (the venue Wi-Fi or your phone's hotspot).");
      } on TimeoutException {
        throw StateError("Can't reach the online request list. Check this PC is on the internet (the venue Wi-Fi or your phone's hotspot).");
      } on HttpException catch (e) {
        throw StateError('The online request list said: ${e.message}');
      } finally {
        http.close(force: true);
      }
      // The Wi-Fi request list on this PC isn't needed now: stop it, so only one list takes requests.
      if (await askRequestList('GET', '/status')) await askRequestList('POST', '/dj/quit');
      await openInBrowser(online.djList);
      setSongbook(url: online.singerPage);
      setRequestsLink(requestsLink);
      return page.count;
    }
    final data = Directory(requestDataDir())..createSync(recursive: true);
    final pagePath = p.join(data.path, 'request-songs.html');
    File(pagePath).writeAsStringSync(page.html);
    if (await askRequestList('GET', '/status')) {
      await askRequestList('POST', '/dj/quit');
      if (!await _waitForRequestList(up: false, tries: 40)) {
        throw StateError('Another request list is still running on this PC. Stop it from its DJ list ("Stop the request list"), then try again.');
      }
    }
    await launch('powershell', [
      '-NoProfile',
      '-ExecutionPolicy',
      'Bypass',
      '-WindowStyle',
      'Hidden',
      '-File',
      server.path,
      '-Page',
      pagePath,
      '-Folder',
      p.join(data.path, 'list'),
      '-NoBrowser',
    ]);
    // A big library makes a big page: give it time to load.
    if (!await _waitForRequestList(up: true, tries: 120)) {
      throw StateError("The request list didn't start. If Windows asked about PowerShell and the network, choose Allow, then try again.");
    }
    await openInBrowser('http://localhost:8080/dj');
    setRequestsLink('localhost:8080');
    if (await detectPcAddress() != null) useThisPcForQr();
    return page.count;
  }

  /// Opens a web page in the default browser. (explorer.exe won't open a
  /// link with ?key=… in it, so Windows' own link opener is used.)
  Future<void> openInBrowser(String url) => launch('rundll32', ['url.dll,FileProtocolHandler', url]);

  /// Tells the desktop "Start song requests" icon which list to open: the
  /// online DJ list while requests are online, else the Wi-Fi list on this PC.
  void _tellDesktopIcon() {
    if (!Platform.isWindows || !_settingsLoaded) return;
    try {
      final f = File(p.join(requestDataDir(), 'online-dj-link.txt'));
      final server = RequestServer.parse(requestsLink);
      if (server != null && server.online) {
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(server.djList);
      } else if (f.existsSync()) {
        f.deleteSync();
      }
    } catch (_) {
      // The icon then starts the Wi-Fi list, as before.
    }
  }

  /// EZTiger's own online request service: each DJ gets their own request
  /// page and DJ list on it (☰ Menu → Song requests → Get my online request page).
  static const onlineRequestService = 'https://eztiger-requests.eztiger-requests.workers.dev';

  /// Signs this DJ up on [onlineRequestService]; replaced in tests.
  Future<String> Function(HttpClient http, String name) registerOnline =
      (http, name) => RequestServer.register(http, onlineRequestService, name);

  /// ☰ Menu → Song requests → Get my online request page: a request page and
  /// DJ list of this DJ's own on EZTiger's online service, connected straight
  /// away. Then Start song requests puts their songs on it.
  Future<void> getOnlineRequestPage() async {
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final name = songbookTitle.trim().isEmpty ? 'Karaoke' : songbookTitle.trim();
      setRequestsLink(await registerOnline(http, name));
    } on SocketException {
      throw StateError("Can't reach the online request service. Check this PC is on the internet.");
    } on TimeoutException {
      throw StateError("Can't reach the online request service. Check this PC is on the internet.");
    } on HttpException catch (e) {
      throw StateError(e.message);
    } finally {
      http.close(force: true);
    }
  }

  /// Sends the singers' page to the online request list; replaced in tests.
  Future<void> Function(RequestServer server, HttpClient http, String html, String name) publishRequestPage =
      (server, http, html, name) => server.publishPage(http, html, name: name);

  void setRequestsLink(String link) {
    requestsLink = link.trim();
    if (RequestServer.parse(requestsLink)?.online ?? false) onlineRequestsLink = requestsLink;
    _tellDesktopIcon();
    _requestsTaken.clear();
    _sentDjEntries = '';
    notifyListeners();
    startSongRequests();
  }

  /// Set once EZTiger closes: a request-list check still under way then changes nothing.
  bool _disposed = false;

  void _setRequestsState(RequestsState v) {
    if (_disposed || requestsState == v) return;
    requestsState = v;
    notifyListeners();
  }

  /// Puts the songs waiting in the request list's singing queue into
  /// Tonight's playlist, in order, each with its singer's name.
  Future<void> checkSongRequests() async {
    final server = RequestServer.parse(requestsLink);
    if (server == null || _requestsBusy) return;
    _requestsBusy = true;
    try {
      final http = _requestsHttp ??= HttpClient()..connectionTimeout = const Duration(seconds: 3);
      final qrHost = isLocalNetworkUrl(songbookUrl) ? Uri.tryParse(songbookUrl.trim())?.host : null;
      final waiting = await server.waiting(http, ip: qrHost ?? pcAddress);
      _setRequestsState(RequestsState.connected);
      for (final r in waiting) {
        if (_disposed) return;
        if (!_requestsTaken.containsKey(r.id)) {
          final t = await findRequestedSong(r);
          if (t != null) _fromRequests.add(await enqueue(t, singer: r.singer.isEmpty ? null : r.singer));
          _requestsTaken[r.id] = t != null;
          status = t != null
              ? '🎤 From the request list: ${r.singer.isEmpty ? '' : '${r.singer} – '}${t.title}'
              : '⚠ Request not in the library: ${r.title} – ${r.artist}${r.singer.isEmpty ? '' : ' (${r.singer})'}';
          notifyListeners();
        }
        await server.collected(http, r.id, found: _requestsTaken[r.id]!);
      }
      await _syncDjEntries(server, http);
    } on RequestServerRefused {
      _setRequestsState(RequestsState.needsCode);
    } catch (_) {
      _setRequestsState(RequestsState.unreachable);
    } finally {
      _requestsBusy = false;
    }
  }

  /// Tonight's playlist entries that came from the request list (already on it).
  final Set<int> _fromRequests = {};

  /// What was last sent with [_syncDjEntries], so it is only sent on a change.
  String _sentDjEntries = '';

  /// The songs in Tonight's playlist with a singer's name that the DJ added
  /// here (a paper slip, say), for the request list's singing queue, where
  /// they show shaded as the DJ's. Songs without a singer (background music)
  /// stay off it. The request list also skips any that match a singer's own
  /// request, so a request isn't shown twice after EZTiger restarts.
  List<Map<String, Object?>> get djEntries => [
    for (final e in queue)
      if ((e.singer ?? '').trim().isNotEmpty && !_fromRequests.contains(e.id))
        {
          'id': e.id,
          'singer': e.singer!.trim(),
          'title': e.track.title,
          'artist': e.track.artist ?? '',
          'played': e.played,
        },
  ];

  Future<void> _syncDjEntries(RequestServer server, HttpClient http) async {
    final items = djEntries;
    final sent = jsonEncode(items);
    if (sent == _sentDjEntries) return;
    try {
      await server.syncDjEntries(http, items);
      _sentDjEntries = sent;
    } on RequestServerRefused {
      rethrow;
    } catch (_) {
      // Try again on the next check; requests still come in meanwhile.
    }
  }

  /// The library's copy of a requested song: the exact file when the request
  /// list knows it, else the song with the same title (and artist).
  Future<Track?> findRequestedSong(SongRequest r) async {
    if (r.path.isNotEmpty) {
      final t = await db.tracks.byPath(r.path);
      if (t != null) return t;
    }
    if (r.file.isNotEmpty) {
      final t = await db.tracks.byPathEnding(r.file);
      if (t != null) return t;
    }
    final title = normalize(r.title), artist = normalize(r.artist);
    if (title.isEmpty) return null;
    bool sameArtist(Track t) {
      final a = normalize(t.artist ?? '');
      return artist.isEmpty || a == artist || (a.isNotEmpty && (a.contains(artist) || artist.contains(a)));
    }

    for (final q in ['${r.title} ${r.artist}', r.title]) {
      for (final g in await db.search.search(q, limit: 30)) {
        for (final t in g.versions) {
          if (normalize(t.title) == title && sameArtist(t)) return t;
        }
      }
    }
    return null;
  }

  // ------------------------------------------------------------- playing

  /// Plays a queue entry now.
  Future<void> playEntry(QueueEntry e) => _cue(e, autostart: true);

  /// Plays a track straight away, without queueing it.
  Future<void> playNow(Track t, {bool autostart = true}) async {
    holdForReview = false;
    nowPlayingQueueId = null;
    _endFade();
    await engine.load(t, autostart: autostart, skipSilence: autocue);
    notifyListeners();
  }

  Future<void> playPause() async {
    if (engine.current == null) {
      final next = upNext;
      if (next != null) await playEntry(next);
      return;
    }
    await engine.playPause();
  }

  /// ⏭: the current song counts as sung, and the next one starts.
  Future<void> next({Duration? fadeIn}) async {
    await _finishCurrent();
    final up = upNext;
    if (up != null) {
      await _cue(up, autostart: true, fadeIn: fadeIn);
    } else {
      await engine.stop();
    }
  }

  /// ⏮: back to the start of the song.
  Future<void> previous() => engine.restart();

  Future<void> _cue(QueueEntry e, {required bool autostart, Duration? fadeIn, Duration? fadeOutOld}) async {
    holdForReview = false;
    if (standby != null) return _cueOnOtherDeck(e, autostart: autostart, fadeIn: fadeIn, fadeOutOld: fadeOutOld);
    nowPlayingQueueId = e.id;
    _endFade();
    // Autocue (and a crossfade) start the song at its first note.
    await engine.load(
      e.track,
      singer: e.singer,
      autostart: autostart,
      fadeIn: fadeIn,
      skipSilence: autocue || fadeIn != null,
    );
    notifyListeners();
  }

  /// 2-deck mode: the song (usually already waiting there) starts on the
  /// other deck, which becomes the live one. The old deck stops, or fades
  /// out over [fadeOutOld] while the new song comes in, and then takes the
  /// next song in the queue.
  Future<void> _cueOnOtherDeck(QueueEntry e, {required bool autostart, Duration? fadeIn, Duration? fadeOutOld}) async {
    await _standbyChain;
    final sb = standby!, old = engine;
    if (standbyQueueId != e.id || sb.current == null || _oldFading) {
      _oldFading = false;
      standbyQueueId = e.id;
      await sb.load(e.track, singer: e.singer, autostart: false, skipSilence: autocue || fadeIn != null);
    }
    _live = 1 - _live;
    standbyQueueId = null;
    nowPlayingQueueId = e.id;
    _endFade();
    await sb.matchLevel(old);
    notifyListeners();
    if (autostart) await sb.play(fadeIn: fadeIn);
    final song = old.current;
    if (song != null && fadeOutOld != null && old.playing) {
      _oldFading = true;
      unawaited(
        old.fadeOut(over: fadeOutOld).then((_) async {
          if (!_oldFading || identical(old, engine) || !identical(old.current, song)) return;
          _oldFading = false;
          await old.stop();
          await _cueStandby();
        }),
      );
      return;
    }
    if (song != null) await old.stop();
    await _cueStandby();
  }

  Future<void> _finishCurrent() async {
    final id = nowPlayingQueueId;
    nowPlayingQueueId = null;
    if (id != null) {
      await db.queue.markSung(id);
    } else if (engine.current != null && engine.position > const Duration(seconds: 30)) {
      await db.history.log(engine.current!.id, singer: engine.singer);
    }
    // The Last played column catches up with the song just played.
    if (engine.current case final cur?) {
      try {
        lastPlayed.addAll(await db.history.lastPlayed([cur.id]));
      } catch (_) {}
    }
    await _reloadQueue();
    if (view == ResultsView.history) await refreshResults();
  }

  Future<void> _onTrackFinished() async {
    if (_fading) return; // the crossfade moves on to the next song itself
    await _finishCurrent();
    final next = upNext;
    if (next == null) {
      await engine.stop();
      return;
    }
    if (mode == PlayMode.autoplay || crossfade) {
      await _cue(next, autostart: true, fadeIn: crossfade ? fadeInLength : null);
    } else if (autocue) {
      await _cue(next, autostart: false); // ready to go, paused
    } else {
      await engine.stop();
    }
  }

  /// Crossfade: near the end of the music (before any silence at the end of
  /// the file), when another song is queued, fade it out and bring the next
  /// one in at its first note. Works in either play mode.
  void _watchForCrossfade() {
    if (!crossfade || _fading || !engine.playing || engine.current == null || upNext == null) return;
    final end = engine.audioEnd;
    if (end < const Duration(seconds: 8)) return;
    var left = end - engine.position;
    if (left > fadeOutTime) return;
    if (left < const Duration(milliseconds: 200)) left = const Duration(milliseconds: 200); // already in the silence
    if (identical(engine.current, _noFadeFor)) return;
    _startCrossfade(left);
  }

  void _startCrossfade(Duration over) {
    if (standby != null && fadeOverlap) {
      // Two decks: the next song comes in on the other deck while this one
      // fades out, overlapping.
      _fading = true;
      () async {
        await _finishCurrent();
        final up = upNext;
        if (up == null) {
          _fading = false;
          return;
        }
        await _cue(up, autostart: true, fadeIn: fadeInLength, fadeOutOld: over);
      }();
      return;
    }
    _fading = true;
    final token = ++_fadeToken;
    final song = engine.current;
    // Pro fades all the way out; Basic dips to a third.
    engine.fadeOut(over: over, to: isPro ? 0 : fadeLevel).then((done) async {
      if (token != _fadeToken) return; // something else already moved on
      _fading = false;
      if (!identical(engine.current, song)) return;
      if (done) {
        await next(fadeIn: fadeInLength);
      } else {
        _noFadeFor = song; // paused or volume moved: let it play out
      }
    });
  }

  void _endFade() {
    _fadeToken++;
    _fading = false;
  }

  // ----------------------------------------------------------- selection

  /// A click on result [i]: plain click selects just it, Ctrl toggles it,
  /// Shift selects the block from the last click.
  void selectRow(int i, {bool shift = false, bool ctrl = false}) {
    if (shift && _anchor != null) {
      if (!ctrl) selection.clear();
      final a = _anchor!, lo = a < i ? a : i, hi = a < i ? i : a;
      for (var k = lo; k <= hi; k++) {
        selection.add(k);
      }
    } else if (ctrl) {
      selection.contains(i) ? selection.remove(i) : selection.add(i);
      _anchor = i;
    } else {
      selection
        ..clear()
        ..add(i);
      _anchor = i;
    }
    notifyListeners();
  }

  void selectAll() {
    selection
      ..clear()
      ..addAll(List.generate(results.length, (i) => i));
    notifyListeners();
  }

  void clearSelection() {
    selection.clear();
    notifyListeners();
  }

  /// The rows being acted on: the selection, or just [orRow] when it is not
  /// part of it.
  List<int> selectedRows({int? orRow}) {
    if (orRow != null && !selection.contains(orRow)) return [orRow];
    return selection.where((i) => i < results.length).toList()..sort();
  }

  /// The selected songs in list order, or just row [orRow] when it is not
  /// part of the selection.
  List<Track> selectedTracks({int? orRow}) {
    if (orRow != null && !selection.contains(orRow)) return [results[orRow].primary];
    final rows = selection.where((i) => i < results.length).toList()..sort();
    return [for (final i in rows) results[i].primary];
  }

  /// Ctrl+C: remembers the songs, and puts "Title - Artist" lines on the
  /// Windows clipboard so they can be pasted into Notepad or an email.
  String copy(List<Track> tracks) {
    copied = tracks;
    _copiedText = tracks.map((t) => t.artist == null ? t.title : '${t.title} - ${t.artist}').join('\r\n');
    status = 'Copied ${tracks.length} ${tracks.length == 1 ? 'song' : 'songs'}';
    notifyListeners();
    return _copiedText;
  }

  /// Turns pasted clipboard text into songs: the songs copied here if the
  /// text is ours, otherwise the best match for each line of a song list.
  Future<List<Track>> songsFromClipboard(String? text) async {
    String norm(String x) => x.replaceAll('\r\n', '\n').trim();
    if (text == null || norm(text).isEmpty || (copied.isNotEmpty && norm(text) == norm(_copiedText))) return copied;
    final matches = await db.search.matchList(text);
    final missing = [
      for (final m in matches)
        if (m.$2 == null) m.$1,
    ];
    status =
        'Matched ${matches.length - missing.length} of ${matches.length} lines'
        '${missing.isEmpty ? '' : ' · not found: ${missing.take(5).join(', ')}${missing.length > 5 ? '…' : ''}'}';
    notifyListeners();
    return [
      for (final m in matches)
        if (m.$2 != null) m.$2!,
    ];
  }

  /// Pastes clipboard [text] into a playlist (see [songsFromClipboard]).
  Future<void> paste(int playlistId, String? text) async {
    final tracks = await songsFromClipboard(text);
    final note = status.startsWith('Matched') ? status : null;
    await addToPlaylist(playlistId, tracks);
    if (note != null) {
      status = note.replaceFirst('Matched', 'Pasted');
      notifyListeners();
    }
  }

  /// Songs dropped at position [at] in a playlist. Songs dragged within the
  /// same playlist are moved, anything else is added.
  Future<void> dropIntoPlaylist(int playlistId, SongDrag d, int at) async {
    if (d.playlistId == playlistId) {
      await db.playlists.moveBlock(playlistId, d.positions, at);
    } else {
      await db.playlists.insertAll(playlistId, d.tracks.map((t) => t.id), at: at);
    }
    await _reloadPlaylists();
    if (view == ResultsView.playlist && selectedPlaylistId == playlistId) await refreshResults();
  }

  /// Songs dropped at position [at] in the queue (moved if they came from it).
  Future<void> dropIntoQueue(SongDrag d, int at) async {
    if (d.queueIds.isNotEmpty) {
      await db.queue.moveBlock(d.queueIds, at);
      await _reloadQueue();
      await _cueStandby();
      return;
    }
    await db.queue.insertAll(d.tracks.map((t) => t.id), at: at);
    await _reloadQueue();
    await _autocue();
  }

  /// Songs dropped on the player: the first is loaded paused, ready to
  /// play, and the rest go to the top of the queue so they come next.
  Future<void> dropOnPlayer(SongDrag d) async {
    if (d.tracks.isEmpty) return;
    if (d.queueIds.isNotEmpty) {
      final e = queue.where((q) => q.id == d.queueIds.first).firstOrNull;
      if (e != null) await playEntry(e);
      return;
    }
    if (d.tracks.length > 1) {
      await db.queue.insertAll(d.tracks.skip(1).map((t) => t.id), at: 0);
      await _reloadQueue();
    }
    await playNow(d.tracks.first, autostart: false); // loaded paused, ready to go
  }

  Future<void> enqueueAll(List<Track> tracks) async {
    for (final t in tracks) {
      await enqueue(t);
    }
  }

  /// Removes the selected rows from the open playlist.
  Future<void> removeSelectedFromPlaylist() async {
    final id = selectedPlaylistId;
    if (view != ResultsView.playlist || id == null || selection.isEmpty) return;
    await db.playlists.removePositions(id, selection.toList());
    await _reloadPlaylists();
    await refreshResults();
  }

  // ----------------------------------------------------------- playlists

  Future<void> _reloadPlaylists() async {
    playlists = await db.playlists.all();
    notifyListeners();
  }

  /// Makes a playlist, optionally filled with [tracks]. Returns its id, or
  /// null when the name is empty or taken.
  Future<int?> createPlaylist(String name, {List<Track> tracks = const []}) async {
    if (name.trim().isEmpty) return null;
    int? id;
    try {
      id = await db.playlists.create(name);
      if (tracks.isNotEmpty) await db.playlists.addAll(id, tracks.map((t) => t.id));
      status = 'Made "${name.trim()}"${tracks.isEmpty ? '' : ' with ${tracks.length} songs'}';
    } catch (_) {
      status = 'There is already a playlist called "$name"';
    }
    await _reloadPlaylists();
    return id;
  }

  Future<void> deletePlaylist(Playlist p) async {
    await db.playlists.delete(p.id);
    if (showPlans.remove(p.id) != null) await _saveShows();
    if (selectedPlaylistId == p.id) {
      selectedPlaylistId = null;
      view = ResultsView.search;
    }
    await _reloadPlaylists();
    await refreshResults();
  }

  Future<void> addToPlaylist(int playlistId, List<Track> tracks) async {
    if (tracks.isEmpty) return;
    await db.playlists.addAll(playlistId, tracks.map((t) => t.id));
    final name = playlists.where((p) => p.id == playlistId).map((p) => p.name).firstOrNull ?? 'playlist';
    status = 'Added ${tracks.length} ${tracks.length == 1 ? 'song' : 'songs'} to $name';
    await _reloadPlaylists();
    if (view == ResultsView.playlist && selectedPlaylistId == playlistId) await refreshResults();
  }

  /// The playlist last loaded into the queue, so the changes made to the
  /// set while singing can be saved back to it (EZTiger Pro).
  int? queuePlaylistId;
  Playlist? get queuePlaylist => playlists.where((p) => p.id == queuePlaylistId).firstOrNull;

  /// True after a playlist is loaded into the queue while nothing plays:
  /// the players stay empty so the running order can be checked first.
  /// Starting a song (double-click the top one) ends it; with 2 decks the
  /// next song then waits on the other deck as usual.
  bool holdForReview = false;

  /// Adds a saved playlist's songs to the queue, and remembers it. Nothing
  /// is loaded into the players unless a song is already playing.
  Future<void> loadPlaylistIntoQueue(int playlistId) async {
    final p = playlists.where((p) => p.id == playlistId).firstOrNull;
    if (p == null) return;
    final idle = !engine.playing && !(standby?.playing ?? false);
    if (idle) holdForReview = true;
    status = idle
        ? 'Added "${p.name}" to $theQueue: check the order, then double-click the first song to start'
        : 'Added "${p.name}" to $theQueue';
    await enqueueAll(await showTracks(playlistId));
    queuePlaylistId = playlistId;
    notifyListeners();
  }

  /// Pro: the playlist becomes the queue as it is now, sung songs and all,
  /// in the order on screen.
  Future<void> replacePlaylistWithQueue(int playlistId) async {
    final old = await db.playlists.tracks(playlistId);
    if (old.isNotEmpty) await db.playlists.removePositions(playlistId, List.generate(old.length, (i) => i));
    // A planned show's break music stays in its intervals, not the songs.
    final music = {for (final m in showPlans[playlistId]?.musicPaths ?? const <String>[]) _pathKey(m)};
    await db.playlists.addAll(playlistId, [
      for (final e in queue)
        if (!music.contains(_pathKey(e.track.path))) e.track.id,
    ]);
    final p = playlists.where((p) => p.id == playlistId).firstOrNull;
    status = 'Saved $theQueue to "${p?.name ?? 'the playlist'}"';
    await _reloadPlaylists();
    if (view == ResultsView.playlist && selectedPlaylistId == playlistId) await refreshResults();
  }

  Future<void> saveQueueTo(int playlistId) async {
    await db.playlists.addQueue(playlistId);
    await _reloadPlaylists();
  }

  Future<void> removeFromPlaylist(int position) async {
    final id = selectedPlaylistId;
    if (id == null) return;
    await db.playlists.removeAt(id, position);
    await _reloadPlaylists();
    await refreshResults();
  }

  Future<void> openPlaylist(Playlist p) async {
    view = ResultsView.playlist;
    selectedPlaylistId = p.id;
    await refreshResults();
  }

  Future<void> openHistory() async {
    view = ResultsView.history;
    await refreshResults();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    _requestsTimer?.cancel();
    _requestsHttp?.close(force: true);
    _vocalTicker?.cancel();
    for (final (i, d) in decks.indexed) {
      d.removeListener(_deckListeners[i]);
    }
    super.dispose();
  }
}

/// The real key and tempo analysis: decodes [media] with the libmpv the app
/// ships, in a background isolate, so the screen never stalls.
Future<TrackAnalysis?> analyseInBackground(String media, String tempDir) {
  final lib = libmpvPath();
  return Isolate.run(() => analyseMediaFile(media, tempDir: tempDir, libmpvPath: lib));
}

/// The real waveform: decodes the whole of [media] at low quality with the
/// app's libmpv, in a background isolate.
Future<Uint8List?> waveformInBackground(String media, String tempDir) {
  final lib = libmpvPath();
  return Isolate.run(() => waveformOfFile(media, tempDir: tempDir, libmpvPath: lib));
}

/// Where the app's libmpv is: beside eztiger.exe on Windows; found by name
/// elsewhere.
String libmpvPath() =>
    Platform.isWindows ? p.join(p.dirname(Platform.resolvedExecutable), defaultLibmpvName()) : defaultLibmpvName();
