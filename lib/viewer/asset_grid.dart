import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:intl/intl.dart';
import 'package:photo_manager/photo_manager.dart';

import '../l10n/app_localizations.dart';
import '../photos/thumbnail_cache.dart';
import '../photos/photo_library_service.dart';
import '../storage/asset_record.dart';
import '../upload/cloud_thumbnails.dart';
import 'photo_grid_layout.dart';
import 'photo_grid_sliver.dart';
import 'photo_pile.dart';

/// One long-press context-menu action offered on a grid tile (e.g.
/// Favorite/Unfavorite, Hide, Delete, Recover) — each screen that shows a
/// grid (Library, Favorites, Hidden, Recently Deleted) supplies its own set.
class TileAction {
  const TileAction({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.isDestructive = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool isDestructive;
}

String dayLabel(AppLocalizations l10n, DateTime dt) {
  final now = DateTime.now();
  final date = DateTime(dt.year, dt.month, dt.day);
  final today = DateTime(now.year, now.month, now.day);
  final diff = today.difference(date).inDays;
  if (diff == 0) return l10n.libraryToday;
  if (diff == 1) return l10n.libraryYesterday;
  final locale = Intl.getCurrentLocale();
  return (_dayFormats[locale] ??= DateFormat.yMMMd(locale)).format(dt);
}

final _dayFormats = <String, DateFormat>{};

/// Builds the day-grouped square grid as slivers — embed directly in any
/// `CustomScrollView`, or let [AssetGridView] do it for you. Shared by the
/// main Library page and the Favorites/Hidden/Recently Deleted screens.
///
/// [records] read oldest-first, newest at the bottom, like Photos; every
/// screen sorts that way before calling.
List<Widget> assetGridSlivers({
  required BuildContext context,
  required List<AssetRecord> records,
  required void Function(AssetRecord) onTap,
  required List<TileAction> Function(AssetRecord) actionsFor,

  /// Multi-select mode: non-null shows a checkmark overlay per tile (checked
  /// iff its `localId` is in the set) instead of the normal favorite/status
  /// badges — `onTap` is expected to toggle membership rather than open the
  /// detail viewer while this is set. `null` (the default) is plain
  /// single-tap browsing, unchanged.
  Set<String>? selectedIds,

  /// The same as [selectedIds], as a listenable: a change redraws only the
  /// checkmarks, not the grid. Wins over [selectedIds] when both are given.
  ValueListenable<Set<String>>? selection,
  String? markedId,

  /// Long-press behaviour. Given, holding a tile calls this (Photos' "hold
  /// to start selecting") instead of opening the [actionsFor] context menu
  /// — the actions then belong on the selection's own action bar, and
  /// [actionsFor] is never called.
  void Function(AssetRecord)? onLongPress,

  /// The precomputed geometry, when the caller needs it for itself (the
  /// date scrubber, jumping to the newest photo). Computed from the screen
  /// width when omitted.
  PhotoGridLayout? layout,

  /// Identifies the grid's sliver render object, so a caller can ask the
  /// viewport where the grid starts.
  Key? gridKey,

  /// See [PhotoManagerThumbnail.onMissing].
  void Function(AssetRecord)? onMissing,

  /// See [AssetTile.onSelectDragUpdate].
  void Function(Offset globalPosition)? onSelectDragUpdate,
  VoidCallback? onSelectDragEnd,

  /// See [AssetTile.imageFor].
  Widget? Function(AssetRecord)? imageFor,

  /// What piles do when touched; needed when [layout] has any.
  PhotoGroupHooks? groups,
}) {
  final l10n = AppLocalizations.of(context)!;
  final grid =
      layout ??
      PhotoGridLayout.of(
        records: records,
        width: MediaQuery.sizeOf(context).width,
      );
  if (grid.isEmpty) return const [];
  // What the tile corners are painted in: the page under the grid.
  final page = CupertinoDynamicColor.resolve(
    CupertinoTheme.of(context).scaffoldBackgroundColor,
    context,
  );
  final now = DateTime.now();
  final selected = selection == null ? selectedIds : null;

  final hooks = groups;
  Widget cellFor(int cell) {
    final record = grid.records[grid.recordAt(cell)];
    final group = hooks == null ? null : grid.groupAt(cell);
    final open = hooks == null ? null : grid.openGroupAt(cell);
    if (hooks != null && group != null && open != null) {
      return FoldTile(
        key: ValueKey('fold:${record.localId}'),
        records: grid.recordsOf(group).toList(),
        extent: grid.tileExtent,
        onTap: () => hooks.onFold(group),
      );
    }
    if (hooks != null && group != null) {
      return PhotoPile(
        key: ValueKey('pile:${record.localId}'),
        records: grid.recordsOf(group).toList(),
        extent: grid.tileExtent,
        selection: selection,
        onOpen: () => hooks.onOpen(group),
        onHold: hooks.onHold,
        onToggle: hooks.onToggle,
        onMissing: onMissing == null ? null : () => onMissing(record),
        onSelectDragUpdate: onSelectDragUpdate,
        onSelectDragEnd: onSelectDragEnd,
      );
    }
    final tile = _tileFor(
      record,
      extent: grid.tileExtent,
      page: open == null ? page : groupBandColor,
      onTap: onTap,
      onLongPress: onLongPress,
      actionsFor: actionsFor,
      selectedIds: selected,
      selection: selection,
      markedId: markedId,
      onMissing: onMissing,
      onSelectDragUpdate: onSelectDragUpdate,
      onSelectDragEnd: onSelectDragEnd,
      imageFor: imageFor,
    );
    if (hooks == null || open == null) return tile;
    final step = grid.tileExtent + grid.spacing;
    return FlyFromPile(
      key: ValueKey('fly:${record.localId}'),
      animate: hooks.justOpened(grid.records[open.group.first].localId),
      from: Offset(
        (grid.columnOfCell(open.firstCell) - grid.columnOfCell(cell)) * step,
        (grid.rowOfCell(open.firstCell) - grid.rowOfCell(cell)) *
            grid.rowExtent,
      ),
      child: tile,
    );
  }

  return [
    PhotoGridSliver(
      key: gridKey,
      layout: grid,
      delegate: _RowsDelegate(
        (context, index) {
          final row = grid.rowAt(index);
          if (row.isHeader) {
            if (grid.headerExtent == 0) return const SizedBox.shrink();
            return _DayHeader(
              label: dayLabel(l10n, grid.sections[row.section].day),
            );
          }
          return Padding(
            padding: EdgeInsets.only(
              left: grid.horizontalPadding,
              right: grid.horizontalPadding,
              bottom: grid.spacing,
            ),
            child: _GroupBands(
              grid: grid,
              row: row,
              child: Row(
                children: [
                  for (var i = 0; i < grid.crossAxisCount; i++) ...[
                    if (i > 0) SizedBox(width: grid.spacing),
                    SizedBox(
                      width: grid.tileExtent,
                      child: i < row.cellCount
                          ? cellFor(row.firstCell + i)
                          : const SizedBox.shrink(),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
        childCount: grid.rowCount,
        inputs: [
          grid,
          l10n,
          page,
          DateTime(now.year, now.month, now.day),
          onTap,
          onLongPress,
          onLongPress == null ? actionsFor : null,
          selected,
          selection,
          markedId,
          onMissing,
          onSelectDragUpdate,
          onSelectDragEnd,
          imageFor,
          groups,
        ],
      ),
    ),
  ];
}

/// The lighter band behind the photos of an open group, running on through
/// the gaps between its tiles and its rows.
class _GroupBands extends StatelessWidget {
  const _GroupBands({
    required this.grid,
    required this.row,
    required this.child,
  });

  final PhotoGridLayout grid;
  final PhotoGridRow row;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final bands = <RRect>[];
    final columns = grid.crossAxisCount;
    final section = grid.sections[row.section];
    for (var i = 0; i < row.cellCount; i++) {
      final cell = row.firstCell + i;
      final open = grid.openGroupAt(cell);
      if (open == null) continue;
      bool joins(int other) =>
          other >= section.firstCell &&
          other < section.firstCell + section.cellCount &&
          open.holds(other);
      final left = i > 0 && joins(cell - 1);
      final right = i < columns - 1 && joins(cell + 1);
      final above = joins(cell - columns);
      final below = joins(cell + columns);
      Radius corner(bool a, bool b) =>
          a || b ? Radius.zero : const Radius.circular(12);
      final x = i * (grid.tileExtent + grid.spacing);
      final out = grid.spacing / 2;
      // Neighbours overlap by a point, so no seam shows between them. The
      // top stops short of the backup line of the row above.
      bands.add(
        RRect.fromLTRBAndCorners(
          x - out,
          above ? -1 : -3,
          x + grid.tileExtent + out + (right ? 1 : 0),
          grid.tileExtent + (below ? grid.spacing : grid.spacing - 2),
          topLeft: corner(above, left),
          topRight: corner(above, right),
          bottomLeft: corner(below, left),
          bottomRight: corner(below, right),
        ),
      );
    }
    if (bands.isEmpty) return child;
    return CustomPaint(painter: _BandPainter(bands), child: child);
  }
}

class _BandPainter extends CustomPainter {
  const _BandPainter(this.bands);

  final List<RRect> bands;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = groupBandColor;
    for (final band in bands) {
      canvas.drawRRect(band, paint);
    }
  }

  @override
  bool shouldRepaint(_BandPainter old) => !listEquals(old.bands, bands);
}

/// Rows rebuild only when something they draw from changed. The stock
/// delegate rebuilds every built tile on any rebuild of the screen above.
class _RowsDelegate extends SliverChildBuilderDelegate {
  _RowsDelegate(
    super.builder, {
    required super.childCount,
    required this.inputs,
  });

  final List<Object?> inputs;

  @override
  bool shouldRebuild(_RowsDelegate oldDelegate) =>
      !listEquals(inputs, oldDelegate.inputs);
}

Widget _tileFor(
  AssetRecord record, {
  required double extent,
  required Color page,
  required void Function(AssetRecord) onTap,
  required void Function(AssetRecord)? onLongPress,
  required List<TileAction> Function(AssetRecord) actionsFor,
  required Set<String>? selectedIds,
  required ValueListenable<Set<String>>? selection,
  required String? markedId,
  required void Function(AssetRecord)? onMissing,
  required void Function(Offset globalPosition)? onSelectDragUpdate,
  required VoidCallback? onSelectDragEnd,
  required Widget? Function(AssetRecord)? imageFor,
}) => AssetTile(
  key: ValueKey(record.localId),
  record: record,
  extent: extent,
  cornerColor: page,
  onTap: () => onTap(record),
  onLongPress: onLongPress == null ? null : () => onLongPress(record),
  onMissing: onMissing == null ? null : () => onMissing(record),
  onSelectDragUpdate: onSelectDragUpdate,
  onSelectDragEnd: onSelectDragEnd,
  actionsFor: onLongPress == null ? actionsFor : null,
  selected: selectedIds?.contains(record.localId),
  selection: selection,
  marked: record.localId == markedId,
  imageFor: imageFor,
);

class _DayHeader extends StatelessWidget {
  const _DayHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
    child: Align(
      alignment: Alignment.bottomLeft,
      child: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 20),
      ),
    ),
  );
}

/// The best image available for [record]: the live local original first,
/// then the OS library, and only then the app's own cached thumbnail —
/// [placeholder] when none of them resolves.
///
/// The cache is the *fallback*, for when there's no original left
/// (cloud-only), or the live source can't be read — a stale absolute path
/// (the app container's UUID changes on reinstall), or an original in a
/// format the engine can't decode (HEIC). Preferring it would blank a tile
/// whose real photo is right there.
///
/// [fileDecodeSize] caps the decode of a file-backed photo without
/// changing what PhotoKit is asked for; it defaults to [thumbnailSize].
Widget assetImage(
  AssetRecord record, {
  required Widget Function() placeholder,
  BoxFit fit = BoxFit.cover,
  int? thumbnailSize,
  int? fileDecodeSize,
  bool fittedThumbnail = false,
  VoidCallback? onMissing,
}) {
  Widget cached() {
    // A cloud-only photo with no picture on disk asks the bucket for one
    // rather than staying grey until someone opens it.
    Widget missing() => record.localDeleted && record.passcodeHash == null
        ? _CloudThumbnail(record: record, fit: fit, placeholder: placeholder)
        : placeholder();
    final thumbnail = record.thumbnailPath;
    if (thumbnail == null) return missing();
    return Image.file(
      File(thumbnail),
      fit: fit,
      errorBuilder: (context, error, stackTrace) => missing(),
    );
  }

  if (record.localDeleted) return cached();
  final path = record.sourcePath;
  if (path != null) {
    final cap = fileDecodeSize ?? thumbnailSize;
    // Covering a square, the short side is what has to reach the size; a
    // landscape photo capped by width would be drawn soft.
    final byHeight =
        fit == BoxFit.cover &&
        (record.width ?? 0) > (record.height ?? double.infinity);
    return Image.file(
      File(path),
      fit: fit,
      // Decoded to the size it is drawn at, not the size it was shot at.
      // Without this a grid of manually-added photos decodes a dozen
      // 12 MP originals into full-resolution bitmaps — tens of megabytes
      // each, held by the image cache, for a 95-point square.
      cacheWidth: byHeight ? null : cap,
      cacheHeight: byHeight ? cap : null,
      errorBuilder: (context, error, stackTrace) => cached(),
    );
  }
  final libraryId = PhotoLibraryService.libraryIdOf(record);
  if (record.sourceType == AssetSourceType.photoManager && libraryId != null) {
    // The thumbnail this app keeps on disk stands in while Photos renders
    // its own: a cold start draws pictures at once instead of a grid of
    // grey squares, and the sharper one replaces it when it lands.
    final saved = record.thumbnailPath;
    return PhotoManagerThumbnail(
      assetId: libraryId,
      fit: fit,
      size: thumbnailSize,
      fitted: fittedThumbnail,
      placeholder: saved == null || fittedThumbnail
          ? placeholder
          : () => Image.file(
              File(saved),
              fit: fit,
              cacheWidth: thumbnailSize,
              errorBuilder: (context, error, stackTrace) => placeholder(),
            ),
      onMissing: onMissing,
    );
  }
  return cached();
}

class _CloudThumbnail extends StatefulWidget {
  const _CloudThumbnail({
    required this.record,
    required this.fit,
    required this.placeholder,
  });

  final AssetRecord record;
  final BoxFit fit;
  final Widget Function() placeholder;

  @override
  State<_CloudThumbnail> createState() => _CloudThumbnailState();
}

/// Asks while on screen and only rebuilds for its own photo.
class _CloudThumbnailState extends State<_CloudThumbnail> {
  final _fetcher = CloudThumbnails.instance;

  @override
  void initState() {
    super.initState();
    _fetcher?.request(widget.record, _onLanded);
  }

  @override
  void didUpdateWidget(_CloudThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.record.localId == widget.record.localId) return;
    _fetcher?.cancel(oldWidget.record.localId, _onLanded);
    _fetcher?.request(widget.record, _onLanded);
  }

  @override
  void dispose() {
    _fetcher?.cancel(widget.record.localId, _onLanded);
    super.dispose();
  }

  void _onLanded() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final path = _fetcher?.pathOf(widget.record.localId);
    if (path == null) return widget.placeholder();
    return Image.file(
      File(path),
      fit: widget.fit,
      errorBuilder: (context, error, stackTrace) => widget.placeholder(),
    );
  }
}

/// The same sources [assetImage] draws, most-preferred first, as image
/// providers — for a caller that needs the pixels themselves (cropping to a
/// face box) rather than a widget. Empty when nothing resolves.
///
/// More than one because the preferred source can still fail to *decode*
/// (an HEIC original), and the cached thumbnail behind it is a JPEG this
/// app wrote.
///
/// [fittedSize] asks PhotoKit for the whole frame at that longest edge
/// rather than its default square crop: a face box is a position in the
/// whole frame.
Future<List<ImageProvider>> assetImageProviders(
  AssetRecord record, {
  int? fittedSize,
}) async {
  final providers = <ImageProvider>[];
  if (!record.localDeleted) {
    final path = record.sourcePath;
    if (path != null) providers.add(FileImage(File(path)));
    final libraryId = PhotoLibraryService.libraryIdOf(record);
    if (path == null &&
        record.sourceType == AssetSourceType.photoManager &&
        libraryId != null) {
      final bytes = await photoManagerThumbnailBytes(
        libraryId,
        size: fittedSize,
        fitted: fittedSize != null,
      );
      if (bytes != null) providers.add(MemoryImage(bytes));
    }
  }
  final thumbnail = record.thumbnailPath;
  if (thumbnail != null) providers.add(FileImage(File(thumbnail)));
  return providers;
}

class AssetTile extends StatelessWidget {
  const AssetTile({
    super.key,
    required this.record,
    required this.extent,
    required this.onTap,
    this.actionsFor,
    this.selected,
    this.selection,
    this.cornerColor = _pageColor,
    this.marked = false,
    this.onLongPress,
    this.onMissing,
    this.onSelectDragUpdate,
    this.onSelectDragEnd,
    this.imageFor,
  });

  final AssetRecord record;

  /// The picture, from somewhere other than [assetImage] — null falls back
  /// to it. A hidden photo only the bucket has draws from its carrier.
  final Widget? Function(AssetRecord)? imageFor;

  /// Side of the square tile, in logical pixels.
  ///
  /// Sized outright rather than an `AspectRatio` filling whatever it's
  /// given: the long-press context menu lays its preview out inside a
  /// `FittedBox`, which offers unbounded constraints, and an `AspectRatio`
  /// handed those throws — so the menu never opened at all.
  final double extent;
  final VoidCallback onTap;

  /// The long-press menu's actions, asked for only when the menu is built.
  final List<TileAction> Function(AssetRecord)? actionsFor;

  /// The page colour, painted into the corners to round them (see
  /// [_RoundedCorners]).
  final Color cornerColor;

  /// Given, replaces the long-press context menu (see `assetGridSlivers`).
  final VoidCallback? onLongPress;

  /// `null` outside multi-select mode; `true`/`false` while selecting (see
  /// `assetGridSlivers`' `selectedIds`).
  final bool? selected;

  /// [selected], as a listenable set of ids: only the checkmark listens.
  final ValueListenable<Set<String>>? selection;

  bool get _selecting => selected != null || selection != null;

  /// The one tile a screen is *about* — the face you tapped to open a
  /// group, say. Drawn with a ring so it is findable in a grid of
  /// near-identical photos, where "the one you came from" is otherwise
  /// indistinguishable from the forty it gathered.
  final bool marked;

  /// See [PhotoManagerThumbnail.onMissing].
  final VoidCallback? onMissing;

  /// Where the finger is, while it is still down from the hold that
  /// started selecting — or dragged sideways across the grid once it has.
  /// Reported in global coordinates: which tile that is, is a question for
  /// whoever owns the grid, not for one tile in it.
  final void Function(Offset globalPosition)? onSelectDragUpdate;
  final VoidCallback? onSelectDragEnd;

  /// Last resort when no image resolves. A video gets the dark play-glyph
  /// tile rather than the grey photo one — for a manually-added file
  /// there's no frame to decode, so this *is* its tile.
  Widget _placeholder() => record.isVideo
      ? const ColoredBox(
          color: CupertinoColors.darkBackgroundGray,
          child: Icon(
            CupertinoIcons.play_circle_fill,
            color: CupertinoColors.white,
            size: 28,
          ),
        )
      : const ColoredBox(
          // Dark, like everything around it. A light grey square in a dark
          // grid reads as a flash of white where a photo should be — which
          // is exactly what a photo deleted over in Photos looked like.
          color: CupertinoColors.darkBackgroundGray,
          child: Icon(
            CupertinoIcons.photo,
            color: CupertinoColors.systemGrey,
            size: 24,
          ),
        );

  @override
  Widget build(BuildContext context) {
    final tile = GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      // The hold that starts selecting has already won the arena, so every
      // move after it comes here rather than to the scroll view — which is
      // what lets one unbroken gesture hold, then sweep across the grid.
      onLongPressMoveUpdate: onSelectDragUpdate == null
          ? null
          : (details) => onSelectDragUpdate!(details.globalPosition),
      onLongPressEnd: onSelectDragEnd == null
          ? null
          : (_) => onSelectDragEnd!(),
      // Once selecting, a sideways drag across tiles picks them up too.
      // Horizontal only: up and down still belong to the grid, which has a
      // library to scroll through.
      onHorizontalDragUpdate: !_selecting || onSelectDragUpdate == null
          ? null
          : (details) => onSelectDragUpdate!(details.globalPosition),
      onHorizontalDragEnd: !_selecting || onSelectDragEnd == null
          ? null
          : (_) => onSelectDragEnd!(),
      child: MetaData(
        // What [onSelectDragUpdate]'s reader hit-tests for: the tile under
        // the finger identifies itself, so nobody has to reconstruct the
        // grid's geometry from a scroll offset.
        metaData: record,
        behavior: HitTestBehavior.opaque,
        child: _tile(),
      ),
    );
    // No actions, no menu. A grid can exist where a long press has
    // nothing to offer — picking faces in or out of a group is one — and
    // `CupertinoContextMenu` asserts rather than degrading, so every tile
    // on such a screen would fail to build.
    if (onLongPress != null) return tile;
    final actions = actionsFor?.call(record) ?? const <TileAction>[];
    if (actions.isEmpty) return tile;
    return CupertinoContextMenu(
      actions: [
        for (final action in actions)
          Builder(
            builder: (menuContext) => CupertinoContextMenuAction(
              isDestructiveAction: action.isDestructive,
              trailingIcon: action.icon,
              onPressed: () {
                // Once the menu has settled back onto the tile: an action
                // that removes the tile or opens a dialog under a menu
                // still flying home leaves the menu pointing at nothing.
                final menu = ModalRoute.of(menuContext);
                Navigator.of(menuContext).pop();
                (menu?.completed ?? Future<void>.value()).then(
                  (_) => action.onPressed(),
                );
              },
              child: Text(action.label),
            ),
          ),
      ],
      child: tile,
    );
  }

  Widget _tile() {
    final video = record.isVideo;

    // Not clipped: the corners are painted over in the page colour, which
    // is one cheap fill per tile where a rounded clip was one per frame.
    final rounded = Stack(
      fit: StackFit.expand,
      children: [
        // Videos draw their poster frame like any other tile — the OS
        // library hands one back for them too, and a black square with
        // a play glyph told you nothing about which video it was.
        // Aspect-fit, not the square crop the OS would give by
        // default: `cover` on the tile crops it back to a square
        // anyway, and asking this way means the viewer opening on top
        // of this tile already has the whole picture in memory to put
        // up on its first frame. 200 on the long edge leaves the short
        // edge about where the old 150 square was.
        imageFor?.call(record) ??
            assetImage(
              record,
              thumbnailSize: 200,
              fittedThumbnail: true,
              placeholder: _placeholder,
              onMissing: onMissing,
            ),
        // Only in the bucket now: dimmed, so what is no longer on this
        // phone reads apart from what is. A flat overlay rather than a
        // greyscale filter, which would be a saveLayer per tile.
        if (record.localDeleted) const ColoredBox(color: Color(0x738E8E93)),
        if (marked)
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(
                    color: CupertinoColors.activeBlue,
                    width: 3,
                  ),
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
            ),
          ),
        if (record.isGif)
          const Positioned(
            top: 4,
            left: 4,
            child: Text(
              'GIF',
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w700,
                color: CupertinoColors.white,
              ),
            ),
          )
        else if (record.isLivePhoto)
          const Positioned(
            top: 4,
            left: 4,
            child: Icon(
              CupertinoIcons.smallcircle_circle,
              size: 14,
              color: CupertinoColors.white,
            ),
          ),
        if (video)
          const Positioned(
            top: 4,
            right: 4,
            child: Icon(
              CupertinoIcons.video_camera_solid,
              size: 14,
              color: CupertinoColors.white,
            ),
          ),
        if (record.isFavorite)
          const Positioned(
            bottom: 4,
            left: 4,
            child: Icon(
              CupertinoIcons.heart_fill,
              size: 14,
              color: CupertinoColors.white,
            ),
          ),
        Positioned(bottom: 4, right: 4, child: StatusDot(record: record)),
        if (selection case final selection?)
          ValueListenableBuilder(
            valueListenable: selection,
            builder: (context, ids, _) =>
                _SelectionMark(selected: ids.contains(record.localId)),
          )
        else if (selected case final selected?)
          _SelectionMark(selected: selected),
        _RoundedCorners(color: cornerColor),
      ],
    );
    // The underline sits in the gap under the tile, outside its corners — the
    // row's own bottom padding — so it underlines the photo rather than
    // covering it.
    return SizedBox.square(
      dimension: extent,
      child: Stack(
        clipBehavior: Clip.none,
        fit: StackFit.expand,
        children: [
          rounded,
          Positioned(
            left: 6,
            right: 6,
            bottom: -4.5,
            height: BackupUnderline.thickness,
            child: BackupUnderline(record: record),
          ),
        ],
      ),
    );
  }
}

