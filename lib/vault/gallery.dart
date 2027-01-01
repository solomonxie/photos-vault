import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart';

import '../l10n/app_localizations.dart';
import '../upload/s3_uploader.dart';
import 'album_index.dart';
import 'bucket.dart';
import 'cache.dart';
import 'carrier.dart';
import 'carrier_seal.dart';
import 'carrier_stream.dart';
import 'cipher.dart';
import 'jpeg_segments.dart';
import 'keys.dart';
import 'object_key.dart';
import 'store.dart';

/// Draws hidden photos.
///
/// **This phone first, the bucket second.** A hidden photo's carrier is kept
/// in `VaultStore` (durable, out of the device backup), so an album opens,
/// scrolls and plays with no network and no bucket configured at all. The
/// bucket is the copy that survives losing the phone, and the only source
/// for a photo the user has deliberately sent back to it.
///
/// Where a tile's bytes come from, in order:
///
/// ```text
/// _memory            decoded, this session
///   ↓ miss
/// store thumbnail    the tile alone, kept for a bucket-only photo
///   ↓ miss
/// store carrier      first 64 KB of the local file, one seek
///   ↓ miss
/// cache              what a previous fetch left behind
///   ↓ miss
/// bucket             one ranged GET of the first 64 KB
/// ```
///
/// The thumbnail riding in the first 64 KB of the carrier is what makes both
/// ends of that cheap: a tile is a seek or one ranged GET, never a 2 MB read.
class VaultGallery {
  VaultGallery({
    required this.keys,
    VaultBucket? bucket,
    VaultCache? cache,
    VaultStore? store,
    VaultCipher? cipher,
  }) : _ownsBucket = bucket == null,
       _bucket = bucket ?? VaultBucket(),
       _cache = cache ?? VaultCache(),
       _store = store ?? VaultStore(),
       _cipher = cipher ?? PlatformCipher();

  final AlbumKeys keys;
  final bool _ownsBucket;
  final VaultBucket _bucket;
  final VaultCache _cache;
  final VaultStore _store;
  final VaultCipher _cipher;

  /// The store, for the album screen: which photos are held in full here,
  /// what that costs, and sending one back to the bucket.
  VaultStore get store => _store;

  /// Decoded tiles for this session. Dropped when the album closes, along
  /// with everything else this screen knows.
  final Map<String, Uint8List> _memory = {};

  /// [carrierIdentity] to what tells each carrier's photo apart, for those
  /// whose prefix this visit read: its base64 [contentTag], else its
  /// [CarrierSeal], else [noContentTag].
  final Map<String, String> contentTags = {};

  /// The album's listing — from the bucket when it answers, from the local
  /// mirror when it doesn't.
  ///
  /// The bucket is asked first because another device may have added to the
  /// album, and its answer is mirrored on the way past so the next offline
  /// open is current. A bucket that doesn't answer is **not** an empty
  /// album: falling through to the mirror is the difference between "no
  /// signal" and "everything is gone".
  Future<List<IndexEntry>> list() async {
    final index = await _bucket.currentIndex();
    if (index == null) return const [];
    return readSection(cipher: _cipher, keys: keys, index: index);
  }

  /// The listing as this phone last saw it, with no network: what the grid
  /// shows while [list] asks the bucket.
  Future<List<IndexEntry>> listLocal() async {
    final index = await _store.readIndex();
    if (index == null) return const [];
    try {
      return readSection(cipher: _cipher, keys: keys, index: index);
    } catch (_) {
      return const [];
    }
  }

  /// Which of [entries] this phone holds in full. The rest are in the bucket
  /// only, and draw from a kept thumbnail until one is downloaded.
  Future<Set<String>> localKeys(List<IndexEntry> entries) =>
      _store.carriersHeld(keys, [for (final e in entries) e.objectKey]);

  /// Bucket reads in flight for tiles. A fast fling asks for hundreds; past
  /// a handful they only queue in the network stack behind each other.
  static const _maxTileFetches = 6;
  int _tileFetches = 0;
  final _tileQueue = Queue<Completer<void>>();

