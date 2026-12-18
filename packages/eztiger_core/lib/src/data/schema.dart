/// SQLite schema for the EZtiger library database.
///
/// Rules that matter (see README, "Decisions"):
///
/// * `playlist_tracks`, `queue` and `singer_history` reference `tracks(id)`
///   with `ON DELETE CASCADE`. Never write to `tracks` with
///   `INSERT OR REPLACE`: REPLACE deletes the old row first, which silently
///   wipes playlists and history. The scanner INSERTs new rows and UPDATEs
///   existing rows by id, so a track's id is stable for the life of its file.
/// * Columns starting `user_` hold Dean's own tag edits. The scanner never
///   writes them, so edits survive every rescan.
library;

/// 2: queue.played_at (played songs stay in the queue).
/// 3: track_analysis (each song's key and tempo).
/// 4: group_key ignores a leading "The" on the artist (rewritten for every track).
/// 5: file_title / file_artist (from the file name) and tag_title / tag_artist
///    (from the ID3 or MP4 tags); title / artist hold whichever the library
///    uses (meta 'names_from': 'tags', the usual, or 'files').
/// 6: folders.songbook_private (kept out of the audience songbook and the
///    song-request page, and so is everything below it).
/// 7: track_waveform and hot_cues (DJ mode's decks).
const int schemaVersion = 7;

const String songbookPrivateStatement = 'ALTER TABLE folders ADD COLUMN songbook_private INTEGER NOT NULL DEFAULT 0';

/// SQL true when the folder `f` is, or is inside, a folder kept out of the
/// songbook. Works with \ and / paths; new subfolders follow by themselves.
const String folderPrivateSql = '''
EXISTS(SELECT 1 FROM folders pv WHERE pv.songbook_private = 1 AND (pv.id = f.id OR (
  substr(f.path, 1, length(pv.path)) = pv.path AND substr(f.path, length(pv.path) + 1, 1) IN ('/', '\\'))))''';

/// Bump when the filename parser or classification rules change. A scan that
/// sees a different value re-parses every track (as UPDATEs, ids unchanged).
/// 2: reads each song's title and artist tags too.
const int parserVersion = 2;

const List<String> namesColumnsStatements = [
  'ALTER TABLE tracks ADD COLUMN file_title TEXT',
  'ALTER TABLE tracks ADD COLUMN file_artist TEXT',
  'ALTER TABLE tracks ADD COLUMN tag_title TEXT',
  'ALTER TABLE tracks ADD COLUMN tag_artist TEXT',
  'ALTER TABLE folders ADD COLUMN names_from TEXT',
  'UPDATE tracks SET file_title = title, file_artist = artist',
];