/// `CupertinoThemeData.scaffoldBackgroundColor` in app.dart.
const _pageColor = Color(0xFF1C1C1E);

/// The tint and checkmark of a tile while selecting.
class _SelectionMark extends StatelessWidget {
  const _SelectionMark({required this.selected});

  final bool selected;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (selected) const ColoredBox(color: Color(0x662E7DFF)),
      Positioned(
        top: 4,
        right: 4,
        child: Icon(
          selected
              ? CupertinoIcons.checkmark_circle_fill
              : CupertinoIcons.circle,
          color: selected ? CupertinoColors.activeBlue : CupertinoColors.white,
          size: 20,
        ),
      ),
    ],
  );
}

/// Rounds a tile by painting its four corners in [color], the page behind
/// the grid: one fill, with no clip for the raster thread to apply to every
/// tile on every frame. Only right on a page of that colour.
class _RoundedCorners extends StatelessWidget {
  const _RoundedCorners({required this.color});

  final Color color;

  static const radius = Radius.circular(8);

  @override
  Widget build(BuildContext context) =>
      IgnorePointer(child: CustomPaint(painter: _CornersPainter(color)));
}

class _CornersPainter extends CustomPainter {
  const _CornersPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawDRRect(
      RRect.fromRectAndRadius(rect, Radius.zero),
      RRect.fromRectAndRadius(rect, _RoundedCorners.radius),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_CornersPainter old) => old.color != color;
}

