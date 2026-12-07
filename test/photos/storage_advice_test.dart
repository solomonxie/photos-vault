import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/photos/storage_advice.dart';
import 'package:photos_vault/storage/asset_record.dart';
import 'package:photos_vault/storage/bucket_object.dart';

import '../support/fake_asset_record_store.dart';

void main() {
  AssetRecord record({
    String localId = 'photo:1',
    bool isVideo = false,
    bool isHidden = false,
    bool localDeleted = false,
    DateTime? deletedAt,
    UploadStatus original = UploadStatus.uploaded,
    int? width,
    int? height,
    String? passcodeHash,
    String? libraryId,
  }) => AssetRecord(
    localId: localId,
    contentHash: localId,
    platform: 'ios',
    createdAt: DateTime(2026, 2, 14),
    updatedAt: DateTime(2026, 2, 14),
    isVideo: isVideo,
    isHidden: isHidden,
    localDeleted: localDeleted,
    deletedAt: deletedAt,
    passcodeHash: passcodeHash,
    libraryId: libraryId,
    width: width,
    height: height,
    derivatives: {DerivativeKind.original: DerivativeState(status: original)},
  );

  StorageItem? advise(
    AssetRecord r, {
    int bytes = 1024,
    String name = 'IMG_1.jpg',
    bool appOwned = false,
  }) => adviseOn(record: r, bytes: bytes, name: name, appOwned: appOwned);

  group('adviseOn', () {
    test('every fix waits behind a backup, because every fix needs one', () {
      final item = advise(
        record(original: UploadStatus.pending),
        bytes: 60 * 1024 * 1024,
      )!;

      expect(item.issues, contains(StorageIssue.largeFile));
      expect(item.fix, StorageFix.backUpFirst);
      expect(item.estimatedSaving, 0);
    });

    test('an un-backed-up photo with nothing wrong with it is not listed', () {
      // Not backed up is the sync queue's problem, not this page's.
      expect(
        advise(record(original: UploadStatus.pending), bytes: 900),
        isNull,
      );
    });

    test('a photo with nothing wrong is never listed, backed up or not', () {
      // What to keep on the phone is the person's call, not this page's.
      expect(advise(record(width: 4032, height: 3024), bytes: 3000000), isNull);
      expect(advise(record(), bytes: 5 * 1024 * 1024), isNull);
    });

    test('a big backed-up video is compressed, never removed', () {
      final item = advise(
        record(isVideo: true, libraryId: 'lib-1'),
        bytes: 900 * 1024 * 1024,
      )!;

      expect(item.issues, {StorageIssue.largeFile});
      expect(item.fixes, [StorageFix.optimize, StorageFix.optimizeRemote]);
    });

    test('an imported video with no frame to draw can only be compressed', () {
      // Nothing in the photo library to take a poster frame from, and no
      // frame extractor of our own — removing it would blank the tile.
      expect(advise(record(isVideo: true), bytes: 900 * 1024 * 1024)!.fixes, [
        StorageFix.optimize,
        StorageFix.optimizeRemote,
      ]);
    });

    test('an un-backed-up video is still offered a backup', () {
      final item = advise(
        record(isVideo: true, original: UploadStatus.failed),
        bytes: 900 * 1024 * 1024,
      )!;

      expect(item.fix, StorageFix.backUpFirst);
    });

    test('an app-owned oversized photo is shrunk rather than removed', () {
      final item = advise(
        record(width: 6000, height: 4000),
        bytes: 40 * 1024 * 1024,
        name: 'scan.png',
        appOwned: true,
      )!;

      expect(item.issues, {
        StorageIssue.largeFile,
        StorageIssue.highResolution,
        StorageIssue.optimizableFormat,
      });
      expect(item.fix, StorageFix.optimize);
      // Full size kept: the saving is the format alone.
      expect(item.estimatedSaving, 16 * 1024 * 1024);
    });

    test('a HEIC is already compact: nothing to offer, whatever its size', () {
      expect(
        advise(
          record(width: 8064, height: 6048),
          bytes: 30 * 1024 * 1024,
          name: 'IMG_1.HEIC',
        ),
        isNull,
      );
    });

    test('an app-held JPEG is never re-encoded to JPEG on the phone', () {
      final item = advise(
        record(width: 6000, height: 4000),
        bytes: 30 * 1024 * 1024,
        name: 'big.jpg',
        appOwned: true,
      )!;

      expect(item.fixes, [StorageFix.optimizeRemote]);
    });

    test('an app-owned optimizable format at a sane size is converted', () {
      final item = advise(
        record(width: 1200, height: 900),
        bytes: 8 * 1024 * 1024,
        name: 'chart.png',
        appOwned: true,
      )!;

      expect(item.issues, contains(StorageIssue.optimizableFormat));
      expect(item.fix, StorageFix.optimize);
    });

    test('a camera-roll photo is shrunk in Photos', () {
      final item = advise(
        record(width: 8064, height: 6048),
        bytes: 60 * 1024 * 1024,
        name: 'IMG_4934.png',
      )!;

      expect(item.issues, contains(StorageIssue.highResolution));
      expect(item.issues, contains(StorageIssue.optimizableFormat));
      expect(item.fixes, [StorageFix.optimize, StorageFix.optimizeRemote]);
    });

    test('an app-held Live Photo is offered the bucket only: a Dart '
        're-encode would lose its motion (04#11)', () {
      final live = AssetRecord(
        localId: 'manual:live',
        contentHash: 'live',
        platform: 'ios',
        createdAt: DateTime(2026, 2, 14),
        updatedAt: DateTime(2026, 2, 14),
        isLivePhoto: true,
        sourcePath: '/tmp/live.jpg',
        width: 8064,
        height: 6048,
        derivatives: const {
          DerivativeKind.original: DerivativeState(
            status: UploadStatus.uploaded,
          ),
          DerivativeKind.livePhoto: DerivativeState(
            status: UploadStatus.uploaded,
          ),
        },
      );

      final item = advise(
        live,
        bytes: 30 * 1024 * 1024,
        name: 'live.jpg',
        appOwned: true,
      )!;

      expect(item.fixes, [StorageFix.optimizeRemote]);
    });

    test('once the bucket copy is smaller, only the phone is offered', () {
      final item = adviseOn(
        record: record(width: 6000, height: 4000),
        bytes: 30 * 1024 * 1024,
        name: 'IMG_1.jpg',
        appOwned: false,
        remoteOptimized: true,
      )!;

      expect(item.fixes, [StorageFix.optimize]);
    });

    test('a not-yet-backed-up file is never rewritten either', () {
      final item = advise(
        record(original: UploadStatus.pending, width: 6000, height: 4000),
        bytes: 40 * 1024 * 1024,
        name: 'scan.png',
        appOwned: true,
      )!;

      expect(item.issues, contains(StorageIssue.highResolution));
      expect(item.fix, StorageFix.backUpFirst);
    });

    test('large is 10 MB for a photo and 100 MB for a video', () {
      bool large(StorageItem? item) =>
          item?.issues.contains(StorageIssue.largeFile) ?? false;

      final big = record(width: 6000, height: 4000);
      expect(large(advise(big, bytes: largePhotoBytes)), isTrue);
      expect(large(advise(big, bytes: largePhotoBytes - 1)), isFalse);
      final video = record(isVideo: true, original: UploadStatus.pending);
      expect(large(advise(video, bytes: largeVideoBytes)), isTrue);
      expect(large(advise(video, bytes: largeVideoBytes - 1)), isFalse);
      // A 50 MB video is unremarkable; a 50 MB photo is not.
      expect(large(advise(big, bytes: 50 * 1024 * 1024)), isTrue);
    });

    test('cloud-only, binned and hidden assets are never listed', () {
      expect(advise(record(localDeleted: true)), isNull);
      expect(advise(record(deletedAt: DateTime(2026))), isNull);
      expect(advise(record(isHidden: true)), isNull);
      expect(advise(record(passcodeHash: 'abc')), isNull);
    });
  });

  group('StorageAdvisor.scan', () {
    test('measures every candidate and lists the biggest file first', () async {
      final store = FakeAssetRecordStore();
      for (var i = 0; i < 3; i++) {
        await store.upsert(
          localId: 'photo:$i',
          contentHash: '$i',
          platform: 'ios',
          width: 6000,
          height: 4000,
          createdAt: DateTime(2026, 1, i + 1),
        );
        await store.updateDerivative(
          'photo:$i',
          DerivativeKind.original,
          const DerivativeState(status: UploadStatus.uploaded),
        );
      }
      final sizes = {'photo:0': 1000, 'photo:1': 9000, 'photo:2': 3000};

      final found = await StorageAdvisor(
        store: store,
        measure: (r) async => AssetMeasure(
          bytes: sizes[r.localId]!,
          name: '${r.localId}.jpg',
          appOwned: false,
        ),
      ).scan();

      expect(found.items.map((i) => i.bytes), [9000, 3000, 1000]);
    });

    test('a photo held only by a bucket no longer set up is not offered a '
        'smaller bucket copy', () async {
      final store = FakeAssetRecordStore();
      for (final (id, key) in [
        ('here', 'photos-vault/originals/here.jpg'),
        ('gone', 'photos-vault2/originals/gone.jpg'),
      ]) {
        await store.upsert(
          localId: id,
          contentHash: id,
          platform: 'ios',
          width: 6000,
          height: 4000,
        );
        await store.updateDerivative(
          id,
          DerivativeKind.original,
          DerivativeState(status: UploadStatus.uploaded, destinationKey: key),
        );
      }
      await store.replaceBucketObjects('t', [
        BucketObject(
          targetId: 't',
          key: 'photos-vault/originals/here.jpg',
          size: 9000,
          lastModified: DateTime(2026),
        ),
      ]);

      final found = await StorageAdvisor(
        store: store,
        measure: (r) async =>
            AssetMeasure(bytes: 9000, name: 'a.jpg', appOwned: false),
      ).scan();

      final fixes = {for (final i in found.items) i.record.localId: i.fixes};
      expect(fixes['here'], contains(StorageFix.optimizeRemote));
      expect(fixes['gone'], isNot(contains(StorageFix.optimizeRemote)));
    });

    test('a page opened again joins the pass already running', () async {
      final store = FakeAssetRecordStore();
      for (var i = 0; i < 3; i++) {
        await store.upsert(
          localId: 'photo:$i',
          contentHash: '$i',
          platform: 'ios',
          width: 6000,
          height: 4000,
        );
        await store.updateDerivative(
          'photo:$i',
          DerivativeKind.original,
          const DerivativeState(status: UploadStatus.uploaded),
        );
      }
      final measured = <String>[];
      final advisor = StorageAdvisor(
        store: store,
        measure: (r) async {
          measured.add(r.localId);
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return AssetMeasure(bytes: 9000, name: 'a.jpg', appOwned: false);
        },
      );

      final first = advisor.scan();
      final second = advisor.scan();
      final swept = await advisor.sweep();
      await Future.wait([first, second]);

      expect(measured, ['photo:0', 'photo:1', 'photo:2']);
      expect((await second).complete, isTrue);
      expect(swept.complete, isFalse);
    });

    test('measures a few at a time, and every one lands (BG-14)', () async {
      final store = FakeAssetRecordStore();
      for (var i = 0; i < 120; i++) {
        await store.upsert(
          localId: 'photo:$i',
          contentHash: '$i',
          platform: 'ios',
          width: 6000,
          height: 4000,
        );
      }
      var running = 0;
      var peak = 0;
      final found = await StorageAdvisor(
        store: store,
        measure: (r) async {
          running++;
          peak = running > peak ? running : peak;
          await Future<void>.delayed(const Duration(milliseconds: 1));
          running--;
          return AssetMeasure(bytes: 9000, name: 'a.jpg', appOwned: false);
        },
      ).scan();

      expect(found.complete, isTrue);
      expect(found.measured, hasLength(120));
      expect(found.items, hasLength(120));
      expect(peak, inInclusiveRange(2, 4));
    });

    test('skips assets nothing can be measured about', () async {
      final store = FakeAssetRecordStore();
      await store.upsert(
        localId: 'photo:gone',
        contentHash: 'gone',
        platform: 'ios',
      );

      final found = await StorageAdvisor(
        store: store,
        measure: (_) async => null,
      ).scan();

      expect(found.items, isEmpty);
    });

    test('never measures an asset it would refuse to list', () async {
      final store = FakeAssetRecordStore();
      await store.upsert(
        localId: 'photo:hidden',
        contentHash: 'h',
        platform: 'ios',
      );
      await store.setHidden('photo:hidden', true);
      final measured = <String>[];

      await StorageAdvisor(
        store: store,
        measure: (r) async {
          measured.add(r.localId);
          return null;
        },
      ).scan();

      expect(measured, isEmpty);
    });

    test('files what it found, and reads it back without measuring', () async {
      final store = FakeAssetRecordStore();
      await store.upsert(
        localId: 'photo:0',
        contentHash: '0',
        platform: 'ios',
        width: 6000,
        height: 4000,
        createdAt: DateTime(2026),
      );
      await store.updateDerivative(
        'photo:0',
        DerivativeKind.original,
        const DerivativeState(status: UploadStatus.uploaded),
      );
      var measures = 0;
      StorageAdvisor advisor() => StorageAdvisor(
        store: store,
        now: () => DateTime(2026, 9, 19, 12, 16),
        measure: (_) async {
          measures++;
          return const AssetMeasure(
            bytes: 30 * 1024 * 1024,
            name: 'a.jpg',
            appOwned: false,
          );
        },
      );

      await advisor().scan();
      final reopened = await advisor().cached();

      expect(measures, 1);
      expect(reopened.scannedAt, DateTime(2026, 9, 19, 12, 16));
      expect(reopened.items.single.bytes, 30 * 1024 * 1024);
    });

    test(
      'a cached item is re-judged against the record as it is now',
      () async {
        final store = FakeAssetRecordStore();
        await store.upsert(
          localId: 'photo:0',
          contentHash: '0',
          platform: 'ios',
          width: 6000,
          height: 4000,
        );
        await store.updateDerivative(
          'photo:0',
          DerivativeKind.original,
          const DerivativeState(status: UploadStatus.uploaded),
        );
        final advisor = StorageAdvisor(
          store: store,
          measure: (_) async => const AssetMeasure(
            bytes: 30 * 1024 * 1024,
            name: 'a.jpg',
            appOwned: false,
          ),
        );
        await advisor.scan();

        // Removed from the device since — the cache must not go on offering
        // to remove it again.
        await store.setLocalDeleted('photo:0', true);

        expect((await advisor.cached()).items, isEmpty);
      },
    );

    test('a cached item hidden since is dropped from the read-back', () async {
      final store = FakeAssetRecordStore();
      await store.upsert(
        localId: 'photo:0',
        contentHash: '0',
        platform: 'ios',
        width: 6000,
        height: 4000,
      );
      await store.updateDerivative(
        'photo:0',
        DerivativeKind.original,
        const DerivativeState(status: UploadStatus.uploaded),
      );
      final advisor = StorageAdvisor(
        store: store,
        measure: (_) async => const AssetMeasure(
          bytes: 30 * 1024 * 1024,
          name: 'a.jpg',
          appOwned: false,
        ),
      );
      await advisor.scan();
      expect((await advisor.cached()).items, hasLength(1));

      await store.setHidden('photo:0', true);

      expect((await advisor.cached()).items, isEmpty);
    });

    test('a pass stopped halfway resumes instead of starting over', () async {
      final store = FakeAssetRecordStore();
      for (var i = 0; i < 6; i++) {
        await store.upsert(
          localId: 'photo:$i',
          contentHash: '$i',
          platform: 'ios',
          width: 6000,
          height: 4000,
          createdAt: DateTime(2026, 1, i + 1),
        );
        await store.updateDerivative(
          'photo:$i',
          DerivativeKind.original,
          const DerivativeState(status: UploadStatus.uploaded),
        );
      }
      final measured = <String>[];
      StorageAdvisor advisor() => StorageAdvisor(
        store: store,
        measure: (r) async {
          measured.add(r.localId);
          return AssetMeasure(
            bytes: 1024,
            name: '${r.localId}.jpg',
            appOwned: false,
          );
        },
      );

      // Leaving the page halfway used to throw the whole pass away.
      final half = await advisor().scan(limit: 2);
      expect(half.complete, isFalse);
      expect(half.measured, hasLength(2));
      measured.clear();

      final rest = await advisor().scan();

      expect(measured, isNot(contains('photo:0')));
      expect(measured, hasLength(4));
      expect(rest.complete, isTrue);
      expect(rest.items, hasLength(6));
      expect(rest.scannedAt, isNotNull);
    });

    test('a finished pass measures nothing until asked to restart', () async {
      final store = FakeAssetRecordStore();
      await store.upsert(
        localId: 'photo:0',
        contentHash: '0',
        platform: 'ios',
        width: 6000,
        height: 4000,
      );
      await store.updateDerivative(
        'photo:0',
        DerivativeKind.original,
        const DerivativeState(status: UploadStatus.uploaded),
      );
      var measures = 0;
      StorageAdvisor advisor() => StorageAdvisor(
        store: store,
        measure: (_) async {
          measures++;
          return const AssetMeasure(
            bytes: 1024,
            name: 'a.jpg',
            appOwned: false,
          );
        },
      );

      await advisor().scan();
      await advisor().scan();
      expect(measures, 1);

      await advisor().scan(restart: true);
      expect(measures, 2);
    });

    test('a photo added since is picked up without a restart', () async {
      final store = FakeAssetRecordStore();
      Future<void> add(String id) async {
        await store.upsert(
          localId: id,
          contentHash: id,
          platform: 'ios',
          width: 6000,
          height: 4000,
        );
        await store.updateDerivative(
          id,
          DerivativeKind.original,
          const DerivativeState(status: UploadStatus.uploaded),
        );
      }

      await add('photo:0');
      final advisor = StorageAdvisor(
        store: store,
        measure: (r) async => AssetMeasure(
          bytes: 1024,
          name: '${r.localId}.jpg',
          appOwned: false,
        ),
      );
      expect((await advisor.scan()).complete, isTrue);

      await add('photo:1');

      expect((await advisor.scan()).items, hasLength(2));
    });

    test('nothing scanned yet reads back as never scanned', () async {
      final scan = await StorageAdvisor(store: FakeAssetRecordStore()).cached();

      expect(scan.neverScanned, isTrue);
      expect(scan.items, isEmpty);
    });

    test('remeasure only re-reads the assets a fix touched', () async {
      final store = FakeAssetRecordStore();
      for (final id in ['a', 'b']) {
        await store.upsert(
          localId: id,
          contentHash: id,
          platform: 'ios',
          width: 6000,
          height: 4000,
        );
        await store.updateDerivative(
          id,
          DerivativeKind.original,
          const DerivativeState(status: UploadStatus.uploaded),
        );
      }
      final measured = <String>[];
      final advisor = StorageAdvisor(
        store: store,
        measure: (r) async {
          measured.add(r.localId);
          return AssetMeasure(
            bytes: r.localId == 'a' ? 30 * 1024 * 1024 : 20 * 1024 * 1024,
            name: '${r.localId}.jpg',
            appOwned: false,
          );
        },
      );
      final scanned = await advisor.scan();
      measured.clear();

      final after = await advisor.remeasure(scanned, {'a'});

      expect(measured, ['a']);
      expect(after.items.map((i) => i.record.localId), ['a', 'b']);
      expect(after.scannedAt, scanned.scannedAt);
    });

    test('reports progress against the number of candidates', () async {
      final store = FakeAssetRecordStore();
      await store.upsert(
        localId: 'photo:0',
        contentHash: '0',
        platform: 'ios',
        width: 6000,
        height: 4000,
      );
      final reports = <(int, int)>[];

      await StorageAdvisor(
        store: store,
        measure: (_) async =>
            const AssetMeasure(bytes: 10, name: 'a.jpg', appOwned: false),
      ).scan(onProgress: (_, done, total) => reports.add((done, total)));

      expect(reports, [(1, 1)]);
    });
  });

  test('formatBytes steps up a unit at a time', () {
    expect(formatBytes(512), '512 B');
    expect(formatBytes(1536), '1.5 KB');
    expect(formatBytes(20 * 1024 * 1024), '20.0 MB');
    expect(formatBytes(3 * 1024 * 1024 * 1024), '3.0 GB');
  });

  test(
    'exact copies are found by their backup hash; a favourite is kept',
    () async {
      final store = FakeAssetRecordStore();
      for (final id in ['a', 'b', 'c']) {
        await store.upsert(localId: id, contentHash: id, platform: 'ios');
        await store.updateDerivative(
          id,
          DerivativeKind.original,
          DerivativeState(
            status: UploadStatus.uploaded,
            backedUpHash: id == 'c' ? 'other' : 'same',
          ),
        );
      }
      await store.setFavorite('b', true);

      final copies = await StorageAdvisor(store: store).duplicates();

      expect(copies.map((i) => i.record.localId), ['a']);
      expect(copies.single.fix, StorageFix.removeDuplicate);
      expect(copies.single.duplicateOf, 'b');
      expect(copies.single.keptId, 'b');
    },
  );

  test('a cloud-only photo is offered a smaller bucket copy, sized from the '
      'listing', () async {
    final store = FakeAssetRecordStore();
    await store.upsert(
      localId: 'gone',
      contentHash: 'g',
      platform: 'ios',
      width: 8000,
      height: 6000,
    );
    await store.updateDerivative(
      'gone',
      DerivativeKind.original,
      const DerivativeState(
        status: UploadStatus.uploaded,
        destinationKey: 'p/originals/x.jpg',
      ),
    );
    await store.setLocalDeleted('gone', true);
    await store.replaceBucketObjects('t', [
      BucketObject(
        targetId: 't',
        key: 'p/originals/x.jpg',
        size: 30 * 1024 * 1024,
        lastModified: DateTime(2026),
      ),
    ]);

    final items = await StorageAdvisor(store: store).cloudOnly();

    expect(items.single.fixes, [StorageFix.optimizeRemote]);
    expect(items.single.bytes, 30 * 1024 * 1024);
  });

  group('StorageAdvisor.sweep', () {
    Future<_CountingStore> library(int n) async {
      final store = _CountingStore();
      for (var i = 0; i < n; i++) {
        await store.upsert(
          localId: 'photo:$i',
          contentHash: '$i',
          platform: 'ios',
          width: 6000,
          height: 4000,
          createdAt: DateTime(2026, 1, i + 1),
        );
        await store.updateDerivative(
          'photo:$i',
          DerivativeKind.original,
          const DerivativeState(status: UploadStatus.uploaded),
        );
      }
      return store;
    }

    StorageAdvisor advisor(_CountingStore store, List<String> measured) =>
        StorageAdvisor(
          store: store,
          measure: (r) async {
            measured.add(r.localId);
            return AssetMeasure(
              bytes: largePhotoBytes,
              name: '${r.localId}.jpg',
              appOwned: false,
            );
          },
        );

    test('a finished pass is not walked, read or written again until '
        'something it read moves', () async {
      final store = await library(3);
      final measured = <String>[];
      final a = advisor(store, measured);

      final first = await a.sweep();
      expect(first.complete, isTrue);
      expect(measured, hasLength(3));
      // The round after the last measure only confirms it: nothing new.
      await a.sweep();
      final writes = store.cacheWrites;
      final listings = store.listings;

      for (var i = 0; i < 3; i++) {
        final again = await a.sweep();
        expect(again.items.map((i) => i.record.localId), [
          for (final i in first.items) i.record.localId,
        ]);
      }
      expect(store.cacheWrites, writes, reason: 'same answer, not rewritten');
      expect(store.listings, listings, reason: 'bucket index not re-read');
      expect(measured, hasLength(3));

      // A new photo is a new input: measured, and the answer filed.
      await store.upsert(
        localId: 'photo:new',
        contentHash: 'new',
        platform: 'ios',
        width: 6000,
        height: 4000,
      );
      final after = await a.sweep();
      expect(measured.last, 'photo:new');
      expect(after.measured, contains('photo:new'));
      expect(store.cacheWrites, writes + 1);

      // A photo binned since: its row drops out of the answer.
      await store.softDelete('photo:0');
      final binned = await a.sweep();
      expect(
        binned.items.map((i) => i.record.localId),
        isNot(contains('photo:0')),
      );
    });

    test('a bucket listing that moved is read again, once per round', () async {
      final store = await library(2);
      final a = advisor(store, []);
      await a.sweep();
      await a.sweep();
      final listings = store.listings;

      await store.replaceBucketObjects('t', [
        BucketObject(
          targetId: 't',
          key: 'photos-vault/originals/photo_0.jpg',
          size: 9000,
          lastModified: DateTime(2026),
        ),
      ]);
      await a.sweep();
      expect(store.listings, listings + 1);
      await a.sweep();
      expect(store.listings, listings + 1);
    });
  });
}

/// Counts what a sweep costs: cache writes and bucket-index reads.
class _CountingStore extends FakeAssetRecordStore {
  int cacheWrites = 0;
  int listings = 0;

  @override
  Future<void> setAppState(String key, String value) {
    if (key == 'storage_scan_v1') cacheWrites++;
    return super.setAppState(key, value);
  }

  @override
  Future<List<BucketObject>> listBucketObjects({String? folder}) {
    listings++;
    return super.listBucketObjects(folder: folder);
  }
}
