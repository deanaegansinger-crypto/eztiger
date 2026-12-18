import 'package:eztiger_core/eztiger_core.dart';
import 'package:flutter/material.dart';

import '../app_state.dart';
import '../platform.dart';
import '../theme.dart';
import 'common.dart';

/// One column of a song table. A column with [fixed] keeps that width
/// (grown with the text size); the others share the rest of the row by
/// [weight], and can be made wider or narrower by dragging their edge.
class TableCol {
  const TableCol(this.id, this.label, {this.weight = 1, this.fixed, this.canHide = true, this.shownByDefault = true});
  final String id;
  final String label;
  final double weight;
  final double? fixed;
  final bool canHide;

  /// Shown until the column menu hides it; false for the extra columns
  /// (BPM, Key…) that are there to pick from.
  final bool shownByDefault;
}

/// The song list's columns (search, playlists and the songs sung). BPM,
/// Key, Length and Last played are there to pick from the column menu.
const resultColumns = [
  TableCol('title', 'Title', weight: 5, canHide: false),
  TableCol('artist', 'Artist', weight: 4),
  TableCol('bpm', 'BPM', fixed: 48, shownByDefault: false),
  TableCol('key', 'Key', fixed: 44, shownByDefault: false),
  TableCol('length', 'Length', fixed: 52, shownByDefault: false),
  TableCol('played', 'Last played', weight: 2, shownByDefault: false),
  TableCol('type', 'Type', fixed: 44),
  TableCol('location', 'Location', weight: 3),
];

/// The song list's columns in DJ mode: the tempo, key and length to mix
/// by, and when each song last played, so none comes round twice in a night.
const djColumns = [
  TableCol('title', 'Title', weight: 5, canHide: false),
  TableCol('artist', 'Artist', weight: 4),
  TableCol('bpm', 'BPM', fixed: 48),
  TableCol('key', 'Key', fixed: 44),
  TableCol('length', 'Length', fixed: 52),
  TableCol('played', 'Last played', weight: 2),
  TableCol('type', 'Type', fixed: 44),
  TableCol('location', 'Location', weight: 2),
];

/// The song list's columns in the Songbook view: title over artist, then
/// each collection that has the song.
const songbookColumns = [
  TableCol('song', 'Song', weight: 6, canHide: false),
  TableCol('versions', 'Versions', weight: 4),
  TableCol('type', 'Type', fixed: 44),
  TableCol('location', 'Location', weight: 2),
];

/// The queue's columns (Tonight's playlist).
const queueColumns = [
  TableCol('num', '#', fixed: 28, canHide: false),
  TableCol('title', 'Title', weight: 5, canHide: false),
  TableCol('artist', 'Artist — Singer', weight: 5),
  TableCol('bpm', 'BPM', fixed: 48, shownByDefault: false),
  TableCol('key', 'Key', fixed: 44, shownByDefault: false),
  TableCol('length', 'Length', fixed: 52, shownByDefault: false),
  TableCol('type', 'Type', fixed: 44),
  TableCol('played', 'Played', weight: 2),
  TableCol('location', 'Location', weight: 2),
  TableCol('remove', '', fixed: 24, canHide: false),
];

/// The queue's columns in DJ mode (Up next), with BPM, key and length.
const djQueueColumns = [
  TableCol('num', '#', fixed: 28, canHide: false),
  TableCol('title', 'Title', weight: 5, canHide: false),
  TableCol('artist', 'Artist', weight: 4),
  TableCol('bpm', 'BPM', fixed: 48),
  TableCol('key', 'Key', fixed: 44),
  TableCol('length', 'Length', fixed: 52),
  TableCol('type', 'Type', fixed: 44, shownByDefault: false),
  TableCol('played', 'Played', weight: 2),
  TableCol('location', 'Location', weight: 2, shownByDefault: false),
  TableCol('remove', '', fixed: 24, canHide: false),
];

double _weight(AppState s, String table, TableCol c) => s.columnWeights['$table.${c.id}'] ?? c.weight;