/// The tile's bottom-right badge: a cloud on every photo the bucket holds
/// in full, whether or not this phone still has it. Cloud-only tiles are
/// also dimmed (see [AssetTile]), so the cloud says "safe" and the dimming
/// says "not here".
class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.record});

  final AssetRecord record;

  static const _size = 13.0;

  /// White on a white photo is nothing at all, so the cloud sits on a dark
  /// outline: a stroked copy of the glyph rather than a blurred shadow,
  /// which was one blur per tile per frame. Built once, so tiles share it.
  static final badge = SizedBox.square(
    dimension: _size,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Text(
          String.fromCharCode(CupertinoIcons.cloud_fill.codePoint),
          style: TextStyle(
            inherit: false,
            fontSize: _size,
            fontFamily: CupertinoIcons.cloud_fill.fontFamily,
            package: CupertinoIcons.cloud_fill.fontPackage,
            height: 1,
            leadingDistribution: TextLeadingDistribution.even,
            foreground: Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.5
              ..strokeJoin = StrokeJoin.round
              ..color = const Color(0x66000000),
          ),
        ),
        const Icon(
          CupertinoIcons.cloud_fill,
          size: _size,
          color: CupertinoColors.white,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (!record.isFullyBackedUp) return const SizedBox.shrink();
    return badge;
  }
}