  Future<Uint8List?> _fetchTilePrefix(String objectKey) async {
    if (_tileFetches >= _maxTileFetches) {
      final turn = Completer<void>();
      _tileQueue.add(turn);
      await turn.future;
    } else {
      _tileFetches++;
    }
    try {
      return await _bucket.thumbnailPrefix(objectKey);
    } finally {
      if (_tileQueue.isNotEmpty) {
        _tileQueue.removeFirst().complete();
      } else {
        _tileFetches--;
      }
    }
  }

  /// Payloads past this are parsed, MAC-checked and decrypted on another
  /// isolate: the HMAC is pure Dart, and over a video it is seconds of
  /// frozen UI. Below it, spawning one costs more than the work.
  static const _offloadBytes = 1024 * 1024;

  Future<OpenedCarrier?> _openBytes(Uint8List bytes) {
    final cipher = _cipher;
    final carrierKeys = keys.carrier;
    OpenedCarrier? open() {
      final payload = payloadOf(bytes);
      return payload == null
          ? null
          : openCarrier(cipher: cipher, keys: carrierKeys, payload: payload);
    }

    if (bytes.length < _offloadBytes) return Future.value(open());
    return _offload(open);
  }

  /// The local carrier, read and opened together off the UI isolate when
  /// it is big, so its bytes are never copied across.
  Future<OpenedCarrier?> _openLocal(String objectKey) async {
    try {
      return await _openFile(await _store.carrierFile(keys, objectKey));
    } catch (_) {
      return null;
    }
  }

  /// A carrier file, local or just downloaded.
  Future<OpenedCarrier?> _openFile(File file) async {
    try {
      if (!await file.exists()) return null;
      if (await file.length() < _offloadBytes) {
        return await _openBytes(await file.readAsBytes());
      }
    } catch (_) {
      return null;
    }
    final path = file.path;
    final cipher = _cipher;
    final carrierKeys = keys.carrier;
    // Streamed: only the original is held, never the carrier too.
    return _offload(
      () => openCarrierFile(cipher: cipher, keys: carrierKeys, path: path),
    );
  }

