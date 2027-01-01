import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:photos_vault/storage/asset_record.dart';
import 'package:photos_vault/storage/asset_record_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('a GIF round-trips, and counts as a video without being one', () async {
    final store = AssetRecordStore(
      databaseFactory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    addTearDown(store.close);

    await store.upsert(
      localId: 'manual:g',
      contentHash: 'g',
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: '/tmp/party.gif',
      isGif: true,
    );

    final saved = (await store.getByLocalId('manual:g'))!;
    expect(saved.isGif, isTrue);
    expect(saved.isVideo, isFalse, reason: 'it never reaches video_player');
    expect(saved.countsAsVideo, isTrue, reason: 'but it is in Videos');
  });

  setUpAll(sqfliteFfiInit);

  // sqflite_common_ffi caches in-memory DBs by path (singleInstance
  // default), so distinct stores using the same sentinel path leak state
  // across tests unless each is explicitly closed.
  AssetRecordStore newStore() {
    final store = AssetRecordStore(
      databaseFactory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    addTearDown(store.close);
    return store;
  }

  test('getByLocalIds reads many records back in one call', () async {
    final store = newStore();
    await store.upsert(localId: 'photo:A', contentHash: 'a', platform: 'ios');
    await store.upsert(localId: 'photo:B', contentHash: 'b', platform: 'ios');
    await store.setPasscodeHash('photo:B', 'h');

    final found = await store.getByLocalIds(['photo:A', 'photo:B', 'photo:C']);

    expect(found.keys, unorderedEquals(['photo:A', 'photo:B']));
    expect(found['photo:B']!.passcodeHash, 'h');
  });

  test(
    'waiting to upload: hidden ones too, never what is up or binned',
    () async {
      final store = newStore();
      for (final id in ['up', 'open', 'hidden', 'binned']) {
        await store.upsert(localId: id, contentHash: id, platform: 'ios');
      }
      await store.updateDerivative(
        'up',
        DerivativeKind.original,
        const DerivativeState(
          status: UploadStatus.uploaded,
          destinationKey: 'originals/up.jpg',
        ),
      );
      await store.setPasscodeHash('hidden', 'h');
      await store.softDelete('binned');
      expect(await store.waitingUploadCount(), 2);
    },
  );

  test('getByLibraryIds finds a page of assets in one call', () async {
    final store = newStore();
    await store.upsert(
      localId: 'photo:A',
      contentHash: 'h',
      platform: 'ios',
      libraryId: 'A2',
    );
    await store.upsert(localId: 'photo:B', contentHash: 'h', platform: 'ios');

    final found = await store.getByLibraryIds(['A2', 'B', 'C']);

    expect(found.keys, unorderedEquals(['A2', 'B']));
    expect(found['A2']!.localId, 'photo:A');
    expect(found['B']!.localId, 'photo:B');
  });

  test('upsert creates a record with all derivatives pending', () async {
    final store = newStore();

    final record = await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );

    expect(record.localId, 'asset-1');
    for (final kind in DerivativeKind.values) {
      expect(record.stateOf(kind).status, UploadStatus.pending);
      expect(record.stateOf(kind).destinationKey, isNull);
    }
  });

  test('upsert persists isVideo, defaulting to false', () async {
    final store = newStore();

    final photo = await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );
    final video = await store.upsert(
      localId: 'asset-2',
      contentHash: 'hash-2',
      platform: 'ios',
      isVideo: true,
    );

    expect(photo.isVideo, isFalse);
    expect(video.isVideo, isTrue);
    expect((await store.getByLocalId('asset-2'))!.isVideo, isTrue);
  });

  test('coordinates and pixel size survive a round trip', () async {
    final store = newStore();
    await store.upsert(
      localId: 'a',
      contentHash: 'a',
      platform: 'ios',
      latitude: 48.86,
      longitude: 2.35,
      width: 5857,
      height: 3905,
    );

    final saved = (await store.getByLocalId('a'))!;
    expect(saved.latitude, 48.86);
    expect(saved.longitude, 2.35);
    expect(saved.width, 5857);
    expect(saved.height, 3905);
    expect(saved.hasCoordinates, isTrue);
  });

  test('setLibraryMetadata fills blanks and leaves the rest alone', () async {
    final store = newStore();
    await store.upsert(
      localId: 'a',
      contentHash: 'a',
      platform: 'ios',
      latitude: 48.86,
      longitude: 2.35,
    );

    await store.setLibraryMetadata('a', width: 100, height: 50);

    final saved = (await store.getByLocalId('a'))!;
    expect(saved.width, 100);
    // Not passed, so not touched — a re-scan of a photo whose GPS tag has
    // since been stripped doesn't lose the coordinates it was found with.
    expect(saved.latitude, 48.86);
  });

  test('listAwaitingPlaceName is photos with a tag and no name', () async {
    final store = newStore();
    await store.upsert(
      localId: 'tagged',
      contentHash: 'tagged',
      platform: 'ios',
      latitude: 1,
      longitude: 2,
    );
    await store.upsert(
      localId: 'named',
      contentHash: 'named',
      platform: 'ios',
      latitude: 1,
      longitude: 2,
    );
    await store.setLocation('named', 'Paris, France');
    await store.upsert(
      localId: 'untagged',
      contentHash: 'untagged',
      platform: 'ios',
    );

    final waiting = await store.listAwaitingPlaceName();

    expect(waiting.map((r) => r.localId), ['tagged']);
  });

  test(
    'a cached place name tells "nothing there" from "never asked"',
    () async {
      final store = newStore();

      expect(await store.cachedPlaceName('1:2'), isNull);

      await store.cachePlaceName('1:2', null);
      final asked = await store.cachedPlaceName('1:2');
      expect(asked, isNotNull);
      expect(asked!.name, isNull);

      await store.cachePlaceName('3:4', 'Paris, France');
      expect((await store.cachedPlaceName('3:4'))!.name, 'Paris, France');
    },
  );

  test('upsert is idempotent for an already-tracked localId', () async {
    final store = newStore();
    final first = await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );

    final second = await store.upsert(
      localId: 'asset-1',
      contentHash: 'different-hash',
      platform: 'ios',
    );

    expect(second.contentHash, first.contentHash);
    expect(await store.listAll(), hasLength(1));
  });

  test('updateDerivative persists status and destination key for that derivative only', () async {
    final store = newStore();
    await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );

    await store.updateDerivative(
      'asset-1',
      DerivativeKind.thumbnail,
      const DerivativeState(
        status: UploadStatus.uploaded,
        destinationKey: 'thumbnails/asset-1.jpg',
      ),
    );

    final record = await store.getByLocalId('asset-1');
    expect(
      record!.stateOf(DerivativeKind.thumbnail).status,
      UploadStatus.uploaded,
    );
    expect(
      record.stateOf(DerivativeKind.thumbnail).destinationKey,
      'thumbnails/asset-1.jpg',
    );
    expect(record.stateOf(DerivativeKind.medium).status, UploadStatus.pending);
  });

  test(
    'updateDerivative persists backedUpHash for that derivative only',
    () async {
      final store = newStore();
      await store.upsert(
        localId: 'asset-1',
        contentHash: 'hash-1',
        platform: 'ios',
      );

      await store.updateDerivative(
        'asset-1',
        DerivativeKind.original,
        const DerivativeState(
          status: UploadStatus.uploaded,
          backedUpHash: 'sha256:abc',
        ),
      );

      final record = await store.getByLocalId('asset-1');
      expect(
        record!.stateOf(DerivativeKind.original).backedUpHash,
        'sha256:abc',
      );
      expect(record.stateOf(DerivativeKind.medium).backedUpHash, isNull);
    },
  );

  test('thumbnail path and the cloud-only flag round-trip', () async {
    final store = newStore();
    await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );

    expect((await store.getByLocalId('asset-1'))!.thumbnailPath, isNull);
    expect((await store.getByLocalId('asset-1'))!.localDeleted, isFalse);

    await store.setThumbnailPath('asset-1', '/thumbs/asset-1.jpg');
    await store.setLocalDeleted('asset-1', true);

    final record = (await store.getByLocalId('asset-1'))!;
    expect(record.thumbnailPath, '/thumbs/asset-1.jpg');
    expect(record.localDeleted, isTrue);
  });

  test('setSourcePath points a record at a restored local file', () async {
    final store = newStore();
    await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );

    await store.setSourcePath('asset-1', '/restored/asset-1.jpg');

    expect(
      (await store.getByLocalId('asset-1'))!.sourcePath,
      '/restored/asset-1.jpg',
    );
  });

  test('listAll returns records ordered by creation', () async {
    final store = newStore();
    await store.upsert(localId: 'asset-1', contentHash: 'h1', platform: 'ios');
    await store.upsert(localId: 'asset-2', contentHash: 'h2', platform: 'ios');

    final all = await store.listAll();
    expect(all.map((r) => r.localId), ['asset-1', 'asset-2']);
  });

  test('getByLocalId returns null when untracked', () async {
    final store = newStore();

    expect(await store.getByLocalId('missing'), isNull);
  });

  test(
    'remove deletes the record so a later upsert re-creates it fresh',
    () async {
      final store = newStore();
      await store.upsert(
        localId: 'asset-1',
        contentHash: 'hash-1',
        platform: 'ios',
      );

      await store.remove('asset-1');

      expect(await store.getByLocalId('asset-1'), isNull);
      final recreated = await store.upsert(
        localId: 'asset-1',
        contentHash: 'hash-2',
        platform: 'ios',
      );
      expect(recreated.contentHash, 'hash-2');
    },
  );

  test('setFavorite toggles the favorite flag', () async {
    final store = newStore();
    await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );

    await store.setFavorite('asset-1', true);
    expect((await store.getByLocalId('asset-1'))!.isFavorite, isTrue);

    await store.setFavorite('asset-1', false);
    expect((await store.getByLocalId('asset-1'))!.isFavorite, isFalse);
  });

  test('setHidden toggles the hidden flag', () async {
    final store = newStore();
    await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );

    await store.setHidden('asset-1', true);
    expect((await store.getByLocalId('asset-1'))!.isHidden, isTrue);

    await store.setHidden('asset-1', false);
    expect((await store.getByLocalId('asset-1'))!.isHidden, isFalse);
  });

  test('softDelete sets deletedAt, restore clears it', () async {
    final store = newStore();
    await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );

    await store.softDelete('asset-1');
    final deleted = await store.getByLocalId('asset-1');
    expect(deleted!.isDeleted, isTrue);

    await store.restore('asset-1');
    final restored = await store.getByLocalId('asset-1');
    expect(restored!.isDeleted, isFalse);
  });

  test(
    'a freshly-upserted record has empty description/tags, no location',
    () async {
      final store = newStore();
      final record = await store.upsert(
        localId: 'asset-1',
        contentHash: 'hash-1',
        platform: 'ios',
      );

      expect(record.description, '');
      expect(record.tags, isEmpty);
      expect(record.location, isNull);
    },
  );

  test(
    'setCreatedAt overwrites the timestamp used for date grouping',
    () async {
      final store = newStore();
      await store.upsert(
        localId: 'asset-1',
        contentHash: 'hash-1',
        platform: 'ios',
        createdAt: DateTime(2020, 1, 1),
      );

      await store.setCreatedAt('asset-1', DateTime(2021, 6, 15));

      expect(
        (await store.getByLocalId('asset-1'))!.createdAt,
        DateTime(2021, 6, 15),
      );
    },
  );

  test('setDescription/setTags/setLocation persist and round-trip', () async {
    final store = newStore();
    await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );

    await store.setDescription('asset-1', 'A trip to the mountains.');
    await store.setTags('asset-1', ['sunset', 'hiking']);
    await store.setLocation('asset-1', 'Kyoto, Japan');

    final record = await store.getByLocalId('asset-1');
    expect(record!.description, 'A trip to the mountains.');
    expect(record.tags, ['sunset', 'hiking']);
    expect(record.location, 'Kyoto, Japan');
  });

  test('setLocation(null) clears a previously-set location', () async {
    final store = newStore();
    await store.upsert(
      localId: 'asset-1',
      contentHash: 'hash-1',
      platform: 'ios',
    );
    await store.setLocation('asset-1', 'Kyoto, Japan');

    await store.setLocation('asset-1', null);

    expect((await store.getByLocalId('asset-1'))!.location, isNull);
  });

  test(
    'allLocations returns distinct, non-empty locations across photos',
    () async {
      final store = newStore();
      await store.upsert(
        localId: 'asset-1',
        contentHash: 'h1',
        platform: 'ios',
      );
      await store.upsert(
        localId: 'asset-2',
        contentHash: 'h2',
        platform: 'ios',
      );
      await store.upsert(
        localId: 'asset-3',
        contentHash: 'h3',
        platform: 'ios',
      );
      await store.setLocation('asset-1', 'Kyoto, Japan');
      await store.setLocation('asset-2', 'Kyoto, Japan');
      await store.setLocation('asset-3', null);

      expect(await store.allLocations(), {'Kyoto, Japan'});
    },
  );

  test('allTags returns the union of tags used across photos', () async {
    final store = newStore();
    await store.upsert(localId: 'asset-1', contentHash: 'h1', platform: 'ios');
    await store.upsert(localId: 'asset-2', contentHash: 'h2', platform: 'ios');
    await store.setTags('asset-1', ['sunset', 'hiking']);
    await store.setTags('asset-2', ['hiking', 'family']);

    expect(await store.allTags(), {'sunset', 'hiking', 'family'});
  });

  test('a reload with nothing changed hands back the same list', () async {
    final store = newStore();
    await store.upsert(localId: 'photo:1', contentHash: 'a', platform: 'ios');

    final first = await store.listAll();
    expect(identical(await store.listAll(), first), isTrue);

    await store.setFavorite('photo:1', true);
    final second = await store.listAll();
    expect(identical(second, first), isFalse);
    expect(second.single.isFavorite, isTrue);

    await store.upsert(localId: 'photo:2', contentHash: 'b', platform: 'ios');
    expect((await store.listAll()).length, 2);

    await store.remove('photo:1');
    final third = await store.listAll();
    expect(third.map((r) => r.localId), ['photo:2']);
    expect(identical(await store.listAll(), third), isTrue);
  });

  test('clearing the library empties the grid without a restart', () async {
    final store = newStore();
    await store.upsert(localId: 'photo:1', contentHash: 'a', platform: 'ios');
    await store.upsert(localId: 'photo:2', contentHash: 'b', platform: 'ios');
    await store.listAll();

    await store.clearAll();

    // The incremental re-read looks for rows newer than the last one it
    // saw, and a bulk delete leaves none — so without dropping the cache
    // by hand the library goes on being served from before the wipe.
    expect(await store.listAll(), isEmpty);
    expect(await store.getAppState('anything'), isNull);
  });

  test('paths from a previous app container are pointed at this one', () async {
    final root = await Directory.systemTemp.createTemp('support_');
    addTearDown(() => root.delete(recursive: true));
    await Directory(p.join(root.path, 'thumbnails')).create();
    await File(p.join(root.path, 'party.gif')).writeAsString('x');
    await File(p.join(root.path, 'thumbnails', 'party.jpg')).writeAsString('x');

    final dbPath = p.join(root.path, 'records.db');
    const old =
        '/var/mobile/Containers/Data/Application/OLD-UUID'
        '/Library/Application Support';

    final before = AssetRecordStore(
      databaseFactory: databaseFactoryFfi,
      path: dbPath,
      appSupportDirectory: () async => root,
    );
    await before.upsert(
      localId: 'manual:g',
      contentHash: 'g',
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: '$old/party.gif',
    );
    await before.setThumbnailPath('manual:g', '$old/thumbnails/party.jpg');
    await before.close();

    // A second open is a relaunch: the container moved under it.
    final after = AssetRecordStore(
      databaseFactory: databaseFactoryFfi,
      path: dbPath,
      appSupportDirectory: () async => root,
    );
    addTearDown(after.close);

    final healed = (await after.listAll()).single;
    expect(healed.sourcePath, p.join(root.path, 'party.gif'));
    expect(
      healed.thumbnailPath,
      p.join(root.path, 'thumbnails', 'party.jpg'),
      reason: 'a cached thumbnail keeps its subdirectory',
    );
  });

  test('container paths are repaired once per container', () async {
    final root = await Directory.systemTemp.createTemp('support_');
    addTearDown(() => root.delete(recursive: true));
    final dbPath = p.join(root.path, 'records.db');
    const a = '11111111-1111-1111-1111-111111111111';
    const b = '22222222-2222-2222-2222-222222222222';
    const c = '33333333-3333-3333-3333-333333333333';
    String at(String container) =>
        '/var/mobile/Containers/Data/Application/$container/Library/x.jpg';

    Future<String?> storedAfterOpen(String container) async {
      final store = AssetRecordStore(
        databaseFactory: databaseFactoryFfi,
        path: dbPath,
        appSupportDirectory: () async => root,
        container: container,
      );
      final path = (await store.getByLocalId('manual:x'))?.sourcePath;
      await store.close();
      return path;
    }

    final first = AssetRecordStore(
      databaseFactory: databaseFactoryFfi,
      path: dbPath,
      appSupportDirectory: () async => root,
      container: a,
    );
    await first.upsert(
      localId: 'manual:x',
      contentHash: 'x',
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: at(a),
    );
    await first.close();

    // A new container: moved.
    expect(await storedAfterOpen(b), at(b));

    // Same container: settled, so a relaunch skips the scans.
    final db = await databaseFactoryFfi.openDatabase(dbPath);
    await db.update('asset_record', {'source_path': at(a)});
    await db.close();
    expect(await storedAfterOpen(b), at(a));

    // A new container (a reinstall) repairs again.
    expect(await storedAfterOpen(c), at(c));
  });

  test(
    'a record remembers when it arrived, apart from when it was taken',
    () async {
      final store = newStore();
      final before = DateTime.now().subtract(const Duration(seconds: 1));

      await store.upsert(
        localId: 'manual:old',
        contentHash: 'old',
        platform: 'ios',
        createdAt: DateTime(2019, 7, 4),
      );

      final saved = (await store.getByLocalId('manual:old'))!;
      expect(saved.createdAt, DateTime(2019, 7, 4));
      expect(saved.addedAt.isBefore(before), isFalse);
    },
  );

  group('who binned it', () {
    test('unbinListed takes out the scan\'s and legacy entries, never the '
        'user\'s or a hidden one (04#1)', () async {
      final dir = await Directory.systemTemp.createTemp('pv_unbin_');
      addTearDown(() => dir.delete(recursive: true));
      final path = p.join(dir.path, 'photos_vault.db');
      final store = AssetRecordStore(
        databaseFactory: databaseFactoryFfi,
        path: path,
      );
      addTearDown(store.close);
      for (final id in ['lib', 'old', 'user', 'hidden', 'kept']) {
        await store.upsert(
          localId: 'photo:$id',
          contentHash: id,
          platform: 'ios',
        );
      }
      await store.softDelete('photo:lib', byLibrary: true);
      await store.softDelete('photo:old');
      await store.softDelete('photo:user');
      await store.softDelete('photo:hidden');
      await store.setPasscodeHash('photo:hidden', 'h');
      final raw = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      await raw.rawUpdate(
        "UPDATE asset_record SET binned_by = NULL "
        "WHERE local_id IN ('photo:old', 'photo:hidden')",
      );
      await raw.close();

      final out = {
        for (final id in ['lib', 'old', 'user', 'hidden', 'kept'])
          id: await store.unbinListed('photo:$id'),
      };

      expect(out, {
        'lib': true,
        'old': true,
        'user': false,
        'hidden': false,
        'kept': false,
      });
      expect((await store.getByLocalId('photo:old'))!.isDeleted, isFalse);
      expect((await store.getByLocalId('photo:user'))!.isDeleted, isTrue);
      expect((await store.getByLocalId('photo:hidden'))!.isDeleted, isTrue);
    });

    test('round-trips, and Recover forgets it', () async {
      final store = newStore();
      await store.upsert(localId: 'photo:A', contentHash: 'a', platform: 'ios');
      await store.upsert(localId: 'photo:B', contentHash: 'b', platform: 'ios');

      await store.softDelete('photo:A', byLibrary: true);
      await store.softDelete('photo:B');

      expect((await store.getByLocalId('photo:A'))!.binnedByLibrary, isTrue);
      expect((await store.getByLocalId('photo:B'))!.binnedByLibrary, isFalse);
      await store.restore('photo:A');
      final back = (await store.getByLocalId('photo:A'))!;
      expect(back.isDeleted, isFalse);
      expect(back.binnedByLibrary, isFalse);
    });

    test('a v19 database gains the column; old bin entries count as the '
        'user\'s', () async {
      final dir = await Directory.systemTemp.createTemp('pv_v19_');
      addTearDown(() => dir.delete(recursive: true));
      final path = p.join(dir.path, 'photos_vault.db');

      // Today's schema, taken back to v19: the column dropped, the version
      // wound back.
      final current = AssetRecordStore(
        databaseFactory: databaseFactoryFfi,
        path: path,
      );
      await current.upsert(
        localId: 'photo:old',
        contentHash: 'old',
        platform: 'ios',
      );
      await current.softDelete('photo:old', byLibrary: true);
      await current.close();
      final raw = await databaseFactoryFfi.openDatabase(path);
      for (final t in await raw.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'trigger'",
      )) {
        await raw.execute('DROP TRIGGER ${t['name']}');
      }
      await raw.execute('ALTER TABLE asset_record DROP COLUMN binned_by');
      await raw.setVersion(19);
      await raw.close();

      final upgraded = AssetRecordStore(
        databaseFactory: databaseFactoryFfi,
        path: path,
      );
      addTearDown(upgraded.close);

      final old = (await upgraded.getByLocalId('photo:old'))!;
      expect(old.isDeleted, isTrue);
      expect(old.binnedByLibrary, isFalse);
      await upgraded.softDelete('photo:old', byLibrary: true);
      expect(
        (await upgraded.getByLocalId('photo:old'))!.binnedByLibrary,
        isTrue,
      );
    });
  });

  group('the hidden transition journal', () {
    AssetRecordStore store() {
      final s = AssetRecordStore(
        databaseFactory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      addTearDown(s.close);
      return s;
    }

    test('hiding writes the hash and the journal row together; un-hiding '
        'resets every key with the hash', () async {
      final s = store();
      await s.upsert(localId: 'photo:a', contentHash: 'a', platform: 'ios');
      await s.updateDerivative(
        'photo:a',
        DerivativeKind.original,
        const DerivativeState(
          status: UploadStatus.uploaded,
          destinationKey: 'p/originals/c.jpg',
          backedUpHash: 'x',
        ),
      );
      await s.recordUpload(
        localId: 'photo:a',
        kind: DerivativeKind.original,
        targetId: 't1',
        destinationKey: 'p/originals/c.jpg',
      );

      await s.openTransition('photo:a', 'hide', passcodeHash: 'h');
      expect((await s.getByLocalId('photo:a'))!.passcodeHash, 'h');
      expect((await s.openTransitions()).single.step, 0);

      await s.openTransition('photo:a', 'unhide', payload: '[1]');
      await s.retractUploads('photo:a', step: 1, unhide: true);

      final after = (await s.getByLocalId('photo:a'))!;
      expect(after.passcodeHash, isNull);
      expect(after.stateOf(DerivativeKind.original).destinationKey, isNull);
      expect(
        after.stateOf(DerivativeKind.original).status,
        UploadStatus.pending,
      );
      expect(
        await s.targetsHolding('photo:a', DerivativeKind.original),
        isEmpty,
      );
      final row = (await s.openTransitions()).single;
      expect((row.kind, row.step, row.payload), ('unhide', 1, '[1]'));

      await s.closeTransition('photo:a');
      expect(await s.openTransitions(), isEmpty);
    });

    test('a copy is hidden from its first write', () async {
      final s = store();
      await s.upsert(
        localId: 'manual:c',
        contentHash: 'c',
        platform: 'ios',
        passcodeHash: 'h',
        isHidden: true,
      );
      // Hidden from the log too: nothing of it, but the mark moved.
      expect(await s.changeLogRows(), isEmpty);
      expect(await s.changeMark(), greaterThan(0));
      expect((await s.getByLocalId('manual:c'))!.isVisibleInLibrary, isFalse);
    });

    test('a v20 database gains the journal and keeps its rows', () async {
      final dir = await Directory.systemTemp.createTemp('pv_v20_');
      addTearDown(() => dir.delete(recursive: true));
      final path = p.join(dir.path, 'photos_vault.db');

      final current = AssetRecordStore(
        databaseFactory: databaseFactoryFfi,
        path: path,
      );
      await current.upsert(
        localId: 'photo:old',
        contentHash: 'o',
        platform: 'ios',
      );
      await current.close();
      final raw = await databaseFactoryFfi.openDatabase(path);
      await raw.execute('DROP TABLE hidden_transition');
      await raw.setVersion(20);
      await raw.close();

      final upgraded = AssetRecordStore(
        databaseFactory: databaseFactoryFfi,
        path: path,
      );
      addTearDown(upgraded.close);

      expect(await upgraded.getByLocalId('photo:old'), isNotNull);
      expect(await upgraded.openTransitions(), isEmpty);
      await upgraded.openTransition('photo:old', 'hide', passcodeHash: 'h');
      expect((await upgraded.openTransitions()).single.localId, 'photo:old');
    });
  });

  group('one record per Photos asset, and the swap journal', () {
    Future<void> photo(
      AssetRecordStore s,
      String id, {
      String? asset,
      DateTime? added,
    }) => s.upsert(
      localId: id,
      contentHash: id,
      platform: 'ios',
      libraryId: asset,
      addedAt: added,
    );

    test('a second record for an asset is refused', () async {
      final s = newStore();
      await photo(s, 'photo:A', asset: 'A');

      final again = await s.upsert(
        localId: 'photo:B',
        contentHash: 'b',
        platform: 'ios',
        libraryId: 'A',
      );
      expect(again.localId, 'photo:A', reason: 'the holder comes back');
      expect(await s.getByLocalId('photo:B'), isNull);
      await photo(s, 'photo:C', asset: 'C');
      await expectLater(
        s.setLibraryId('photo:C', 'A'),
        throwsA(isA<DatabaseException>()),
      );

      // A restore keeps its row, unlinked, rather than lose it.
      final restored = await s.upsert(
        localId: 'photo:D',
        contentHash: 'd',
        platform: 'ios',
        libraryId: 'A',
        keepOnLibraryConflict: true,
      );
      expect(restored.libraryId, isNull);
      expect((await s.getByLocalId('photo:D'))!.libraryId, isNull);
      expect((await s.getByLibraryId('A'))!.localId, 'photo:A');
    });

    test('filings made at once are all kept, one per record', () async {
      final s = newStore();
      final filed = await Future.wait([
        for (final id in ['a', 'b', 'c', 'd', 'a'])
          s.fileSwap(PendingSwap(localId: id, oldAsset: '$id-old')),
      ]);
      expect(filed.where((f) => f), hasLength(4));
      expect([
        for (final w in await s.pendingSwaps()) w.localId,
      ], unorderedEquals(['a', 'b', 'c', 'd']));
    });

    test('taking an asset over merges the record on it and closes the swap '
        'in one write; a locked one stops it', () async {
      final s = newStore();
      await photo(s, 'photo:X', asset: 'X');
      await photo(s, 'photo:C', asset: 'C');
      await s.setTags('photo:C', ['beach']);
      await s.setDescription('photo:C', 'at the pier');
      await s.fileSwap(
        const PendingSwap(localId: 'photo:X', oldAsset: 'X', newAsset: 'C'),
      );

      expect(
        await s.adoptAsset(
          'photo:X',
          'C',
          width: 2560,
          optimized: true,
          closeSwap: true,
        ),
        isTrue,
      );
      final x = (await s.getByLocalId('photo:X'))!;
      expect(x.libraryId, 'C');
      expect(x.localOptimized, isTrue);
      expect(x.width, 2560);
      expect(x.tags, ['beach']);
      expect(x.description, 'at the pier');
      expect(await s.getByLocalId('photo:C'), isNull);
      expect(await s.mergedInto(), {'photo:C': 'photo:X'});
      expect(await s.pendingSwaps(), isEmpty);

      await photo(s, 'photo:L', asset: 'L');
      await s.setLocked('photo:L', true);
      expect(await s.adoptAsset('photo:X', 'L'), isFalse);
      expect((await s.getByLocalId('photo:X'))!.libraryId, 'C');
      expect(await s.getByLocalId('photo:L'), isNotNull);
    });

    test('a v22 database with shared assets and the old swap list upgrades '
        'without losing a row', () async {
      final dir = await Directory.systemTemp.createTemp('pv_v22_');
      addTearDown(() => dir.delete(recursive: true));
      final path = p.join(dir.path, 'photos_vault.db');

      final current = AssetRecordStore(
        databaseFactory: databaseFactoryFfi,
        path: path,
      );
      final early = DateTime(2025);
      final late = DateTime(2026);
      // X moved onto its copy C; the scan had made photo:C of it first.
      await photo(current, 'photo:X', asset: 'X', added: early);
      await photo(current, 'photo:C', asset: 'C2', added: late);
      // Two sharing B, neither the scan's own: the older keeps it.
      await photo(current, 'photo:B1', asset: 'B', added: early);
      await photo(current, 'photo:B2', asset: 'B2', added: late);
      await photo(current, 'photo:Y', asset: 'Y');
      await photo(current, 'photo:Z', asset: 'Z');
      await current.close();

      final raw = await databaseFactoryFfi.openDatabase(path);
      await raw.execute('DROP INDEX asset_record_library_id_unique');
      await raw.execute('DROP TABLE pending_swap');
      await raw.execute(
        'CREATE INDEX asset_record_library_id ON asset_record (library_id)',
      );
      await raw.rawUpdate(
        "UPDATE asset_record SET library_id = 'C' "
        "WHERE local_id IN ('photo:X', 'photo:C')",
      );
      await raw.rawUpdate(
        "UPDATE asset_record SET library_id = 'B' WHERE local_id = 'photo:B2'",
      );
      await raw.insert('app_state', {
        'key': 'pending_swaps_v1',
        'value': jsonEncode([
          // Filed, not yet asked.
          {
            'id': 'photo:Y',
            'asset': 'Y2',
            'w': 2560,
            'h': 1920,
            'old': 9,
            'new': 1,
          },
          // Applied before a kill: Z is on its copy already.
          {'id': 'photo:Z', 'asset': 'Z', 'old': 9, 'new': 1},
          // A duplicate removal, and one whose record is gone.
          {'id': 'photo:B1', 'old': 5},
          {'id': 'photo:gone', 'asset': 'G', 'old': 1, 'new': 0},
        ]),
      });
      final before =
          (await raw.rawQuery('SELECT COUNT(*) FROM asset_record'))
                  .single
                  .values
                  .first
              as int?;
      await raw.setVersion(22);
      await raw.close();

      final upgraded = AssetRecordStore(
        databaseFactory: databaseFactoryFfi,
        path: path,
      );
      addTearDown(upgraded.close);

      expect(await upgraded.listAll(), hasLength(before!));
      expect((await upgraded.getByLibraryId('C'))!.localId, 'photo:X');
      expect((await upgraded.getByLocalId('photo:C'))!.libraryId, isNull);
      expect((await upgraded.getByLibraryId('B'))!.localId, 'photo:B1');
      expect((await upgraded.getByLocalId('photo:B2'))!.libraryId, isNull);
      expect(
        jsonDecode((await upgraded.getAppState('library_id_unlinked_v23'))!),
        {'photo:C': 'C', 'photo:B2': 'B'},
      );

      final swaps = {
        for (final w in await upgraded.pendingSwaps()) w.localId: w,
      };
      expect(swaps.keys, unorderedEquals(['photo:Y', 'photo:B1']));
      expect(swaps['photo:Y']!.oldAsset, 'Y');
      expect(swaps['photo:Y']!.newAsset, 'Y2');
      expect(swaps['photo:Y']!.width, 2560);
      expect(swaps['photo:B1']!.oldAsset, 'B');
      expect(swaps['photo:B1']!.replaces, isFalse);
      expect(await upgraded.getAppState('pending_swaps_v1'), isNull);

      // And the rule holds from here on.
      final again = await upgraded.upsert(
        localId: 'photo:new',
        contentHash: 'n',
        platform: 'ios',
        libraryId: 'C',
      );
      expect(again.localId, 'photo:X');
    });
  });

  group('PW2: a scan page in one transaction', () {
    ScannedAsset scanned(String id, {int second = 0, bool favorite = false}) =>
        ScannedAsset(
          localId: 'photo:$id',
          libraryId: id,
          platform: 'ios',
          createdAt: DateTime.fromMillisecondsSinceEpoch(second * 1000),
          isFavorite: favorite,
          width: 10,
          height: 20,
        );

    test(
      'inserts new assets, and hands back the holder of a taken one',
      () async {
        final store = newStore();
        await store.upsert(
          localId: 'photo:old',
          contentHash: 'x',
          platform: 'ios',
          libraryId: 'b',
        );

        final held = await store.insertScanned([
          scanned('a', favorite: true),
          scanned('b'),
        ]);

        expect(held['a']!.localId, 'photo:a');
        expect(held['a']!.isFavorite, isTrue);
        expect(held['a']!.width, 10);
        expect(held['a']!.sourceType, AssetSourceType.photoManager);
        expect(held['b']!.localId, 'photo:old', reason: 'one record per asset');
        expect(await store.getByLocalId('photo:b'), isNull);
      },
    );

    test('a local id already taken is left out of the answer', () async {
      final store = newStore();
      await store.upsert(
        localId: 'photo:a',
        contentHash: 'x',
        platform: 'ios',
        libraryId: 'elsewhere',
      );

      final held = await store.insertScanned([scanned('a')]);

      expect(held, isEmpty);
      expect((await store.getByLocalId('photo:a'))!.libraryId, 'elsewhere');
    });

    test('favourites and blanks are written in one go', () async {
      final store = newStore();
      await store.insertScanned([scanned('a'), scanned('b')]);

      await store.applyScanUpdates(
        favorites: {'photo:a': true},
        metadata: {
          'photo:b': (
            latitude: 1.5,
            longitude: 2.5,
            width: null,
            height: null,
            isScreenshot: null,
          ),
        },
      );

      expect((await store.getByLocalId('photo:a'))!.isFavorite, isTrue);
      final b = (await store.getByLocalId('photo:b'))!;
      expect(b.latitude, 1.5);
      expect(b.width, 10, reason: 'a null leaves the column alone');
    });

    test('says whether restored rows are waiting', () async {
      final store = newStore();
      expect(await store.hasRelinkPending(), isFalse);
      await store.upsert(localId: 'photo:r', contentHash: 'r', platform: 'ios');
      await store.markRelinkPending('photo:r', DateTime(2020));
      expect(await store.hasRelinkPending(), isTrue);
    });

    test('adopted photos that left a hidden folder, and only those', () async {
      final store = newStore();
      for (final (id, tag) in [
        ('manual:vault-here', 'a'),
        ('manual:vault-moved', 'b'),
        ('manual:vault-unhidden', null),
        ('manual:other', 'b'),
      ]) {
        await store.upsert(
          localId: id,
          contentHash: id,
          platform: 'ios',
          sourceType: AssetSourceType.manualFile,
          passcodeHash: tag,
        );
      }

      expect(
        await store.adoptedIdsOutside('a'),
        unorderedEquals(['manual:vault-moved', 'manual:vault-unhidden']),
      );
    });

    test('a big batch is merged into the order, not re-sorted wrong', () async {
      final store = newStore();
      await store.insertScanned([
        for (var i = 0; i < 100; i++) scanned('e$i', second: i * 2),
      ]);
      await store.listAll();

      await store.insertScanned([
        for (var i = 0; i < 300; i++) scanned('o$i', second: i * 2 + 1),
      ]);
      await store.setCreatedAt(
        'photo:e0',
        DateTime.fromMillisecondsSinceEpoch(999999 * 1000),
      );
      final all = await store.listAll();

      expect(all, hasLength(400));
      expect(all.map((r) => r.localId).toSet(), hasLength(400));
      for (var i = 1; i < all.length; i++) {
        expect(
          all[i - 1].createdAt.isAfter(all[i].createdAt),
          isFalse,
          reason: 'oldest first at $i',
        );
      }
      expect(all.last.localId, 'photo:e0');
    });
  });
}
