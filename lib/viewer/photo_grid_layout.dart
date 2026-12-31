import 'dart:math' as math;
import 'dart:typed_data';

import '../storage/asset_record.dart';
import 'photo_groups.dart';

/// One day of the grid: its header row plus the tile rows under it.
class PhotoGridSection {
  const PhotoGridSection({
    required this.day,
    required this.firstRecord,
    required this.recordCount,
    required this.firstCell,
    required this.cellCount,
    required this.firstRow,
    required this.rowCount,
    required this.offset,
    required this.extent,
  });

  /// Midnight of the day these records fall on.
  final DateTime day;
  final int firstRecord;
  final int recordCount;

  /// Its tiles — as many as its records, until a group folds some away.
  final int firstCell;
  final int cellCount;

  /// Index of this section's header in the flat row list; its tile rows are
  /// `firstRow + 1 .. firstRow + rowCount - 1`.
  final int firstRow;
  final int rowCount;
  final double offset;
  final double extent;

  int get tileRowCount => rowCount - 1;
}

/// What a flat row index resolves to — the day header, or a run of tiles.
class PhotoGridRow {
  const PhotoGridRow.header(this.section)
    : firstCell = -1,
      cellCount = 0,
      isHeader = true;
  const PhotoGridRow.tiles(this.section, this.firstCell, this.cellCount)
    : isHeader = false;

  final int section;
  final int firstCell;
  final int cellCount;
  final bool isHeader;
}

/// A group spread out in the grid: its fold tile, then its photos.
class OpenGroup {
  const OpenGroup(this.group, this.firstCell);

  final PhotoGroup group;

  /// The fold tile's cell; the photos are the [PhotoGroup.count] after it.
  final int firstCell;

  int get lastCell => firstCell + group.count;

  bool holds(int cell) => cell >= firstCell && cell <= lastCell;
}

/// Geometry for a day-grouped photo grid, flattened to one list of
/// fixed-height rows.
///
/// A library of a hundred thousand photos is ~35k rows across ~4k days —
/// far too many to give each day its own sliver, and too many to walk
/// linearly per frame. Every lookup here is O(log sections) off a
/// precomputed per-section offset, which is what lets the grid render as a
/// single sliver, jump straight to the newest photo, and answer "what month
/// is at this scroll offset?" for the scrubber.
///
/// [records] must be sorted oldest-first — the grid reads bottom-newest,
/// like Photos.
class PhotoGridLayout {
  PhotoGridLayout._({
    required this.records,
    required this.sections,
    required this.crossAxisCount,
    required this.tileExtent,
    required this.spacing,
    required this.horizontalPadding,
    required this.headerExtent,
    required this.rowExtent,
    required this.rowCount,
    required this.totalExtent,
    required this.dateOf,
    required this.groups,
    required this.openGroups,
    required this._cells,
  });

  factory PhotoGridLayout.of({
    required List<AssetRecord> records,
    required double width,
    int crossAxisCount = 3,
    double spacing = 8,
    double horizontalPadding = 8,
    double headerExtent = 44,
    DateTime Function(AssetRecord) dateOf = takenAt,

    /// Piles up photos shot together (see [findPhotoGroups]).
    bool grouped = false,

    /// A group holding any of these photos is spread out, not piled.
    Set<String> openIds = const {},
  }) {
    final columns = math.max(1, crossAxisCount);
    final tileExtent = math.max(
      1.0,
      (width - 2 * horizontalPadding - (columns - 1) * spacing) / columns,
    );
    final rowExtent = tileExtent + spacing;

    final sections = <PhotoGridSection>[];
    var offset = 0.0;
    var row = 0;
    var i = 0;
    final keyOf = _dayKeyOf(dateOf);
    final groups = grouped
        ? findPhotoGroups(records, keyOf)
        : const <PhotoGroup>[];
    final openGroups = <OpenGroup>[];
    // One slot spare per group, for its fold tile.
    final cells = groups.isEmpty
        ? null
        : Int32List(records.length + groups.length);
    var cell = 0;
    var g = 0;
    while (i < records.length) {
      final key = keyOf(records[i]);
      var end = i + 1;
      while (end < records.length && keyOf(records[end]) == key) {
        end++;
      }
      final day = _midnight(dateOf(records[i]));
      final count = end - i;
      final firstCell = cell;
      if (cells == null) {
        cell += count;
      } else {
        for (var r = i; r < end;) {
          if (g == groups.length || groups[g].first != r) {
            cells[cell++] = r++;
            continue;
          }
          final group = groups[g];
          if (_isOpen(records, group, openIds)) {
            openGroups.add(OpenGroup(group, cell));
            cells[cell++] = ~g;
            for (var m = 0; m < group.count; m++) {
              cells[cell++] = r + m;
            }
          } else {
            cells[cell++] = ~g;
          }
          r = group.end;
          g++;
        }
      }
      final cellCount = cell - firstCell;
      final tileRows = (cellCount + columns - 1) ~/ columns;
      final extent = headerExtent + tileRows * rowExtent;
      sections.add(
        PhotoGridSection(
          day: day,
          firstRecord: i,
          recordCount: count,
          firstCell: firstCell,
          cellCount: cellCount,
          firstRow: row,
          rowCount: tileRows + 1,
          offset: offset,
          extent: extent,
        ),
      );
      offset += extent;
      row += tileRows + 1;
      i = end;
    }

    return PhotoGridLayout._(
      records: records,
      sections: sections,
      crossAxisCount: columns,
      tileExtent: tileExtent,
      spacing: spacing,
      horizontalPadding: horizontalPadding,
      headerExtent: headerExtent,
      rowExtent: rowExtent,
      rowCount: row,
      totalExtent: offset,
      dateOf: dateOf,
      groups: groups,
      openGroups: openGroups,
      cells: cells == null ? null : Int32List.sublistView(cells, 0, cell),
    );
  }