  static Future<OpenedCarrier?> _offload(OpenedCarrier? Function() work) async {
    try {
      return await Isolate.run(work);
    } on ArgumentError catch (e) {
      // Only a cipher that can't cross isolates (a test double) opens here;
      // a RangeError or bad key from the work itself is just a failure.
      if (e is RangeError || !'$e'.contains('isolate message')) return null;
      try {
        return work();
      } catch (_) {
        return null;
      }
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> thumbnail(String objectKey) async {
    final held = _memory[objectKey];
    if (held != null) return held;

    // Kept on purpose for a photo whose full copy went back to the bucket.
    final kept = await _store.readThumbnail(keys, objectKey);
    if (kept != null) {
      _memory[objectKey] = kept;
      return kept;
    }

    // The local carrier's own first 64 KB. One seek, no network, and the
    // reason an album scrolls offline.
    final localPrefix = await _store.carrierPrefix(keys, objectKey);
    if (localPrefix != null) {
      final opened = _openPrefix(localPrefix);
      if (opened != null) {
        _memory[objectKey] = opened;
        return opened;
      }
    }

    final cached = await _cache.read(CachePool.thumbnail, keys, objectKey);
    if (cached != null) {
      _memory[objectKey] = cached;
      return cached;
    }

    return _loadThumbnail(objectKey);
  }

  final _loading = <String, Future<Uint8List?>>{};

  /// One bucket read per photo, however many tiles and the prefetch ask.
  /// Kept in the store, not the cache: the cache evicts, and an evicted tile
  /// would be fetched again for ever.
  Future<Uint8List?> _loadThumbnail(String objectKey) =>
      _loading[objectKey] ??= _fetchThumbnail(objectKey).whenComplete(() {
        // A block: an arrow would return the removed future, and
        // whenComplete would wait on the very future it completes.
        _loading.remove(objectKey);
      });

  Future<Uint8List?> _fetchThumbnail(String objectKey) async {
    final prefix = await _fetchTilePrefix(objectKey);
    if (prefix == null) return null;
    final payload = payloadOfPrefix(prefix);
    if (payload == null) return null;
    final opened = openThumbnail(
      cipher: _cipher,
      keys: keys.carrier,
      payloadPrefix: payload,
    );
    if (opened == null) return null;
    _noteContent(objectKey, payload);
    _memory[objectKey] = opened;
    await _store.writeThumbnail(keys, objectKey, opened);
    return opened;
  }

  bool _disposed = false;

  /// Downloads the thumbnail of every [entries] photo this phone has
  /// neither the carrier nor a kept thumbnail for, so the next open draws
  /// from disk. Two at a time, leaving the tile queue to what is on
  /// screen; stops when the album closes and resumes on the next open.
  Future<void> prefetchThumbnails(List<IndexEntry> entries) async {
    final all = [for (final e in entries) e.objectKey];
    final have = {
      ...await _store.carriersHeld(keys, all),
      ...await _store.thumbnailsHeld(keys, all),
    };
    final todo = Queue<String>.of([
      for (final key in all)
        if (!have.contains(key)) key,
    ]);
    Future<void> worker() async {
      while (!_disposed && todo.isNotEmpty) {
        await _loadThumbnail(todo.removeFirst());
      }
    }

    await Future.wait([worker(), worker()]);
  }

  /// Read, and nothing in it to go by: not asked again.
  static const noContentTag = '-';

  void _noteContent(String objectKey, Uint8List? payload) {
    String? found;
    if (payload != null) {
      try {
        final tag = openMeta(
          cipher: _cipher,
          keys: keys.carrier,
          payloadPrefix: payload,
        )?.contentTag;
        found = tag != null
            ? base64Encode(tag)
            : CarrierSeal.fromPrefix(keys.carrier, payload)?.encode();
      } catch (_) {}
    }
    contentTags[carrierIdentity(objectKey)] = found ?? noContentTag;
  }

  /// [contentTags] for [entries] whose tile came from disk, so whose carrier
  /// was never read: one 64 KB read each, four at a time. One that fails is
  /// left unknown.
  Future<void> readContentTags(List<IndexEntry> entries) async {
    final todo = Queue<String>.of([for (final e in entries) e.objectKey]);
    Future<void> worker() async {
      while (!_disposed && todo.isNotEmpty) {
        final key = todo.removeFirst();
        try {
          final prefix = await _fetchTilePrefix(key);
          if (prefix != null) _noteContent(key, payloadOfPrefix(prefix));
        } catch (_) {}
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
  }

  /// The photo itself: the local carrier when this phone still holds one,
  /// then the disk cache, then the bucket.
  ///
  /// Nothing is written to the cache on the local path — the carrier *is*
  /// the local copy, and a decrypted second copy of it in Caches would be
  /// the same photo twice, one of them purgeable.
  Future<Uint8List?> original(IndexEntry entry) async {
    final local = await _openLocal(entry.objectKey);
    if (local != null) return local.original;

    final pool = entry.isVideo ? CachePool.video : CachePool.photo;
    final cached = await _cache.read(pool, keys, entry.objectKey);
    if (cached != null) return cached;

    final object = await _bucket.objectFile(entry.objectKey);
    if (object == null) return null;
    final opened = await _openFile(object);
    await dropScratch(object);
    if (opened == null) return null;
    await _cache.write(pool, keys, entry.objectKey, opened.original);
    return opened.original;
  }

  /// Whether the bucket has lost [entry]'s carrier, as opposed to being
  /// unreachable.
  Future<bool> isLostFromBucket(IndexEntry entry) =>
      _bucket.isAbsent(entry.objectKey);

  /// Fetches [entry]'s carrier back from the bucket and keeps it, so the
  /// photo is on this phone again. The opposite of [sendBackToBucket].
  Future<bool> download(IndexEntry entry) async {
    final object = await _bucket.objectFile(entry.objectKey);
    if (object == null) return false;
    try {
      // Only a carrier this album's key can open: anything else is somebody
      // else's object, or a truncated download, and storing it would leave a
      // photo that claims to be here and opens as nothing.
      if (await _openFile(object) == null) return false;
      return await _store.putCarrier(keys, entry.objectKey, object) != null;
    } finally {
      await dropScratch(object);
    }
  }

  /// Drops the full local copy and keeps the tile, for a photo the user is
  /// happy to leave in the bucket. Refuses when the bucket hasn't got it:
  /// this app's copy is the only one until something else can be shown to
  /// hold it, and "free up space" must never mean "lose the photo". Every
  /// bucket has to answer for it, and for a Live Photo's `.mov` too: one
  /// answering is not the others having it.
  Future<bool> sendBackToBucket(IndexEntry entry) async {
    for (final key in siblingCarrierKeys(entry.objectKey)) {
      if (key != entry.objectKey && !await _store.hasCarrier(keys, key)) {
        continue;
      }
      if (!await _bucket.isEverywhere(key)) return false;
    }
    final tile = await thumbnail(entry.objectKey);
    return _store.sendBackToBucket(keys, entry.objectKey, thumbnail: tile);
  }

  /// Puts every carrier of [entries] filed with no bucket into the buckets
  /// that exist now — a Live Photo's `.mov` too. Returns how many went.
  Future<int> sendUnsent(List<IndexEntry> entries) async {
    var sent = 0;
    for (final entry in entries) {
      for (final key in siblingCarrierKeys(entry.objectKey)) {
        if (!await _store.isUnsent(keys, key)) continue;
        if (!await _store.hasCarrier(keys, key)) continue;
        final file = await _store.carrierFile(keys, key);
        if (!await _bucket.putEverywhere(file, key)) continue;
        await _store.setUnsent(keys, key, false);
        sent++;
      }
    }
    return sent;
  }

  /// The carrier behind [objectKey], opened, from this phone or a bucket.
  /// [absent] only when no copy exists anywhere it could be.
  Future<({OpenedCarrier? opened, bool absent})> openFull(
    String objectKey,
  ) async {
    if (await _store.hasCarrier(keys, objectKey)) {
      return (opened: await _openLocal(objectKey), absent: false);
    }
    final fetched = await _bucket.fetchFile(objectKey);
    final file = fetched.file;
    if (file == null) return (opened: null, absent: fetched.absent);
    try {
      return (opened: await _openFile(file), absent: false);
    } finally {
      await dropScratch(file);
    }
  }

  Uint8List? _openPrefix(Uint8List prefix) {
    final payload = payloadOfPrefix(prefix);
    if (payload == null) return null;
    return openThumbnail(
      cipher: _cipher,
      keys: keys.carrier,
      payloadPrefix: payload,
    );
  }

  void dispose() {
    _disposed = true;
    _memory.clear();
    if (_ownsBucket) _bucket.close();
  }
}

/// A carrier and its Live Photo twin share a name and differ by extension;
/// the index lists only the still.
List<String> siblingCarrierKeys(String objectKey) {
  final dot = objectKey.lastIndexOf('.');
  if (dot == -1) return [objectKey];
  final base = objectKey.substring(0, dot);
  return {objectKey, '$base.mov'}.toList();
}

/// The payload out of a *partial* carrier — a JPEG prefix has its segments,
/// an MP4 one does not, since its boxes are only parseable whole.
Uint8List? payloadOfPrefix(Uint8List prefix) {
  final jpeg = carrierPayloadFromPrefix(prefix);
  if (jpeg.isNotEmpty) return jpeg;
  return payloadOf(prefix);
}

/// A hidden photo's thumbnail, out of its carrier. Says nothing while it
/// waits — a spinner per tile on a scrolling grid is worse than an empty
/// square.
class VaultThumbnail extends StatefulWidget {
  const VaultThumbnail({
    super.key,
    required this.gallery,
    required this.objectKey,
  });

  final VaultGallery gallery;
  final String objectKey;

  @override
  State<VaultThumbnail> createState() => _VaultThumbnailState();
}

class _VaultThumbnailState extends State<VaultThumbnail> {
  Uint8List? _bytes;
  var _tried = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final bytes = await widget.gallery.thumbnail(widget.objectKey);
    if (!mounted) return;
    setState(() {
      _bytes = bytes;
      _tried = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    return ColoredBox(
      color: const Color(0xFF1C1C1E),
      child: bytes != null
          ? Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true)
          : Center(
              child: _tried
                  ? Text(
                      AppLocalizations.of(context)!.vaultLockedItem,
                      style: const TextStyle(
                        fontSize: 11,
                        color: CupertinoColors.systemGrey,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
    );
  }
}
