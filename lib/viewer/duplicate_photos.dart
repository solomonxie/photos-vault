import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:path/path.dart' as p;

import '../l10n/app_localizations.dart';
import '../photos/derived_asset.dart';
import '../photos/person_store.dart';
import '../photos/photo_library_service.dart';
import '../storage/asset_record.dart';
import '../storage/asset_record_store.dart';

/// Identical copies of [records], bytes untouched. Rows are keyed by content
/// hash, so a photo this app already owns as a file has no second identity
/// and is skipped, as is one whose original isn't on the phone.
Future<({List<AssetRecord> created, int skipped})> copyRecords(
  List<AssetRecord> records, {
  required AssetRecordStore store,
  required PersonStore? personStore,
  Future<String?> Function(AssetRecord record)? pathOf,
}) async {
  final created = <AssetRecord>[];
  var skipped = 0;
  for (final r in records) {
    final path = r.localDeleted || r.localId.startsWith('manual:')
        ? null
        : await (pathOf ?? _pathOf)(r);
    if (path == null) {
      skipped++;
      continue;
    }
    try {
      created.add(
        await createDerivedAsset(
          source: r,
          bytes: await File(path).readAsBytes(),
          extension: p.extension(path),
          keepMotion: true,
          store: store,
          personStore: personStore,
        ),
      );
    } catch (_) {
      skipped++;
    }
  }
  return (created: created, skipped: skipped);
}

Future<String?> _pathOf(AssetRecord record) async {
  final direct = record.sourcePath;
  if (direct != null && File(direct).existsSync()) return direct;
  if (record.sourceType != AssetSourceType.photoManager) return null;
  try {
    return (await PhotoLibraryService.resolveFile(record))?.path;
  } catch (_) {
    return null;
  }
}

void showSkippedCopies(BuildContext context, int skipped) {
  if (skipped == 0) return;
  showCupertinoDialog<void>(
    context: context,
    builder: (context) => CupertinoAlertDialog(
      content: Text(
        AppLocalizations.of(context)!.libraryHideDuplicateSkipped(skipped),
      ),
      actions: [
        CupertinoDialogAction(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(AppLocalizations.of(context)!.actionCancel),
        ),
      ],
    ),
  );
}
