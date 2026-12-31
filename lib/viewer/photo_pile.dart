import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';
import '../storage/asset_record.dart';
import 'asset_grid.dart';
import 'photo_groups.dart';

/// Behind the photos of an open group.
const groupBandColor = Color(0xFF5A5A5F);
const _paper = Color(0xFFF4F4F2);

/// What the grid does with a group. One object for the life of the grid,
/// so handing it down never counts as a change.
class PhotoGroupHooks {
  PhotoGroupHooks({
    required this.onOpen,
    required this.onFold,
    required this.onHold,
    required this.onToggle,
  });

  final void Function(PhotoGroup) onOpen;
  final void Function(PhotoGroup) onFold;
  final void Function(List<AssetRecord>) onHold;
  final void Function(List<AssetRecord>) onToggle;

  String? _openedId;
  final _sinceOpened = Stopwatch();

  void opened(String firstId) {
    _openedId = firstId;
    _sinceOpened
      ..reset()
      ..start();
  }

  /// Only tiles there for the opening fly; one scrolled to later is still.
  bool justOpened(String firstId) =>
      firstId == _openedId && _sinceOpened.elapsedMilliseconds < 200;
}

/// What a pile says it is to a sweep's hit test (see [AssetTile]'s
/// `MetaData`).
class PileOfPhotos {
  const PileOfPhotos(this.records);

  final List<AssetRecord> records;
}

/// A closed group: tilted prints, so it is no clean square like a photo.
///
/// No clips, blurs or saved layers — three images and a few flat fills —
/// and the two prints underneath load at a third of the size: only their
/// edges show.
class PhotoPile extends StatelessWidget {
  const PhotoPile({
    super.key,
    required this.records,
    required this.extent,
    required this.selection,
    required this.onOpen,
    required this.onHold,
    required this.onToggle,
    this.onMissing,
    this.onSelectDragUpdate,
    this.onSelectDragEnd,
  });

  final List<AssetRecord> records;
  final double extent;
  final ValueListenable<Set<String>>? selection;
  final VoidCallback onOpen;
  final void Function(List<AssetRecord>) onHold;
  final void Function(List<AssetRecord>) onToggle;
  final VoidCallback? onMissing;
  final void Function(Offset globalPosition)? onSelectDragUpdate;
  final VoidCallback? onSelectDragEnd;