/// How much of a photo is safe in the bucket, as a line under its tile.
enum BackupLine {
  /// Everything is up. Solid green.
  safe,

  /// Some of it is going up now — green for what's there, yellow for the
  /// rest.
  uploading,

  /// Waiting its turn. Solid yellow.
  pending,

  /// The last try failed. Dashed red: it won't fix itself by waiting.
  failed,

  /// Coming down from the bucket, not going up: blue, with a glint.
  downloading,

  /// In line to come down: the same blue, still.
  waiting;

  static BackupLine of(AssetRecord record) {
    if (record.isFullyBackedUp) return safe;
    final parts = [
      record.stateOf(DerivativeKind.original).status,
      if (record.isLivePhoto) record.stateOf(DerivativeKind.livePhoto).status,
      if (record.hasEdit) record.stateOf(DerivativeKind.edited).status,
    ];
    if (parts.contains(UploadStatus.uploading)) return uploading;
    if (parts.contains(UploadStatus.failed)) return failed;
    return pending;
  }

  /// The green share of the line: a Live Photo with its still up and its
  /// motion going is further along than one with nothing up.
  static double safeShare(AssetRecord record) {
    final parts = [
      record.stateOf(DerivativeKind.original).status,
      if (record.isLivePhoto) record.stateOf(DerivativeKind.livePhoto).status,
      if (record.hasEdit) record.stateOf(DerivativeKind.edited).status,
    ];
    var done = 0.0;
    for (final status in parts) {
      if (status == UploadStatus.uploaded) done += 1;
      if (status == UploadStatus.uploading) done += 0.5;
    }
    return done / parts.length;
  }
}

