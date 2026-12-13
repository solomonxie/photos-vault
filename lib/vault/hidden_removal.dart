import 'dart:async';
import 'dart:io';

import '../photos/photo_library_service.dart';
import '../photos/thumbnail_cache.dart';
import '../settings/backup_targets_store.dart';
import '../settings/s3_backup_target.dart';
import '../storage/asset_record.dart';
import '../storage/asset_record_store.dart';
import '../upload/object_keys.dart';
import '../upload/pending_deletes.dart';
import 'album_index.dart';
import 'bucket.dart';
import 'hidden_transition.dart';
import 'keys.dart';
import 'object_key.dart';
import 'store.dart';

/// Deleting a hidden photo, for good.
///
/// Not the library's delete: that one bins the photo into Recently Deleted,
/// which opens without a passcode — a hidden photo there is a hidden photo
/// shown to anyone holding the phone. So this is permanent, and the screen
/// says so before it runs.
///
/// Order is index first, then this phone's files, then the bucket. The
/// index is what lists the album; once a photo is out of it nothing draws
/// it, and a crash after that point leaves an orphaned encrypted file at
/// worst — never a listed photo whose bytes are gone. Bucket objects go
/// through [PendingDeletes], so a delete made offline still lands.
class HiddenRemoval {
  HiddenRemoval({
    required this.store,
    BackupTargetsStore? targetsStore,
    VaultStore? vaultStore,
    VaultBucket? bucket,
    PendingDeletes? pendingDeletes,
    ThumbnailCache? thumbnails,
  }) : _targets = targetsStore ?? BackupTargetsStore(),
       _vaultStore = vaultStore ?? VaultStore(),
       _pendingDeletes = pendingDeletes ?? PendingDeletes(store: store),
       _thumbnails = thumbnails ?? ThumbnailCache(store: store),
       _bucket =
           bucket ??
           VaultBucket(
             targetsStore: targetsStore ?? BackupTargetsStore(),
             store: vaultStore,
           );

  final AssetRecordStore store;
  final BackupTargetsStore _targets;
  final VaultStore _vaultStore;
  final VaultBucket _bucket;
  final PendingDeletes _pendingDeletes;
  final ThumbnailCache _thumbnails;

  late final _deferred = DeferredDeletes(
    store: store,
    pending: _pendingDeletes,
  );
  late final _holds = DeferredDeletes.untilCarrier(
    store: store,
    pending: _pendingDeletes,
  );

  /// Takes un-hidden [records] that an earlier build adopted out of the
  /// album index, so their tiles don't come back as photos to re-adopt.
  /// False when the index couldn't be rewritten.
  Future<bool> unlistRecords(
    AlbumKeys keys,
    List<AssetRecord> records, {
    List<PassphraseEntry> passphrases = const [],
  }) async {
    final keysOf = <String>{
      for (final r in records)
        if (isAdopted(r)) ...relativeCarrierKeys(r, null),
    };
    if (keysOf.isEmpty) return true;
    return _unlist(keys, keysOf, passphrases);
  }

  /// Removes [records] (hidden, not yet filed) and [entries] (filed into the
  /// album index) from [keys]' album. [passphrases] are written back with
  /// the index unchanged.
  /// False when nothing was deleted because the index couldn't be
  /// rewritten.
  ///
  /// [replacedBy] maps a record's `localId` or an entry's key to the
  /// `localId` of the copy replacing it: its bucket objects then wait
  /// until that copy's carrier is in every bucket.
  Future<bool> delete({
    required AlbumKeys? keys,
    List<AssetRecord> records = const [],
    List<IndexEntry> entries = const [],
    List<PassphraseEntry> passphrases = const [],
    Map<String, String> replacedBy = const {},
  }) async {
    final filedKeys = <String>{
      for (final e in entries) ...siblingKeys(e.objectKey),
      // An adopted photo is still listed under the key it came in by.
      for (final r in records)
        if (isAdopted(r)) ...relativeCarrierKeys(r, null),
    };
    final recordCarrierKeys = <String>{
      if (keys != null)
        for (final r in records) ...[
          vaultCarrierKey(r, keys.carrier),
          if (r.isLivePhoto) vaultLiveCarrierKey(r, keys.carrier),
        ],
    };

    // What a bucket actually holds: filed carriers that went up, and a
    // record's uploads by their recorded keys. A photo never backed up has
    // nothing remote, so nothing is asked of the network for it. Read
    // before the local files go: removing them clears the unsent marks.
    final sentKeys = <String>{};
    if (keys != null) {
      for (final e in entries) {
        if (!await _vaultStore.isUnsent(keys, e.objectKey)) {
          sentKeys.addAll(siblingKeys(e.objectKey));
        }
      }
    }

    if (keys != null) {
      // A filed photo is listed for sure. An unfiled record may have been
      // listed since (a scan of the bucket adds what it finds), and left
      // there its tile outlives its carrier as a grey 404 — so it is
      // taken out too, best effort: offline, the delete still goes ahead.
      if (filedKeys.isNotEmpty &&
          !await _unlist(keys, filedKeys, passphrases)) {
        return false;
      }
      if (recordCarrierKeys.isNotEmpty) {
        await _unlist(keys, recordCarrierKeys, passphrases);
      }
      await _vaultStore.removeAll(keys, {...filedKeys, ...recordCarrierKeys});
    }

    // Before the rows go: removing one takes with it the per-bucket upload
    // rows that say which key each bucket holds.
    final targets = await _loadTargets();
    final recordTasks = <String, Set<PendingDelete>>{};
    final heldPlain = <String, List<PendingDelete>>{};
    for (final record in records) {
      recordTasks[record.localId] = {
        for (final t in deletionTasksFor(
          record,
          targets,
          await heldKeysOf(store, record.localId),
        ))
          t.asCarrier(),
        ...carrierTasksFor(record, keys, targets),
      };
      // Plain copies a hide was holding for the carrier: the photo is
      // going, so they go too, still checked for being carriers.
      heldPlain[record.localId] = await _holds.take(record.localId);
    }

    for (final record in records) {
      final path = record.sourcePath;
      if (path != null) {
        for (final file in [
          path,
          PhotoLibraryService.heldLiveVideoPath(path),
        ]) {
          try {
            await File(file).delete();
          } catch (_) {
            // Already gone.
          }
        }
      }
      await _thumbnails.remove(record);
      await store.remove(record.localId);
    }

    // Carriers, retired by the vault: the guard lets these through.
    final tasks = <PendingDelete>[];
    for (final MapEntry(key: id, value: carriers) in recordTasks.entries) {
      final copy = replacedBy[id];
      if (copy == null) {
        tasks
          ..addAll(carriers)
          ..addAll(heldPlain[id]!);
      } else {
        await _deferred.add(copy, carriers);
        await _holds.add(copy, heldPlain[id]!);
      }
    }
    for (final e in entries) {
      if (!sentKeys.contains(e.objectKey)) continue;
      final sent = _sentTasks(targets, siblingKeys(e.objectKey));
      final copy = replacedBy[e.objectKey];
      if (copy == null) {
        tasks.addAll(sent);
      } else {
        await _deferred.add(copy, sent);
      }
    }
    if (tasks.isEmpty) return true;
    await _pendingDeletes.add(tasks);
    // Queued is enough to answer: the photo is already gone from the
    // album and this phone, and a screen waiting on one round trip per
    // object looked like a delete that did nothing.
    unawaited(_drain(targets));
    return true;
  }

