import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/storage/asset_record.dart';
import 'package:photos_vault/vault/album_index.dart';
import 'package:photos_vault/vault/carrier.dart';
import 'package:photos_vault/vault/carrier_seal.dart';
import 'package:photos_vault/vault/cipher.dart';
import 'package:photos_vault/vault/hidden_twins.dart';
import 'package:photos_vault/vault/retired_carriers.dart';

import '../support/fake_asset_record_store.dart';

void main() {
  final taken = DateTime.utc(2023, 5, 1, 10);

  IndexEntry entry(String key, {DateTime? at, int w = 40, int h = 30}) =>
      IndexEntry(
        objectKey: key,
        takenAt: at ?? taken,
        width: w,
        height: h,
        isVideo: false,
      );

  late FakeAssetRecordStore store;

  Future<AssetRecord> row(String id, {DateTime? at}) async {
    await store.upsert(
      localId: id,
      contentHash: id,
      platform: 'ios',
      createdAt: at ?? taken,
      width: 40,
      height: 30,
      passcodeHash: 'tag',
    );
    return (await store.getByLocalId(id))!;
  }

  setUp(() => store = FakeAssetRecordStore());

  test('a pending row is pointed at the carrier already up', () async {
    final r = await row('manual:a');
    final joined = await HiddenTwins(store)
        .combine([r], [entry('originals/20230501100000_${'a' * 32}.jpg')]);
    expect(joined, 1);
    final after = (await store.getByLocalId('manual:a'))!;
    expect(
      after.stateOf(DerivativeKind.original).destinationKey,
      'originals/20230501100000_${'a' * 32}.jpg',
    );
  });

  test('a row with its own carrier retires the spare one', () async {
    final r = await row('manual:a');
    await store.updateDerivative(
      r.localId,
      DerivativeKind.original,
      DerivativeState(
        status: UploadStatus.uploaded,
        destinationKey: 'originals/20230501100000_${'b' * 32}.jpg',
      ),
    );
    final own = (await store.getByLocalId('manual:a'))!;
    final joined = await HiddenTwins(store)
        .combine([own], [entry('originals/20230501100000_${'a' * 32}.jpg')]);
    expect(joined, 1);
    expect(await RetiredCarriers(store).all(), {'originals/${'a' * 32}.jpg'});
  });

  test('ambiguous or undated photos are left alone', () async {
    final a = await row('manual:a');
    final b = await row('manual:b');
    expect(
      await HiddenTwins(store)
          .combine([a, b], [entry('originals/20230501100000_${'a' * 32}.jpg')]),
      0,
    );
    final old = await row('manual:c', at: DateTime.utc(1900));
    expect(
      await HiddenTwins(store).combine(
        [old],
        [
          entry(
            'originals/19000101000000_${'c' * 32}.jpg',
            at: DateTime.utc(1900),
          ),
        ],
      ),
      0,
    );
  });

  test('a cloud-only photo is the row whose file has its content tag, '
      'even among same-moment photos', () async {
    final keys = CarrierKeys.forAlbum(Uint8List(32));
    final a = await row('manual:a');
    final b = await row('manual:b');
    await store.setSourcePath('manual:a', '/a');
    await store.setSourcePath('manual:b', '/b');
    final rows = [
      (await store.getByLocalId('manual:a'))!,
      (await store.getByLocalId('manual:b'))!,
    ];
    final tags = {'originals/y': base64Encode(contentTagOf(keys, 'hash-b'))};

    final joined = await HiddenContentTwins(
      store,
      keys,
      hashFile: (path) async => 'hash-${path.substring(1)}',
    ).combine(rows, [entry('originals/y')], tags);

    expect(joined, 1);
    expect(
      (await store.getByLocalId(b.localId))!
          .stateOf(DerivativeKind.original)
          .destinationKey,
      'originals/y',
    );
    expect(
      (await store.getByLocalId(a.localId))!
          .stateOf(DerivativeKind.original)
          .destinationKey,
      isNull,
    );
  });

  test('a content tag matches a row with no size recorded', () async {
    final keys = CarrierKeys.forAlbum(Uint8List(32));
    await store.upsert(
      localId: 'manual:a',
      contentHash: 'hash-a',
      platform: 'ios',
      sourcePath: '/no-size',
      createdAt: taken,
      passcodeHash: 'tag',
    );

    final joined =
        await HiddenContentTwins(
          store,
          keys,
          hashFile: (_) async => 'hash-a',
        ).combine(
          [(await store.getByLocalId('manual:a'))!],
          [entry('originals/z', w: 0, h: 0), entry('originals/untagged')],
          {
            'originals/z': base64Encode(contentTagOf(keys, 'hash-a')),
            'originals/untagged': '',
          },
        );

    expect(joined, 1);
  });

  group('a carrier with no content tag', () {
    final keys = CarrierKeys.forAlbum(Uint8List(32));
    final photo = Uint8List.fromList(
      List.generate(3 * 1024 * 1024 + 5, (i) => i * 7 & 0xFF),
    );
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('seal'));
    tearDown(() => dir.deleteSync(recursive: true));

    // Only its first bytes, as a ranged read brings them.
    String sealOf(Uint8List original) => CarrierSeal.fromPrefix(
      keys,
      Uint8List.sublistView(
        buildPayload(
          cipher: PlatformCipher(),
          keys: keys,
          masterSalt: Uint8List(16),
          thumbnail: Uint8List(900),
          original: original,
          extension: 'heic',
        ),
        0,
        2000,
      ),
    )!.encode();

    Future<AssetRecord> held(String id, Uint8List bytes) async {
      final path = '${dir.path}/${id.hashCode}';
      File(path).writeAsBytesSync(bytes);
      await store.upsert(
        localId: id,
        contentHash: id,
        platform: 'ios',
        sourcePath: path,
        createdAt: DateTime.utc(2020),
        passcodeHash: 'tag',
      );
      return (await store.getByLocalId(id))!;
    }

    test('is the photo here with the same bytes, whatever its date', () async {
      final other = Uint8List.fromList(photo)..[photo.length - 1] ^= 1;
      final rows = [
        await held('manual:other', other),
        await held('manual:same', photo),
      ];
      final joined = await HiddenContentTwins(store, keys).combine(
        rows,
        [entry('originals/z', w: 0, h: 0)],
        {'originals/z': sealOf(photo)},
      );
      expect(joined, 1);
      Future<String?> keyOf(String id) async =>
          (await store.getByLocalId(id))!
              .stateOf(DerivativeKind.original)
              .destinationKey;
      expect(await keyOf('manual:same'), 'originals/z');
      expect(await keyOf('manual:other'), isNull);
    });

    test('stays when only the length agrees, or the key differs', () async {
      final other = Uint8List.fromList(photo)..[0] ^= 1;
      final rows = [await held('manual:other', other)];
      expect(
        await HiddenContentTwins(
          store,
          keys,
        ).combine(rows, [entry('originals/z')], {'originals/z': sealOf(photo)}),
        0,
      );
      final wrong = CarrierKeys.forAlbum(Uint8List(32)..[0] = 1);
      final payload = buildPayload(
        cipher: PlatformCipher(),
        keys: keys,
        masterSalt: Uint8List(16),
        thumbnail: Uint8List(9),
        original: photo,
        extension: 'heic',
      );
      expect(CarrierSeal.fromPrefix(wrong, payload), isNull);
    });

    test('is not its own twin once brought down', () async {
      final name = '20230501100000_${'a' * 32}';
      final rows = [await held('manual:vault-$name', photo)];
      expect(
        await HiddenContentTwins(store, keys).combine(
          rows,
          [entry('originals/$name.jpg')],
          {'originals/${'a' * 32}.jpg': sealOf(photo)},
        ),
        0,
      );
    });
  });
}
