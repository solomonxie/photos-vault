import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../photos/file_hash.dart' as file_hash;
import '../photos/smaller_export.dart';
import '../photos/image_pipeline.dart';
import '../storage/asset_record.dart';
import 'carrier.dart';
import 'carrier_stream.dart';
import 'cipher.dart';
import 'decoy.dart';
import 'keys.dart';
import 'object_key.dart';
import 'still_video.dart';

/// Turns a hidden photo into the one object it becomes: somebody else's
/// picture, carrying this one inside it.
///
/// Everything that touches a decoder runs on an isolate — a 12 MP upscale
/// on the UI isolate is a freeze, and this is called from the sync queue
/// while the grid is being scrolled.
class CarrierBuilder {
  CarrierBuilder({
    VaultCipher? cipher,
    StillVideo? stillVideo,
    Future<Directory> Function()? temporaryDirectory,
    Future<Uint8List?> Function(AssetRecord record)? posterFrame,
    Future<Duration?> Function(AssetRecord record)? videoDuration,
    Future<Uint8List?> Function(Uint8List bytes)? nativeThumbnail,
    Future<Uint8List?> Function(Uint8List thumbnail, int width, int height)?
    nativeUpscale,
    Random? random,
  }) : _cipher = cipher ?? PlatformCipher(),
       _nativeThumbnail = nativeThumbnail ?? _iosThumbnail,
       _nativeUpscale = nativeUpscale ?? _iosUpscale,
       _stillVideo = stillVideo ?? const StillVideo(),
       _temporaryDirectory =
           temporaryDirectory ??
           (() => Directory.systemTemp.createTemp('byop_carrier_')),
       _posterFrame = posterFrame ?? ((_) async => null),
       _videoDuration = videoDuration ?? ((_) async => null),
       _random = random ?? Random.secure();

  final VaultCipher _cipher;
  final StillVideo _stillVideo;
  final Future<Directory> Function() _temporaryDirectory;
  final Future<Uint8List?> Function(AssetRecord record) _posterFrame;
  final Future<Duration?> Function(AssetRecord record) _videoDuration;
  final Future<Uint8List?> Function(Uint8List bytes) _nativeThumbnail;
  final Future<Uint8List?> Function(Uint8List thumbnail, int width, int height)
  _nativeUpscale;
  final Random _random;

  /// HEIC, which the pure-Dart decoder has never read — and most hidden
  /// photos are HEIC. Bytes in, bytes out: nothing written to disk.
  static Future<Uint8List?> _iosThumbnail(Uint8List bytes) =>
      encodeNatively(bytes, format: 'jpeg', maxEdge: thumbnailMaxEdge);

  /// The decoy by ImageIO: what the pure-Dart encode took seconds for, and
  /// the same cost whatever the hidden photo weighs.
  static Future<Uint8List?> _iosUpscale(Uint8List thumb, int w, int h) =>
      upscaleNatively(thumb, width: w, height: h, quality: decoyQuality);

  /// How many decoys each picture has already worn. Kept in memory only —
  /// a table of which object wears which face would be a list of exactly
  /// which objects are carriers, in the database, riding to the bucket in
  /// the snapshot.
  final Map<String, int> _decoyUses = {};

  /// The carrier for [record], written to a temp file the caller owns, or
  /// null when there is no decoy to wear — in which case the upload is
  /// refused rather than sent as something conspicuous.
  ///
  /// [motionOf] is set for a Live Photo's `.mov` half — the path of its
  /// still, which gives the poster. It goes up as a video carrier, so it is
  /// named `.mov` beside the still's `.jpg` rather than over it.
  Future<File?> build({
    required AssetRecord record,
    required String filePath,
    required AlbumKeys keys,
    required List<DecoyCandidate> candidates,
    String? motionOf,
  }) async {
    // The original is read inside the isolates that need it, never here: a
    // video held on the UI heap, twice over while it is encrypted, is what
    // iOS kills the app for.
    final payloadBytes = await File(filePath).length();
    final asVideo = record.countsAsVideo || motionOf != null;
    final thumbnail = motionOf != null
        ? await _stillThumbnail(motionOf)
        : await _thumbnailFor(record, filePath);
    if (thumbnail == null) return null;

    final chosen = chooseDecoy(
      candidates: [for (final c in candidates) c.source],
      payloadBytes: payloadBytes,
      wantVideo: asVideo,
      usedCounts: _decoyUses,
      random: _random,
    );
    if (chosen == null) return null;
    final candidate = candidates.firstWhere((c) => c.source.id == chosen.id);
    final decoyThumbnail = await candidate.thumbnail();
    if (decoyThumbnail == null) return null;

    final dir = await _temporaryDirectory();
    final extension = p.extension(filePath).replaceFirst('.', '').toLowerCase();
    final nonce = hiddenNonce(keys.carrier, record);
    final meta = CarrierMeta(
      takenAt: record.createdAt,
      width: record.width ?? 0,
      height: record.height ?? 0,
      isVideo: record.countsAsVideo,
      contentTag: await _tagOf(keys, filePath),
    );
    final baseName = hiddenBaseName(keys.carrier, record);

    final carrier = asVideo
        ? await _videoCarrier(
            keys: keys,
            candidate: candidate,
            decoyThumbnail: decoyThumbnail,
            thumbnail: thumbnail,
            originalPath: filePath,
            extension: extension,
            directory: dir,
            nonce: nonce,
            meta: meta,
            baseName: baseName,
          )
        : await _photoCarrier(
            keys: keys,
            candidate: candidate,
            decoyThumbnail: decoyThumbnail,
            thumbnail: thumbnail,
            originalPath: filePath,
            extension: extension,
            directory: dir,
            nonce: nonce,
            meta: meta,
            baseName: baseName,
          );
    if (carrier == null) return null;
    _decoyUses[chosen.id] = (_decoyUses[chosen.id] ?? 0) + 1;
    return carrier;
  }

