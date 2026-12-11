import 'dart:io';

import 'package:photos_vault/backup/app_snapshot.dart';
import 'package:photos_vault/backup/backup_device.dart';
import 'package:photos_vault/backup/icloud_backup.dart';
import 'package:photos_vault/backup/icloud_drive.dart';
import 'package:photos_vault/backup/snapshot_archive.dart';
import 'package:photos_vault/backup/snapshot_index.dart';
import 'package:photos_vault/photos/person.dart';
import 'package:photos_vault/storage/asset_record.dart';

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/photos/person_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/fake_album_store.dart';
import '../support/fake_asset_record_store.dart';
import '../support/fake_person_store.dart';

/// An iCloud container that lives in a map — the folder, not the plumbing,
/// is what these cases are about.
class _FakeDrive implements ICloudDrive {
  _FakeDrive({this.state = ICloudState.available});

  ICloudState state;
  final files = <String, String>{};
  final archives = <String, Uint8List>{};

  @override
  Future<ICloudState> status() async => state;

  /// Blobs by name, copied by bytes.
  final blobs = <String, List<int>>{};

  @override
  Future<bool> putBlob(String name, String path) async {
    blobs[name] ??= await File(path).readAsBytes();
    return true;
  }

  @override
  Future<bool> getBlob(String name, String path) async {
    final bytes = blobs[name];
    if (bytes == null) return false;
    await File(path).writeAsBytes(bytes);
    return true;
  }

  @override
  Future<List<String>?> listBlobs() async => blobs.keys.toList();

  @override
  Future<bool> deleteBlob(String name) async => blobs.remove(name) != null;

  @override
  Future<bool> write(String name, String contents) async {
    if (state != ICloudState.available) return false;
    files[name] = contents;
    return true;
  }

  @override
  Future<bool> writeBytes(String name, Uint8List bytes) async {
    if (state != ICloudState.available) return false;
    archives[name] = bytes;
    return true;
  }

  @override
  Future<String?> readLatest() async {
    if (files.isEmpty) return null;
    final newest = files.keys.toList()..sort();
    return files[newest.last];
  }

  @override
  Future<Uint8List?> readBytes(String name) async => archives[name];

  @override
  Future<Uint8List?> readLatestBytes() async {
    if (archives.isEmpty) return null;
    final newest = archives.keys.toList()..sort();
    return archives[newest.last];
  }

  @override
  Future<DateTime?> latestWriteAt() async =>
      files.isEmpty && archives.isEmpty ? null : DateTime(2026, 9, 17);

  @override
  Future<List<String>> list() async => [...files.keys, ...archives.keys];

  @override
  Future<bool> delete(String name) async =>
      files.remove(name) != null || archives.remove(name) != null;
}

({
  FakeAssetRecordStore assets,
  FakeAlbumStore albums,
  FakePersonStore people,
  AppSnapshotIo io,
})
_stores() {
  final assets = FakeAssetRecordStore();
  final albums = FakeAlbumStore();
  final people = FakePersonStore();
  return (
    assets: assets,
    albums: albums,
    people: people,
    io: AppSnapshotIo(
      assetRecordStore: assets,
      albumStore: albums,
      personStore: people,
    ),
  );
}

const _me = '11111111-1111-4111-8111-111111111111';
const _other = '22222222-2222-4222-8222-222222222222';

