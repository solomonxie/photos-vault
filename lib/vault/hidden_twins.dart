import '../storage/asset_record.dart';
import '../storage/asset_record_store.dart';
import 'album_index.dart';
import 'object_key.dart';
import 'retired_carriers.dart';

/// One photo held twice: a row here and a bucket carrier of the same
/// photo under another name — what a reinstall leaves when the folder's
/// photos are carried again from older carriers while the owner's carriers
/// are already in the bucket.
///
/// Matched by what the index records of a photo (instant, size, kind), and
/// only where that is unique on both sides and the instant is real; a
/// guess that could join two different photos is not made. Additive: a
/// pending row is pointed at the carrier that is already up (so it is never
/// sent a second time), and a carrier beside a row that already has its own
/// is retired (hidden here); nothing is deleted from any bucket.
class HiddenTwins {
  HiddenTwins(this.store);

  final AssetRecordStore store;

  static final _earliest = DateTime.utc(1980);

  static String? _print(DateTime at, int width, int height, bool video) =>
      at.isBefore(_earliest) || width <= 0 || height <= 0
      ? null
      : '${at.millisecondsSinceEpoch}|$width|$height|$video';

  /// How many rows were joined to a carrier or had a spare one retired.
  Future<int> combine(List<AssetRecord> rows, List<IndexEntry> entries) async {
    final byEntry = <String, List<IndexEntry>>{};
    for (final e in entries) {
      final print = _print(e.takenAt, e.width, e.height, e.isVideo);
      if (print != null) (byEntry[print] ??= []).add(e);
    }
    final byRow = <String, List<AssetRecord>>{};
    for (final r in rows) {
      final print = _print(
        r.createdAt,
        r.width ?? 0,
        r.height ?? 0,
        r.countsAsVideo,
      );
      if (print != null) (byRow[print] ??= []).add(r);
    }
    var joined = 0;
    final spare = <String>[];
    for (final MapEntry(key: print, value: held) in byRow.entries) {
      final carriers = byEntry[print];
      if (held.length != 1 || carriers == null || carriers.length != 1) {
        continue;
      }
      final row = held.single;
      final carrier = carriers.single;
      final own = row.stateOf(DerivativeKind.original).destinationKey;
      if (own == null) {
        await store.updateDerivative(
          row.localId,
          DerivativeKind.original,
          DerivativeState(
            status: UploadStatus.uploaded,
            destinationKey: carrier.objectKey,
          ),
        );
        joined++;
      } else if (carrierIdentity(own) != carrierIdentity(carrier.objectKey) &&
          !own.endsWith(carrier.objectKey)) {
        spare.add(carrier.objectKey);
        joined++;
      }
    }
    if (spare.isNotEmpty) await RetiredCarriers(store).add(spare);
    return joined;
  }
}