  Future<void> _drain(List<S3BackupTarget> targets) async {
    try {
      await _pendingDeletes.drain(targets);
    } catch (_) {
      // Queued; the next sync retries.
    }
  }

  /// Un-hiding filed photos, once Photos holds each again: [plainIds] maps
  /// an entry's object key to the `localId` of its copy in Photos. Index
  /// first, then this phone's carriers. The buckets' carriers wait in
  /// [DeferredDeletes] until that copy has reached every bucket.
  Future<bool> release({
    required AlbumKeys keys,
    required Map<String, String> plainIds,
    List<PassphraseEntry> passphrases = const [],
  }) async {
    if (plainIds.isEmpty) return true;
    final carrierKeys = <String>{
      for (final key in plainIds.keys) ...siblingKeys(key),
    };
    if (!await _unlist(keys, carrierKeys, passphrases)) return false;
    await _vaultStore.removeAll(keys, carrierKeys);
    final targets = await _loadTargets();
    final deferred = DeferredDeletes(store: store, pending: _pendingDeletes);
    for (final MapEntry(key: objectKey, value: localId) in plainIds.entries) {
      await deferred.add(localId, _sentTasks(targets, siblingKeys(objectKey)));
    }
    return true;
  }

  Future<bool> _unlist(
    AlbumKeys keys,
    Set<String> carrierKeys,
    List<PassphraseEntry> passphrases,
  ) async {
    try {
      final album = await _bucket.readAlbum(keys);
      final kept = [
        for (final e in album.entries)
          if (!carrierKeys.contains(e.objectKey)) e,
      ];
      if (kept.length == album.entries.length) return true;
      final index = await _bucket.encodeAlbum(
        keys: keys,
        entries: kept,
        passphrases: passphrases.isEmpty ? album.passphrases : passphrases,
      );
      if (index == null) return false;
      // Landed here and marked unpublished; the buckets get it in the
      // background, and every read offers it again until they have.
      await _bucket.keepIndex(index);
      unawaited(_bucket.pushIndex(index));
      return true;
    } catch (_) {
      return false;
    }
  }

  /// A carrier and its Live Photo twin share a name and differ by
  /// extension. The index does not say which stills have a twin, so both
  /// are named; a missing one is a 404, which counts as gone.
  static List<String> siblingKeys(String objectKey) {
    final dot = objectKey.lastIndexOf('.');
    if (dot == -1) return [objectKey];
    final base = objectKey.substring(0, dot);
    return {objectKey, '$base.jpg', '$base.mov'}.toList();
  }

  /// One task per bucket; with none readable (no keychain), one naming no
  /// bucket that waits for one, rather than none at all.
  static List<PendingDelete> _sentTasks(
    List<S3BackupTarget> targets,
    Iterable<String> keys,
  ) => [
    if (targets.isEmpty)
      for (final key in keys)
        PendingDelete(objectKey: key, targetId: '', carrier: true)
    else
      for (final target in targets)
        for (final key in keys)
          PendingDelete(
            objectKey: VaultBucket.resolveKey(target, key),
            targetId: target.id,
            carrier: true,
          ),
  ];

  Future<List<S3BackupTarget>> _loadTargets() async {
    try {
      return await _targets.loadAll();
    } catch (_) {
      return const [];
    }
  }
}
