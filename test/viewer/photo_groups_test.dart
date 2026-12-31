import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/l10n/app_localizations.dart';
import 'package:photos_vault/storage/asset_record.dart';
import 'package:photos_vault/viewer/asset_grid.dart';
import 'package:photos_vault/viewer/asset_grid_view.dart';
import 'package:photos_vault/viewer/photo_grid_layout.dart';
import 'package:photos_vault/viewer/photo_groups.dart';
import 'package:photos_vault/viewer/photo_pile.dart';

final _noon = DateTime(2026, 9, 12, 12);

AssetRecord _photo(
  String id,
  double minute, {
  double? lat,
  double lon = -125.7,
  String? place,
  DateTime? day,
  bool screenshot = false,
}) {
  final at = (day ?? _noon).add(Duration(seconds: (minute * 60).round()));
  return AssetRecord(
    localId: id,
    contentHash: id,
    platform: 'test',
    sourceType: AssetSourceType.manualFile,
    sourcePath: '/tmp/$id.jpg',
    createdAt: at,
    updatedAt: at,
    latitude: lat,
    longitude: lat == null ? null : lon,
    location: place,
    isScreenshot: screenshot,
  );
}

int _day(AssetRecord r) => r.createdAt.day;

List<(int, int)> _found(List<AssetRecord> records) => [
  for (final g in findPhotoGroups(records, _day)) (g.first, g.count),
];

/// A single photo either side of a burst of [count] at the beach.
List<AssetRecord> _beach(int count) => [
  _photo('before', -200, lat: 49),
  for (var i = 0; i < count; i++)
    _photo('b$i', i.toDouble(), lat: 49, place: 'Long Beach, Tofino'),
  _photo('after', 300, lat: 49),
];