  static bool _isOpen(
    List<AssetRecord> records,
    PhotoGroup group,
    Set<String> openIds,
  ) {
    if (openIds.isEmpty) return false;
    for (var i = group.first; i < group.end; i++) {
      if (openIds.contains(records[i].localId)) return true;
    }
    return false;
  }

  /// [records] swapped for [next], which [markSameShape] said has the
  /// same records at the same places: the sections still hold.
  PhotoGridLayout withRecords(List<AssetRecord> next) => PhotoGridLayout._(
    records: next,
    sections: sections,
    crossAxisCount: crossAxisCount,
    tileExtent: tileExtent,
    spacing: spacing,
    horizontalPadding: horizontalPadding,
    headerExtent: headerExtent,
    rowExtent: rowExtent,
    rowCount: rowCount,
    totalExtent: totalExtent,
    dateOf: dateOf,
    groups: groups,
    openGroups: openGroups,
    cells: _cells,
  );

  /// Whether [next] groups as [previous] did, given [sameShape]: only a
  /// place or screenshot mark that changed could change that.
  static bool samePlaces(List<AssetRecord> next, List<AssetRecord> previous) {
    for (var i = 0; i < next.length; i++) {
      final a = next[i];
      final b = previous[i];
      if (identical(a, b)) continue;
      if (a.latitude != b.latitude ||
          a.longitude != b.longitude ||
          a.isScreenshot != b.isScreenshot) {
        return false;
      }
    }
    return true;
  }

  /// Says [next] is [previous] with records replaced in place, each by one
  /// with the same id and capture time (a heart, a tag, upload state).
  static void markSameShape(
    List<AssetRecord> next,
    List<AssetRecord> previous,
  ) => _sameShapeAs[next] = previous;

  /// Whether a layout of [previous] fits [next] (see [markSameShape]).
  /// For [takenAt] only: an arrival date can move with the same record.
  static bool sameShape(List<AssetRecord> next, List<AssetRecord>? previous) =>
      previous != null &&
      identical(_sameShapeAs[next], previous) &&
      next.length == previous.length;

  static final _sameShapeAs = Expando<List<AssetRecord>>();

  final List<AssetRecord> records;
  final List<PhotoGridSection> sections;
  final int crossAxisCount;
  final double tileExtent;
  final double spacing;
  final double horizontalPadding;
  final double headerExtent;

  /// A tile row's full height — the tiles plus the gap under them.
  final double rowExtent;
  final int rowCount;
  final double totalExtent;

  /// Which date the days are grouped by — when a photo was taken, or for
  /// Recently Added, when it arrived. [records] are sorted by the same one.
  final DateTime Function(AssetRecord) dateOf;

  /// Photos drawn as one, in order. Empty unless laid out `grouped`.
  final List<PhotoGroup> groups;
  final List<OpenGroup> openGroups;

  /// What each tile draws: a record's index, or `~` a group's. Null when
  /// nothing is grouped and tile n is record n.
  final Int32List? _cells;

  /// The group [cell] stands for — a pile, or an open group's fold tile.
  PhotoGroup? groupAt(int cell) {
    final value = _cells?[cell] ?? cell;
    return value < 0 ? groups[~value] : null;
  }

  /// The record [cell] draws; a group's first photo for a pile.
  int recordAt(int cell) {
    final value = _cells?[cell] ?? cell;
    return value < 0 ? groups[~value].first : value;
  }

  /// The open group [cell] belongs to. A scan, over the few a person opens.
  OpenGroup? openGroupAt(int cell) {
    for (final open in openGroups) {
      if (open.holds(cell)) return open;
    }
    return null;
  }

  Iterable<AssetRecord> recordsOf(PhotoGroup group) =>
      records.getRange(group.first, group.end);

