import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:photos_vault/l10n/app_localizations.dart';
import 'package:photos_vault/storage/asset_record.dart';
import 'package:photos_vault/viewer/detail_screen.dart';
import 'package:photos_vault/viewer/zoom_page_route.dart';
import 'package:photos_vault/viewer/search_picker_sheet.dart';

import '../support/fake_asset_record_store.dart';
import '../support/fake_person_store.dart';

import 'package:flutter/cupertino.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _wrap(Widget child) => CupertinoApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: child,
);

AssetRecord _record({
  required String localId,
  bool isFavorite = false,
  bool isVideo = false,
}) => AssetRecord(
  localId: localId,
  contentHash: localId,
  platform: 'ios',
  createdAt: DateTime(2026, 1, 1),
  updatedAt: DateTime(2026, 1, 1),
  sourceType: AssetSourceType.manualFile,
  sourcePath: '/tmp/$localId.jpg',
  isFavorite: isFavorite,
  isVideo: isVideo,
);

AssetRecord _photoManagerRecord({required String localId}) => AssetRecord(
  localId: 'photo:$localId',
  contentHash: localId,
  platform: 'ios',
  createdAt: DateTime(2026, 1, 1),
  updatedAt: DateTime(2026, 1, 1),
  sourceType: AssetSourceType.photoManager,
);

// Smallest possible valid PNG (1x1, transparent).
final _tinyPngBytes = Uint8List.fromList([
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52, //
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42, 0x60, 0x82,
]);

Future<void> _scrollToInfoPanel(WidgetTester tester) async {
  await tester.drag(find.byType(CustomScrollView), const Offset(0, -1000));
  await tester.pumpAndSettle();
}

