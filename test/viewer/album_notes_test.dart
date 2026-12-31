import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos_vault/l10n/app_localizations.dart';
import 'package:photos_vault/storage/note.dart';
import 'package:photos_vault/viewer/album_notes.dart';
import 'package:photos_vault/viewer/notes_screen.dart';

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

  final seeAll = find.byKey(const ValueKey('notesSeeAll'));

  testWidgets('three or fewer are all there; more leave a way to the rest', (
    tester,
  ) async {
    await pump(tester, _Book(3));
    expect(find.byType(NoteRow), findsNWidgets(3));
    expect(seeAll, findsNothing);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, _Book(8));
    expect(find.byType(NoteRow), findsNWidgets(3));
    expect(find.text('See All 8 Notes'), findsOneWidget);

    await tester.tap(seeAll);
    await tester.pumpAndSettle();
    expect(find.byType(NoteRow), findsNWidgets(8));
    expect(find.text('DECEMBER 2020'), findsOneWidget);
    expect(find.text('NOVEMBER 2020'), findsOneWidget);
  });

  testWidgets('search reads the whole note', (tester) async {
    await pump(tester, _Book(8));
    await tester.tap(seeAll);
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('notesSearch'));
    await tester.enterText(field, 'BODY 6');
    await tester.pump();
    expect(find.byType(NoteRow), findsOneWidget);
    expect(find.text('Note 6'), findsOneWidget);
    await tester.enterText(field, 'nowhere');
    await tester.pump();
    expect(find.text('No matching notes.'), findsOneWidget);
  });

  testWidgets('a swipe deletes only once confirmed, and the album follows', (
    tester,
  ) async {
    final book = _Book(8);
    await pump(tester, book);
    await tester.tap(seeAll);
    await tester.pumpAndSettle();
    Future<void> swipe(String answer) async {
      await tester.drag(find.text('Note 1'), const Offset(-350, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text(answer));
      await tester.pumpAndSettle();
    }

    await swipe('Cancel');
    expect(book.notes, hasLength(8));
    await swipe('Delete');
    expect(book.notes, hasLength(7));
    expect(find.text('Note 1'), findsNothing);

    Navigator.of(tester.element(find.byType(NotesScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.text('See All 7 Notes'), findsOneWidget);
    expect(find.text('Note 1'), findsNothing);
  });

  testWidgets('an old note edited comes to the top; a long one fits', (
    tester,
  ) async {
    final book = _Book(8);
    await pump(tester, book);
    await tester.tap(seeAll);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Note 5'));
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
      tester.widget<NoteRow>(find.byType(NoteRow).first).note.text,
      startsWith('Longest'),
    );
  });

  test('a title is the first line, or as many words of it as fit', () {
    expect(splitNote('Ring\n\nbought  here\nkeep'), (
      'Ring',
      'bought here keep',
    ));
    expect(splitNote('Locker 217'), ('Locker 217', ''));
    final (title, rest) = splitNote('one two three four five six ' * 4);
    expect(title.length, lessThanOrEqualTo(41));
    expect('${title.replaceAll('…', '')} $rest', startsWith('one two three'));
    expect(splitNote('字' * 60).$1, '${'字' * 40}…');
  });
}