/// A text underline for the photo above it: what is safe in the cloud and
/// what isn't, readable across a whole screen of tiles at once.
///
/// Green rather than grey for "safe": grey disappears into the dark page
/// and reads as "disabled", and it would be one colour too many next to the
/// grey of a cloud-only tile. Green and yellow are one scale — the green
/// length is how much is up — so an upload in progress is the same line
/// filling in. Dashed red vs solid carries the failed answer without colour.
/// Only an uploading line moves — a glint running along its yellow part,
/// behind its own repaint boundary — so the cost is bounded by the few
/// uploads in flight, not by the tiles on screen.
class BackupUnderline extends StatelessWidget {
  const BackupUnderline({super.key, required this.record});

  final AssetRecord record;

  static const thickness = 2.5;
  static const green = Color(0xFF30D158);
  static const yellow = Color(0xFFFFC53D);
  static const red = Color(0xFFFF453A);
  static const blue = Color(0xFF0A84FF);

  @override
  Widget build(BuildContext context) {
    // Only a cloud-only tile can be coming down, so only those listen.
    if (!record.localDeleted) return _line(context, BackupLine.of(record));
    return ValueListenableBuilder<DownloadMarks>(
      valueListenable: downloadMarks,
      builder: (context, marks, _) => _line(
        context,
        marks.active == record.localId
            ? BackupLine.downloading
            : marks.failed.contains(record.localId)
            ? BackupLine.failed
            : marks.waiting && record.passcodeHash != null
            ? BackupLine.waiting
            : BackupLine.of(record),
      ),
    );
  }

