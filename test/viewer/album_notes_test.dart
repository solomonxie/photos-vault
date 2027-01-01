import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/l10n/app_localizations.dart';
import 'package:photos_vault/storage/note.dart';
import 'package:photos_vault/viewer/album_notes.dart';

class _Book implements NoteBook {
  _Book(int count) {
    for (var i = 0; i < count; i++) {
      final at = DateTime(2020, 12, 28).subtract(Duration(days: i * 10));
      notes.add(
        Note(id: '$i', text: 'Note $i\nbody $i', createdAt: at, updatedAt: at),
      );
    }
  }

  final notes = <Note>[];

  @override
  Future<List<Note>> list() async => [...notes];

  @override
  Future<Note> save(String text, {Note? existing}) async {
    final now = DateTime.now();
    final note = Note(
      id: existing?.id ?? 'new',
      text: text,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );
    notes
      ..removeWhere((n) => n.id == note.id)
      ..add(note);
    return note;
  }

  @override
  Future<void> delete(String id) async => notes.removeWhere((n) => n.id == id);
}

void main() {
  Future<void> pump(WidgetTester tester, NoteBook book) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      CupertinoApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: CupertinoPageScaffold(
          child: ListView(children: [AlbumNotes(book: book)]),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('recent months are open and older ones open in place', (
    tester,
  ) async {
    // Three a month, back from Dec 28, 2020.
    await pump(tester, _Book(24));
    expect(find.text('December 2020'), findsOneWidget);
    expect(find.text('November 2020'), findsOneWidget);
    expect(find.text('Earlier in 2020'), findsOneWidget);
    // Opened until eight or more show.
    expect(find.byType(NoteCard), findsNWidgets(9));

    await tester.tap(find.byKey(const ValueKey('noteMonth:2020-12')));
    await tester.pump();
    expect(find.byType(NoteCard), findsNWidgets(6));

    final september = find.byKey(const ValueKey('noteMonth:2020-9'));
    await tester.ensureVisible(september);
    await tester.tap(september);
    await tester.pump();
    expect(find.byType(NoteCard).evaluate().length, greaterThan(6));
  });

  testWidgets('a few notes need no search', (tester) async {
    await pump(tester, _Book(3));
    expect(find.byType(NoteCard), findsNWidgets(3));
    expect(find.byKey(const ValueKey('notesSearch')), findsNothing);
  });

  testWidgets('search reads whole notes, in folded months too', (tester) async {
    await pump(tester, _Book(24));
    final field = find.byKey(const ValueKey('notesSearch'));
    await tester.enterText(field, 'BODY 20');
    await tester.pump();
    expect(find.byType(NoteCard), findsOneWidget);
    await tester.enterText(field, 'nowhere');
    await tester.pump();
    expect(find.text('No matching notes.'), findsOneWidget);
  });

  testWidgets('an old note edited comes to the top; a long one fits', (
    tester,
  ) async {
    await pump(tester, _Book(8));
    await tester.tap(find.textContaining('Note 5'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('hiddenNoteField')),
      'Longest\n${'and on\n' * 200}',
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NoteCard>(find.byType(NoteCard).first).note.text,
      startsWith('Longest'),
    );
  });

  test('past four months, notes are grouped by year', () {
    final groups = groupNotes(
      [
        for (var i = 0; i < 20; i++)
          Note(
            id: '$i',
            text: '$i',
            createdAt: DateTime(2026, 8 - i, 5),
            updatedAt: DateTime(2026, 8 - i, 5),
          ),
      ],
      now: DateTime(2026, 9),
      earlierIn: (y) => 'Earlier in $y',
    );
    expect(groups.map((g) => g.label), [
      'August',
      'July',
      'June',
      'May',
      'Earlier in 2026',
      '2025',
    ]);
    expect(groups.expand((g) => g.notes), hasLength(20));
  });
}
