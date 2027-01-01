import 'package:flutter/cupertino.dart';
import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';
import '../storage/note.dart';
import 'link_text.dart';
import 'note_editor.dart';

/// Notes of one month, or of everything older under one [label].
typedef NoteGroup = ({String key, String label, List<Note> notes});

/// [notes], newest first, by month for the newest [months] that have any,
/// then by year, so the headings stay few however long the album is kept.
List<NoteGroup> groupNotes(
  List<Note> notes, {
  required DateTime now,
  required String Function(int year) earlierIn,
  int months = 4,
}) {
  final groups = <NoteGroup>[];
  for (final note in notes) {
    final at = note.updatedAt;
    final month = '${at.year}-${at.month}';
    if (groups.isNotEmpty && groups.last.key == month) {
      groups.last.notes.add(note);
      continue;
    }
    if (groups.length < months) {
      final format = at.year == now.year
          ? DateFormat.MMMM()
          : DateFormat.yMMMM();
      groups.add((key: month, label: format.format(at), notes: [note]));
      continue;
    }
    final year = '${at.year}';
    if (groups.last.key == year) {
      groups.last.notes.add(note);
      continue;
    }
    final split = groups.any((g) => g.key.startsWith('$year-'));
    groups.add((
      key: year,
      label: split ? earlierIn(at.year) : year,
      notes: [note],
    ));
  }
  return groups;
}

/// An album's notes under a heading, by month: the newest open, older ones
/// folded to a line that opens in place. Tap a note to read or edit it, +
/// to add. The same for a hidden album (sealed [NoteBook]) and an ordinary
/// one.
class AlbumNotes extends StatefulWidget {
  const AlbumNotes({super.key, required this.book});

  final NoteBook book;

  @override
  State<AlbumNotes> createState() => _AlbumNotesState();
}

class _AlbumNotesState extends State<AlbumNotes> {
  /// Months open by themselves until this many notes show, so the first
  /// days of a month aren't a list of one.
  static const _openAtLeast = 8;

  /// Fewer than this are seen at a glance.
  static const _searchFrom = 6;

  final _query = TextEditingController();
  List<Note> _notes = const [];
  List<NoteGroup> _groups = const [];
  final _open = <String, bool>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final notes = [...await widget.book.list()]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    if (!mounted) return;
    setState(() {
      _notes = notes;
      _arrange();
      var showing = 0;
      for (final (i, g) in _groups.indexed) {
        if (i > 0 && showing >= _openAtLeast) break;
        // One the user folded stays folded.
        _open.putIfAbsent(g.key, () => true);
        showing += g.notes.length;
      }
    });
  }

  String get _wanted => _query.text.trim().toLowerCase();

  void _arrange() {
    final wanted = _wanted;
    final l10n = AppLocalizations.of(context)!;
    _groups = groupNotes(
      [
        for (final n in _notes)
          if (n.text.toLowerCase().contains(wanted)) n,
      ],
      now: DateTime.now(),
      earlierIn: (year) => l10n.notesEarlierIn('$year'),
    );
  }

  Future<void> _edit([Note? note]) async {
    if (await editNote(context, widget.book, note)) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final searching = _wanted.isNotEmpty;
    const grey = TextStyle(fontSize: 12, color: CupertinoColors.systemGrey);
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
          if (_notes.isEmpty) Text(l10n.hiddenNotesEmpty, style: grey),
          if (searching || _notes.length >= _searchFrom)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: CupertinoSearchTextField(
                key: const ValueKey('notesSearch'),
                controller: _query,
                autocorrect: false,
                placeholder: l10n.notesSearch,
                onChanged: (_) => setState(_arrange),
              ),
            ),
          if (searching && _groups.isEmpty)
            Text(l10n.notesNoResults, style: grey),
          for (final g in _groups) ...[
            _MonthRow(
              group: g,
              // A match is never behind a fold.
              open: searching || (_open[g.key] ?? false),
              onTap: searching
                  ? null
                  : () =>
                        setState(() => _open[g.key] = !(_open[g.key] ?? false)),
            ),
            if (searching || (_open[g.key] ?? false))
              for (final note in g.notes)
                NoteCard(
                  key: ValueKey('note:${note.id}'),
                  note: note,
                  onTap: () => _edit(note),
                ),
          ],
        ],
      ),
    );
  }
}

class _MonthRow extends StatelessWidget {
  const _MonthRow({
    required this.group,
    required this.open,
    required this.onTap,
  });

  final NoteGroup group;
  final bool open;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: onTap != null,
    expanded: open,
    child: GestureDetector(
      key: ValueKey('noteMonth:${group.key}'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        height: 44,
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: Color(0xFF2C2C2E), width: 0.5)),
        ),
        child: Row(
          children: [
            Text(
              group.label,
              style: const TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w600,
                color: CupertinoColors.white,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '${group.notes.length}',
                style: const TextStyle(
                  fontSize: 14,
                  color: CupertinoColors.systemGrey,
                ),
              ),
            ),
            if (onTap != null)
              Icon(
                open
                    ? CupertinoIcons.chevron_down
                    : CupertinoIcons.chevron_forward,
                size: 16,
                color: CupertinoColors.systemGrey,
              ),
          ],
        ),
      ),
    ),
  );
}

/// A note's text, up to six lines with its links tappable, and its date.
class NoteCard extends StatelessWidget {
  const NoteCard({super.key, required this.note, required this.onTap});

  final Note note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF2C2C2E),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinkText(
            note.text,
            maxLines: 6,
            style: const TextStyle(fontSize: 15, color: CupertinoColors.white),
          ),
          const SizedBox(height: 6),
          Text(
            DateFormat.yMMMd().add_jm().format(note.updatedAt),
            style: const TextStyle(
              fontSize: 12,
              color: CupertinoColors.systemGrey,
            ),
          ),
        ],
      ),
    ),
  );
}