  /// Null when the file cannot be read: the carrier is then just untagged.
  Future<Uint8List?> _tagOf(AlbumKeys keys, String path) async {
    try {
      return contentTagOf(keys.carrier, await file_hash.hashFile(path));
    } catch (_) {
      return null;
    }
  }

  Future<File?> _photoCarrier({
    required AlbumKeys keys,
    required DecoyCandidate candidate,
    required Uint8List decoyThumbnail,
    required Uint8List thumbnail,
    required String originalPath,
    required String extension,
    required Directory directory,
    required Uint8List nonce,
    required CarrierMeta meta,
    required String baseName,
  }) async {
    final source = candidate.source;
    final native = await _nativeUpscale(
      decoyThumbnail,
      source.width,
      source.height,
    );
    final decoy = await Isolate.run(
      () => native != null
          ? stampDecoyJpeg(native, source.takenAt)
          : buildDecoyJpeg(
              thumbnail: decoyThumbnail,
              width: source.width,
              height: source.height,
              takenAt: source.takenAt,
            ),
    );
    if (decoy == null) return null;
    final cipher = _cipher;
    final carrierKeys = keys.carrier;
    final salt = keys.entry.salt;
    final out = p.join(directory.path, '$baseName.jpg');
    final wrote = await Isolate.run(
      () => writeCarrierFile(
        cipher: cipher,
        keys: carrierKeys,
        masterSalt: salt,
        decoy: decoy,
        video: false,
        thumbnail: thumbnail,
        originalPath: originalPath,
        extension: extension,
        outPath: out,
        nonce: nonce,
        meta: meta,
      ),
    );
    return wrote ? File(out) : null;
  }

  /// The decoy runs for the decoy's own duration, which is what makes the
  /// object plausible: 200 MB over three minutes is an ordinary capture,
  /// the same bytes over two seconds is 800 Mbps and nothing on earth.
  Future<File?> _videoCarrier({
    required AlbumKeys keys,
    required DecoyCandidate candidate,
    required Uint8List decoyThumbnail,
    required Uint8List thumbnail,
    required String originalPath,
    required String extension,
    required Directory directory,
    required Uint8List nonce,
    required CarrierMeta meta,
    required String baseName,
  }) async {
    final duration = candidate.duration;
    if (duration == null || duration <= Duration.zero) return null;
    final decoyPath = p.join(directory.path, 'decoy.mov');
    final decoyFile = await _stillVideo.render(
      still: decoyThumbnail,
      width: candidate.source.width,
      height: candidate.source.height,
      duration: duration,
      path: decoyPath,
    );
    if (decoyFile == null) return null;
    final cipher = _cipher;
    final carrierKeys = keys.carrier;
    final salt = keys.entry.salt;
    final decoyFilePath = decoyFile.path;
    final out = p.join(directory.path, '$baseName.mov');
    // Streamed (BG-13): the decoy and a chunk in memory, not the video.
    final bool wrote;
    try {
      wrote = await Isolate.run(
        () => writeCarrierFile(
          cipher: cipher,
          keys: carrierKeys,
          masterSalt: salt,
          decoy: File(decoyFilePath).readAsBytesSync(),
          video: true,
          thumbnail: thumbnail,
          originalPath: originalPath,
          extension: extension,
          outPath: out,
          nonce: nonce,
          meta: meta,
        ),
      );
    } finally {
      await decoyFile.delete();
    }
    return wrote ? File(out) : null;
  }

  /// The hidden photo's own thumbnail, made here and never written to disk
  /// in the clear — it goes straight into the carrier, encrypted.
  Future<Uint8List?> _thumbnailFor(AssetRecord record, String path) async {
    if (record.countsAsVideo) {
      final poster = await _posterFrame(record);
      if (poster == null || poster.length <= carrierThumbnailBudget) {
        return poster;
      }
      return Isolate.run(
        () => encodeThumbnail(poster, maxBytes: carrierThumbnailBudget),
      );
    }
    try {
      return await _stillThumbnail(path);
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _stillThumbnail(String stillPath) async {
    try {
      final dart = await Isolate.run(
        () async => encodeThumbnail(
          await File(stillPath).readAsBytes(),
          maxBytes: carrierThumbnailBudget,
        ),
      );
      if (dart != null) return dart;
      final native = await _nativeThumbnail(
        await File(stillPath).readAsBytes(),
      );
      if (native == null || native.length <= carrierThumbnailBudget) {
        return native;
      }
      return await Isolate.run(
        () => encodeThumbnail(native, maxBytes: carrierThumbnailBudget),
      );
    } catch (_) {
      return null;
    }
  }

  Future<Duration?> durationOf(AssetRecord record) => _videoDuration(record);
}

/// A photo the carrier could pretend to be, with its thumbnail fetched
/// lazily — the pool is the whole ordinary library, and reading every
/// candidate's thumbnail to choose one would be absurd.
class DecoyCandidate {
  const DecoyCandidate({
    required this.source,
    required this.thumbnail,
    this.duration,
  });

  final DecoySource source;
  final Future<Uint8List?> Function() thumbnail;

  /// Videos only, and required for them: the decoy runs this long.
  final Duration? duration;
}