  static const _inset = 9.0;
  static const _tilt = -2 * math.pi / 180;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final selecting = selection != null;
    final place = groupPlace(records);
    final drag = onSelectDragUpdate;
    return Semantics(
      button: true,
      label: [?place, l10n.pilePhotos(records.length)].join(', '),
      child: SizedBox.square(
        dimension: extent,
        child: GestureDetector(
          onTap: onOpen,
          onLongPress: () => onHold(records),
          onLongPressMoveUpdate: drag == null
              ? null
              : (details) => drag(details.globalPosition),
          onLongPressEnd: onSelectDragEnd == null
              ? null
              : (_) => onSelectDragEnd!(),
          onHorizontalDragUpdate: !selecting || drag == null
              ? null
              : (details) => drag(details.globalPosition),
          onHorizontalDragEnd: !selecting || onSelectDragEnd == null
              ? null
              : (_) => onSelectDragEnd!(),
          child: MetaData(
            metaData: PileOfPhotos(records),
            behavior: HitTestBehavior.opaque,
            child: Stack(
              clipBehavior: Clip.none,
              fit: StackFit.expand,
              children: [
                _Print(records[2], angle: -11 * math.pi / 180, size: 64),
                _Print(records[1], angle: 8 * math.pi / 180, size: 64),
                _Print(
                  records.first,
                  angle: _tilt,
                  size: 200,
                  onMissing: onMissing,
                  caption: place ?? _time(records.first),
                ),
                Positioned(
                  left: 6,
                  right: 6,
                  bottom: -4.5,
                  height: BackupUnderline.thickness,
                  child: BackupUnderline.ofGroup(records),
                ),
                if (selection case final selection?)
                  ValueListenableBuilder(
                    valueListenable: selection,
                    builder: (context, ids, _) => _mark(l10n, ids),
                  )
                else
                  Positioned(top: 1, right: 1, child: _Count(records.length)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _mark(AppLocalizations l10n, Set<String> ids) {
    final total = records.length;
    // Over the photos of the piles on screen, once per change of selection.
    final picked = records.where((r) => ids.contains(r.localId)).length;
    return Stack(
      clipBehavior: Clip.none,
      fit: StackFit.expand,
      children: [
        if (picked == total)
          Padding(
            padding: const EdgeInsets.all(_inset),
            child: Transform.rotate(
              angle: _tilt,
              child: const ColoredBox(color: Color(0x662E7DFF)),
            ),
          ),
        Positioned(
          top: 1,
          left: 0,
          child: _Count(
            total,
            label: picked == 0 ? null : l10n.pileSelected(picked, total),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: GestureDetector(
            key: const ValueKey('pileToggle'),
            behavior: HitTestBehavior.opaque,
            onTap: () => onToggle(records),
            child: SizedBox.square(
              dimension: 48,
              child: Align(
                alignment: Alignment.topRight,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    // White on the white paper is nothing at all.
                    color: picked == 0
                        ? const Color(0x99000000)
                        : CupertinoColors.white,
                  ),
                  child: Icon(
                    picked == 0
                        ? CupertinoIcons.circle
                        : picked == total
                        ? CupertinoIcons.checkmark_circle_fill
                        : CupertinoIcons.minus_circle_fill,
                    size: 25,
                    color: picked == 0
                        ? CupertinoColors.white
                        : CupertinoColors.activeBlue,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _Print extends StatelessWidget {
  const _Print(
    this.record, {
    required this.angle,
    required this.size,
    this.caption,
    this.onMissing,
  });

  final AssetRecord record;
  final double angle;
  final int size;
  final String? caption;
  final VoidCallback? onMissing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(PhotoPile._inset),
    child: Transform.rotate(
      angle: angle,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _paper,
          borderRadius: BorderRadius.circular(3),
          // Sets one white print off from the next without a shadow blur.
          border: Border.all(color: const Color(0x59000000), width: 0.5),
        ),
        child: Padding(
          padding: const EdgeInsets.all(3.5),
          child: Stack(
            fit: StackFit.expand,
            children: [
              assetImage(
                record,
                thumbnailSize: size,
                fittedThumbnail: caption != null,
                onMissing: onMissing,
                placeholder: () =>
                    const ColoredBox(color: CupertinoColors.darkBackgroundGray),
              ),
              // Only in the bucket: dimmed, as its own tile would be.
              if (record.localDeleted)
                const ColoredBox(color: Color(0x738E8E93)),
              if (caption case final caption?)
                Align(
                  alignment: Alignment.bottomLeft,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0xB3000000)],
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(5, 20, 5, 4),
                      child: SizedBox(
                        width: double.infinity,
                        child: Text(
                          caption,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textScaler: TextScaler.noScaling,
                          style: const TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: CupertinoColors.white,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// How many are in the pile; blue once some are picked, with [label].
class _Count extends StatelessWidget {
  const _Count(this.count, {this.label});

  final int count;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final color = label == null ? CupertinoColors.black : CupertinoColors.white;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: label == null ? _paper : CupertinoColors.activeBlue,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x59000000), width: 0.5),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (label == null) ...[
              Icon(CupertinoIcons.square_on_square, size: 12, color: color),
              const SizedBox(width: 4),
            ],
            Text(
              label ?? '$count',
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: color,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Leads an open group: what it is, and the way to fold it back up.
class FoldTile extends StatelessWidget {
  const FoldTile({
    super.key,
    required this.records,
    required this.extent,
    required this.onTap,
  });

  final List<AssetRecord> records;
  final double extent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final place = groupPlace(records);
    final count = l10n.pilePhotos(records.length);
    final from = _time(records.first);
    final to = _time(records.last);
    Text line(String text, {bool title = false}) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      textScaler: TextScaler.noScaling,
      style: title
          ? const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: CupertinoColors.white,
            )
          : const TextStyle(fontSize: 11.5, color: Color(0xFFAEAEB2)),
    );
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: extent,
        height: extent,
        padding: const EdgeInsets.all(11),
        decoration: BoxDecoration(
          color: const Color(0xFF3A3A3C),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(
              CupertinoIcons.arrow_down_right_arrow_up_left,
              size: 26,
              color: CupertinoColors.white,
            ),
            const Spacer(),
            line(place == null ? count : shortPlace(place), title: true),
            const SizedBox(height: 2),
            line(from == to ? from : '$from–$to'),
            if (place != null) line(count),
          ],
        ),
      ),
    );
  }
}

/// Folds the group being read once its [FoldTile] has scrolled away.
class CloseGroupButton extends StatelessWidget {
  const CloseGroupButton({
    super.key,
    required this.place,
    required this.onPressed,
  });

  final String? place;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return CupertinoButton(
      key: const ValueKey('closeGroup'),
      padding: const EdgeInsets.symmetric(horizontal: 20),
      minimumSize: const Size(44, 44),
      color: const Color(0xF23A3A3C),
      borderRadius: BorderRadius.circular(22),
      onPressed: onPressed,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            CupertinoIcons.arrow_down_right_arrow_up_left,
            size: 16,
            color: CupertinoColors.white,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              place == null
                  ? l10n.pileCloseUnnamed
                  : l10n.pileClose(shortPlace(place!)),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: CupertinoColors.white,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A photo leaving its pile for its place in the grid, once, as the group
/// opens.
class FlyFromPile extends StatefulWidget {
  const FlyFromPile({
    super.key,
    required this.animate,
    required this.from,
    required this.child,
  });

  final bool animate;

  /// Where the pile is, from here.
  final Offset from;
  final Widget child;

  @override
  State<FlyFromPile> createState() => _FlyFromPileState();
}

class _FlyFromPileState extends State<FlyFromPile>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    value: widget.animate ? 0 : 1,
  );
  late final _curve = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeOutCubic,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller.isCompleted) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _controller.value = 1;
    } else {
      _controller.forward();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _curve,
    builder: (context, child) => Transform.translate(
      offset: widget.from * (1 - _curve.value),
      child: child,
    ),
    child: widget.child,
  );
}

String _time(AssetRecord record) =>
    (_timeFormats[Intl.getCurrentLocale()] ??= DateFormat.jm()).format(
      record.createdAt.toLocal(),
    );

final _timeFormats = <String, DateFormat>{};