  /// The tile record [index] is drawn on: its own, or its pile.
  int cellOfRecord(int index) {
    final cells = _cells;
    if (cells == null) return index;
    var lo = 0;
    var hi = cells.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (recordAt(mid) <= index) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  static DateTime takenAt(AssetRecord r) => r.createdAt;
  static DateTime addedAt(AssetRecord r) => r.addedAt;

  bool get isEmpty => rowCount == 0;

  /// The local day as `y·512 + m·32 + d`, kept per record: a record is
  /// the same object across reloads while its row is unchanged, so a
  /// re-layout after a scan page costs a lookup per photo, not a
  /// time-zone conversion and two allocations.
  static int Function(AssetRecord) _dayKeyOf(
    DateTime Function(AssetRecord) dateOf,
  ) {
    final memo = identical(dateOf, takenAt)
        ? _takenDays
        : identical(dateOf, addedAt)
        ? _addedDays
        : null;
    int compute(AssetRecord r) {
      final local = dateOf(r).toLocal();
      return local.year * 512 + local.month * 32 + local.day;
    }

    if (memo == null) return compute;
    return (r) => memo[r] ??= compute(r);
  }

  static final _takenDays = Expando<int>();
  static final _addedDays = Expando<int>();

  static DateTime _midnight(DateTime dt) {
    final local = dt.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  /// Largest section index whose [PhotoGridSection.firstRow] is `<= row`.
  int sectionOfRow(int row) {
    if (sections.isEmpty) return -1;
    var lo = 0;
    var hi = sections.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (sections[mid].firstRow <= row) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// Largest section index whose [PhotoGridSection.offset] is `<= offset`.
  int sectionAtOffset(double offset) {
    if (sections.isEmpty) return -1;
    var lo = 0;
    var hi = sections.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (sections[mid].offset <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  PhotoGridRow rowAt(int row) {
    final sectionIndex = sectionOfRow(row);
    final s = sections[sectionIndex];
    if (row == s.firstRow) return PhotoGridRow.header(sectionIndex);
    final tileRow = row - s.firstRow - 1;
    final first = s.firstCell + tileRow * crossAxisCount;
    final remaining = s.firstCell + s.cellCount - first;
    return PhotoGridRow.tiles(
      sectionIndex,
      first,
      math.min(crossAxisCount, remaining),
    );
  }

  double extentOfRow(int row) {
    if (row < 0 || row >= rowCount) return 0;
    return sections[sectionOfRow(row)].firstRow == row
        ? headerExtent
        : rowExtent;
  }

  double offsetOfRow(int row) {
    if (row <= 0) return 0;
    if (row >= rowCount) return totalExtent;
    final s = sections[sectionOfRow(row)];
    if (row == s.firstRow) return s.offset;
    return s.offset + headerExtent + (row - s.firstRow - 1) * rowExtent;
  }

  /// The row drawn at [offset] — the first row when above the grid, the
  /// last when past its end.
  int rowAtOffset(double offset) {
    if (rowCount == 0) return 0;
    if (offset <= 0) return 0;
    if (offset >= totalExtent) return rowCount - 1;
    final index = sectionAtOffset(offset);
    final s = sections[index];
    final within = offset - s.offset;
    if (within < headerExtent) return s.firstRow;
    // Nudged before flooring: `within` is a difference of accumulated
    // doubles, so a row's own start offset can land a hair under its true
    // value and read as the row above it.
    final tileRow = ((within - headerExtent) / rowExtent + 1e-9).floor();
    return math.min(s.firstRow + 1 + tileRow, s.firstRow + s.rowCount - 1);
  }

  /// The last row that starts strictly before [offset] — the trailing edge
  /// of a viewport ending there, so a row starting exactly at [offset]
  /// isn't counted as visible.
  int lastRowBefore(double offset) {
    if (rowCount == 0) return 0;
    final row = rowAtOffset(offset);
    if (row > 0 && offsetOfRow(row) >= offset) return row - 1;
    return row;
  }

  /// Section holding the record at [index] — binary search, same as
  /// everything else here.
  int sectionOfRecord(int index) {
    if (sections.isEmpty) return -1;
    var lo = 0;
    var hi = sections.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) ~/ 2;
      if (sections[mid].firstRecord <= index) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// The tile row a record is drawn on.
  int rowOfRecord(int index) {
    final s = sections[sectionOfRecord(index)];
    return s.firstRow +
        1 +
        (cellOfRecord(index) - s.firstCell) ~/ crossAxisCount;
  }

  int rowOfCell(int cell) {
    final s = sections[sectionOfRecord(recordAt(cell))];
    return s.firstRow + 1 + (cell - s.firstCell) ~/ crossAxisCount;
  }

  int columnOfCell(int cell) =>
      (cell - sections[sectionOfRecord(recordAt(cell))].firstCell) %
      crossAxisCount;

  /// First record taken on or after [day] — how a scroll position survives
  /// the library growing underneath it: the photo the viewport was resting
  /// on is found again by *when it was taken*, which doesn't change when
  /// older photos arrive above it.
  ///
  /// Returns [records.length] when everything is older than [day].
  int indexOnOrAfter(DateTime day) {
    var lo = 0;
    var hi = records.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (dateOf(records[mid]).isBefore(day)) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// The day shown at [offset] — what the scrubber labels itself with.
  DateTime? dayAtOffset(double offset) {
    if (sections.isEmpty) return null;
    return sections[sectionAtOffset(offset.clamp(0, totalExtent))].day;
  }
}