void main() {
  group('which photos group', () {
    test('close in time and place, three or more', () {
      expect(_found(_beach(4)), [(1, 4)]);
      expect(_found(_beach(2)), isEmpty);
      expect(_found(const []), isEmpty);
    });

    test('in one place, up to an hour apart', () {
      List<AssetRecord> every(double minutes) => [
        for (var i = 0; i < 3; i++) _photo('a$i', i * minutes, lat: 49),
      ];
      expect(_found(every(60)), [(0, 3)]);
      expect(_found(every(61)), isEmpty);
    });

    test('screenshots stay out of a pile of camera shots', () {
      expect(
        _found([
          for (var i = 0; i < 3; i++) _photo('a$i', i * 1.0),
          for (var i = 3; i < 6; i++) _photo('s$i', i * 1.0, screenshot: true),
        ]),
        [(0, 3), (3, 3)],
      );
    });

    test('a photo taken across town starts another run', () {
      expect(
        _found([
          for (var i = 0; i < 3; i++) _photo('a$i', i * 1.0, lat: 49),
          for (var i = 3; i < 6; i++) _photo('b$i', i * 1.0, lat: 49.01),
        ]),
        [(0, 3), (3, 3)],
      );
    });

    test('one without a place cannot bridge two places', () {
      expect(
        _found([
          _photo('a', 0, lat: 49),
          _photo('b', 1),
          _photo('c', 2, lat: 49.01),
        ]),
        isEmpty,
      );
    });

    test('without places only a few minutes count', () {
      expect(_found([for (var i = 0; i < 3; i++) _photo('a$i', i * 4.0)]), [
        (0, 3),
      ]);
      expect(
        _found([for (var i = 0; i < 3; i++) _photo('a$i', i * 10.0)]),
        isEmpty,
      );
      expect(
        _found([for (var i = 0; i < 3; i++) _photo('a$i', i * 10.0, lat: 49)]),
        [(0, 3)],
      );
    });

    test('a run stops at midnight', () {
      final late = DateTime(2026, 9, 12, 23, 58);
      expect(
        _found([for (var i = 0; i < 5; i++) _photo('a$i', i * 1.0, day: late)]),
        [(2, 3)],
      );
    });
  });

  group('layout', () {
    PhotoGridLayout layout(
      List<AssetRecord> r, [
      Set<String> open = const {},
    ]) => PhotoGridLayout.of(
      records: r,
      width: 390,
      grouped: true,
      openIds: open,
    );

    test('a pile is one tile, and every photo in it is found there', () {
      final grid = layout(_beach(7));
      expect(grid.sections.single.cellCount, 3);
      expect(grid.sections.single.recordCount, 9);
      expect(grid.groupAt(1)!.count, 7);
      for (var i = 1; i <= 7; i++) {
        expect(grid.cellOfRecord(i), 1);
      }
      expect(grid.recordAt(2), 8);
      expect(grid.rowOfRecord(8), 1);
    });

    test('open, it is a fold tile and then every photo', () {
      // Any of its photos keeps it open, not just the first.
      final grid = layout(_beach(7), {'b3'});
      expect(grid.sections.single.cellCount, 10);
      expect(grid.groupAt(1), isNotNull);
      expect(grid.groupAt(2), isNull);
      expect(grid.recordAt(2), 1);
      expect(grid.openGroupAt(1), isNotNull);
      expect(grid.openGroupAt(8), isNotNull);
      expect(grid.openGroupAt(9), isNull);
      expect(grid.rowOfRecord(8), 4);
    });
  });

  group('in the grid', () {
    late List<String> tapped;
    late ValueNotifier<Set<String>> picked;
    setUp(() {
      tapped = [];
      picked = ValueNotifier({});
    });

    Future<void> pump(
      WidgetTester tester,
      List<AssetRecord> records, {
      bool selecting = false,
    }) async {
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        CupertinoApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AssetGridView(
            records: records,
            grouped: true,
            onTap: (r) => tapped.add(r.localId),
            onLongPress: (_) {},
            actionsFor: (_) => const [],
            selection: selecting ? picked : null,
            onHoldGroup: (g) => tapped.add('hold ${g.length}'),
            onToggleGroup: (g) => picked.value = {for (final r in g) r.localId},
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('a tap opens it in place, the fold tile closes it', (
      tester,
    ) async {
      await pump(tester, _beach(5));
      expect(find.byType(AssetTile), findsNWidgets(2));
      expect(find.text('5'), findsOneWidget);
      final pile = tester.getTopLeft(find.byType(PhotoPile));

      await tester.tap(find.byType(PhotoPile));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoPile), findsNothing);
      expect(find.byType(AssetTile), findsNWidgets(7));
      expect(tester.getTopLeft(find.byType(FoldTile)), pile);
      expect(find.text('Long Beach'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('b2')));
      expect(tapped, ['b2']);

      await tester.tap(find.byType(FoldTile));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoPile), findsOneWidget);
      expect(find.byType(AssetTile), findsNWidgets(2));
    });

    testWidgets('it stays open when its first photo is deleted', (
      tester,
    ) async {
      final records = _beach(5);
      await pump(tester, records);
      await tester.tap(find.byType(PhotoPile));
      await tester.pumpAndSettle();
      await pump(tester, [...records]..removeAt(1));
      expect(find.byType(FoldTile), findsOneWidget);
      expect(find.byType(AssetTile), findsNWidgets(6));
    });

    testWidgets('holding takes it all; its circle picks it while selecting', (
      tester,
    ) async {
      await pump(tester, _beach(5));
      await tester.longPress(find.byType(PhotoPile));
      expect(tapped, ['hold 5']);

      await pump(tester, _beach(5), selecting: true);
      picked.value = {'b0', 'b1'};
      await tester.pump();
      expect(find.text('2 of 5'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pileToggle')));
      await tester.pump();
      expect(find.text('5 of 5'), findsOneWidget);
      expect(find.byType(PhotoPile), findsOneWidget, reason: 'not opened');
    });

    testWidgets('deep inside a long group, a button folds it back into view', (
      tester,
    ) async {
      await pump(tester, _beach(90));
      await tester.tap(find.byType(PhotoPile));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('closeGroup')), findsNothing);

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1500));
      await tester.pumpAndSettle();
      expect(find.byType(FoldTile), findsNothing);
      expect(find.text('Close Long Beach'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('closeGroup')));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoPile).hitTestable(), findsOneWidget);
      expect(find.byKey(const ValueKey('closeGroup')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}