void main() {
  setUpAll(sqfliteFfiInit);

  test('a backup carries the work, and the switch turns it on', () async {
    final source = _stores();
    await source.assets.upsert(
      localId: 'photo:PH1',
      contentHash: 'PH1',
      platform: 'ios',
      libraryId: 'PH1',
    );
    await source.assets.setLocation('photo:PH1', 'Kyoto, Japan');
    await source.assets.setTags('photo:PH1', ['temple', 'autumn']);
    final drive = _FakeDrive();
    final backup = ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    );

    // On unless turned off: the copy that gets the library's work back
    // after a reinstall is not something the user should have to find.
    expect(await backup.isEnabled(), isTrue);
    await backup.setEnabled(false);
    expect(await backup.isEnabled(), isFalse);
    await backup.setEnabled(true);

    expect(await backup.isEnabled(), isTrue);
    // Flipping it on backed up at once, rather than waiting for the next
    // change — which could be days off.
    expect(drive.archives.keys.where(isSnapshotArchiveName), hasLength(1));
    expect(
      drive.archives.keys.where(isSnapshotArchiveName).single,
      deviceDailyArchiveName(DateTime.now(), await backup.device.id()),
    );
    // And the readable index landed beside it, loose, for the recovery that
    // starts in a Files window rather than in this app.
    expect(drive.archives.keys, contains(indexEntryName));
  });

  test('the folder keeps four days and drops the older ones', () async {
    final source = _stores();
    await source.assets.upsert(
      localId: 'photo:PH1',
      contentHash: 'PH1',
      platform: 'ios',
    );
    await source.assets.setAppState(BackupDevice.key, _me);
    final drive = _FakeDrive();
    // Ten already up there, plus a file that isn't ours, another phone's
    // and an old shared one.
    for (var day = 1; day <= 10; day++) {
      drive.archives['202609${day.toString().padLeft(2, '0')}-$_me.zip'] =
          Uint8List(0);
    }
    drive.archives['holiday.zip'] = Uint8List(0);
    drive.archives['20260801-$_other.zip'] = Uint8List(0);
    drive.archives['20260801.zip'] = Uint8List(0);

    await ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    ).backUpNow();

    // Eleven of this phone's were written, so the oldest go and four are
    // left — and the user's own file stays, because the folder is theirs.
    expect(
      drive.archives.keys.where((n) => deviceOfArchive(n) == _me),
      hasLength(ICloudBackup.keepCopies),
    );
    expect(drive.archives.keys, isNot(contains('20260901-$_me.zip')));
    expect(drive.archives.keys, contains('holiday.zip'));
    expect(
      drive.archives.keys,
      containsAll(['20260801-$_other.zip', '20260801.zip']),
    );
    expect(
      drive.archives.keys,
      contains(deviceDailyArchiveName(DateTime.now(), _me)),
    );
  });

  test('a final copy is never pruned away', () async {
    final source = _stores();
    await source.assets.upsert(
      localId: 'photo:PH1',
      contentHash: 'PH1',
      platform: 'ios',
    );
    await source.assets.setAppState(BackupDevice.key, _me);
    final drive = _FakeDrive();
    for (var day = 1; day <= 10; day++) {
      drive.archives['202609${day.toString().padLeft(2, '0')}-$_me.zip'] =
          Uint8List(0);
    }
    drive.archives['20260105-090000-pre-deletion-photos-vault.zip'] = Uint8List(
      0,
    );
    // The two spellings already sitting in people's folders count too.
    drive.archives['99999999-before-removal-20260101-000000.zip'] = Uint8List(
      0,
    );

    await ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    ).backUpNow();

    // Ten days of dailies is a promise about dailies. A copy taken because
    // everything was about to be destroyed is wanted long after that.
    expect(
      drive.archives.keys,
      containsAll([
        '20260105-090000-pre-deletion-photos-vault.zip',
        '99999999-before-removal-20260101-000000.zip',
      ]),
    );
    expect(drive.archives.keys, isNot(contains('20260901-$_me.zip')));
  });

  test('final copies are kept, but not without limit', () async {
    final source = _stores();
    await source.assets.upsert(
      localId: 'photo:PH1',
      contentHash: 'PH1',
      platform: 'ios',
    );
    final drive = _FakeDrive();
    for (var day = 1; day <= 5; day++) {
      drive.archives['2026010$day-090000-pre-deletion-photos-vault.zip'] =
          Uint8List(0);
    }

    await ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    ).backUpNow();

    // Age is the wrong rule for these, but exempting them outright leaves
    // one more file in somebody's own Drive for every wipe they ever do.
    final finals = drive.archives.keys.where(isPreDeletionArchiveName).toList()
      ..sort(comparePreDeletionArchives);
    expect(finals, [
      '20260103-090000-pre-deletion-photos-vault.zip',
      '20260104-090000-pre-deletion-photos-vault.zip',
      '20260105-090000-pre-deletion-photos-vault.zip',
    ]);
  });

  test('a reinstall comes back to the final copy, not a newer daily', () async {
    final source = _stores();
    await source.assets.upsert(
      localId: 'photo:PH1',
      contentHash: 'PH1',
      platform: 'ios',
    );
    final drive = _FakeDrive();
    final icloud = ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    );
    await icloud.backUpBeforeDeletion();

    // What the app writes next, with the library now empty: a dated
    // archive of nothing, and the newest name in the folder.
    await source.io.clearAll();
    await icloud.backUpNow();

    final fresh = _stores();
    final restored = await ICloudBackup(
      snapshots: fresh.io,
      settings: fresh.assets,
      drive: drive,
    ).restoreIfFreshInstall();

    expect(restored, 1);
    expect(await fresh.assets.getByLocalId('photo:PH1'), isNotNull);
  });

  test('a write that did not happen is not remembered as done', () async {
    final source = _stores();
    await source.assets.upsert(
      localId: 'photo:PH1',
      contentHash: 'PH1',
      platform: 'ios',
    );
    final drive = _FakeDrive(state: ICloudState.notReady);
    final backup = ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    );

    expect(await backup.backUpNow(), isFalse);

    // Recorded anyway, and tomorrow's gate would see no change and skip —
    // for good.
    expect(await backup.schedule.lastRunAt(), isNull);
    expect(await backup.schedule.isDue(), isTrue);
  });

  test('a reinstall gets its library back without being asked', () async {
    final source = _stores();
    await source.assets.upsert(
      localId: 'photo:PH1',
      contentHash: 'PH1',
      platform: 'ios',
      libraryId: 'PH1',
    );
    await source.assets.setLocation('photo:PH1', 'Kyoto, Japan');
    await source.assets.setDescription('photo:PH1', 'The maple one');
    final album = await source.albums.upsert(id: 'a1', name: 'Japan');
    await source.albums.addAssets(album.id, ['photo:PH1']);
    final person = await source.people.create(name: 'Mia');
    await source.people.addAssets(person.id, ['photo:PH1']);
    final drive = _FakeDrive();
    await ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    ).setEnabled(true);

    // Same iCloud folder, a brand new empty app.
    final fresh = _stores();
    final restored = await ICloudBackup(
      snapshots: fresh.io,
      settings: fresh.assets,
      drive: drive,
    ).restoreIfFreshInstall();

    expect(restored, 1);
    final photo = (await fresh.assets.getByLocalId('photo:PH1'))!;
    expect(photo.location, 'Kyoto, Japan');
    expect(photo.description, 'The maple one');
    expect(photo.libraryId, 'PH1');
    expect(await fresh.albums.localIdsIn('a1'), ['photo:PH1']);
    expect((await fresh.people.listAll()).single.name, 'Mia');
    // Whoever restored plainly wants the copy kept.
    expect(
      await ICloudBackup(
        snapshots: fresh.io,
        settings: fresh.assets,
        drive: drive,
      ).isEnabled(),
      isTrue,
    );
  });

  test('a library that already has photos is never restored over', () async {
    final source = _stores();
    await source.assets.upsert(
      localId: 'photo:PH1',
      contentHash: 'PH1',
      platform: 'ios',
    );
    final drive = _FakeDrive();
    await ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    ).setEnabled(true);

    final other = _stores();
    await other.assets.upsert(
      localId: 'photo:PH9',
      contentHash: 'PH9',
      platform: 'ios',
    );

    expect(
      await ICloudBackup(
        snapshots: other.io,
        settings: other.assets,
        drive: drive,
      ).restoreIfFreshInstall(),
      0,
    );
    expect(await other.assets.getByLocalId('photo:PH1'), isNull);
  });

  test('restoring happens once, not on every launch', () async {
    final source = _stores();
    await source.assets.upsert(
      localId: 'photo:PH1',
      contentHash: 'PH1',
      platform: 'ios',
    );
    final drive = _FakeDrive();
    await ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    ).setEnabled(true);

    final fresh = _stores();
    final backup = ICloudBackup(
      snapshots: fresh.io,
      settings: fresh.assets,
      drive: drive,
    );
    expect(await backup.restoreIfFreshInstall(), 1);
    // The library is empty again — the user cleared it — and a second run
    // must not hand them a stale snapshot back.
    await fresh.assets.remove('photo:PH1');
    expect(await backup.restoreIfFreshInstall(), 0);
  });

  test('an unusable container backs up nothing, quietly', () async {
    final source = _stores();
    final drive = _FakeDrive(state: ICloudState.driveOff);
    final backup = ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    );

    await backup.setEnabled(true);

    expect(drive.files, isEmpty);
    // Still on: the switch is the user's choice, not a report on whether
    // iCloud happened to be reachable this minute.
    expect(await backup.isEnabled(), isTrue);
  });

  test(
    'one file, overwritten — not a shelf of near-identical snapshots',
    () async {
      final source = _stores();
      await source.assets.upsert(
        localId: 'photo:PH1',
        contentHash: 'PH1',
        platform: 'ios',
      );
      final drive = _FakeDrive();
      final backup = ICloudBackup(
        snapshots: source.io,
        settings: source.assets,
        drive: drive,
      );

      await backup.setEnabled(true);
      await backup.backUpNow();
      await backup.backUpNow();

      // Same month, same file: a backup twice in September is one
      // September.
      expect(drive.archives.keys.where(isSnapshotArchiveName).toList(), [
        deviceDailyArchiveName(DateTime.now(), await backup.device.id()),
      ]);
    },
  );

  test('an empty library writes nothing', () async {
    final source = _stores();
    final drive = _FakeDrive();
    final backup = ICloudBackup(
      snapshots: source.io,
      settings: source.assets,
      drive: drive,
    );
    expect(await backup.backUpNow(), isFalse);
    expect(drive.archives, isEmpty);
    expect(await backup.schedule.isDue(), isFalse, reason: 'until it changes');
  });

  group('the snapshot', () {
    test('survives a round trip through text', () async {
      final source = _stores();
      await source.assets.upsert(
        localId: 'manual:a',
        contentHash: 'a',
        platform: 'ios',
        sourceType: AssetSourceType.manualFile,
        sourcePath: '/old/container/a.jpg',
      );
      final mia = await source.people.create(name: 'Mia');
      final dan = await source.people.create(name: 'Daniel');
      await source.people.addRelationship(
        mia.id,
        dan.id,
        RelationshipType.sibling,
        scope: PersonScope.open,
      );

      final encoded = (await source.io.export()).encode();
      final decoded = AppSnapshot.decode(encoded)!;
      final fresh = _stores();
      await fresh.io.import(decoded);

      final photo = (await fresh.assets.getByLocalId('manual:a'))!;
      // The old container is gone; the path in it would never open again.
      expect(photo.sourcePath, isNull);
      expect(
        (await fresh.people.relationshipsFor(mia.id)).single.type,
        RelationshipType.sibling,
      );
    });

    test('refuses one written by a newer version of the app', () {
      expect(AppSnapshot.decode('{"version": 99, "assets": []}'), isNull);
      expect(AppSnapshot.decode('not json at all'), isNull);
    });
  });
}
