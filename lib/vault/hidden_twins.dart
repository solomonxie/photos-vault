import 'dart:convert';

import '../photos/file_hash.dart' as file_hash;
import '../storage/asset_record.dart';
import '../storage/asset_record_store.dart';
import 'album_index.dart';
import 'carrier.dart';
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

  static String? fingerprint(DateTime at, int width, int height, bool video) =>
      at.isBefore(_earliest) || width <= 0 || height <= 0
      ? null
      : '${at.millisecondsSinceEpoch}|$width|$height|$video';

  /// How many rows were joined to a carrier or had a spare one retired.
  Future<int> combine(List<AssetRecord> rows, List<IndexEntry> entries) async {
    final byEntry = <String, List<IndexEntry>>{};
    for (final e in entries) {
      final print = fingerprint(e.takenAt, e.width, e.height, e.isVideo);
      if (print != null) (byEntry[print] ??= []).add(e);
    }
    final byRow = <String, List<AssetRecord>>{};
    for (final r in rows) {
      final print = fingerprint(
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

/// [row] takes [key] as its backed-up copy if it has none, else [key] is
/// retired. Additive: nothing is deleted from any bucket.
Future<void> joinCarrier(
  AssetRecordStore store,
  AssetRecord row,
  String key,
) async {
  final own = row.stateOf(DerivativeKind.original).destinationKey;
  if (own == null) {
    await store.updateDerivative(
      row.localId,
      DerivativeKind.original,
      DerivativeState(status: UploadStatus.uploaded, destinationKey: key),
    );
  } else if (carrierIdentity(own) != carrierIdentity(key)) {
    await RetiredCarriers(store).add([key]);
  }
}

/// Photos the bucket holds that a row here already has, told apart by the
/// keyed content tag in the carrier ([contentTagOf]) against the row's own
/// file: no download. Only rows of the same instant and size are hashed,
/// each once per run.
class HiddenContentTwins {
  HiddenContentTwins(
    this.store,
    this.keys, {
    Future<String> Function(String)? hashFile,
  }) : _hashFile = hashFile ?? file_hash.hashFile;

  final AssetRecordStore store;
  final CarrierKeys keys;
  final Future<String> Function(String path) _hashFile;

  static final _rowTags = <String, String>{};

  /// How many of [entries] were joined to a row. [tags] maps
  /// [carrierIdentity] to a base64 tag.
  Future<int> combine(
    List<AssetRecord> rows,
    List<IndexEntry> entries,
    Map<String, String> tags,
  ) async {
    final byPrint = <String, List<AssetRecord>>{};
    for (final r in rows) {
      if (r.localDeleted || r.sourcePath == null) continue;
      final print = HiddenTwins.fingerprint(
        r.createdAt,
        r.width ?? 0,
        r.height ?? 0,
        r.countsAsVideo,
      );
      if (print != null) (byPrint[print] ??= []).add(r);
    }
    var joined = 0;
    for (final e in entries) {
      final tag = tags[carrierIdentity(e.objectKey)];
      final print = HiddenTwins.fingerprint(
        e.takenAt,
        e.width,
        e.height,
        e.isVideo,
      );
      final held = print == null ? null : byPrint[print];
      if (tag == null || held == null) continue;
      for (final r in held) {
        if (await _tagOfRow(r) == tag) {
          await joinCarrier(store, r, e.objectKey);
          joined++;
          break;
        }
      }
    }
    return joined;
  }

  Future<String?> _tagOfRow(AssetRecord r) async {
    final id = '${r.localId}|${r.sourcePath}';
    final held = _rowTags[id];
    if (held != null) return held;
    try {
      final hash = await _hashFile(r.sourcePath!);
      return _rowTags[id] = base64Encode(contentTagOf(keys, hash));
    } catch (_) {
      return null;
    }
  }
}