/// Whether [c] shows in [table]. The settings keep the columns switched
/// from how they start ([TableCol.shownByDefault]), so a column first hidden
/// is listed to show it, and one first shown is listed to hide it.
bool columnShown(AppState s, String table, TableCol c) {
  if (!c.canHide) return true;
  final switched = s.hiddenColumns.contains('$table.${c.id}');
  return c.shownByDefault ? !switched : switched;
}

List<TableCol> _visible(AppState s, String table, List<TableCol> cols) => [
  for (final c in cols)
    if (columnShown(s, table, c)) c,
];

/// The width of the ☰ columns button at the end of a table's headings; each
/// row leaves the same gap so the columns line up.
double get columnsButtonWidth => touchUi ? 30 : 20;

/// The BPM, Key, Length and Last played cells for [t], in any song table.
Map<String, Widget> songInfoCells(BuildContext context, AppState s, Track t) {
  final a = s.songAnalysis[t.path];
  final len = s.lengthOfPath(t.path);
  final played = s.lastPlayed[t.id];
  final dim = TextStyle(fontSize: 11, fontFamily: vfdFont, color: context.ez.textDim);
  Widget cell(String text, {TextStyle? style, Key? key}) =>
      Text(text, key: key, maxLines: 1, overflow: TextOverflow.ellipsis, style: style ?? dim);
  return {
    'bpm': cell(
      a == null ? '–' : '${a.bpmRounded}',
      key: Key('bpm-${t.id}'),
      style: a == null
          ? dim
          : TextStyle(fontSize: 11, fontFamily: vfdFont, fontWeight: FontWeight.w700, color: EzColors.cyan),
    ),
    'key': cell(a?.key ?? '–', key: Key('key-${t.id}')),
    'length': cell(len == null ? '–' : fmt(len), key: Key('length-${t.id}')),
    'played': cell(played == null ? '' : lastPlayedText(played), key: Key('played-${t.id}')),
  };
}

/// When a song last played, short: "Tonight 21:40", "Yesterday", "3 days
/// ago", "12 Oct".
String lastPlayedText(DateTime at, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(at.year, at.month, at.day);
  final days = today.difference(day).inDays;
  String two(int v) => v.toString().padLeft(2, '0');
  // A night out runs past midnight: within the last 12 hours is "Tonight".
  if (n.difference(at).inHours < 12 && !at.isAfter(n)) return 'Tonight ${two(at.hour)}:${two(at.minute)}';
  if (days == 0) return 'Today ${two(at.hour)}:${two(at.minute)}';
  if (days == 1) return 'Yesterday';
  if (days < 7) return '$days days ago';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${at.day} ${months[at.month - 1]}${at.year == n.year ? '' : ' ${at.year}'}';
}

/// A row of cells laid out in the table's columns (hidden ones left out).
class ColumnsRow extends StatelessWidget {
  const ColumnsRow({super.key, required this.table, required this.columns, required this.cells});
  final String table;
  final List<TableCol> columns;
  final Map<String, Widget> cells;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    return Row(
      children: [
        for (final c in _visible(s, table, columns))
          if (c.fixed != null)
            SizedBox(width: listSize(context, c.fixed!), child: cells[c.id])
          else
            Expanded(flex: (_weight(s, table, c) * 100).round(), child: cells[c.id] ?? const SizedBox()),
        SizedBox(width: columnsButtonWidth),
      ],
    );
  }
}

/// The column headings: drag the line at a heading's right edge to make it
/// wider or narrower; the ☰ button at the end (or right-click, or press and
/// hold on the tablet) opens a menu to pick which columns show.
class ColumnsHeader extends StatelessWidget {
  const ColumnsHeader({
    super.key,
    required this.table,
    required this.columns,
    this.headings = const {},
    this.onSort,
    this.sortedBy,
    this.sortDown = false,
  });
  final String table;
  final List<TableCol> columns;

  /// Headings that do more than show the label (e.g. sort on tap).
  final Map<String, Widget> headings;

  /// Sorts by BPM, Key, Length or Last played when their heading is
  /// clicked (null: those headings don't sort here).
  final ValueChanged<String>? onSort;