  /// One line for a whole pile: how much of it is up, or that some failed.
  /// Still, whatever is moving: a pile is not a progress bar.
  static Widget ofGroup(List<AssetRecord> records) {
    var safe = 0;
    var failed = false;
    for (final record in records) {
      final line = BackupLine.of(record);
      if (line == BackupLine.safe) safe++;
      if (line == BackupLine.failed) failed = true;
    }
    return CustomPaint(
      painter: _UnderlinePainter(
        line: failed
            ? BackupLine.failed
            : safe == records.length
            ? BackupLine.safe
            : BackupLine.uploading,
        safeShare: safe / records.length,
      ),
    );
  }

  Widget _line(BuildContext context, BackupLine line) {
    final moving =
        line == BackupLine.uploading || line == BackupLine.downloading;
    if (moving && !MediaQuery.disableAnimationsOf(context)) {
      return RepaintBoundary(
        child: _MovingUnderline(
          line: line,
          safeShare: line == BackupLine.uploading
              ? BackupLine.safeShare(record)
              : 0,
        ),
      );
    }
    return CustomPaint(
      painter: _UnderlinePainter(
        line: line,
        safeShare: line == BackupLine.uploading
            ? BackupLine.safeShare(record)
            : 0,
      ),
    );
  }
}

/// Which cloud-only tile the Hidden album is bringing down now, and which
/// it could not. One photo at a time, so one tile listens to a change.
class DownloadMarks {
  const DownloadMarks({
    this.active,
    this.failed = const {},
    this.waiting = false,
  });

  final String? active;
  final Set<String> failed;

  /// The rest of the album's cloud-only tiles are in line.
  final bool waiting;
}

final downloadMarks = ValueNotifier<DownloadMarks>(const DownloadMarks());

class _MovingUnderline extends StatefulWidget {
  const _MovingUnderline({required this.line, required this.safeShare});

  final BackupLine line;
  final double safeShare;

  @override
  State<_MovingUnderline> createState() => _MovingUnderlineState();
}

class _MovingUnderlineState extends State<_MovingUnderline>
    with SingleTickerProviderStateMixin {
  late final _glint = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  )..repeat();

  @override
  void dispose() {
    _glint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: _UnderlinePainter(
      line: widget.line,
      safeShare: widget.safeShare,
      glint: _glint,
    ),
  );
}

class _UnderlinePainter extends CustomPainter {
  const _UnderlinePainter({
    required this.line,
    required this.safeShare,
    this.glint,
  }) : super(repaint: glint);

  final BackupLine line;
  final double safeShare;
  final Animation<double>? glint;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    final paint = Paint()
      ..strokeWidth = size.height
      ..strokeCap = StrokeCap.round;
    switch (line) {
      case BackupLine.safe:
        canvas.drawLine(
          Offset(0, y),
          Offset(size.width, y),
          paint..color = BackupUnderline.green,
        );
      case BackupLine.uploading:
        final split = size.width * safeShare;
        canvas.drawLine(
          Offset(split, y),
          Offset(size.width, y),
          paint..color = BackupUnderline.yellow,
        );
        if (split > 0) {
          canvas.drawLine(
            Offset(0, y),
            Offset(split, y),
            paint..color = BackupUnderline.green,
          );
        }
        final t = glint?.value;
        if (t != null && split < size.width) {
          final span = size.width - split;
          final glintWidth = math.min(14.0, span);
          final start = split + (span + glintWidth) * t - glintWidth;
          canvas.drawLine(
            Offset(math.max(start, split), y),
            Offset(math.min(start + glintWidth, size.width), y),
            paint..color = const Color(0xFFFFFFFF).withValues(alpha: 0.85),
          );
        }
      case BackupLine.downloading || BackupLine.waiting:
        canvas.drawLine(
          Offset(0, y),
          Offset(size.width, y),
          paint..color = BackupUnderline.blue.withValues(alpha: 0.45),
        );
        final t = glint?.value;
        if (t != null) {
          const glintWidth = 22.0;
          final start = (size.width + glintWidth) * t - glintWidth;
          canvas.drawLine(
            Offset(math.max(start, 0), y),
            Offset(math.min(start + glintWidth, size.width), y),
            paint..color = BackupUnderline.blue,
          );
        }
      case BackupLine.pending:
        canvas.drawLine(
          Offset(0, y),
          Offset(size.width, y),
          paint..color = BackupUnderline.yellow,
        );
      case BackupLine.failed:
        paint.color = BackupUnderline.red;
        const dash = 5.0;
        const gap = 4.0;
        for (var x = 0.0; x < size.width; x += dash + gap) {
          canvas.drawLine(
            Offset(x, y),
            Offset(math.min(x + dash, size.width), y),
            paint,
          );
        }
    }
  }

  @override
  bool shouldRepaint(_UnderlinePainter old) =>
      old.line != line || old.safeShare != safeShare || old.glint != glint;
}

/// The square at the end of the roll that adds photos. Shaped like a tile
/// because it stands where one would: same size, same corners, and the plus
/// where the picture would be.
class AddPhotosTile extends StatelessWidget {
  const AddPhotosTile({super.key, required this.extent, required this.onTap});

