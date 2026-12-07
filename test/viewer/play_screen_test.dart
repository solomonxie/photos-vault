import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/l10n/app_localizations.dart';
import 'package:photos_vault/storage/asset_record.dart';
import 'package:photos_vault/viewer/play_screen.dart';

import '../support/fake_asset_record_store.dart';

Widget _wrap(Widget child) => CupertinoApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: child,
);

AssetRecord _video(String id) => AssetRecord(
  localId: id,
  contentHash: id,
  platform: 'ios',
  createdAt: DateTime(2024),
  updatedAt: DateTime(2024),
  isVideo: true,
);

void main() {
  testWidgets('an album of only videos has nothing to play', (tester) async {
    await tester.pumpWidget(
      _wrap(PlayScreen(records: [_video('v1')], store: FakeAssetRecordStore())),
    );
    await tester.pumpAndSettle();

    expect(find.text('No photos to play.'), findsOneWidget);
  });

  testWidgets('tapping shows the controls', (tester) async {
    await tester.pumpWidget(
      _wrap(PlayScreen(records: [_video('v1')], store: FakeAssetRecordStore())),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(CupertinoIcons.pause_fill), findsOneWidget);

    await tester.tap(find.byType(PlayScreen));
    await tester.pumpAndSettle();
    final opacity = tester.widget<AnimatedOpacity>(
      find.ancestor(
        of: find.byIcon(CupertinoIcons.pause_fill),
        matching: find.byType(AnimatedOpacity),
      ),
    );
    expect(opacity.opacity, 1);
  });

  testWidgets('plays photos in order, skips videos, leaves at the end', (
    tester,
  ) async {
    final dir = Directory.systemTemp.createTempSync('pv_play_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
    );
    AssetRecord photo(String id) {
      final f = File('${dir.path}/$id.png')..writeAsBytesSync(png);
      return AssetRecord(
        localId: id,
        contentHash: id,
        platform: 'ios',
        createdAt: DateTime(2024),
        updatedAt: DateTime(2024),
        sourcePath: f.path,
      );
    }

    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump(const Duration(seconds: 3));
    }

    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => CupertinoButton(
            onPressed: () => Navigator.of(context).push(
              CupertinoPageRoute<void>(
                builder: (_) => PlayScreen(
                  records: [photo('p1'), _video('v1'), photo('p2')],
                  store: FakeAssetRecordStore(),
                ),
              ),
            ),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pump(const Duration(milliseconds: 400));
    await settle();
    expect(find.textContaining('1 / 2'), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    await settle();
    expect(find.textContaining('2 / 2'), findsOneWidget);

    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byType(PlayScreen), findsNothing);
  });
}
