import 'package:flutter/cupertino.dart';

import '../l10n/app_localizations.dart';
import '../storage/note.dart';
import 'notes_screen.dart';

/// An album's notes: the newest [_shown] under a heading, the rest on
/// [NotesScreen]. Tap one to read or edit it, + to add. The same for a hidden album (sealed [NoteBook]) and an
/// ordinary one.
class AlbumNotes extends StatefulWidget {
  const AlbumNotes({super.key, required this.book});

  final NoteBook book;

  @override
  State<AlbumNotes> createState() => _AlbumNotesState();
}

class _AlbumNotesState extends State<AlbumNotes> {
  static const _shown = 3;

  List<Note> _notes = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    // As [NotesScreen] lists them, by the date a row shows.
    final notes = [...await widget.book.list()]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (mounted) setState(() => _notes = notes);
  }

  Future<void> _edit([Note? note]) async {
    if (await editNote(context, widget.book, note)) await _load();
  }

  Future<void> _seeAll() async {
    await Navigator.of(context).push(
      CupertinoPageRoute<void>(builder: (_) => NotesScreen(book: widget.book)),
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 28, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  [
                    l10n.hiddenNotesTitle.toUpperCase(),
                    if (_notes.isNotEmpty) '${_notes.length}',
                  ].join('  '),
                  style: const TextStyle(
                    fontSize: 13,
                    letterSpacing: 0.4,
                    color: CupertinoColors.systemGrey,
                  ),
                ),
              ),
              CupertinoButton(
                key: const ValueKey('hiddenNoteAdd'),
                padding: EdgeInsets.zero,
                minimumSize: Size.zero,
                onPressed: _edit,
                child: const Icon(CupertinoIcons.add_circled, size: 22),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_notes.isEmpty)
            Text(
              l10n.hiddenNotesEmpty,
              style: const TextStyle(
                fontSize: 12,
                color: CupertinoColors.systemGrey,
              ),
            )
          else ...[
            for (final (i, note) in _notes.take(_shown).indexed)
              NoteRow(
                note: note,
                first: i == 0,
                last: i == _notes.length - 1,
                onTap: () => _edit(note),
              ),
            if (_notes.length > _shown)
              NoteRowFrame(
                key: const ValueKey('notesSeeAll'),
                first: false,
                last: true,
                onTap: _seeAll,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.notesSeeAll(_notes.length),
                        style: const TextStyle(
                          fontSize: 15,
                          color: CupertinoColors.activeBlue,
                        ),
                      ),
                    ),
                    const Icon(
                      CupertinoIcons.chevron_forward,
                      size: 16,
                      color: CupertinoColors.systemGrey,
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