  final double extent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: onTap,
    child: SizedBox.square(
      dimension: extent,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: CupertinoColors.systemGrey5.darkColor,
          borderRadius: const BorderRadius.all(_RoundedCorners.radius),
        ),
        child: Icon(
          CupertinoIcons.add,
          size: extent * 0.32,
          color: CupertinoColors.systemGrey,
        ),
      ),
    ),
  );
}

/// Loads and caches a camera-roll asset's thumbnail bytes on demand —
/// `photoManager` records carry no `sourcePath`, only the id needed to
/// resolve one via `photo_manager`. See IMPLEMENTATION_PLAN.md T2.1.
class PhotoManagerThumbnail extends StatefulWidget {
  const PhotoManagerThumbnail({
    super.key,
    required this.assetId,
    this.fit = BoxFit.cover,
    this.size,
    this.fitted = false,
    this.placeholder,
    this.onMissing,
  });

  /// Ask for the whole photo rather than a square crop of it — see
  /// [photoManagerThumbnailBytes]. What a full-screen stand-in wants; a
  /// grid tile wants the crop.
  final bool fitted;

  /// How the thumbnail is fitted. A grid tile covers its square; the
  /// viewer, which shows this while the full-size original is still being
  /// exported, has to *contain* — the same photo drawn cover then contain
  /// visibly jumps when the real one arrives.
  final BoxFit fit;

  /// Longest edge to ask the OS for, in pixels. A grid tile is happy with
  /// the default; standing in for a full-screen photo is not, and a 200px
  /// thumbnail blown up to the screen then replaced is the blur-then-snap
  /// everybody notices.
  final int? size;

  /// The *library's* id for the asset (`PhotoLibraryService.libraryIdOf`),
  /// not this app's `localId` — for a photo that left the library and came
  /// back, they name different things.
  final String assetId;

  /// Called once when the library turns out not to have this asset at all.
  /// The grid is where a deleted photo is *noticed* — long before the next
  /// full scan — so it's the grid that says so. A hint only: the receiver
  /// checks access and asks again before acting on it.
  final VoidCallback? onMissing;

  /// What to draw with nothing to draw yet. A grid tile's light grey is
  /// right in a grid and wrong full-screen, where for one frame it is a
  /// white flash between the photo you tapped and the photo you opened.
  final Widget Function()? placeholder;

  @override
  State<PhotoManagerThumbnail> createState() => _PhotoManagerThumbnailState();
}

/// The OS library's own thumbnail for a `photoManager` asset, cached for
/// the session. `null` when the asset is gone from the library, or the
/// plugin isn't there (tests).
///
/// [cancelToken] lets a tile that leaves the screen drop its request, so a
/// fling or a scrubber drag doesn't leave a backlog ahead of what is
/// visible once it stops; [abandoned] says it did.
Future<Uint8List?> photoManagerThumbnailBytes(
  String assetId, {
  int? size,
  bool fitted = false,
  PMCancelToken? cancelToken,
  bool Function()? abandoned,
}) async {
  // Asked for and found missing once already. Without this, every rebuild
  // of a tile whose photo is gone is two platform round trips that can
  // only fail, and a library with a screenful of them stutters on every
  // scroll.
  if (_knownMissing.contains(assetId)) return null;
  final key = _thumbnailKey(assetId, size, fitted);
  final cached = _thumbnailBytes.remove(key);
  if (cached != null) return _thumbnailBytes[key] = cached;
  final held = fitted ? _fittedThumbnails[assetId] : null;
  if (held != null && held.size == size) return held.bytes;
  try {
    // Asked by id alone first: a thumbnail needs nothing else, and the
    // lookup that builds a full entity was a second round trip per tile.
    Uint8List? bytes;
    if (size != null) {
      bytes = await AssetEntity(id: assetId, typeInt: 1, width: 0, height: 0)
          .thumbnailDataWithOption(
            thumbnailOption(size, fitted: fitted),
            cancelToken: cancelToken,
          );
    }
    if (abandoned?.call() ?? false) return null;
    if (bytes == null) {
      final entity = await AssetEntity.fromId(assetId);
      bytes = size == null
          ? await entity?.thumbnailData
          : await entity?.thumbnailDataWithOption(
              thumbnailOption(size, fitted: fitted),
              cancelToken: cancelToken,
            );
    }
    if (abandoned?.call() ?? false) return null;
    if (bytes != null) {
      // A full-screen stand-in is ten tiles' worth; it lives only in the
      // small fitted cache, never in the one counted in tiles.
      if (size == null || size <= _tileSizedThumbnail) _remember(key, bytes);
      if (fitted) _rememberFitted(assetId, size!, bytes);
    }
    return bytes;
  } catch (_) {
    return null;
  }
}

/// PhotoKit's default content mode is *aspect fill*, so asking for a
/// square gets a square — a centre crop of the photo. Fine behind a grid
/// tile drawn `cover`, and wrong anywhere the whole photo is meant to be
/// visible: drawn `contain` the crop shows as a square picture that jumps
/// to the real framing the moment the original arrives. [fitted] asks for
/// aspect-fit instead, so a stand-in is the same picture, same shape.
///
/// And the size asked for is the size that comes back. PhotoKit's default
/// delivery is *opportunistic*, which calls back twice — a degraded
/// thumbnail first, the real render after — and the plugin answers on the
/// first callback and ignores the second. So every request here, at any
/// size, was quietly being served the degraded one. `highQualityFormat`
/// calls back once, with the image that was actually asked for.
String _thumbnailKey(String assetId, int? size, bool fitted) {
  if (size == null) return assetId;
  return fitted ? '$assetId@${size}f' : '$assetId@$size';
}

/// Whether the OS library has no such asset any more — the difference
/// between a thumbnail that didn't come back this time (iCloud, throttling,
/// a busy device) and a photo that was deleted over in Photos. Only the
/// second is worth acting on, and only the entity itself can tell them
/// apart.
Future<bool> photoManagerAssetMissing(String assetId) async {
  if (_knownMissing.contains(assetId)) return true;
  try {
    if (await AssetEntity.fromId(assetId) != null) return false;
    _knownMissing.add(assetId);
    return true;
  } catch (_) {
    // Couldn't ask — no plugin, no permission. Assume it's still there.
    return false;
  }
}

