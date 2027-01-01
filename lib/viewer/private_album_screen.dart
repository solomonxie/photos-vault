import 'dart:convert';
import 'dart:async';
import 'dart:math' show Random;
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';

import '../photos/derived_asset.dart';
import '../l10n/app_localizations.dart';
import '../photos/library_custody.dart';
import '../photos/person_owner.dart';
import '../photos/person_placement.dart';
import '../photos/person_store.dart';
import '../storage/asset_record.dart';
import '../settings/backup_targets_store.dart';
import '../storage/asset_record_store.dart';
import '../upload/pending_deletes.dart';
import '../vault/album_index.dart';
import '../vault/bucket.dart';
import '../vault/cache.dart';
import '../upload/network_policy.dart';
import '../vault/gallery.dart';
import '../vault/hidden_twins.dart';
import '../main.dart' show screenshotRequest;
import '../vault/filed_photos.dart';
import '../vault/hidden_notes.dart';
import 'album_notes.dart';
import '../vault/object_key.dart';
import '../vault/hidden_removal.dart';
import '../vault/hidden_repair.dart';
import '../vault/hidden_transition.dart';
import '../vault/passphrase_sheet.dart';
import '../vault/plain_files.dart';
import '../vault/private_lifecycle.dart';
import '../upload/bucket_import.dart';
import '../vault/hidden_bucket_scan.dart';
import '../vault/hidden_leftovers.dart';
import '../vault/hidden_migration.dart';
import '../vault/keys.dart';
import '../vault/owner_folder.dart';
import '../vault/passcode_tags.dart';
import '../vault/store.dart';
import 'asset_grid.dart';
import 'back_swipe_edge.dart';
import 'asset_grid_view.dart';
import 'asset_picker_screen.dart';
import 'detail_screen.dart';
import 'resize_photos.dart';
import 'select_all.dart';
import 'select_sweep.dart';
import 'play_screen.dart';
import 'person_picker_sheet.dart';
import 'private_album_gate.dart';
import 'tap_to_top_bar.dart';
import 'zoom_page_route.dart';
import '../vault/hidden_backup.dart';

/// How many photos of its own the folder tagged `tag` still holds; see
/// [HiddenLeftovers]. Overridable for tests.
typedef LeftoverCounter = Future<int> Function(String tag, AlbumKeys? keys);

/// Carries what only the bucket holds under [from] into the folder tagged
/// [toTag]; how many stopped counting there. See [carryBucketOnly].
/// Overridable for tests.
typedef LeftoverCarrier = Future<int> Function(
  String fromTag,
  AlbumKeys from,
  String toTag,
);

/// Contents of a private "album" — every [AssetRecord] currently tagged
/// with [passcodeHash]. There's no separate album entity to load: this
/// *is* the query. Reached via Utilities' "Hidden" row through
/// `private_album_gate.dart`. Header shows item count + total size; the
/// "..." menu offers adding from the full library and clearing the group
/// (every member's `passcodeHash` back to `null` — nothing is destroyed).
/// See DESIGN.md.
class PrivateAlbumScreen extends StatefulWidget {
  const PrivateAlbumScreen({
    super.key,
    required this.passcodeHash,
    required this.assetRecordStore,
    this.custody,
    this.albumKeys,
    this.vaultKeys,
    this.targetsStore,
    this.title,
    this.digits,
    this.personStore,
    this.leftoverCodes = const [],
    this.countLeftover,
    this.carryLeftover,
    this.folderPersonId,
  });

  /// Whose folder this is. Un-hiding puts a photo in that person's own
  /// library: their page only, or the main library for the owner. Null
  /// where it isn't known, as before: the main library.
  final String? folderPersonId;

  final String passcodeHash;

  /// Folders a move left behind (the bare digits, a merged person's).
  /// Each that still holds photos of its own is a row at the bottom; the
  /// rest show nothing. Codes in memory only, like [digits].
  final List<String> leftoverCodes;
  final LeftoverCounter? countLeftover;
  final LeftoverCarrier? carryLeftover;

  /// The four digits this album was opened with, in memory only: Move to
  /// Person sends photos to that person's folder under the same digits.
  final String? digits;
  final PersonStore? personStore;

  /// A person's folder names itself; the Utilities album doesn't.
  final String? title;
  final AssetRecordStore assetRecordStore;

  /// Overridable for tests so they never touch the real photo library.
  final LibraryCustody? custody;

  /// Where the buckets are, for the one question hiding has to ask: with
  /// none configured this app's container becomes the only copy. Overridable
  /// so tests don't reach the keychain.
  final BackupTargetsStore? targetsStore;

  /// This album's key, derived when the gate took the code. Absent only
  /// where nothing has been set up yet, which is also where nothing can
  /// have been uploaded.
  final AlbumKeys? albumKeys;
  final VaultKeys? vaultKeys;

  /// Backs up hidden photos — encrypted copies to every bucket, the photos
  /// themselves untouched. Set by the library screen, which owns the upload
  /// machinery; null where there is none (tests).
  static HiddenBackup? hiddenBackup;

  @override
  State<PrivateAlbumScreen> createState() => _PrivateAlbumScreenState();
}

