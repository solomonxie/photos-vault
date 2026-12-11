import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/storage/asset_record.dart';
import 'package:photos_vault/vault/album_index.dart';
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
}