const List<String> schemaStatements = [
  '''
CREATE TABLE meta (
  key   TEXT PRIMARY KEY,
  value TEXT NOT NULL
)''',
  '''
CREATE TABLE folders (
  id          INTEGER PRIMARY KEY,
  path        TEXT NOT NULL UNIQUE,
  parent_id   INTEGER REFERENCES folders(id) ON DELETE CASCADE,
  name        TEXT NOT NULL,
  -- 1 for folders Dean added to the library; rescans walk roots only.
  is_root     INTEGER NOT NULL DEFAULT 0,
  -- 0 when Dean has removed this folder from the searchable library.
  -- The scanner skips it and everything below it.
  included    INTEGER NOT NULL DEFAULT 1,
  -- Song names for this folder and below: 'tags', 'files', or NULL to
  -- follow the folder above it (and the library's setting at the top).
  names_from  TEXT,
  -- 1 to keep this folder and everything below it out of the audience
  -- songbook and the song-request page (still searchable by the DJ).
  songbook_private INTEGER NOT NULL DEFAULT 0,
  -- Tracks directly in this folder, and in it plus all its subfolders.
  track_count INTEGER NOT NULL DEFAULT 0,
  total_count INTEGER NOT NULL DEFAULT 0
)''',
  'CREATE INDEX idx_folders_parent ON folders(parent_id)',
  '''
CREATE TABLE tracks (
  id             INTEGER PRIMARY KEY,
  folder_id      INTEGER NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
  -- The playable file: .mp3 of a CDG pair, a video, an audio file or a .zip.
  path           TEXT NOT NULL UNIQUE,
  file_name      TEXT NOT NULL,
  -- cdg | cdg_zip | video | audio
  kind           TEXT NOT NULL,
  cdg_path       TEXT,
  lyrics_path    TEXT,
  lyrics_text    TEXT,
  has_stems      INTEGER NOT NULL DEFAULT 0,
  -- song | mix (long mix albums, slideshow videos and so on)
  category       TEXT NOT NULL DEFAULT 'song',
  size           INTEGER NOT NULL,
  mtime          INTEGER NOT NULL,
  -- Fingerprint of the companion files (cdg, lyrics, stems). Freshness is
  -- mtime AND pair_sig: dropping a .cdg beside an untouched .mp3 changes
  -- the track without changing the mp3's timestamp.
  pair_sig       TEXT NOT NULL,
  title          TEXT NOT NULL,
  artist         TEXT,
  -- The names from the file name, and from the file's tags (null if blank).
  file_title     TEXT,
  file_artist    TEXT,
  tag_title      TEXT,
  tag_artist     TEXT,
  version        TEXT,
  catalogue_code TEXT,
  -- Normalised artist|title, used to group copies of the same song.
  group_key      TEXT NOT NULL,
  user_title     TEXT,
  user_artist    TEXT,
  user_kind      TEXT,
  added_at       INTEGER NOT NULL
)''',
  'CREATE INDEX idx_tracks_folder ON tracks(folder_id)',
  'CREATE INDEX idx_tracks_type ON tracks(kind)',
  'CREATE INDEX idx_tracks_group ON tracks(group_key)',
  '''
CREATE TABLE playlists (
  id         INTEGER PRIMARY KEY,
  name       TEXT NOT NULL UNIQUE,
  created_at INTEGER NOT NULL
)''',
  '''
CREATE TABLE playlist_tracks (
  playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE,
  track_id    INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
  position    INTEGER NOT NULL,
  PRIMARY KEY (playlist_id, position)
)''',
  'CREATE INDEX idx_playlist_tracks_track ON playlist_tracks(track_id)',
  '''
CREATE TABLE queue (
  id        INTEGER PRIMARY KEY,
  track_id  INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
  singer    TEXT,
  position  INTEGER NOT NULL,
  played_at INTEGER
)''',
  '''
CREATE TABLE singer_history (
  id        INTEGER PRIMARY KEY,
  track_id  INTEGER NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
  singer    TEXT,
  sung_at   INTEGER NOT NULL
)''',
  'CREATE INDEX idx_history_sung_at ON singer_history(sung_at)',
  trackAnalysisStatement,
  ...djStatements,
];

/// DJ mode: each song's waveform, made the first time it loads on a deck
/// (by path, like [trackAnalysisStatement]; size and mtime say whether the
/// file has changed since), and the hot cues set on it, up to 4 a song.
const List<String> djStatements = [
  '''
CREATE TABLE IF NOT EXISTS track_waveform (
  path        TEXT PRIMARY KEY,
  size        INTEGER NOT NULL,
  mtime       INTEGER NOT NULL,
  -- How loud each 1/per_second of a second is, a byte each (0-255).
  peaks       BLOB NOT NULL,
  per_second  INTEGER NOT NULL
)''',
  '''
CREATE TABLE IF NOT EXISTS hot_cues (
  path  TEXT NOT NULL,
  slot  INTEGER NOT NULL,
  at_ms INTEGER NOT NULL,
  PRIMARY KEY (path, slot)
)''',
];

/// Each song's key and tempo, worked out the first time it loads into a
/// player. Keyed by file path (not track id) so it survives the song being
/// taken out of the library and put back; size and mtime say whether the
/// file has changed since.
const String trackAnalysisStatement = '''
CREATE TABLE IF NOT EXISTS track_analysis (
  path        TEXT PRIMARY KEY,
  size        INTEGER NOT NULL,
  mtime       INTEGER NOT NULL,
  -- C, C#, D, Eb … for majors, Cm, C#m … for minors; NULL if it couldn't tell.
  musical_key TEXT,
  bpm         REAL,
  analysed_at INTEGER NOT NULL
)''';

/// Full-text index. A standalone FTS5 table keyed by track id, holding
/// normalised text. It is rebuilt once at the end of a scan that changed
/// something (not maintained by triggers), and patched row by row when Dean
/// edits a track's tags.
const String ftsStatement = '''
CREATE VIRTUAL TABLE tracks_fts USING fts5(
  title, artist, version, folder, file, lyrics,
  tokenize = 'unicode61 remove_diacritics 2'
)''';
