import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/upload/sync_job.dart';
import 'package:photos_vault/viewer/settings_home_screen.dart';

SyncJob _job(SyncJobKind kind, SyncJobStatus status) => SyncJob(
  id: 'j',
  localId: 'a',
  kind: kind,
  displayName: 'a.jpg',
  status: status,
  createdAt: DateTime(2026),
  updatedAt: DateTime(2026),
  assetCreatedAt: DateTime(2026),
);

void main() {
  test('no bucket says not backed up, whatever is queued', () {
    final s = BackupStatus.of(jobs: [], paused: false, hasBucket: false);
    expect(s.state, BackupState.none);
  });

  test(
    'outstanding original uploads count; other jobs and done ones do not',
    () {
      final s = BackupStatus.of(
        jobs: [
          _job(SyncJobKind.uploadOriginal, SyncJobStatus.pending),
          _job(SyncJobKind.uploadOriginal, SyncJobStatus.running),
          _job(SyncJobKind.uploadOriginal, SyncJobStatus.done),
          _job(SyncJobKind.uploadThumbnail, SyncJobStatus.pending),
        ],
        paused: false,
        hasBucket: true,
      );
      expect((s.state, s.left), (BackupState.uploading, 2));
    },
  );

  test('paused with work waiting, and backed up when nothing is', () {
    final waiting = [_job(SyncJobKind.uploadOriginal, SyncJobStatus.pending)];
    expect(
      BackupStatus.of(jobs: waiting, paused: true, hasBucket: true).state,
      BackupState.paused,
    );
    expect(
      BackupStatus.of(jobs: [], paused: true, hasBucket: null).state,
      BackupState.backedUp,
    );
  });
}