  /// The column sorted by, with its arrow ([sortDown]: the other way round).
  final String? sortedBy;
  final bool sortDown;

  Future<void> _menu(BuildContext context, Offset at) async {
    final s = AppScope.of(context);
    final c = await showMenuAt<String>(context, at, [
      const PopupMenuItem(enabled: false, height: 28, child: Text('SHOW COLUMNS', style: TextStyle(fontSize: 11))),
      for (final col in columns)
        if (col.canHide)
          CheckedPopupMenuItem(
            key: Key('col-$table-${col.id}'),
            value: col.id,
            checked: columnShown(s, table, col),
            child: Text(col.label),
          ),
      const PopupMenuDivider(),
      const PopupMenuItem(key: Key('col-reset'), value: '_reset', child: Text('Reset columns')),
    ]);
    if (c == '_reset') {
      s.resetColumns(table);
    } else if (c != null) {
      s.toggleColumn('$table.$c');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final shown = _visible(s, table, columns);
    final flexible = [
      for (final c in shown)
        if (c.fixed == null) c,
    ];
    return MenuArea(
      onMenu: (at) => _menu(context, at),
      child: LayoutBuilder(
        builder: (context, box) {
          final fixedWidth = shown.fold(0.0, (w, c) => w + (c.fixed == null ? 0 : listSize(context, c.fixed!)));
          final flexWidth = (box.maxWidth - fixedWidth - columnsButtonWidth).clamp(1.0, double.infinity);
          final totalWeight = flexible.fold(0.0, (w, c) => w + _weight(s, table, c));

          Widget heading(TableCol c) {
            if (headings[c.id] case final h?) return h;
            final sort = onSort;
            if (sort == null || !AppState.sortableColumns.contains(c.id)) return HeadText(c.label);
            final on = sortedBy == c.id;
            return InkWell(
              key: Key('sort-$table-${c.id}'),
              onTap: () => sort(c.id),
              child: Row(
                children: [
                  Flexible(child: HeadText(c.label, color: on ? EzColors.brass : null)),
                  if (on) Icon(sortDown ? Icons.arrow_upward : Icons.arrow_downward, size: 11, color: EzColors.brass),
                ],
              ),
            );
          }

          return Row(
            children: [
              for (final c in shown)
                if (c.fixed != null)
                  SizedBox(width: listSize(context, c.fixed!), child: heading(c))
                else
                  Expanded(
                    flex: (_weight(s, table, c) * 100).round(),
                    child: Row(
                      children: [
                        Expanded(child: heading(c)),
                        // The last flexible column has no right-hand neighbour to trade width with.
                        if (c != flexible.last)
                          _ResizeHandle(
                            key: Key('resize-$table-${c.id}'),
                            onDrag: (dx) {
                              final next = flexible[flexible.indexOf(c) + 1];
                              final dw = dx * totalWeight / flexWidth;
                              final a = _weight(s, table, c), b = _weight(s, table, next);
                              // Neither column gets narrower than a sliver.
                              final min = totalWeight * 0.06;
                              final move = dw.clamp(min - a, b - min);
                              s.setColumnWeights(table, {c.id: a + move, next.id: b - move});
                            },
                          ),
                      ],
                    ),
                  ),
              // The columns menu, for picking which columns show.
              SizedBox(
                width: columnsButtonWidth,
                child: Tooltip(
                  message: 'Choose the columns',
                  child: GestureDetector(
                    key: Key('columns-$table'),
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (d) => _menu(context, d.globalPosition),
                    child: Icon(Icons.view_column, size: touchUi ? 18 : 14, color: context.ez.textDim),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ResizeHandle extends StatelessWidget {
  const _ResizeHandle({super.key, required this.onDrag});
  final ValueChanged<double> onDrag;

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.resizeColumn,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragUpdate: (d) => onDrag(d.delta.dx),
      child: SizedBox(
        width: touchUi ? 22 : 10,
        height: touchUi ? 30 : 16,
        child: Center(
          child: Container(width: 1, height: touchUi ? 18 : 12, color: context.ez.border),
        ),
      ),
    ),
  );
}