/// Assets the library has already said it doesn't have. Only ever grows
/// by one entry per deleted photo, and is dropped whole by
/// [clearThumbnailCaches] — which a re-scan is what would put one back.

/// What's already in memory for [assetId], preferring the size asked for
/// but taking any other over nothing: the grid has usually just drawn this
/// photo smaller, and one frame of a smaller thumbnail is invisible next to
/// the alternative, which is an empty rectangle.
/// A [fitted] caller falls back only to other fitted sizes, though — the
/// square crops in the cache are the jump it exists to avoid.
Uint8List? cachedThumbnailBytes(
  String assetId, {
  int? size,
  bool fitted = false,
}) {
  final exact = _thumbnailBytes[_thumbnailKey(assetId, size, fitted)];
  if (exact != null) return exact;
  if (fitted) return _fittedThumbnails[assetId]?.bytes;
  return _thumbnailBytes[assetId];
}

final _knownMissing = <String>{};

/// The OS's thumbnail bytes for this session, most recently used last.
///
/// Capped, and that is the whole point: unbounded, this grew by one JPEG
/// per tile ever scrolled past — hundreds of megabytes down a real
/// library, which iOS answers by squeezing the app until it stalls.
///
/// Generous, for the opposite reason: an evicted tile has to go back to
/// PhotoKit when it scrolls into view again, which is a blank square and
/// a round trip. At roughly 20 KB a tile this is ~40 MB and a hundred
/// screenfuls, so ordinary scrolling back and forth never re-fetches and
/// only a long sweep through the library drops anything.
const _thumbnailCacheEntries = 2000;
const _tileSizedThumbnail = 400;
final _thumbnailBytes = <String, Uint8List>{};

void _remember(String key, Uint8List bytes) {
  _thumbnailBytes.remove(key);
  _thumbnailBytes[key] = bytes;
  while (_thumbnailBytes.length > _thumbnailCacheEntries) {
    _thumbnailBytes.remove(_thumbnailBytes.keys.first);
  }
}

/// Everything held in memory for thumbnails, dropped. Called when iOS says
/// it is short of memory — the alternative to handing some back is being
/// killed, and every one of these is re-fetchable from the library.
/// Puts bytes in the session cache as if the OS had just answered with
/// them. A widget test has no photo library to ask, and the alternative is
/// asserting on a placeholder, which every wrong answer also draws.
@visibleForTesting
void rememberThumbnailBytes(String assetId, Uint8List bytes, {int? size}) =>
    _remember(_thumbnailKey(assetId, size, false), bytes);

void clearThumbnailCaches() {
  _thumbnailBytes.clear();
  _fittedThumbnails.clear();
  _knownMissing.clear();
}

/// The largest aspect-fit thumbnail seen for an asset, whatever size asked
/// for it. The grid draws one of these per tile, which is what lets the
/// viewer put the right picture up on its first frame instead of an empty
/// rectangle while a bigger one renders.
final _fittedThumbnails = <String, ({int size, Uint8List bytes})>{};

/// A full-screen stand-in is megapixels, not kilobytes — a handful of
/// them is already more memory than every grid tile on screen. Enough to
/// cover a swipe either way through the viewer, and no more.
const _fittedCacheEntries = 12;

void _rememberFitted(String assetId, int size, Uint8List bytes) {
  final held = _fittedThumbnails.remove(assetId);
  if (held != null && held.size >= size) {
    _fittedThumbnails[assetId] = held;
    return;
  }
  _fittedThumbnails[assetId] = (size: size, bytes: bytes);
  while (_fittedThumbnails.length > _fittedCacheEntries) {
    _fittedThumbnails.remove(_fittedThumbnails.keys.first);
  }
}

class _PhotoManagerThumbnailState extends State<PhotoManagerThumbnail> {
  Uint8List? _bytes;
  _Request? _request;

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    // Whatever is in memory goes up on the first frame; the right size
    // arrives over it.
    _bytes = cachedThumbnailBytes(
      widget.assetId,
      size: widget.size,
      fitted: widget.fitted,
    );
    _load();
  }

  /// A *different photo in the same place*: an album cover whose newest
  /// photo just left, a person's avatar reassigned, a tile reused down the
  /// grid. The element is kept and [initState] does not run again, so
  /// without this the widget goes on drawing the photo it first loaded.
  @override
  void didUpdateWidget(PhotoManagerThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assetId == widget.assetId &&
        oldWidget.size == widget.size &&
        oldWidget.fitted == widget.fitted) {
      return;
    }
    // Whatever is already in memory for the new one, then the right size
    // over it — the same two steps as a fresh mount. Null until it lands
    // is correct: a placeholder beats the wrong photo.
    _bytes = cachedThumbnailBytes(
      widget.assetId,
      size: widget.size,
      fitted: widget.fitted,
    );
    _load();
  }

  Future<void> _load() async {
    _request?.cancel();
    final request = _request = _Request();
    final bytes = await photoManagerThumbnailBytes(
      widget.assetId,
      size: widget.size,
      fitted: widget.fitted,
      cancelToken: request.token,
      abandoned: () => request.cancelled,
    );
    if (request.cancelled) return;
    if (bytes == null) {
      if (await photoManagerAssetMissing(widget.assetId)) {
        widget.onMissing?.call();
      }
      return;
    }
    if (!mounted || identical(bytes, _bytes)) return;
    setState(() => _bytes = bytes);
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes == null) {
      return widget.placeholder?.call() ??
          const ColoredBox(color: CupertinoColors.systemGrey5);
    }
    return Image.memory(
      bytes,
      fit: widget.fit,
      errorBuilder: (context, error, stackTrace) => const ColoredBox(
        color: CupertinoColors.systemGrey5,
        child: Icon(CupertinoIcons.photo),
      ),
    );
  }
}

/// One tile's thumbnail request, dropped when the tile goes.
class _Request {
  final token = PMCancelToken();
  bool cancelled = false;

  void cancel() {
    if (cancelled) return;
    cancelled = true;
    // No plugin in tests; nothing to cancel then.
    token.cancelRequest().catchError((Object _) {});
  }
}