class _PrivateAlbumScreenState extends State<PrivateAlbumScreen>
    with WidgetsBindingObserver, PrivateScreenLifecycle {
  final _gridKey = GlobalKey<AssetGridViewState>();
  late final LibraryCustody _custody =
      widget.custody ?? LibraryCustody(store: widget.assetRecordStore);
  List<AssetRecord> _records = const [];

  /// Until the first read lands, "empty" would be a claim about photos not
  /// yet looked at.
  bool _loaded = false;
  int _totalBytes = 0;
  bool _selecting = false;
  Set<String> _selectedIds = {};

  @override
  void initState() {
    super.initState();
    _reload();
    _loadFromBucket();
    _loadTarget();
    _loadRepairs();
    _loadLeftovers();
    _watchBackup();
    _screenshotHook();
  }

  /// Simulator screenshots only — see `LibraryScreenState._screenshotHook`.
  Future<void> _screenshotHook() async {
    final screen = screenshotRequest()?.$1;
    if (screen != 'hidden-backup' && screen != 'hidden-detail') return;
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!mounted || _records.isEmpty) return;
    if (screen == 'hidden-backup') unawaited(_hiddenBackup?.run());
    if (screen == 'hidden-detail') _open(_records.first);
  }

  /// Photos the one-time repair listed as adopted with a second carrier.
  /// Shown here only, behind the code.
  Set<String> _repairIds = const {};

  int get _twoCarriers =>
      _records.where((r) => _repairIds.contains(r.localId)).length;

  Future<void> _loadRepairs() async {
    try {
      final found =
          await HiddenRepair(store: widget.assetRecordStore).findings() ??
          const [];
      if (!mounted) return;
      setState(
        () => _repairIds = {
          for (final f in found)
            if (f.kind == RepairKind.twoCarriers) f.localId,
        },
      );
    } catch (_) {
      // Nothing to say.
    }
  }

  List<({String code, String tag, AlbumKeys? keys, int count})> _leftovers =
      const [];

  Future<void> _loadLeftovers() async {
    final vault = widget.vaultKeys;
    if (widget.leftoverCodes.isEmpty || vault == null) return;
    final count =
        widget.countLeftover ??
        HiddenLeftovers(store: widget.assetRecordStore).count;
    final tags = PasscodeTags(
      records: widget.assetRecordStore,
      vaultKeys: vault,
    );
    final found = <({String code, String tag, AlbumKeys? keys, int count})>[];
    for (final code in widget.leftoverCodes) {
      try {
        final tag = await tags.tagFor(code);
        if (tag == widget.passcodeHash) continue;
        // On the ring, so what stays there keeps backing up.
        final keys = await vault.unlockAlbum(code, tag);
        final n = await count(tag, keys);
        if (n > 0) found.add((code: code, tag: tag, keys: keys, count: n));
      } catch (_) {
        // Not shown this time; counted again on the next unlock.
      }
    }
    if (mounted) setState(() => _leftovers = found);
  }

  Future<void> _openLeftover(
    ({String code, String tag, AlbumKeys? keys, int count}) leftover,
  ) async {
    await Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (_) => PrivateAlbumScreen(
          passcodeHash: leftover.tag,
          assetRecordStore: widget.assetRecordStore,
          custody: widget.custody,
          albumKeys: leftover.keys,
          vaultKeys: widget.vaultKeys,
          targetsStore: widget.targetsStore,
          digits: widget.digits,
          personStore: widget.personStore,
          folderPersonId: widget.folderPersonId,
          title: AppLocalizations.of(context)!.privateAlbumOlderPhotos,
        ),
      ),
    );
    if (!mounted) return;
    await _reload();
    await _loadLeftovers();
  }

  /// One row per leftover folder, below this folder's own photos.
  Widget _leftoversSliver(AppLocalizations l10n) => SliverToBoxAdapter(
    child: Column(
      children: [
        for (final (i, leftover) in _leftovers.indexed)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
            child: CupertinoButton(
              key: ValueKey('hiddenLeftover$i'),
              color: const Color(0xFF2C2C2E),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              onPressed: () => _openLeftover(leftover),
              child: Row(
                children: [
                  const Icon(CupertinoIcons.folder, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      l10n.privateAlbumOlderPhotosRow(leftover.count),
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                  const Icon(CupertinoIcons.chevron_forward, size: 16),
                ],
              ),
            ),
          ),
      ],
    ),
  );

  late final HiddenNotes? _notesStore = widget.albumKeys == null
      ? null
      : HiddenNotes(store: widget.assetRecordStore, keys: widget.albumKeys!);
  Widget _notesSliver(AppLocalizations l10n) {
    final book = _notesStore;
    return SliverToBoxAdapter(
      child: book == null ? const SizedBox.shrink() : AlbumNotes(book: book),
    );
  }

  @override
  void dispose() {
    _backupTick?.cancel();
    _unwatchBackup();
    _gallery?.dispose();
    super.dispose();
  }

  /// The album as the bucket's index knows it: entries filed by older
  /// builds or other phones, which have no row here. Photos hidden on this
  /// phone keep their rows.
  Future<void> _loadFromBucket() async {
    final keys = widget.albumKeys;
    if (keys == null) return;
    try {
      _superseded = await supersededCarrierKeys(
        widget.assetRecordStore,
        widget.passcodeHash,
        keys,
      );
    } catch (_) {}
    if (!mounted) return;
    if (_superseded.isNotEmpty) setState(() => _doomed = {..._superseded});
    final gallery = VaultGallery(keys: keys);
    // This phone's last copy of the listing first, so the grid is up
    // before the bucket answers.
    final mirrored = await gallery.listLocal();
    if (!mounted) {
      gallery.dispose();
      return;
    }
    if (mirrored.isNotEmpty) {
      setState(() {
        _gallery = gallery;
        _cloudEntries = mirrored;
      });
      unawaited(_reloadHoldings());
    }
    final listed = await gallery.list();
    if (!mounted) {
      gallery.dispose();
      return;
    }
    final entries = [...listed, ...await _foundInBucket(keys, listed)];
    if (!mounted) {
      gallery.dispose();
      return;
    }
    final known = await widget.vaultKeys?.entries() ?? const [];
    if (!mounted) {
      gallery.dispose();
      return;
    }
    final vault = widget.vaultKeys;
    if (vault != null) {
      // Once per open album, in the background: old carrier names become
      // protocol names. Nothing here waits on it.
      unawaited(
        HiddenMigration(
          targetsStore: widget.targetsStore ?? BackupTargetsStore(),
          vaultStore: VaultStore(),
          bucket: VaultBucket(),
          passphrases: vault.entries,
          recordStore: widget.assetRecordStore,
        ).run(keys),
      );
    }
    if (entries.isNotEmpty) _keepAlbum();
    setState(() {
      _gallery = gallery;
      _cloudEntries = entries;
      _passphrases = known;
    });
    await _reloadHoldings();
    unawaited(_combineTwins(entries));
    unawaited(_combineByContent(gallery));
    unawaited(gallery.prefetchThumbnails(entries));
    // Filed while there was no bucket: offered up now one may exist.
    unawaited(gallery.sendUnsent(entries));
    unawaited(_bringBackFiled().then((_) => _mergeHeldTwice()));
    unawaited(_downloadAllSlowly());
  }

  bool _downloading = false;
  final _downloadFailed = <String>{};

  /// [entry] as an ordinary row, or null: one photo that throws must not
  /// stop the ones after it.
  Future<AssetRecord?> _adopt(
    AlbumKeys keys,
    IndexEntry entry, {
    bool download = false,
  }) async {
    try {
      return await _filed.adopt(
        keys,
        widget.passcodeHash,
        entry,
        download: download,
      );
    } catch (_) {
      return null;
    }
  }

  /// First those taken at the instant of a photo already here: likely the
  /// same one shown twice, which only its bytes can settle. Then newest
  /// first, as the grid opens on the newest.
  IndexEntry? get _nextToDownload {
    final held = {for (final r in _records) r.createdAt.millisecondsSinceEpoch};
    IndexEntry? next;
    var nextTwin = false;
    for (final e in _entriesWithoutRows) {
      if (_downloadFailed.contains(e.objectKey)) continue;
      final twin = held.contains(e.takenAt.millisecondsSinceEpoch);
      if (next == null ||
          twin && !nextTwin ||
          twin == nextTwin && e.takenAt.isAfter(next.takenAt)) {
        next = e;
        nextTwin = twin;
      }
    }
    return next;
  }

  /// Every photo only the bucket has, brought down to this phone one at a
  /// time with a pause between, for as long as the album is open. Best
  /// effort and deliberately slow: the transfer is native and the
  /// decrypt and hash run off the UI isolate, so the pause is what keeps
  /// the grid smooth. Off Wi-Fi it waits rather than ends. A failed one is
  /// not retried this visit.
  Future<void> _downloadAllSlowly() async {
    final keys = widget.albumKeys;
    if (keys == null || _downloading) return;
    _downloading = true;
    downloadMarks.value = DownloadMarks(
      failed: {for (final key in _downloadFailed) _standInId(key)},
    );
    try {
      // What is already here is told apart first, so it is not fetched.
      final gallery = _gallery;
      if (gallery != null) {
        _markDownload(waiting: _nextToDownload != null);
        await _combineByContent(gallery, read: true);
      }
      var sinceReload = 0;
      var fetchedAny = false;
      while (mounted) {
        final next = _nextToDownload;
        if (next == null) break;
        if (NetworkPolicy.blocked) {
          _markDownload(waiting: true);
          await Future<void>.delayed(const Duration(seconds: 5));
          continue;
        }
        _markDownload(active: _standInId(next.objectKey), waiting: true);
        final record = await _adopt(keys, next, download: true);
        if (record != null) {
          fetchedAny = true;
          if (_entriesWithoutRows.any((e) => e.objectKey == next.objectKey)) {
            // Joined to a photo already held: not fetched again.
            _downloadFailed.add(next.objectKey);
            await _reloadSuperseded();
          }
          // Another cloud copy of the one just brought down.
          if (gallery != null) {
            await _joinTwins(
              gallery,
              HiddenContentTwins(widget.assetRecordStore, keys.carrier),
              rows: [record],
            );
          }
        } else {
          _downloadFailed.add(next.objectKey);
          _markDownload(failed: _standInId(next.objectKey), waiting: true);
          if (fetchedAny) await _dropIfGone(next);
        }
        if (!mounted) return;
        if (record != null && ++sinceReload >= 10) {
          sinceReload = 0;
          await _reload();
          await _reloadHoldings();
        }
        await Future<void>.delayed(const Duration(seconds: 2));
      }
      if (mounted && sinceReload > 0) {
        await _reload();
        await _reloadHoldings();
      }
    } catch (_) {
      // Tried again on the next open.
    } finally {
      _downloading = false;
      _markDownload();
    }
  }

  void _markDownload({String? active, String? failed, bool waiting = false}) {
    final now = downloadMarks.value;
    downloadMarks.value = DownloadMarks(
      active: active,
      failed: {...now.failed, ?failed},
      waiting: waiting,
    );
  }

  /// A listed photo every bucket answers 404 for, and this phone holds no
  /// copy of, is a ghost: its tile can never open. Dropped from the index
  /// like a delete would, but only after this visit has fetched another
  /// photo from the same buckets — so a wrong or unreachable bucket, which
  /// 404s everything, never empties the album.
  Future<void> _dropIfGone(IndexEntry entry) async {
    final gallery = _gallery;
    if (gallery == null || _onThisPhone.contains(entry.objectKey)) return;
    if (!await gallery.isLostFromBucket(entry) || !mounted) return;
    _dropFromView(entries: [entry]);
    await _removal.delete(
      keys: widget.albumKeys,
      entries: [entry],
      passphrases: _passphrases,
    );
  }

  static const _tagsKey = 'hidden_content_tags_v1';

  /// What is known of each carrier's content, by [carrierIdentity].
  Map<String, String> _tags = const {};

  bool _untold(VaultGallery gallery, IndexEntry e) {
    final id = carrierIdentity(e.objectKey);
    return (gallery.contentTags[id] ?? _tags[id] ?? '').isEmpty;
  }

  /// Cloud-only photos whose carrier holds the very photo of a row here are
  /// that photo: joined, not shown twice. What is learned is kept so a later
  /// visit needs no read. [read] asks the bucket for those not known yet,
  /// a few at a time, each lot kept and shown before the next: closing the
  /// album part-way loses nothing.
  Future<void> _combineByContent(
    VaultGallery gallery, {
    bool read = false,
  }) async {
    final keys = widget.albumKeys;
    if (keys == null) return;
    try {
      final store = widget.assetRecordStore;
      final raw = await store.getAppState(_tagsKey);
      _tags = {
        if (raw != null) ...(jsonDecode(raw) as Map).cast<String, String>(),
        ..._tags,
      };
      final twins = HiddenContentTwins(store, keys.carrier);
      await _joinTwins(gallery, twins);
      if (!read) return;
      final todo = [
        for (final e in _entriesWithoutRows)
          if (_untold(gallery, e)) e,
      ];
      for (var i = 0; i < todo.length; i += 24) {
        if (!mounted || NetworkPolicy.blocked) return;
        final lot = todo.skip(i).take(24).toList();
        await gallery.readContentTags(lot);
        await _joinTwins(gallery, twins, among: lot);
      }
    } catch (_) {}
  }

  Future<void> _joinTwins(
    VaultGallery gallery,
    HiddenContentTwins twins, {
    List<IndexEntry>? among,
    List<AssetRecord>? rows,
  }) async {
    final store = widget.assetRecordStore;
    final before = _tags.length;
    _tags = {..._tags, ...gallery.contentTags};
    if (_tags.isEmpty) return;
    if (_tags.length != before || among != null) {
      await store.setAppState(_tagsKey, jsonEncode(_tags));
    }
    if (!mounted) return;
    final joined = await twins.combine(
      rows ?? await store.forPasscodeHash(widget.passcodeHash),
      among ?? _entriesWithoutRows,
      _tags,
    );
    if (joined == 0 || !mounted) return;
    await _reloadSuperseded();
    await _reload();
    await _reloadHoldings();
  }

  /// Rows earlier builds made for photos already here ([FiledPhotos]).
  Future<void> _mergeHeldTwice() async {
    try {
      if (await _filed.mergeHeldTwice(widget.passcodeHash) == 0) return;
      if (!mounted) return;
      await _reloadSuperseded();
      await _reload();
      await _reloadHoldings();
    } catch (_) {}
  }

  /// A photo held as a row and as a carrier under another name is shown
  /// once ([HiddenTwins]).
  Future<void> _combineTwins(List<IndexEntry> entries) async {
    try {
      final rows = await widget.assetRecordStore.forPasscodeHash(
        widget.passcodeHash,
      );
      final joined = await HiddenTwins(widget.assetRecordStore)
          .combine(rows, entries);
      if (joined == 0 || !mounted) return;
      final keys = widget.albumKeys;
      if (keys != null) {
        _superseded = await supersededCarrierKeys(
          widget.assetRecordStore,
          widget.passcodeHash,
          keys,
        );
      }
      if (!mounted) return;
      setState(() => _doomed = {..._doomed, ..._superseded});
      await _reload();
      await _reloadHoldings();
    } catch (_) {}
  }

  /// This album's carriers the bucket listing has but neither the index
  /// nor a row here names: what another phone sent. Matched by name
  /// against the album's key, each read once per app run.
  static final _found = <String, List<IndexEntry>>{};

  /// The bucket listing the scan reads is a full `ls` of three folders, so
  /// it is refreshed in the background at most this often, and the album
  /// is looked through again only if the listing grew or shrank.
  static DateTime? _listingRefreshedAt;
  static const _listingMaxAge = Duration(minutes: 30);

  void _refreshListingThenReload(String tag) {
    final at = _listingRefreshedAt;
    if (at != null && DateTime.now().difference(at) < _listingMaxAge) return;
    _listingRefreshedAt = DateTime.now();
    unawaited(() async {
      try {
        // After the grid has drawn and its first thumbnails are in: the
        // listing commit is a large write on the one database.
        await Future<void>.delayed(const Duration(seconds: 8));
        if (!mounted) return;
        final store = widget.assetRecordStore;
        final before = await store.bucketObjectCount();
        await BucketIndexer(
          targetsStore: widget.targetsStore ?? BackupTargetsStore(),
          recordStore: store,
        ).refresh();
        if (await store.bucketObjectCount() == before || !mounted) return;
        _found.remove(tag);
        await _loadFromBucket();
      } catch (_) {
        _listingRefreshedAt = null;
      }
    }());
  }

  Future<List<IndexEntry>> _foundInBucket(
    AlbumKeys keys,
    List<IndexEntry> listed,
  ) async {
    final tag = base64Encode(keys.sectionTag);
    _refreshListingThenReload(tag);
    try {
      // A copy queued for deletion (a second upload of a photo here) is on
      // its way out, not a photo only the bucket has.
      final doomed = _doomed = {
        for (final t in await PendingDeletes(
          store: widget.assetRecordStore,
        ).pending())
          if (_relativeKey(t.objectKey) case final key?) carrierIdentity(key),
        ..._superseded,
      };
      final held = _found[tag];
      if (held != null) {
        return [
          for (final e in held)
            if (!doomed.contains(carrierIdentity(e.objectKey))) e,
        ];
      }
      final rows = _keysOf(
        await widget.assetRecordStore.forPasscodeHash(widget.passcodeHash),
      );
      final vault = widget.vaultKeys;
      final scan = HiddenBucketScan(
        store: widget.assetRecordStore,
        targetsStore: widget.targetsStore ?? BackupTargetsStore(),
        bucket: VaultBucket(),
        passphrases: vault?.entries ?? () async => const [],
      );
      final known = {...rows, ...doomed, for (final e in listed) e.objectKey};
      // The names at once, so the grid fills; their real dates follow.
      final quick = await scan.find(keys, known: known, read: false);
      if (quick.isNotEmpty) {
        unawaited(
          scan.find(keys, known: known).then((read) {
            _found[tag] = read;
            unawaited(scan.add(keys, read).catchError((_) => 0));
            if (!mounted) return;
            unawaited(_gallery?.prefetchThumbnails(read));
            final ids = {for (final e in quick) e.objectKey};
            setState(() {
              _cloudEntries = [
                for (final e in _cloudEntries)
                  if (!ids.contains(e.objectKey)) e,
                ...read,
              ];
            });
          }),
        );
      }
      return _found[tag] = quick;
    } catch (_) {
      return const [];
    }
  }

  late final FiledPhotos _filed = FiledPhotos(records: widget.assetRecordStore);

  /// Photos older builds filed — plain file gone, only the carrier left —
  /// made ordinary again from the carrier this phone holds, so every photo
  /// here shows and opens the same way. Local only; a bucket-only one is
  /// brought down when it is tapped.
  Future<void> _bringBackFiled() async {
    final keys = widget.albumKeys;
    if (keys == null) return;
    var changed = false;
    for (final record in List.of(_records)) {
      if (!mounted) return;
      final path = record.sourcePath;
      if (record.sourceType != AssetSourceType.manualFile) continue;
      if (path != null && await File(path).exists()) continue;
      if (await _filed.restoreRow(keys, record)) changed = true;
    }
    for (final entry in _entriesWithoutRows) {
      if (!mounted) return;
      final record = await _adopt(keys, entry);
      if (record != null) changed = true;
    }
    if (!mounted) return;
    if (await _filed.repairMotion(
      keys,
      await widget.assetRecordStore.forPasscodeHash(widget.passcodeHash),
    )) {
      changed = true;
    }
    if (changed && mounted) {
      await _reload();
      await _reloadHoldings();
    }
    // A copy or an import hidden from its first write lands beside the
    // library's files; it goes under `vault/plain/` now, not next launch.
    try {
      if (await PlainFiles(store: widget.assetRecordStore).settleAll() > 0 &&
          mounted) {
        await _reload();
      }
    } catch (_) {}
  }

  /// Every key a row here is known by in the bucket. An index entry with
  /// one of them is that row's backup, not a second photo.
  Set<String> _rowKeys = const {};

  static const _standInPrefix = 'vaultEntry:';

  static String _standInId(String objectKey) => '$_standInPrefix$objectKey';

  /// What a bucket-only photo is drawn as: a record that is nowhere but the
  /// bucket, so the grid dims it and badges it like any other cloud-only
  /// photo. Never written; the tap that opens it gives it a real row.
  AssetRecord _standIn(IndexEntry e) {
    final moves = e.hasMotion == true && !e.isVideo;
    const up = UploadStatus.uploaded;
    return AssetRecord(
      localId: _standInId(e.objectKey),
      contentHash: e.objectKey,
      platform: Platform.operatingSystem,
      createdAt: e.takenAt,
      updatedAt: e.takenAt,
      sourceType: AssetSourceType.manualFile,
      localDeleted: true,
      isVideo: e.isVideo,
      isLivePhoto: moves,
      width: e.width == 0 ? null : e.width,
      height: e.height == 0 ? null : e.height,
      passcodeHash: widget.passcodeHash,
      derivatives: {
        DerivativeKind.original: DerivativeState(
          status: up,
          destinationKey: e.objectKey,
        ),
        if (moves) DerivativeKind.livePhoto: const DerivativeState(status: up),
      },
    );
  }

  /// Rows and bucket-only photos in one date order, built once per change
  /// of either rather than on every build.
  List<AssetRecord> get _gridRecords {
    final from = (_records, _cloudEntries, _rowKeys, _doomed);
    final was = _gridFrom;
    if (was != null &&
        identical(was.$1, from.$1) &&
        identical(was.$2, from.$2) &&
        identical(was.$3, from.$3) &&
        identical(was.$4, from.$4) &&
        _gridShuffle == _shuffle) {
      return _grid;
    }
    final entries = _entriesWithoutRows;
    _gridShuffle = _shuffle;
    _standIns = {for (final e in entries) _standInId(e.objectKey): e};
    _gridFrom = from;
    return _grid = _ordered(
      entries.isEmpty
          ? _records
          : ([..._records, ...entries.map(_standIn)]
              ..sort((a, b) => a.createdAt.compareTo(b.createdAt))),
    );
  }

  /// The seed of the order [_randomize] chose; null is by date. Not kept:
  /// the album opens by date every time.
  int? _shuffle;
  int? _gridShuffle;

  /// [dated] is oldest-first.
  List<AssetRecord> _ordered(List<AssetRecord> dated) => switch (_shuffle) {
    final seed? => [...dated]..shuffle(Random(seed)),
    _ => dated,
  };

  void _randomize() =>
      setState(() => _shuffle = DateTime.now().microsecondsSinceEpoch);

  /// What can play: a video has no length a slideshow could give it, and a
  /// bucket-only photo isn't here to be shown.
  List<AssetRecord> get _playable => [
    for (final r in _gridRecords)
      if (!r.isVideo && !r.localDeleted && r.sourcePath != null) r,
  ];

  /// In the order of the grid, from its top.
  void _playSlides() => Navigator.of(context).push(
    CupertinoPageRoute<void>(
      fullscreenDialog: true,
      builder: (_) =>
          PlayScreen(records: _playable, store: widget.assetRecordStore),
    ),
  );

  (List<AssetRecord>, List<IndexEntry>, Set<String>, Set<String>)? _gridFrom;
  List<AssetRecord> _grid = const [];
  Map<String, IndexEntry> _standIns = const {};

  Widget? _imageFor(AssetRecord record) {
    final entry = _standIns[record.localId];
    final gallery = _gallery;
    if (entry == null || gallery == null) return null;
    return VaultThumbnail(gallery: gallery, objectKey: entry.objectKey);
  }

  /// Selected photos only the bucket has, brought down and given rows, so
  /// what follows treats them like the rest. The ids to act on.
  Future<List<String>> _selectionBroughtDown() async {
    final ids = {..._selectedIds};
    final keys = widget.albumKeys;
    final picked = [for (final id in ids) ?_standIns[id]];
    if (picked.isEmpty) return ids.toList();
    ids.removeAll(picked.map((e) => _standInId(e.objectKey)));
    if (keys == null) return ids.toList();
    setState(() => _busy = true);
    try {
      for (final entry in picked) {
        _markDownload(
          active: _standInId(entry.objectKey),
          waiting: _downloading,
        );
        final record = await _adopt(keys, entry, download: true);
        if (record != null) ids.add(record.localId);
      }
    } finally {
      _markDownload(waiting: _downloading);
      if (mounted) setState(() => _busy = false);
    }
    if (mounted) {
      await _reload();
      await _reloadHoldings();
    }
    return ids.toList();
  }

  List<IndexEntry> get _entriesWithoutRows => [
    for (final e in _cloudEntries)
      if (carrierIdentity(e.objectKey) case final id
          when !_rowKeys.contains(id) && !_doomed.contains(id))
        e,
  ];

  /// Copies queued for deletion, and ones left behind by an additive move
  /// ([_superseded]): never shown as photos only the bucket has.
  Set<String> _doomed = const {};

  /// This album's old carriers of photos moved to another folder.
  Set<String> _superseded = const {};

  /// After photos only the bucket had were carried out: off the grid.
  Future<void> _reloadSuperseded() async {
    final keys = widget.albumKeys;
    if (keys == null) return;
    try {
      final found = await supersededCarrierKeys(
        widget.assetRecordStore,
        widget.passcodeHash,
        keys,
      );
      if (!mounted) return;
      setState(() {
        _superseded = found;
        _doomed = {..._doomed, ...found};
      });
    } catch (_) {}
  }

  /// By [carrierIdentity], as [_doomed] is: a name worked out in another
  /// time zone is the same carrier.
  Set<String> _keysOf(List<AssetRecord> records) {
    final keys = widget.albumKeys;
    return {
      for (final r in records) ...[
        if (keys != null)
          // A keyed hash of the id and the extension, so worked out once.
          _carrierKeys['${r.countsAsVideo}|${r.localId}'] ??= carrierIdentity(
            vaultCarrierKey(r, keys.carrier),
          ),
        if (r.localId.startsWith('manual:vault-'))
          carrierIdentity(
            vaultObjectKey(
              'originals',
              '${r.localId.substring('manual:vault-'.length)}'
                  '${r.countsAsVideo ? '.mov' : '.jpg'}',
            ),
          ),
        if (_relativeKey(r.stateOf(DerivativeKind.original).destinationKey)
            case final key?)
          carrierIdentity(key),
      ],
    };
  }

  final _carrierKeys = <String, String>{};

  /// `originals/<name>` from a key that may carry the bucket's prefix.
  String? _relativeKey(String? key) {
    if (key == null) return null;
    final at = key.indexOf('originals/');
    return at == -1 ? key : key.substring(at);
  }

  HiddenBackup? get _hiddenBackup => PrivateAlbumScreen.hiddenBackup;

  /// Backup runs on its own, app-wide, and carries on after this screen
  /// closes; here it is only watched. The underlines say how it's going:
  /// yellow waiting, moving while it goes, green when it's in every bucket.
  void _watchBackup() {
    final backup = _hiddenBackup;
    if (backup == null) return;
    backup.uploading.addListener(_onUploading);
    backup.changed.addListener(_onBackupChanged);
    backup.problems.addListener(_onProblems);
    unawaited(backup.run());
  }

  void _unwatchBackup() {
    final backup = _hiddenBackup;
    if (backup == null) return;
    backup.uploading.removeListener(_onUploading);
    backup.changed.removeListener(_onBackupChanged);
    backup.problems.removeListener(_onProblems);
  }

  void _onUploading() {
    final id = _hiddenBackup?.uploading.value;
    if (!mounted || id == null) return;
    for (final r in _records) {
      if (r.localId == id) _showUploading(r);
    }
  }

  /// Uploads land one after another: at most one reload per
  /// [_backupSettle], and the change that started it is in that one.
  void _onBackupChanged() {
    if (!mounted || _backupTick != null) return;
    _backupTick = Timer(_backupSettle, () {
      _backupTick = null;
      if (mounted) unawaited(_reload());
    });
  }

  static const _backupSettle = Duration(milliseconds: 500);

  /// Read in `build` ([_backupProblems]): a redraw, not a reload.
  void _onProblems() {
    if (mounted) setState(() {});
  }

  Timer? _backupTick;

  /// This album's photos that didn't go up on the last pass, and why the
  /// first one didn't.
  (int, String)? get _backupProblems {
    final problems = _hiddenBackup?.problems.value ?? const {};
    final mine = [for (final r in _records) ?problems[r.localId]];
    return mine.isEmpty ? null : (mine.length, mine.first);
  }

  /// The underline moves at once rather than after the first database write.
  void _showUploading(AssetRecord record) {
    final state = record.stateOf(DerivativeKind.original);
    setState(() {
      _records = [
        for (final r in _records)
          r.localId == record.localId
              ? r.withDerivative(
                  DerivativeKind.original,
                  DerivativeState(
                    status: UploadStatus.uploading,
                    destinationKey: state.destinationKey,
                  ),
                )
              : r,
      ];
    });
  }

  /// Which entries are held in full here, and what that weighs. Its own
  /// pass, after the grid is already on screen: it stats a directory, and a
  /// photo grid must not wait on a filesystem walk.
  Future<void> _reloadHoldings() async {
    final gallery = _gallery;
    if (gallery == null) return;
    final held = await gallery.localKeys(_cloudEntries);
    final usage = await gallery.store.usage();
    if (!mounted) return;
    setState(() {
      _onThisPhone = held;
      _localBytes = usage.carrierBytes + usage.thumbnailBytes;
    });
  }

  /// Whether there is anywhere for these photos to go. The one thing the
  /// footer still has to answer, now that backup is not a choice.
  bool _hasTarget = false;

  /// The long explanation is collapsed to its first few lines. Three
  /// bullets is enough to tell somebody whether they want the rest; ten of
  /// them unasked-for is a wall nobody reads, on the screen where the
  /// photos are.
  bool _howExpanded = false;
  static const _howCollapsedLines = 3;

  VaultGallery? _gallery;
  List<IndexEntry> _cloudEntries = const [];

  /// Which of [_cloudEntries] this phone still holds in full. The rest draw
  /// from a kept thumbnail and need a download to open.
  Set<String> _onThisPhone = const {};

  /// What the carriers cost on this phone — the number that makes "send some
  /// of these back to the bucket" a decision rather than a guess.
  int _localBytes = 0;

  List<PassphraseEntry> _passphrases = const [];

  /// Its own load, deliberately not part of [_reload]: this reaches secure
  /// storage, and a photo grid must not wait on — or be emptied by — a
  /// question about buckets.
  Future<void> _loadTarget() async {
    try {
      final has =
          (await (widget.targetsStore ?? BackupTargetsStore()).loadAll())
              .isNotEmpty;
      if (mounted) setState(() => _hasTarget = has);
    } catch (_) {
      // No secure storage (tests, a locked keychain) — the footer just
      // reads as "no bucket", which is the safer thing to say.
    }
  }

  /// An album that holds something is remembered across launches, so its
  /// backups resume; one opened by a mistyped code is not.
  void _keepAlbum() =>
      unawaited(widget.vaultKeys?.keepAlbum(widget.passcodeHash));

  Future<void> _reload() async {
    final all = await widget.assetRecordStore.forPasscodeHash(
      widget.passcodeHash,
    );
    if (!mounted) return;
    // Binned ones too: a hidden photo never shows in Recently Deleted, so
    // one binned by an older build is reachable only from here.
    final records = [
      for (final r in all)
        if (!_removing.contains(r.localId)) r,
    ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    if (records.isNotEmpty) _keepAlbum();
    setState(() {
      _loaded = true;
      _records = records;
      _rowKeys = _keysOf(records);
    });
    unawaited(_sumBytes(records));
  }

  /// Best-effort: only files already on disk, never an iCloud fetch for a
  /// header stat. Async stats after the grid is up, not one sync call per
  /// record on the UI isolate.
  /// A size found is kept per path, so a reload stats only new paths and
  /// ones not found before; a file rewritten under the same path keeps its
  /// old size until the screen is opened again.
  Future<void> _sumBytes(List<AssetRecord> records) async {
    final sizes = await Future.wait([
      for (final r in records)
        if (r.sourcePath case final path?)
          if (_sizes[path] case final known?)
            Future.value(known)
          else
            File(path).stat().then((s) {
              if (s.type == FileSystemEntityType.notFound) return 0;
              return _sizes[path] = s.size;
            }, onError: (_) => 0),
    ]);
    if (!mounted || !identical(records, _records)) return;
    setState(() {
      _totalBytes = sizes.fold(0, (a, b) => a + b);
    });
  }

  final _sizes = <String, int>{};

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  Future<void> _removeFromAlbum(AssetRecord record) =>
      _removeManyFromAlbum([record.localId]);

  /// Clears `passcodeHash` (back to the main library) for every id — shared
  /// by the single-tile "Remove from Private Album" action and
  /// multi-select's "Move to Library".
  ///
  /// "Back to the library" means the OS photo library too: hiding took the
  /// photo out of Photos, so taking it out of hiding puts it back. A photo
  /// the library refuses is still un-hidden here — it just stays this
  /// app's alone, which is the state it was already in.
  ///
  /// [localIds] is read once, here: the selection can change while this
  /// runs, and what was tapped is what goes.
  Future<void> _removeManyFromAlbum(Iterable<String> localIds) async {
    if (_busy) return;
    final ids = localIds.toList();
    setState(() => _busy = true);
    var failed = 0;
    final unhiddenIds = <String>[];
    // Only the owner's library is mirrored in Photos; anyone else's
    // folder un-hides onto their page.
    final whose = widget.folderPersonId;
    final toPhotos =
        whose == null ||
        whose == await PersonOwner(widget.assetRecordStore).id();
    try {
      for (final id in ids) {
        final record = await widget.assetRecordStore.getByLocalId(id);
        if (record == null || record.passcodeHash != widget.passcodeHash) {
          continue;
        }
        final keys = widget.albumKeys;
        final unhidden = await _transition.unhideRecord(
          record,
          keys: keys,
          unlist: keys == null || !isAdopted(record)
              ? null
              : (r) => _removal.unlistRecords(keys, [
                  r,
                ], passphrases: _passphrases),
        );
        if (unhidden) unhiddenIds.add(id);
        // Read again: un-hiding moved its file back out of `vault/plain/`.
        if (!unhidden ||
            toPhotos &&
                await _custody.putBack(
                      await widget.assetRecordStore.getByLocalId(id) ?? record,
                    ) ==
                    CustodyResult.failed) {
          failed++;
        }
      }
      // Owned by the folder's person: the owner's main library, or
      // someone else's page.
      if (toPhotos) {
        await widget.assetRecordStore.setOwner([
          for (final r in await widget.assetRecordStore.listOf(unhiddenIds))
            if (!r.isMine) r.localId,
        ], null);
      } else {
        await PersonPlacement(
          records: widget.assetRecordStore,
          people: _people,
          custody: _custody,
        ).restoreTo(whose, unhiddenIds);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (failed > 0 && mounted) {
      final l10n = AppLocalizations.of(context)!;
      await _showNote(l10n.privateAlbumReturnFailed(failed));
    }
    if (mounted) await _reloadSuperseded();
    if (mounted) await _reload();
  }

  /// A Move to Library under way: the bar is dead until it ends, so a
  /// second tap can't put the same photos back twice.
  bool _busy = false;

  late final HiddenTransition _transition = HiddenTransition(
    store: widget.assetRecordStore,
    loadTargets: widget.targetsStore?.loadAll,
  );

  Future<void> _showNote(String message) => showCupertinoDialog<void>(
    context: context,
    builder: (context) => CupertinoAlertDialog(
      content: Text(message),
      actions: [
        CupertinoDialogAction(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(AppLocalizations.of(context)!.actionOk),
        ),
      ],
    ),
  );

  void _enterSelectMode() => setState(() => _selecting = true);

  final _sweep = SelectSweep<String>();

  /// Holding a photo starts selecting it; the same finger then sweeps.
  void _startSelecting(AssetRecord record) {
    final before = _selectedIds;
    setState(() {
      _selecting = true;
      _selectedIds = {..._selectedIds, record.localId};
    });
    _sweep.begin(record.localId, base: before);
  }

  void _onSweep(Offset globalPosition) {
    if (!_selecting) return;
    final record = metaDataUnder<AssetRecord>(context, globalPosition);
    if (record == null) return;
    final next = _sweep.over(
      record.localId,
      _selectedIds,
      () => [for (final r in _gridRecords) r.localId],
    );
    if (next != null) setState(() => _selectedIds = next);
  }

  void _exitSelectMode() => setState(() {
    _selecting = false;
    _selectedIds = {};
  });

  /// A new set, never the one a running Move to Library was handed.
  void _toggleSelected(AssetRecord record) => setState(() {
    final id = record.localId;
    _selectedIds = _selectedIds.contains(id)
        ? _selectedIds.difference({id})
        : {..._selectedIds, id};
  });

  Future<void> _moveSelectedToLibrary() async {
    if (_selectedIds.isEmpty || _busy) return;
    await _removeManyFromAlbum(await _selectionBroughtDown());
    if (mounted) _exitSelectMode();
  }

  /// Permanent, not the library's bin: Recently Deleted opens without a
  /// passcode. See `../vault/hidden_removal.dart`.
  late final HiddenRemoval _removal = HiddenRemoval(
    store: widget.assetRecordStore,
    targetsStore: widget.targetsStore,
  );

  Future<bool> _delete(AssetRecord record) => _deleteHidden(records: [record]);

  Future<bool> _deleteHidden({
    List<AssetRecord> records = const [],
    List<IndexEntry> entries = const [],
    Map<String, String> replacedBy = const {},
    bool ask = true,
  }) async {
    final count = records.length + entries.length;
    if (count == 0) return false;
    if (ask && !await _confirmHiddenDelete(count)) return false;
    _dropFromView(records: records, entries: entries);
    _removing.addAll(records.map((r) => r.localId));
    // Not awaited: the bucket side takes seconds, and the viewer that
    // asked was left showing a photo already gone from the grid until it
    // finished. One at a time; a failure puts the photos back and says so.
    _deleting = _deleting.then(
      (_) => _finishDelete(records, entries, replacedBy),
      onError: (_) {},
    );
    return true;
  }

  Future<void> _deleting = Future.value();

  /// Deletes still under way: their rows exist until the bucket side is
  /// done, and a reload in between must not bring them back.
  final Set<String> _removing = {};

  Future<void> _finishDelete(
    List<AssetRecord> records,
    List<IndexEntry> entries,
    Map<String, String> replacedBy,
  ) async {
    var done = false;
    try {
      done = await _removal.delete(
        keys: widget.albumKeys,
        records: records,
        entries: entries,
        passphrases: _passphrases,
        replacedBy: replacedBy,
      );
    } catch (_) {}
    _removing.removeAll(records.map((r) => r.localId));
    if (!mounted) return;
    await _reload();
    // The bucket-side listing only changes when a filed photo went.
    if (entries.isNotEmpty) await _refreshCloud();
    if (!done && mounted) {
      await _say(AppLocalizations.of(context)!.hiddenDeleteFailed);
    }
  }

  /// Off the grid and out of the selection at once — the delete itself
  /// reaches the bucket index, and a tile that sits there selected while
  /// it does reads as a delete that did nothing.
  void _dropFromView({
    List<AssetRecord> records = const [],
    List<IndexEntry> entries = const [],
  }) {
    final ids = {for (final r in records) r.localId};
    final keys = {for (final e in entries) e.objectKey};
    // Their carriers stay in the bucket listing until the queued deletes
    // land, and would otherwise come back as grey bucket-only tiles.
    final carriers = _keysOf(records);
    setState(() {
      _doomed = {..._doomed, ...carriers};
      _records = [
        for (final r in _records)
          if (!ids.contains(r.localId)) r,
      ];
      _cloudEntries = [
        for (final e in _cloudEntries)
          if (!keys.contains(e.objectKey)) e,
      ];
      _selectedIds = _selectedIds.difference({...ids, ...keys.map(_standInId)});
      if (_selectedIds.isEmpty) _selecting = false;
    });
  }

  Future<bool> _confirmHiddenDelete(int count) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(l10n.hiddenDeleteConfirmTitle(count)),
        message: Text(l10n.hiddenDeleteConfirmBody),
        actions: [
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.actionDelete),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.actionCancel),
        ),
      ),
    );
    return confirmed ?? false;
  }

  Future<void> _refreshCloud() async {
    final gallery = _gallery;
    if (gallery == null) return;
    final entries = await gallery.list();
    if (!mounted) return;
    setState(() => _cloudEntries = entries);
    await _reloadHoldings();
  }

  /// Where the selection goes: a person's folder under the same digits, or
  /// another code.
  Future<void> _chooseMove() async {
    if (widget.digits == null) return _moveSelected();
    final l10n = AppLocalizations.of(context)!;
    final toPerson = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        actions: [
          CupertinoActionSheetAction(
            key: const ValueKey('hiddenMoveToPerson'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.hiddenMoveToPerson),
          ),
          CupertinoActionSheetAction(
            key: const ValueKey('hiddenMoveToCode'),
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.hiddenMoveToCode),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
      ),
    );
    if (toPerson == null || !mounted) return;
    return toPerson ? _moveSelectedToPerson() : _moveSelected();
  }

  late final PersonStore _people = widget.personStore ?? PersonStore();

  /// Into a person's folder under the digits this one was opened with —
  /// no keypad; made by the move if it held nothing. Additive: the backup
  /// re-encrypts each photo under that folder's key and nothing is deleted
  /// from a bucket. Photos only the bucket has are carried there; one
  /// that can't move (a failed download) stays here.
  Future<void> _moveSelectedToPerson() async {
    final l10n = AppLocalizations.of(context)!;
    final digits = widget.digits;
    if (digits == null) return;
    final people = [
      for (final p in await _people.listAll())
        if (!p.locked) p,
    ];
    final ownerId = await PersonOwner(widget.assetRecordStore).id();
    if (!mounted) return;
    final person = await showPersonPickerSheet(
      context: context,
      candidates: people,
      personStore: _people,
      title: l10n.hiddenMoveToPersonTitle,
      ownerId: ownerId,
    );
    if (person == null || !mounted) return;
    // Photos only the bucket has are carried straight there, not brought
    // down here first.
    final entries = [for (final id in _selectedIds) ?_standIns[id]];
    final ids = [
      for (final id in _selectedIds)
        if (!_standIns.containsKey(id)) id,
    ];
    setState(() => _busy = true);
    late final HiddenMoveResult result;
    try {
      result = await moveToPersonFolder(
        store: widget.assetRecordStore,
        vaultKeys: widget.vaultKeys,
        transition: _transition,
        from: widget.albumKeys,
        fromTag: widget.passcodeHash,
        personId: person.id,
        digits: digits,
        localIds: ids,
        entries: entries,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    unawaited(PrivateAlbumScreen.hiddenBackup?.run());
    if (!mounted) return;
    if (result.sameFolder) {
      await _showNote(l10n.hiddenMoveSamePerson);
      return;
    }
    if (result.noKey) {
      await _showNote(l10n.hiddenMoveNoKey);
      return;
    }
    _exitSelectMode();
    await _reloadSuperseded();
    if (!mounted) return;
    await _reload();
    if (!mounted) return;
    final failed = ids.length + entries.length - result.moved;
    await _showNote(
      failed > 0
          ? l10n.hiddenMoveFailed(failed)
          : l10n.hiddenMovePersonDone(result.moved, person.name),
    );
  }

  /// Into another hidden album, named by its code — typed once, in the
  /// clear, so a typo is seen before Move. Each photo is re-encrypted
  /// under the other album's key by the backup; its copies under this one
  /// go only once that's in every bucket.
  Future<void> _moveSelected() async {
    final l10n = AppLocalizations.of(context)!;
    final code = await _askMoveCode(l10n);
    if (code == null || !mounted) return;
    final tag = await PasscodeTags(records: widget.assetRecordStore)
        .tagFor(code);
    if (!mounted) return;
    if (tag == widget.passcodeHash) {
      await _showNote(l10n.hiddenMoveSameAlbum);
      return;
    }
    final from = widget.albumKeys;
    final vault = widget.vaultKeys;
    final to = vault == null ? null : await vault.unlockAlbum(code, tag);
    if (!mounted) return;
    // Its carriers here can only be retired once it has one there.
    if (from != null && to == null) {
      await _showNote(l10n.hiddenMoveNoKey);
      return;
    }
    final asked = _selectedIds.length;
    final ids = await _selectionBroughtDown();
    if (!mounted) return;
    setState(() => _busy = true);
    var moved = 0;
    try {
      for (final id in ids) {
        final record = await widget.assetRecordStore.getByLocalId(id);
        if (record == null || record.passcodeHash != widget.passcodeHash) {
          continue;
        }
        final ok = await _transition.moveRecord(
          record,
          from: from,
          to: tag,
          unlist: from == null || !isAdopted(record)
              ? null
              : (r) => _removal.unlistRecords(from, [
                  r,
                ], passphrases: _passphrases),
        );
        if (ok) moved++;
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await vault?.keepAlbum(tag);
    unawaited(PrivateAlbumScreen.hiddenBackup?.run());
    if (!mounted) return;
    _exitSelectMode();
    // First, or a moved photo's old carrier comes back as a grey tile.
    await _reloadSuperseded();
    if (!mounted) return;
    await _reload();
    if (!mounted) return;
    final failed = asked - moved;
    await _showNote(
      failed > 0 ? l10n.hiddenMoveFailed(failed) : l10n.hiddenMoveDone(moved),
    );
  }

  Future<String?> _askMoveCode(AppLocalizations l10n) async {
    final controller = TextEditingController();
    final code = await showCupertinoDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialog) => CupertinoAlertDialog(
          title: Text(l10n.hiddenMoveTitle),
          content: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              children: [
                Text(l10n.hiddenMoveBody),
                const SizedBox(height: 12),
                CupertinoTextField(
                  key: const ValueKey('hiddenMoveCode'),
                  controller: controller,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  textAlign: TextAlign.center,
                  maxLength: 4,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: const TextStyle(fontSize: 24, letterSpacing: 8),
                  onChanged: (_) => setDialog(() {}),
                ),
              ],
            ),
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(l10n.actionCancel),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: controller.text.length == 4
                  ? () => Navigator.of(dialogContext).pop(controller.text)
                  : null,
              child: Text(l10n.hiddenMoveAction),
            ),
          ],
        ),
      ),
    );
    // Not disposed: the closing dialog still builds the field; GC has it.
    return code;
  }

  Future<void> _deleteSelected() async {
    final chosen = _records
        .where((r) => _selectedIds.contains(r.localId))
        .toList();
    final entries = [for (final id in _selectedIds) ?_standIns[id]];
    if (await _deleteHidden(records: chosen, entries: entries)) {
      _exitSelectMode();
    }
  }

  /// Resized copies stay in this album; a replaced original goes through
  /// [HiddenRemoval], for good — there is no Recently Deleted in here.
  Future<void> _resizeSelected() async {
    final l10n = AppLocalizations.of(context)!;
    final ids = (await _selectionBroughtDown()).toSet();
    if (!mounted) return;
    final chosen = [
      for (final r in _records)
        if (ids.contains(r.localId) && !r.countsAsVideo) r,
    ];
    // Which copy stands in for which original: an original's backup goes
    // only once its copy's is up.
    final copies = <String, String>{};
    final created = await resizePhotos<AssetRecord>(
      context,
      records: chosen,
      readBytes: (r) async {
        final path = r.sourcePath;
        return path == null ? null : File(path).readAsBytes();
      },
      saveCopy: (source, bytes, extension) async {
        final copy = await createDerivedAsset(
          source: source,
          bytes: bytes,
          extension: extension,
          keepMotion: true,
          store: widget.assetRecordStore,
        );
        copies[source.localId] = copy.localId;
        return copy;
      },
      replaceOriginals: (originals) {
        _dropFromView(records: originals);
        return _removal.delete(
          keys: widget.albumKeys,
          records: originals,
          passphrases: _passphrases,
          replacedBy: copies,
        );
      },
      replaceNote: l10n.resizeBodyHidden,
    );
    if (created.isEmpty || !mounted) return;
    _exitSelectMode();
    await _reload();
  }

  Future<void> _addFromLibrary() async {
    final l10n = AppLocalizations.of(context)!;
    final picked = await Navigator.of(context).push<List<AssetRecord>>(
      CupertinoPageRoute(
        builder: (_) => AssetPickerScreen(
          title: l10n.privateAlbumPickerMoveTitle,
          assetRecordStore: widget.assetRecordStore,
          excludeIds: _records.map((r) => r.localId).toSet(),
        ),
      ),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    // The same hide the grid's own action performs — including taking the
    // photos out of Photos. Adding from in here used to only set the hash,
    // so the photos vanished from this app and stayed in the camera roll.
    // The album is already open, so its passcode isn't asked for again.
    await hideIntoPrivateAlbum(
      context,
      assetRecordStore: widget.assetRecordStore,
      records: picked,
      passcodeHash: widget.passcodeHash,
      custody: _custody,
      targetsStore: widget.targetsStore,
      onSettled: () {
        if (mounted) _reload();
      },
    );
    await _reload();
  }

  Future<void> _confirmDeleteAlbum() async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => CupertinoAlertDialog(
        title: Text(l10n.privateAlbumDeleteConfirmTitle),
        content: Text(l10n.privateAlbumDeleteConfirmBody),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.actionCancel),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.actionDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    // Through the same path a single "Move to Library" takes, so every
    // photo goes back to Photos rather than only losing its passcode.
    await _removeManyFromAlbum(_records.map((r) => r.localId).toList());
    // Anything that didn't go back, or lives only in the bucket, is still
    // here: the album stays open on it rather than closing over it.
    if (mounted && _records.isEmpty && _entriesWithoutRows.isEmpty) {
      Navigator.of(context).pop();
    }
  }

  void _open(AssetRecord record) {
    if (_selecting) {
      _toggleSelected(record);
      return;
    }
    final records = _gridRecords;
    final entries = {..._standIns};
    // Reloaded on the way back: a resize or edit in the viewer adds photos
    // this grid hasn't read.
    Navigator.of(context)
        .push(
          ZoomPageRoute(
            builder: (_) => DetailScreen(
              records: records,
              initialIndex: records.indexWhere(
                (r) => r.localId == record.localId,
              ),
              assetRecordStore: widget.assetRecordStore,
              onDelete: (r) => switch (entries[r.localId]) {
                final entry? => _deleteHidden(entries: [entry]),
                _ => _delete(r),
              },
              cloudOnly: CloudOnlySource(
                has: (r) => entries.containsKey(r.localId),
                thumbnail: (r) async =>
                    _gallery?.thumbnail(entries[r.localId]!.objectKey),
                fetch: (r) => _fetchCloud(entries[r.localId]!),
              ),
              onReplaceWithCopies: (originals, copies) =>
                  // Replace Original was the answer; no second question.
                  _deleteHidden(
                    records: originals,
                    replacedBy: copies,
                    ask: false,
                  ),
            ),
          ),
        )
        .then((_) {
          if (mounted) unawaited(_reload());
        });
  }

  Future<void> _say(String message) => showCupertinoDialog<void>(
    context: context,
    builder: (dialogContext) => CupertinoAlertDialog(
      content: Text(message),
      actions: [
        CupertinoDialogAction(
          isDefaultAction: true,
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(AppLocalizations.of(context)!.actionOk),
        ),
      ],
    ),
  );

  /// Brought down once and kept as an ordinary photo; never fetched again.
  /// One that can't be given a row yet (never sent) still shows its bytes.
  Future<({AssetRecord? record, Uint8List? bytes, bool lost})> _fetchCloud(
    IndexEntry entry,
  ) async {
    final keys = widget.albumKeys;
    final record = keys == null
        ? null
        : await _adopt(keys, entry, download: true);
    if (record != null) {
      if (mounted) {
        await _reload();
        await _reloadHoldings();
      }
      return (record: record, bytes: null, lost: false);
    }
    final gallery = _gallery;
    final bytes = await gallery?.original(entry);
    return (
      record: null,
      bytes: bytes,
      lost:
          bytes == null &&
          gallery != null &&
          await gallery.isLostFromBucket(entry),
    );
  }

  /// This album's own settings, in one place. The backup switch lives here
  /// rather than in the footer now: it is the album's setting, not a
  /// caption on the copy that explains it, and the copy below still says
  /// which way it sits.
  Future<void> _showAlbumMenu() async {
    final l10n = AppLocalizations.of(context)!;
    final keys = widget.vaultKeys;
    final playable = _playable.isNotEmpty;
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (sheetContext) => CupertinoActionSheet(
        // Which passphrases this phone can still derive, and their hints.
        // A line of context rather than a section of the page: it is only
        // ever read when deciding whether to add another one.
        message: _passphrases.isEmpty && _gridRecords.isEmpty
            ? null
            : Column(
                children: [
                  if (_passphrases.isNotEmpty)
                    Text(
                      [
                        for (final entry in _passphrases)
                          '${entry.id == widget.albumKeys?.entry.id ? l10n.vaultPassphraseInUse : l10n.vaultPassphraseAdded}'
                              ' · '
                              '${entry.hint.isEmpty ? l10n.vaultPassphraseNoHint : l10n.vaultPassphraseHint(entry.hint)}',
                      ].join('\n'),
                      style: const TextStyle(fontSize: 13),
                    ),
                  if (_passphrases.isNotEmpty && _gridRecords.isNotEmpty)
                    const SizedBox(height: 12),
                  if (_gridRecords.isNotEmpty)
                    Row(
                      children: [
                        _MenuButton(
                          key: const ValueKey('hiddenSlides'),
                          icon: CupertinoIcons.play_fill,
                          label: l10n.privateAlbumSlides,
                          onPressed: playable
                              ? () {
                                  Navigator.of(sheetContext).pop();
                                  _playSlides();
                                }
                              : null,
                        ),
                        const SizedBox(width: 10),
                        _MenuButton(
                          key: const ValueKey('hiddenRandomize'),
                          icon: CupertinoIcons.shuffle,
                          label: l10n.privateAlbumRandomize,
                          onPressed: () {
                            Navigator.of(sheetContext).pop();
                            _randomize();
                          },
                        ),
                      ],
                    ),
                ],
              ),
        actions: [
          if (keys != null) ...[
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.of(sheetContext).pop();
                _addPassphrase();
              },
              child: Text(l10n.vaultAddPassphraseTitle),
            ),
            if (widget.albumKeys != null)
              CupertinoActionSheetAction(
                onPressed: () {
                  Navigator.of(sheetContext).pop();
                  _findInBucket();
                },
                child: Text(l10n.privateAlbumFindInBucket),
              ),
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () {
                Navigator.of(sheetContext).pop();
                _forgetOnThisPhone();
              },
              child: Text(l10n.vaultForgetOnThisPhone),
            ),
          ],
          if (_records.isNotEmpty)
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () {
                Navigator.of(sheetContext).pop();
                _confirmDeleteAlbum();
              },
              child: Text(l10n.privateAlbumDeleteAlbum),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(sheetContext).pop(),
          child: Text(l10n.actionCancel),
        ),
      ),
    );
  }

  /// Lists the bucket once, then holds every name against this album's key.
  /// Anything that matches is added to the album; nothing else is touched.
  Future<void> _findInBucket() async {
    final keys = widget.albumKeys;
    final vault = widget.vaultKeys;
    if (keys == null || vault == null) return;
    final l10n = AppLocalizations.of(context)!;
    final targets = widget.targetsStore ?? BackupTargetsStore();
    await BucketIndexer(
      targetsStore: targets,
      recordStore: widget.assetRecordStore,
    ).refresh();
    final found = await HiddenBucketScan(
      store: widget.assetRecordStore,
      targetsStore: targets,
      bucket: VaultBucket(),
      passphrases: vault.entries,
    ).run(keys);
    if (!mounted) return;
    await showCupertinoDialog<void>(
      context: context,
      builder: (dialogContext) => CupertinoAlertDialog(
        content: Text(l10n.privateAlbumFindInBucketDone(found)),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: Text(l10n.actionOk),
          ),
        ],
      ),
    );
    if (found > 0) await _loadFromBucket();
  }

  Future<void> _addPassphrase() async {
    final keys = widget.vaultKeys;
    if (keys == null) return;
    // Candidates come from the bucket's own index: a phone restored from
    // nothing has no entries of its own, and the hint has to reach it
    // somehow.
    final known = await keys.entries();
    final fromBucket = widget.albumKeys == null
        ? const <PassphraseEntry>[]
        : (await VaultBucket().readAlbum(widget.albumKeys!)).passphrases;
    final candidates = {
      for (final e in [...known, ...fromBucket]) e.id: e,
    }.values.toList();
    if (!mounted) return;
    final added = await showAddPassphraseSheet(
      context,
      keys: keys,
      candidates: candidates,
    );
    if (added && mounted) await _loadFromBucket();
  }

  Future<void> _forgetOnThisPhone() async {
    await widget.vaultKeys?.forgetOnThisDevice();
    await VaultCache().clear();
    if (mounted) Navigator.of(context).pop();
  }

  /// Where the photos end, because that is where you are when you want
  /// another one — the same reasoning as the library's own "+" (see
  /// `docs/design/uiux/collections.md`).
  Widget _addSliver(AppLocalizations l10n) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
      child: SizedBox(
        width: double.infinity,
        child: CupertinoButton(
          color: const Color(0xFF2C2C2E),
          padding: const EdgeInsets.symmetric(vertical: 12),
          onPressed: _addFromLibrary,
          child: Text(
            l10n.privateAlbumMoveFromLibrary,
            style: const TextStyle(fontSize: 16),
          ),
        ),
      ),
    ),
  );

  /// The design's own decisions, in plain sentences. They are the kind of
  /// thing somebody wants once, before trusting this with anything.
  Widget _howItWorks(AppLocalizations l10n) {
    final bullets = l10n.privateAlbumHowBullets.split('\n');
    final shown = _howExpanded
        ? bullets
        : bullets.take(_howCollapsedLines).toList();
    return SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.privateAlbumHowTitle.toUpperCase(),
              style: const TextStyle(
                fontSize: 13,
                letterSpacing: 0.4,
                color: CupertinoColors.systemGrey,
              ),
            ),
            const SizedBox(height: 10),
            for (final bullet in shown)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      '\u2022  ',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.45,
                        color: CupertinoColors.systemGrey,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        bullet,
                        style: const TextStyle(
                          fontSize: 13,
                          height: 1.45,
                          color: CupertinoColors.systemGrey,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            CupertinoButton(
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              onPressed: () => setState(() => _howExpanded = !_howExpanded),
              child: Text(
                _howExpanded ? l10n.actionLess : l10n.actionMore,
                style: const TextStyle(fontSize: 15),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// What happens to a hidden photo, on the screen the hidden photos are
  /// on. Nothing to choose here: hiding a photo *is* sending it to the
  /// bucket encrypted, and the only fork left is whether a bucket exists.
  Widget _backupFooter(AppLocalizations l10n) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.privateAlbumBackupTitle.toUpperCase(),
            style: const TextStyle(
              fontSize: 13,
              letterSpacing: 0.4,
              color: CupertinoColors.systemGrey,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            _hasTarget
                ? l10n.privateAlbumBackupStatusOn
                : l10n.privateAlbumBackupStatusOff,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: CupertinoColors.white,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            _hasTarget
                ? l10n.privateAlbumBackupExplainer
                : l10n.privateAlbumBackupNoBucket,
            style: const TextStyle(
              fontSize: 13,
              height: 1.45,
              color: CupertinoColors.systemGrey,
            ),
          ),
          if (_backupProblems case (final count, final reason)) ...[
            const SizedBox(height: 12),
            Text(
              l10n.privateAlbumBackUpProblems(count, reason),
              style: const TextStyle(
                fontSize: 13,
                height: 1.45,
                color: CupertinoColors.systemOrange,
              ),
            ),
          ],
          if (_twoCarriers > 0) ...[
            const SizedBox(height: 12),
            Text(
              l10n.privateAlbumTwoCarriers(_twoCarriers),
              key: const ValueKey('hiddenTwoCarriers'),
              style: const TextStyle(
                fontSize: 13,
                height: 1.45,
                color: CupertinoColors.systemGrey,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            l10n.privateAlbumBackupRecentlyDeleted,
            style: const TextStyle(
              fontSize: 13,
              height: 1.45,
              color: CupertinoColors.systemGrey,
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return withPrivacyCover(
      CupertinoPageScaffold(
        navigationBar: TapToTopBar(
          onTap: () => _gridKey.currentState?.jumpToOldest(),
          bar: CupertinoNavigationBar(
            middle: Text(widget.title ?? l10n.privateAlbumScreenTitle),
            leading: _selecting
                ? SelectAllButton(
                    total: _gridRecords.length,
                    selectedCount: _selectedIds.length,
                    onSelectNext: () => setState(
                      () => _selectedIds = selectEverything(
                        _gridRecords.reversed.map((r) => r.localId),
                        _selectedIds,
                      ),
                    ),
                    onDeselectAll: () => setState(() => _selectedIds = {}),
                  )
                : null,
            // Everything that acts on the *album* rather than on a photo is
            // behind the one button: the backup switch, the passphrases, the
            // delete. They are settings for this album, and a row of them
            // across the top read as a toolbar of unrelated verbs — with
            // "Delete Private Album" sitting in red next to "Add", a tap away
            // from each other.
            trailing: _selecting
                ? SelectionDoneButton(
                    key: const ValueKey('privateSelectionDone'),
                    onPressed: _exitSelectMode,
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_gridRecords.isNotEmpty)
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          minimumSize: Size.zero,
                          onPressed: _enterSelectMode,
                          child: Text(
                            l10n.privateAlbumSelectButton,
                            style: const TextStyle(fontSize: 15),
                          ),
                        ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: Size.zero,
                        onPressed: _showAlbumMenu,
                        child: const Icon(
                          CupertinoIcons.ellipsis_circle,
                          size: 22,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 8,
                ),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Both grids in one number. Counting only the local
                      // records read as an empty album the moment the
                      // carriers were filed and the rows deleted.
                      if (!_loaded)
                        const CupertinoActivityIndicator(radius: 8)
                      else
                        Text(
                          '${l10n.privateAlbumItemCount(_gridRecords.length)}'
                          ' · ${_formatSize(_totalBytes + _localBytes)}'
                          '${_shuffle == null ? '' : ' · ${l10n.privateAlbumRandomOrder}'}',
                          style: const TextStyle(
                            color: CupertinoColors.systemGrey,
                          ),
                        ),
                      // What is held in full here, which is the number the
                      // "free up space" decision is made against.
                      if (_onThisPhone.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            l10n.vaultLocalFooter(
                              _onThisPhone.length,
                              _formatSize(_localBytes),
                            ),
                            style: const TextStyle(
                              fontSize: 12,
                              color: CupertinoColors.systemGrey,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: BackSwipeEdge<AssetRecord>(
                  onTap: _open,
                  onLongPress: _startSelecting,
                  onLongPressMove: _onSweep,
                  onLongPressEnd: _sweep.end,
                  child: AssetGridView(
                    key: _gridKey,
                    records: _gridRecords,
                    flat: _shuffle != null,
                    imageFor: _imageFor,
                    onTap: _open,
                    selectedIds: _selecting ? _selectedIds : null,
                    onLongPress: _startSelecting,
                    onSelectDragUpdate: _onSweep,
                    onSelectDragEnd: _sweep.end,
                    // Mounted even with nothing in it, so the backup footer is
                    // there for the decision that gets made before the first
                    // photo goes in.
                    emptySliver: SliverToBoxAdapter(
                      key: const ValueKey('privateAlbumEmpty'),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 48),
                        child: Center(
                          child: !_loaded
                              ? const CupertinoActivityIndicator()
                              : Text(
                                  l10n.privateAlbumEmpty,
                                  style: const TextStyle(
                                    color: CupertinoColors.systemGrey,
                                  ),
                                ),
                        ),
                      ),
                    ),
                    trailingSlivers: [
                      _addSliver(l10n),
                      _notesSliver(l10n),
                      _leftoversSliver(l10n),
                      _backupFooter(l10n),
                      _howItWorks(l10n),
                    ],
                    actionsFor: (r) => [
                      TileAction(
                        icon: CupertinoIcons.eye,
                        label: l10n.privateAlbumRemove,
                        onPressed: () => _removeFromAlbum(r),
                      ),
                      TileAction(
                        icon: CupertinoIcons.delete,
                        label: l10n.libraryDeleteTooltip,
                        isDestructive: true,
                        onPressed: () => _delete(r),
                      ),
                    ],
                  ),
                ),
              ),
              if (_selecting)
                SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: CupertinoButton.filled(
                            onPressed: _selectedIds.isEmpty || _busy
                                ? null
                                : _moveSelectedToLibrary,
                            child: Text(
                              l10n.privateAlbumMoveSelectedToLibrary(
                                _selectedIds.length,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        CupertinoButton(
                          key: const ValueKey('hiddenMoveButton'),
                          color: const Color(0xFF2C2C2E),
                          onPressed: _selectedIds.isEmpty || _busy
                              ? null
                              : _chooseMove,
                          child: Semantics(
                            label: l10n.hiddenMoveTitle,
                            child: const Icon(CupertinoIcons.folder),
                          ),
                        ),
                        const SizedBox(width: 8),
                        CupertinoButton(
                          color: const Color(0xFF2C2C2E),
                          onPressed: _selectedIds.isEmpty || _busy
                              ? null
                              : _resizeSelected,
                          child: const Icon(CupertinoIcons.fullscreen_exit),
                        ),
                        const SizedBox(width: 8),
                        CupertinoButton(
                          color: const Color(0xFF2C2C2E),
                          onPressed: _selectedIds.isEmpty || _busy
                              ? null
                              : _deleteSelected,
                          child: const Icon(
                            CupertinoIcons.delete,
                            color: CupertinoColors.systemRed,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One of the two things done often, above the album's settings.
class _MenuButton extends StatelessWidget {
  const _MenuButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Expanded(
    child: CupertinoButton(
      color: const Color(0xFF48484A),
      borderRadius: BorderRadius.circular(12),
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
      onPressed: onPressed,
      child: Column(
        children: [
          Icon(
            icon,
            size: 24,
            color: onPressed == null
                ? CupertinoColors.systemGrey
                : CupertinoColors.activeBlue,
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              color: onPressed == null
                  ? CupertinoColors.systemGrey
                  : CupertinoColors.activeBlue,
            ),
          ),
        ],
      ),
    ),
  );
}