/// The panel is taller than the screen, so anything in it has to be brought
/// into view before it can be tapped — which row ends up off-screen depends
/// on what else the panel is showing.
Future<void> _tapInPanel(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Grid and stand-in images are decoded at the size they're drawn, which
/// wraps the provider in a [ResizeImage] — the file underneath is what
/// these tests are about either way.
File _fileOf(ImageProvider provider) => switch (provider) {
  ResizeImage(imageProvider: final inner) => _fileOf(inner),
  FileImage(file: final file) => file,
  _ => throw ArgumentError('not a file image: $provider'),
};

void main() {
  testWidgets('tapping the heart toggles favorite and calls back', (
    tester,
  ) async {
    final record = _record(localId: 'a');
    String? toggledId;

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (r) async => toggledId = r.localId,
        ),
      ),
    );
    await tester.pump();

    expect(find.byIcon(CupertinoIcons.heart), findsOneWidget);

    await tester.tap(find.byIcon(CupertinoIcons.heart));
    await tester.pump();

    expect(toggledId, 'a');
    expect(find.byIcon(CupertinoIcons.heart_fill), findsOneWidget);
  });

  testWidgets(
    'dragging the photo down past the threshold dismisses the screen',
    (tester) async {
      final record = _record(localId: 'a');

      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => CupertinoButton(
              onPressed: () => Navigator.of(context).push(
                CupertinoPageRoute(
                  builder: (_) => DetailScreen(
                    records: [record],
                    initialIndex: 0,
                    assetRecordStore: FakeAssetRecordStore(),
                    personStore: FakePersonStore(),
                    onDelete: (_) async => true,
                    onToggleFavorite: (_) async {},
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(DetailScreen), findsOneWidget);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, 150));
      await tester.pumpAndSettle();

      expect(find.byType(DetailScreen), findsNothing);
    },
  );

  testWidgets('a pull down that comes out at an angle still dismisses', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => CupertinoButton(
            onPressed: () => Navigator.of(context).push(
              CupertinoPageRoute(
                builder: (_) => DetailScreen(
                  records: [
                    _record(localId: 'a'),
                    _record(localId: 'b'),
                  ],
                  initialIndex: 0,
                  assetRecordStore: FakeAssetRecordStore(),
                  personStore: FakePersonStore(),
                  onDelete: (_) async => true,
                  onToggleFavorite: (_) async {},
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // Down, but well off vertical — a thumb arcs, it doesn't travel
    // straight. Fed a few pixels at a time, the way a finger arrives: the
    // pager takes this drag, and the pull is read from the pointer anyway.
    await _dragBy(tester, const Offset(3, 3), steps: 30);

    expect(find.byType(DetailScreen), findsNothing);
  });

  testWidgets('a shallow pull, 30 degrees off horizontal, still dismisses', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => CupertinoButton(
            onPressed: () => Navigator.of(context).push(
              CupertinoPageRoute(
                builder: (_) => DetailScreen(
                  records: [
                    _record(localId: 'a'),
                    _record(localId: 'b'),
                  ],
                  initialIndex: 0,
                  assetRecordStore: FakeAssetRecordStore(),
                  personStore: FakePersonStore(),
                  onDelete: (_) async => true,
                  onToggleFavorite: (_) async {},
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await _dragBy(tester, const Offset(5, 3), steps: 40);

    expect(find.byType(DetailScreen), findsNothing);
  });

  testWidgets('a flat sideways swipe still pages instead of dismissing', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [
            _record(localId: 'a'),
            _record(localId: 'b'),
          ],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    // Sideways with a little lift in it — about 11 degrees.
    await _dragBy(tester, const Offset(-15, -3), steps: 40);

    expect(find.byType(DetailScreen), findsOneWidget);
    final pager = tester.widget<PageView>(find.byType(PageView));
    expect(pager.controller!.page, closeTo(1, 0.01));
  });

  testWidgets('the photo comes with the finger, and springs back', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [
            _record(localId: 'a'),
            _record(localId: 'b'),
          ],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    final photo = find.byType(CustomScrollView).first;
    final resting = tester.getCenter(photo);

    // 48 down, 24 across — a pull, delivered the way a thumb arrives.
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
    );
    for (var i = 0; i < 6; i++) {
      await gesture.moveBy(const Offset(4, 8));
      await tester.pump();
    }

    final held = tester.getCenter(photo);
    expect(held.dy, greaterThan(resting.dy));
    expect(
      held.dx,
      greaterThan(resting.dx),
      reason: 'sideways too — the photo is in hand, not on a rail',
    );
    // The toolbars are out of the way of what's being dragged.
    expect(
      tester
          .widgetList<Opacity>(find.byType(Opacity))
          .any((o) => o.opacity < 1),
      isTrue,
    );

    // Let go short of the threshold and it goes back where it was.
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.byType(DetailScreen), findsOneWidget);
    expect(
      tester.getCenter(photo),
      offsetMoreOrLessEquals(resting, epsilon: 1),
    );
  });

  testWidgets('a small downward drag snaps back instead of dismissing', (
    tester,
  ) async {
    final record = _record(localId: 'a');

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 20));
    await tester.pumpAndSettle();

    expect(find.byType(DetailScreen), findsOneWidget);
  });

  testWidgets('Done pops the screen', (tester) async {
    final record = _record(localId: 'a');

    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => CupertinoButton(
            onPressed: () => Navigator.of(context).push(
              CupertinoPageRoute(
                builder: (_) => DetailScreen(
                  records: [record],
                  initialIndex: 0,
                  assetRecordStore: FakeAssetRecordStore(),
                  personStore: FakePersonStore(),
                  onDelete: (_) async => true,
                  onToggleFavorite: (_) async {},
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(DetailScreen), findsOneWidget);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.byType(DetailScreen), findsNothing);
  });

  testWidgets(
    'a photoManager record resolves its file instead of showing unavailable',
    (tester) async {
      final record = _photoManagerRecord(localId: 'a1');
      final tempFile = File(
        '${Directory.systemTemp.path}/detail_screen_test_a1.png',
      )..writeAsBytesSync(_tinyPngBytes);
      addTearDown(() => tempFile.deleteSync());

      await tester.pumpWidget(
        _wrap(
          DetailScreen(
            records: [record],
            initialIndex: 0,
            assetRecordStore: FakeAssetRecordStore(),
            personStore: FakePersonStore(),
            onDelete: (_) async => true,
            onToggleFavorite: (_) async {},
            resolvePhotoManagerFile: (_) async => tempFile,
          ),
        ),
      );
      // Still resolving: a spinner, not the "unavailable" note.
      await tester.pump();
      expect(
        find.byIcon(CupertinoIcons.exclamationmark_triangle),
        findsNothing,
      );

      // Let the resolver's future complete and the widget rebuild.
      await tester.pump();

      expect(
        find.byIcon(CupertinoIcons.exclamationmark_triangle),
        findsNothing,
      );
      expect(find.byType(Image), findsOneWidget);
    },
  );

  testWidgets(
    'a photoManager record removed from the library shows the unavailable note',
    (tester) async {
      final record = _photoManagerRecord(localId: 'gone');

      await tester.pumpWidget(
        _wrap(
          DetailScreen(
            records: [record],
            initialIndex: 0,
            assetRecordStore: FakeAssetRecordStore(),
            personStore: FakePersonStore(),
            onDelete: (_) async => true,
            onToggleFavorite: (_) async {},
            resolvePhotoManagerFile: (_) async => null,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(
        find.byIcon(CupertinoIcons.exclamationmark_triangle),
        findsOneWidget,
      );
    },
  );

  testWidgets('double-tapping a photo zooms in, and again zooms back out', (
    tester,
  ) async {
    final tempFile = File(
      '${Directory.systemTemp.path}/detail_screen_test_zoom.png',
    )..writeAsBytesSync(_tinyPngBytes);
    addTearDown(() => tempFile.deleteSync());
    final record = _record(localId: 'zoom')
        .withSourcePath(tempFile.path, DateTime(2026, 1, 1));

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    final viewerFinder = find.byType(InteractiveViewer);
    expect(viewerFinder, findsOneWidget);
    double scale() => tester
        .widget<InteractiveViewer>(viewerFinder)
        .transformationController!
        .value
        .getMaxScaleOnAxis();
    expect(scale(), closeTo(1, 0.01));

    Future<void> doubleTapAt(Offset position) async {
      await tester.tapAt(position);
      await tester.pump(kDoubleTapMinTime);
      await tester.tapAt(position);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
    }

    final center = tester.getCenter(viewerFinder);
    await doubleTapAt(center);
    expect(scale(), greaterThan(2));

    await doubleTapAt(center);
    expect(scale(), closeTo(1, 0.01));
  });

  testWidgets('zooming leaves nothing outside the viewer to pan off', (
    tester,
  ) async {
    final tempFile = File(
      '${Directory.systemTemp.path}/detail_screen_test_standin.png',
    )..writeAsBytesSync(_tinyPngBytes);
    addTearDown(() => tempFile.deleteSync());
    final record = _record(localId: 'zoom')
        .withSourcePath(tempFile.path, DateTime(2026, 1, 1));

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    // The stand-in sits *under* the real photo until it has painted, so
    // before any zoom there are two copies of the same picture on screen.
    expect(find.byType(Image), findsNWidgets(2));

    final viewer = find.byType(InteractiveViewer);
    final center = tester.getCenter(viewer);
    await tester.tapAt(center);
    await tester.pump(kDoubleTapMinTime);
    await tester.tapAt(center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    // Inside the viewer, two: the screen-sized photo and the
    // full-resolution copy laid exactly over it once zoomed. They share
    // one transform, so a pan moves both and they stay registered — which
    // is the whole reason the sharp copy goes here rather than replacing
    // the other one (swapping `cacheWidth` on a single Image threw the
    // decoded picture away and flashed black mid-zoom).
    final insideViewer = find.descendant(
      of: find.byType(InteractiveViewer),
      matching: find.byType(Image),
    );
    expect(insideViewer, findsNWidgets(2));
    // And two in the whole tree, so none outside it. The stand-in is what
    // used to be out there, and it is the copy that doesn't pan.
    expect(find.byType(Image), findsNWidgets(2));
    // The sharp copy is capped at what a 3x zoom can show, never the
    // sensor's full resolution.
    final widths = [
      for (final image in tester.widgetList<Image>(insideViewer))
        (image.image as ResizeImage).width!,
    ]..sort();
    expect(widths.last, widths.first * 3);
  });

  testWidgets('editing the date/time via the header persists it', (
    tester,
  ) async {
    final record = _record(localId: 'a');
    final assetRecordStore = FakeAssetRecordStore();
    await assetRecordStore.upsert(
      localId: record.localId,
      contentHash: record.localId,
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: record.sourcePath,
      createdAt: record.createdAt,
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: assetRecordStore,
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await _scrollToInfoPanel(tester);

    // Opening the wheels and closing them leaves the value alone.
    expect(find.byKey(const ValueKey('detailAdjustDate')), findsNothing);
    // Clear of the top of the screen, where the viewer's bar sits.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 150));
    await tester.pumpAndSettle();
    final dateRow = find.byKey(const ValueKey('dateRow'));
    await tester.tap(dateRow);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('datePicker')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('timeRow')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('timePicker')), findsOneWidget);
    expect(find.byKey(const ValueKey('datePicker')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('timeRow')));
    await tester.pumpAndSettle();

    final saved = await assetRecordStore.getByLocalId('a');
    expect(saved!.createdAt, DateTime(2026, 1, 1));
  });

  testWidgets('a new date shows in the viewer at once and is stored', (
    tester,
  ) async {
    final record = _record(localId: 'a');
    final assetRecordStore = FakeAssetRecordStore();
    await assetRecordStore.upsert(
      localId: record.localId,
      contentHash: record.localId,
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: record.sourcePath,
      createdAt: record.createdAt,
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: assetRecordStore,
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await _scrollToInfoPanel(tester);

    // Clear of the top of the screen, where the viewer's bar sits.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 150));
    await tester.pumpAndSettle();
    final dateRow = find.byKey(const ValueKey('dateRow'));
    await tester.tap(dateRow);
    await tester.pumpAndSettle();
    final wheels = tester.getRect(find.byKey(const ValueKey('datePicker')));
    await tester.dragFrom(
      Offset(wheels.center.dx + 100, wheels.center.dy),
      const Offset(0, 200),
    );
    // Saved once the wheel has rested.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    final saved = await assetRecordStore.getByLocalId('a');
    expect(saved!.createdAt.year, isNot(2026));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('dateRow')),
        matching: find.textContaining('${saved.createdAt.year}'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('editing the location shows it in place of "No Location"', (
    tester,
  ) async {
    final record = _record(localId: 'a');
    final assetRecordStore = FakeAssetRecordStore();
    await assetRecordStore.upsert(
      localId: record.localId,
      contentHash: record.localId,
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: record.sourcePath,
      createdAt: record.createdAt,
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: assetRecordStore,
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await _scrollToInfoPanel(tester);

    expect(find.text('No Location'), findsOneWidget);
    await _tapInPanel(tester, find.text('No Location'));
    await tester.enterText(find.byKey(searchPickerFieldKey), 'Kyoto, Japan');
    await tester.pump();
    await tester.tap(find.text('Use “Kyoto, Japan”'));
    await tester.pumpAndSettle();

    expect(find.text('Kyoto, Japan'), findsOneWidget);
    final saved = await assetRecordStore.getByLocalId('a');
    expect(saved!.location, 'Kyoto, Japan');
  });

  testWidgets('editing the description persists it', (tester) async {
    final record = _record(localId: 'a');
    final assetRecordStore = FakeAssetRecordStore();
    await assetRecordStore.upsert(
      localId: record.localId,
      contentHash: record.localId,
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: record.sourcePath,
      createdAt: record.createdAt,
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: assetRecordStore,
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await _scrollToInfoPanel(tester);

    await tester.enterText(
      find.widgetWithText(
        CupertinoTextField,
        'Add a description',
        skipOffstage: false,
      ),
      'A trip to the mountains.',
    );
    await tester.pump();

    final saved = await assetRecordStore.getByLocalId('a');
    expect(saved!.description, 'A trip to the mountains.');
  });

  testWidgets('adding then removing a tag persists both changes', (
    tester,
  ) async {
    final record = _record(localId: 'a');
    final assetRecordStore = FakeAssetRecordStore();
    await assetRecordStore.upsert(
      localId: record.localId,
      contentHash: record.localId,
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: record.sourcePath,
      createdAt: record.createdAt,
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: assetRecordStore,
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await _scrollToInfoPanel(tester);

    await tester.tap(find.text('Tags'));
    await tester.pump();
    await tester.tap(
      find.byIcon(CupertinoIcons.add_circled, skipOffstage: false).first,
    );
    await tester.pumpAndSettle();

    // A compact popup, not a full-page push — the search field sits well
    // below the screen's midpoint, not flush with the top.
    final searchFieldTop = tester
        .getTopLeft(find.byKey(searchPickerFieldKey))
        .dy;
    final screenHeight =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(searchFieldTop, greaterThan(screenHeight * 0.4));

    await tester.enterText(find.byKey(searchPickerFieldKey), 'sunset');
    await tester.pump();
    await tester.tap(find.text('Use “sunset”'));
    await tester.pumpAndSettle();

    expect(find.text('sunset'), findsOneWidget);
    var saved = await assetRecordStore.getByLocalId('a');
    expect(saved!.tags, ['sunset']);

    await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill));
    await tester.pump();

    saved = await assetRecordStore.getByLocalId('a');
    expect(saved!.tags, isEmpty);
  });

  testWidgets('tagging then untagging a person persists both changes', (
    tester,
  ) async {
    final record = _record(localId: 'a');
    final assetRecordStore = FakeAssetRecordStore();
    await assetRecordStore.upsert(
      localId: record.localId,
      contentHash: record.localId,
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: record.sourcePath,
      createdAt: record.createdAt,
    );
    final personStore = FakePersonStore();
    await personStore.create(name: 'Mia');

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: assetRecordStore,
          personStore: personStore,
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await _scrollToInfoPanel(tester);

    await tester.tap(find.text('People'));
    await tester.pump();
    await tester.tap(
      find.byIcon(CupertinoIcons.add_circled, skipOffstage: false).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mia'));
    await tester.pumpAndSettle();

    expect(find.text('Mia'), findsOneWidget);
    var tagged = await personStore.peopleFor('a');
    expect(tagged.map((p) => p.name), ['Mia']);

    await tester.tap(find.byIcon(CupertinoIcons.xmark_circle_fill));
    await tester.pumpAndSettle();

    tagged = await personStore.peopleFor('a');
    expect(tagged, isEmpty);
  });

  testWidgets('tapping a tagged person opens their own page', (tester) async {
    final record = _record(localId: 'a');
    final assetRecordStore = FakeAssetRecordStore();
    await assetRecordStore.upsert(
      localId: record.localId,
      contentHash: record.localId,
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: record.sourcePath,
      createdAt: record.createdAt,
    );
    final personStore = FakePersonStore();
    final mia = await personStore.create(name: 'Mia');
    await personStore.addAssets(mia.id, ['a']);

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: assetRecordStore,
          personStore: personStore,
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await _scrollToInfoPanel(tester);

    await tester.tap(find.text('Mia'));
    await tester.pumpAndSettle();

    // Lands on Mia's own page, not an edit sheet.
    expect(find.text('Mia'), findsWidgets);
    expect(find.byType(CupertinoNavigationBarBackButton), findsOneWidget);
  });

  testWidgets('the info-circle button reveals the info panel below', (
    tester,
  ) async {
    final record = _record(localId: 'a');
    final assetRecordStore = FakeAssetRecordStore();
    await assetRecordStore.upsert(
      localId: record.localId,
      contentHash: record.localId,
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: record.sourcePath,
      createdAt: record.createdAt,
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: assetRecordStore,
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('No Location', skipOffstage: false), findsOneWidget);
    expect(find.text('No Location'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('detailMoreButton')));

    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(CupertinoIcons.info_circle));
    await tester.pumpAndSettle();

    expect(find.text('No Location'), findsOneWidget);
  });

  testWidgets('no photo, hidden or not, is offered to an AI service', (
    tester,
  ) async {
    for (final record in [
      _record(localId: 'open'),
      _record(localId: 'hidden').withHidden(true),
    ]) {
      await tester.pumpWidget(
        _wrap(
          DetailScreen(
            key: ValueKey(record.localId),
            records: [record],
            initialIndex: 0,
            assetRecordStore: FakeAssetRecordStore(),
            personStore: FakePersonStore(),
            onDelete: (_) async => true,
            onToggleFavorite: (_) async {},
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('detailMoreButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(CupertinoIcons.info_circle));
      await tester.pumpAndSettle();

      expect(find.text('No Location'), findsOneWidget);
      expect(find.textContaining('Ask AI', skipOffstage: false), findsNothing);
      expect(
        find.byIcon(CupertinoIcons.sparkles, skipOffstage: false),
        findsNothing,
      );
    }
  });

  testWidgets('a Live Photo whose motion failed does not read as backed up', (
    tester,
  ) async {
    final record = AssetRecord(
      localId: 'live',
      contentHash: 'live',
      platform: 'ios',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      sourceType: AssetSourceType.manualFile,
      sourcePath: '/tmp/live.jpg',
      isLivePhoto: true,
      derivatives: const {
        DerivativeKind.original: DerivativeState(status: UploadStatus.uploaded),
        DerivativeKind.livePhoto: DerivativeState(status: UploadStatus.failed),
      },
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    expect(
      find.text('Backed up · Live: Not backed up', skipOffstage: false),
      findsOneWidget,
    );
  });

  testWidgets('the share sheet offers "Export As…" for a photo, not a video', (
    tester,
  ) async {
    final photo = _record(localId: 'a');
    final video = _record(localId: 'b', isVideo: true);

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [photo, video],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('detailMoreButton')));

    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(CupertinoIcons.share));
    await tester.pumpAndSettle();
    expect(find.text('Share Original'), findsOneWidget);
    expect(find.text('Export As…'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    await tester.drag(find.byType(PageView), const Offset(-800, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('detailMoreButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(CupertinoIcons.share));
    await tester.pumpAndSettle();
    expect(find.text('Share Original'), findsOneWidget);
    expect(find.text('Export As…'), findsNothing);
  });

  testWidgets('the share sheet offers the bucket once a photo is up there', (
    tester,
  ) async {
    final loose = _record(localId: 'a');
    final backedUp = _record(localId: 'b').withDerivative(
      DerivativeKind.original,
      const DerivativeState(
        status: UploadStatus.uploaded,
        destinationKey: 'originals/b.jpg',
      ),
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [loose, backedUp],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('detailMoreButton')));

    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(CupertinoIcons.share));
    await tester.pumpAndSettle();
    expect(find.text('Open in Browser'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    await tester.drag(find.byType(PageView), const Offset(-800, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('detailMoreButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(CupertinoIcons.share));
    await tester.pumpAndSettle();
    expect(find.text('Open in Browser'), findsOneWidget);
  });

  testWidgets('Edit goes straight to edit mode, not a menu', (tester) async {
    final record = _record(localId: 'a');

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [record],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    await _scrollToInfoPanel(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('detailEditButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('detailEditButton')));
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.byType(CupertinoActionSheet), findsNothing);
  });

  testWidgets('a locked photo says why instead of opening the editor', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [_record(localId: 'locked').withLocked(true)],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pump();

    await _scrollToInfoPanel(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('detailEditButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('detailEditButton')));
    await tester.pumpAndSettle();

    expect(find.text('This photo is locked. Unlock it to edit it.'), findsOne);
    expect(find.text('Crop'), findsNothing);
    expect(find.text('Rotate'), findsNothing);
  });

  group('cloud-only', () {
    AssetRecord cloudOnly() => AssetRecord(
      localId: 'manual:gone',
      contentHash: 'gone',
      platform: 'ios',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 1),
      sourceType: AssetSourceType.manualFile,
      sourcePath: '/tmp/gone.jpg',
      thumbnailPath: '/tmp/gone-thumb.jpg',
      localDeleted: true,
      derivatives: const {
        DerivativeKind.original: DerivativeState(
          status: UploadStatus.uploaded,
          destinationKey: 'originals/manual_gone.jpg',
        ),
      },
    );

    Widget screen({
      required Future<String?> Function(AssetRecord) restore,
      AssetRecord? record,
      Future<String?> Function(AssetRecord)? restoreThumbnail,
    }) => _wrap(
      DetailScreen(
        records: [record ?? cloudOnly()],
        initialIndex: 0,
        assetRecordStore: FakeAssetRecordStore(),
        personStore: FakePersonStore(),
        onDelete: (_) async => true,
        onToggleFavorite: (_) async {},
        restoreOriginal: restore,
        restoreThumbnail: restoreThumbnail ?? (_) async => null,
      ),
    );

    testWidgets(
      'offers to download the full resolution instead of the missing original',
      (tester) async {
        await tester.pumpWidget(screen(restore: (_) async => null));
        await tester.pump();

        // Drawn from the cached thumbnail, not the deleted original.
        final image = tester.widget<Image>(find.byType(Image).first);
        expect(_fileOf(image.image).path, '/tmp/gone-thumb.jpg');
        expect(
          find.text('Download Full Resolution'),
          findsNothing,
          reason: 'not a pill across the photo it is offering to improve',
        );

        // It lives in the info panel now.
        await _scrollToInfoPanel(tester);
        expect(find.text('Download Full Resolution'), findsOneWidget);
      },
    );

    testWidgets('a backed-up photo missing from this phone offers Download, '
        'not "no longer available"', (tester) async {
      final restored = AssetRecord(
        localId: 'photo:elsewhere',
        contentHash: 'elsewhere',
        platform: 'ios',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
        derivatives: const {
          DerivativeKind.original: DerivativeState(
            status: UploadStatus.uploaded,
            destinationKey: 'originals/elsewhere.jpg',
          ),
        },
      );
      await tester.pumpWidget(
        _wrap(
          DetailScreen(
            records: [restored],
            initialIndex: 0,
            assetRecordStore: FakeAssetRecordStore(),
            personStore: FakePersonStore(),
            onDelete: (_) async => true,
            onToggleFavorite: (_) async {},
            resolvePhotoManagerFile: (_) async => null,
            restoreOriginal: (_) async => null,
            restoreThumbnail: (_) async => null,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text("This file isn't available anymore."), findsNothing);
      await _scrollToInfoPanel(tester);
      expect(find.text('Download Full Resolution'), findsOneWidget);
    });

    testWidgets('the thumbnail fills the screen rather than sitting in it', (
      tester,
    ) async {
      await tester.pumpWidget(screen(restore: (_) async => null));
      await tester.pump();

      // A `Center` around it would hand it loose constraints, so a 320px
      // thumbnail would draw as a 320px stamp in the middle of the screen.
      final size = tester.getSize(find.byType(Image).first);
      final page = tester.getSize(find.byType(DetailScreen));
      expect(size.width, page.width);
      expect(size.height, greaterThan(page.height / 2));
    });

    testWidgets('a successful download swaps in the restored original', (
      tester,
    ) async {
      await tester.pumpWidget(
        screen(restore: (_) async => '/tmp/restored.jpg'),
      );
      await tester.pump();
      await _scrollToInfoPanel(tester);

      await _tapInPanel(tester, find.text('Download Full Resolution'));

      expect(find.text('Download Full Resolution'), findsNothing);
      // Back up to the photo, which the info panel was covering.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 1000));
      await tester.pumpAndSettle();
      final image = tester.widget<Image>(find.byType(Image).first);
      expect(_fileOf(image.image).path, '/tmp/restored.jpg');
    });

    testWidgets(
      'with no thumbnail left, one is pulled back out of the bucket',
      (tester) async {
        var asked = 0;
        await tester.pumpWidget(
          screen(
            restore: (_) async => null,
            record: cloudOnly().withThumbnailPath(null),
            restoreThumbnail: (_) async {
              asked++;
              return '/tmp/from-bucket.jpg';
            },
          ),
        );
        await tester.pumpAndSettle();

        expect(asked, 1);
        final image = tester.widget<Image>(find.byType(Image).first);
        expect(_fileOf(image.image).path, '/tmp/from-bucket.jpg');
        await _scrollToInfoPanel(tester);
        expect(
          find.text('Download Full Resolution'),
          findsOneWidget,
          reason: 'a thumbnail is not the original coming back',
        );
      },
    );

    testWidgets('and the bucket is only asked once, however it answers', (
      tester,
    ) async {
      var asked = 0;
      await tester.pumpWidget(
        screen(
          restore: (_) async => null,
          record: cloudOnly().withThumbnailPath(null),
          restoreThumbnail: (_) async {
            asked++;
            return null;
          },
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump();

      expect(
        asked,
        1,
        reason: 'a request per rebuild would be a request per frame',
      );
      expect(find.textContaining('is only in your bucket'), findsOneWidget);
    });

    testWidgets('a failed download leaves the offer up to try again', (
      tester,
    ) async {
      await tester.pumpWidget(
        screen(restore: (_) async => throw Exception('offline')),
      );
      await tester.pump();
      await _scrollToInfoPanel(tester);

      await _tapInPanel(tester, find.text('Download Full Resolution'));

      expect(find.text('Download Full Resolution'), findsOneWidget);
    });
  });

  group('location from the photo\'s own metadata', () {
    testWidgets('fills an empty Location and saves it', (tester) async {
      final store = FakeAssetRecordStore();
      final record = _record(localId: 'geo');
      await store.upsert(
        localId: record.localId,
        contentHash: record.contentHash,
        platform: record.platform,
        sourceType: AssetSourceType.manualFile,
        sourcePath: record.sourcePath,
      );

      await tester.pumpWidget(
        _wrap(
          DetailScreen(
            records: [record],
            initialIndex: 0,
            assetRecordStore: store,
            personStore: FakePersonStore(),
            resolvePlaceName: (_) async => 'Kyoto, Japan',
            onDelete: (_) async => true,
            onToggleFavorite: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _scrollToInfoPanel(tester);

      expect(find.text('Kyoto, Japan'), findsOneWidget);
      expect(
        (await store.getByLocalId('geo'))?.location,
        'Kyoto, Japan',
        reason: 'persisted, not just shown',
      );
    });

    testWidgets('never overwrites a place the user typed', (tester) async {
      final store = FakeAssetRecordStore();
      final record = _record(localId: 'typed').withLocation('Home');
      var geocoded = false;

      await tester.pumpWidget(
        _wrap(
          DetailScreen(
            records: [record],
            initialIndex: 0,
            assetRecordStore: store,
            personStore: FakePersonStore(),
            resolvePlaceName: (_) async {
              geocoded = true;
              return 'Kyoto, Japan';
            },
            onDelete: (_) async => true,
            onToggleFavorite: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _scrollToInfoPanel(tester);

      expect(geocoded, isFalse);
      expect(find.text('Home'), findsOneWidget);
    });

    testWidgets('an untagged photo just stays "No Location"', (tester) async {
      await tester.pumpWidget(
        _wrap(
          DetailScreen(
            records: [_record(localId: 'plain')],
            initialIndex: 0,
            assetRecordStore: FakeAssetRecordStore(),
            personStore: FakePersonStore(),
            resolvePlaceName: (_) async => null,
            onDelete: (_) async => true,
            onToggleFavorite: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _scrollToInfoPanel(tester);

      expect(find.text('No Location'), findsOneWidget);
    });
  });

  group('opening and dismissing', () {
    testWidgets('opens by zooming out of the middle, not sliding in', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => CupertinoButton(
              onPressed: () => Navigator.of(context).push(
                ZoomPageRoute<void>(
                  builder: (_) => DetailScreen(
                    records: [_record(localId: 'a')],
                    initialIndex: 0,
                    assetRecordStore: FakeAssetRecordStore(),
                    personStore: FakePersonStore(),
                    onDelete: (_) async => true,
                    onToggleFavorite: (_) async {},
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      // Mid-flight it's smaller than full size and see-through, rather
      // than off to one side.
      final scale = tester.widget<ScaleTransition>(
        find.byType(ScaleTransition).last,
      );
      expect(scale.scale.value, lessThan(1));
      expect(scale.scale.value, greaterThan(0.5));

      await tester.pumpAndSettle();
      expect(find.byType(DetailScreen), findsOneWidget);
    });

    testWidgets('a short pull down is enough to dismiss', (tester) async {
      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (context) => CupertinoButton(
              onPressed: () => Navigator.of(context).push(
                ZoomPageRoute<void>(
                  builder: (_) => DetailScreen(
                    records: [_record(localId: 'a')],
                    initialIndex: 0,
                    assetRecordStore: FakeAssetRecordStore(),
                    personStore: FakePersonStore(),
                    onDelete: (_) async => true,
                    onToggleFavorite: (_) async {},
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Bouncing physics hand back roughly a third of the drag past the
      // edge, so this is a modest pull — well short of the half-screen
      // haul the old threshold needed.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 120));
      await tester.pumpAndSettle();

      expect(find.byType(DetailScreen), findsNothing);
    });
  });

  testWidgets('the keyboard leaves the page where it is', (tester) async {
    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [_record(localId: 'a')],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final before = tester.getSize(find.byType(CustomScrollView).first);

    // A caption field takes focus: the keyboard covers the bottom of the
    // screen. The page must not relayout around it — that's what dragged
    // the photo and everything under it upward.
    tester.view.viewInsets = const FakeViewPadding(bottom: 900);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();

    expect(tester.getSize(find.byType(CustomScrollView).first), before);
  });

  group('zoomed in', () {
    Future<void> pumpPair(WidgetTester tester) async {
      await tester.pumpWidget(
        _wrap(
          DetailScreen(
            records: [
              _record(localId: 'a'),
              _record(localId: 'b'),
            ],
            initialIndex: 0,
            assetRecordStore: FakeAssetRecordStore(),
            personStore: FakePersonStore(),
            onDelete: (_) async => true,
            onToggleFavorite: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// Double-tap is the zoom this test can drive; pinch needs two pointers
    /// and the same state comes out either way.
    Future<void> zoom(WidgetTester tester) async {
      final centre = tester.getCenter(find.byType(InteractiveViewer).first);
      await tester.tapAt(centre);
      await tester.pump(kDoubleTapMinTime);
      await tester.tapAt(centre);
      await tester.pumpAndSettle();
    }

    testWidgets('a drag pans the photo instead of turning the page', (
      tester,
    ) async {
      await pumpPair(tester);
      final pager = tester.widget<PageView>(find.byType(PageView));
      expect(pager.physics, isNot(isA<NeverScrollableScrollPhysics>()));

      await zoom(tester);

      // The pager stands down entirely — panning a zoomed photo and
      // swiping to the next one are the same gesture, and the pager wins
      // it by default.
      expect(
        tester.widget<PageView>(find.byType(PageView)).physics,
        isA<NeverScrollableScrollPhysics>(),
      );
      expect(
        tester
            .widget<CustomScrollView>(find.byType(CustomScrollView).first)
            .physics,
        isA<NeverScrollableScrollPhysics>(),
        reason: 'and so does the info panel, for vertical drags',
      );
    });

    testWidgets('a pinch goes on past where the double-tap stopped', (
      tester,
    ) async {
      await pumpPair(tester);
      await zoom(tester);
      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer).first,
      );
      final controller = viewer.transformationController!;
      expect(controller.value.getMaxScaleOnAxis(), closeTo(3, 0.01));

      final centre = tester.getCenter(find.byType(InteractiveViewer).first);
      final a = await tester.startGesture(centre - const Offset(20, 0));
      final b = await tester.startGesture(centre + const Offset(20, 0));
      await a.moveBy(const Offset(-60, 0));
      await b.moveBy(const Offset(60, 0));
      await a.up();
      await b.up();
      await tester.pumpAndSettle();

      expect(controller.value.getMaxScaleOnAxis(), greaterThan(3.5));
    });

    for (final degrees in [0, 30, 45, 60, 90, 135]) {
      for (final oneFinger in [false, true]) {
        testWidgets('a pinch at $degrees degrees zooms, '
            '${oneFinger ? 'one finger' : 'both fingers'} moving', (
          tester,
        ) async {
          await pumpPair(tester);
          final viewer = find.byType(InteractiveViewer).first;
          final controller = tester
              .widget<InteractiveViewer>(viewer)
              .transformationController!;
          final centre = tester.getCenter(viewer);
          final way = Offset.fromDirection(degrees * math.pi / 180);
          final a = await tester.startGesture(centre - way * 40, pointer: 1);
          final b = await tester.startGesture(centre + way * 40, pointer: 2);
          await tester.pump(const Duration(milliseconds: 16));
          for (var i = 0; i < 25; i++) {
            if (!oneFinger) await a.moveBy(way * -5);
            await b.moveBy(way * 5);
            await tester.pump(const Duration(milliseconds: 16));
          }
          await a.up();
          await b.up();
          await tester.pumpAndSettle();

          expect(controller.value.getMaxScaleOnAxis(), greaterThan(1.5));
          expect(
            tester.widget<PageView>(find.byType(PageView)).controller!.page,
            0,
          );
        });
      }
    }

    testWidgets('and zooming back out hands the page back', (tester) async {
      await pumpPair(tester);
      await zoom(tester);
      await zoom(tester);

      expect(
        tester.widget<PageView>(find.byType(PageView)).physics,
        isNot(isA<NeverScrollableScrollPhysics>()),
      );
    });
  });

  testWidgets('no AI Suggest, and no Find Faces button', (tester) async {
    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [_record(localId: 'a')],
          initialIndex: 0,
          assetRecordStore: FakeAssetRecordStore(),
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _scrollToInfoPanel(tester);

    // No photo goes to an AI vendor; faces are found when it opens.
    expect(find.text('AI Suggest'), findsNothing);
    expect(find.text('Find Faces'), findsNothing);
  });

  testWidgets('a photo with coordinates offers a pin; one without does not', (
    tester,
  ) async {
    final store = FakeAssetRecordStore();
    final tagged = await store.upsert(
      localId: 'gps',
      contentHash: 'gps',
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: '/tmp/gps.jpg',
      latitude: 35.0116,
      longitude: 135.7681,
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [tagged],
          initialIndex: 0,
          assetRecordStore: store,
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(DetailScreen), const Offset(0, -600));
    await tester.pumpAndSettle();

    expect(find.byIcon(CupertinoIcons.map_pin_ellipse), findsOneWidget);
  });

  testWidgets('no coordinates, no pin — a typed place name is not a map', (
    tester,
  ) async {
    final store = FakeAssetRecordStore();
    final untagged = await store.upsert(
      localId: 'plain',
      contentHash: 'plain',
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: '/tmp/plain.jpg',
    );
    await store.setLocation('plain', 'Kyoto');

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [untagged],
          initialIndex: 0,
          assetRecordStore: store,
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(DetailScreen), const Offset(0, -600));
    await tester.pumpAndSettle();

    // A pin that opens the wrong street is worse than no pin.
    expect(find.byIcon(CupertinoIcons.map_pin_ellipse), findsNothing);
  });

  testWidgets('Info shows where the photo sits in the bucket, once it is '
      'there', (tester) async {
    final store = FakeAssetRecordStore();
    await store.upsert(
      localId: 'up',
      contentHash: 'up',
      platform: 'ios',
      sourceType: AssetSourceType.manualFile,
      sourcePath: '/tmp/up.jpg',
    );
    await store.updateDerivative(
      'up',
      DerivativeKind.original,
      const DerivativeState(
        status: UploadStatus.uploaded,
        destinationKey: 'originals/up.jpg',
      ),
    );

    await tester.pumpWidget(
      _wrap(
        DetailScreen(
          records: [(await store.getByLocalId('up'))!],
          initialIndex: 0,
          assetRecordStore: store,
          personStore: FakePersonStore(),
          onDelete: (_) async => true,
          onToggleFavorite: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.drag(find.byType(DetailScreen), const Offset(0, -600));
    await tester.pumpAndSettle();

    expect(find.text('Bucket Location'), findsOneWidget);
    expect(find.text('originals/up.jpg'), findsOneWidget);
  });

  group('a photo only the bucket has', () {
    final standIn = _record(localId: 'vaultEntry:a').withLocalDeleted(true);

    Future<void> open(
      WidgetTester tester,
      List<AssetRecord> records,
      Future<({AssetRecord? record, Uint8List? bytes, bool lost})> Function()
      fetch,
    ) async {
      await tester.pumpWidget(
        _wrap(
          DetailScreen(
            records: records,
            initialIndex: records.indexOf(standIn),
            assetRecordStore: FakeAssetRecordStore(),
            personStore: FakePersonStore(),
            onDelete: (_) async => false,
            cloudOnly: CloudOnlySource(
              has: (r) => r.localId == 'vaultEntry:a',
              thumbnail: (_) async => _tinyPngBytes,
              fetch: (_) => fetch(),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('opens in the same viewer and becomes the real one there', (
      tester,
    ) async {
      await open(tester, [
        _record(localId: 'x'),
        standIn,
        _record(localId: 'y'),
      ], () async => (record: _record(localId: 'a'), bytes: null, lost: false));
      expect(find.byKey(const ValueKey('detailMoreButton')), findsOneWidget);
      expect(find.byKey(const ValueKey('a')), findsOneWidget);
      expect(find.byKey(const ValueKey('vaultEntry:a')), findsNothing);
    });

    testWidgets('that proves to be one already here is shown once', (
      tester,
    ) async {
      await open(tester, [
        _record(localId: 'x'),
        standIn,
      ], () async => (record: _record(localId: 'x'), bytes: null, lost: false));
      await tester.pump();
      expect(
        tester
            .widget<PageView>(find.byType(PageView))
            .childrenDelegate
            .estimatedChildCount,
        1,
      );
      expect(find.byKey(const ValueKey('x')), findsOneWidget);
    });

    testWidgets('says why it did not come, and tries again when asked', (
      tester,
    ) async {
      var asked = 0;
      await open(tester, [standIn], () async {
        asked++;
        return (record: null, bytes: null, lost: false);
      });
      expect(asked, 1);
      await tester.tap(find.byKey(const ValueKey('detailCloudRetry')));
      await tester.pump();
      expect(asked, 2);
    });
  });
}

/// A drag delivered in small steps from the middle of the page, so the
/// gesture arena resolves it the way a real finger would rather than in one
/// jump past everyone's slop.
Future<void> _dragBy(
  WidgetTester tester,
  Offset step, {
  required int steps,
}) async {
  final gesture = await tester.startGesture(
    tester.getCenter(find.byType(PageView)),
  );
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(step);
    await tester.pump();
  }
  await gesture.up();
  await tester.pumpAndSettle();
}
