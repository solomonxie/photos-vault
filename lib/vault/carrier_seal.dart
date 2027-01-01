import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'carrier.dart';
import 'carrier_stream.dart';
import 'cipher.dart';

/// A carrier's header and the MAC over its encrypted original, both in its
/// first 64 KB. Encrypting a file here under the same header gives the same
/// MAC only if it is the same photo: proof with no download, for carriers
/// written before [CarrierMeta.contentTag].
class CarrierSeal {
  CarrierSeal._(this.header, this._head, this._mac);

  final CarrierHeader header;
  final Uint8List _head;
  final Uint8List _mac;

  static const _prefix = 'seal:';
  static const _macBytes = 32;

  /// Null when [keys] do not open it or the prefix stops short of the MAC.
  static CarrierSeal? fromPrefix(CarrierKeys keys, Uint8List payload) {
    final header = CarrierHeader.parse(payload);
    if (header == null || !headerBelongsTo(header, keys.macKey)) return null;
    final at = header.length + _macBytes + header.thumbLength;
    if (header.originalLength <= 0 || payload.length < at + _macBytes) {
      return null;
    }
    return CarrierSeal._(
      header,
      Uint8List.fromList(payload.sublist(0, header.length)),
      Uint8List.fromList(payload.sublist(at, at + _macBytes)),
    );
  }

  String encode() => '$_prefix${base64Encode([..._head, ..._mac])}';

  static CarrierSeal? decode(String? text) {
    if (text == null || !text.startsWith(_prefix)) return null;
    try {
      final raw = base64Decode(text.substring(_prefix.length));
      final header = CarrierHeader.parse(raw);
      if (header == null || raw.length != header.length + _macBytes) {
        return null;
      }
      return CarrierSeal._(
        header,
        raw.sublist(0, header.length),
        raw.sublist(header.length),
      );
    } catch (_) {
      return null;
    }
  }

  /// Whether the file at [path] is the very photo inside. Synchronous file
  /// I/O: for isolates only.
  bool matchesFile(VaultCipher cipher, CarrierKeys keys, String path) {
    final file = File(path).openSync();
    try {
      final length = header.originalLength;
      if (file.lengthSync() != length) return false;
      late Digest digest;
      final mac = Hmac(sha256, keys.macKey).startChunkedConversion(
        ChunkedConversionSink<Digest>.withCallback((d) => digest = d.single),
      )..add(_head);
      for (var at = 0; at < length; at += streamChunk) {
        final want = length - at < streamChunk ? length - at : streamChunk;
        final plain = file.readSync(want);
        if (plain.length != want) return false;
        mac.add(
          ctrAt(
            cipher,
            key: keys.encKey,
            iv: header.ivFull,
            offset: at,
            data: plain,
          ),
        );
      }
      mac.close();
      return bytesMatch(_mac, digest.bytes);
    } finally {
      file.closeSync();
    }
  }
}
