import 'package:flutter/cupertino.dart';
import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';
import '../storage/note.dart';
import 'link_text.dart';

const _card = Color(0xFF2C2C2E);

/// Every note of one album, newest first by month, searchable. Behind a
/// code when the album is: it is pushed over the private album, which takes
/// everything above the library with it when the app is left.
class NotesScreen extends StatefulWidget {
  const NotesScreen({super.key, required this.book});

  final NoteBook book;

  @override
  State<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends State<NotesScreen> {
  final _query = TextEditingController();
  List<Note> _all = const [];

  /// Month headings (String) and notes, as listed.
  List<Object> _rows = const [];
  bool _loaded = false;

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
      _all = notes;
      _loaded = true;
      _arrange();
    });
  }

  void _arrange() {
    final wanted = _query.text.trim().toLowerCase();
    final rows = <Object>[];
    String? month;
    for (final note in _all) {
      if (!note.text.toLowerCase().contains(wanted)) continue;
      final at = note.updatedAt;
      final its =
          (at.year == DateTime.now().year
                  ? DateFormat.MMMM()
                  : DateFormat.yMMMM())
              .format(at);
      if (its != month) rows.add(month = its);
      rows.add(note);
    }
    _rows = rows;
  }

  Future<void> _edit([Note? note]) async {
    if (await editNote(context, widget.book, note)) await _load();
  }

  Future<bool> _confirmDelete() async {
    final l10n = AppLocalizations.of(context)!;
    return await showCupertinoDialog<bool>(
          context: context,
          builder: (dialog) => CupertinoAlertDialog(
            title: Text(l10n.notesDeleteTitle),
            content: Text(l10n.notesDeleteBody),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.of(dialog).pop(false),
                child: Text(l10n.actionCancel),
              ),
              CupertinoDialogAction(
                isDestructiveAction: true,
                onPressed: () => Navigator.of(dialog).pop(true),
                child: Text(l10n.actionDelete),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _delete(Note note) async {
    // A dismissed row has to leave the tree at once.
    setState(() {
      _all = [
        for (final n in _all)
          if (n.id != note.id) n,
      ];
      _arrange();
    });
    await widget.book.delete(note.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: Text(l10n.hiddenNotesTitle),
        trailing: CupertinoButton(
          key: const ValueKey('notesAdd'),
          padding: EdgeInsets.zero,
          minimumSize: Size.zero,
          onPressed: _edit,
          child: const Icon(CupertinoIcons.add_circled, size: 22),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
              child: CupertinoSearchTextField(
                key: const ValueKey('notesSearch'),
                controller: _query,
                autocorrect: false,
                placeholder: l10n.notesSearch,
                onChanged: (_) => setState(_arrange),
              ),
            ),
            Expanded(
              child: _rows.isEmpty && _loaded
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text(
                          _all.isEmpty
                              ? l10n.hiddenNotesEmpty
                              : l10n.notesNoResults,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: CupertinoColors.systemGrey,
                          ),
                        ),
                      ),
                    )
                  : ListView.builder(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: EdgeInsets.fromLTRB(
                        20,
                        0,
                        20,
                        24 + MediaQuery.paddingOf(context).bottom,
                      ),
                      itemCount: _rows.length,
                      itemBuilder: (_, i) => _row(i),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(int i) {
    final row = _rows[i];
    if (row is! Note) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 18, 16, 7),
        child: Text(
          (row as String).toUpperCase(),
          style: const TextStyle(
            fontSize: 13,
            letterSpacing: 0.4,
            color: CupertinoColors.systemGrey,
          ),
        ),
      );
    }
    return Dismissible(
      key: ValueKey('note:${row.id}'),
      direction: DismissDirection.endToStart,
      confirmDismiss: (_) => _confirmDelete(),
      onDismissed: (_) => _delete(row),
      background: Container(
        color: CupertinoColors.systemRed,
        alignment: AlignmentDirectional.centerEnd,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: const Icon(CupertinoIcons.delete, color: CupertinoColors.white),
      ),
      child: NoteRow(
        note: row,
        first: _rows[i - 1] is String,
        last: i == _rows.length - 1 || _rows[i + 1] is String,
        onTap: () => _edit(row),
      ),
    );
  }
}

/// A note's first line, and the start of the rest on one line. A long
/// single line is cut at a word and runs on.
(String, String) splitNote(String text) {
  final trimmed = text.trim();
  final cut = trimmed.indexOf('\n');
  final line = cut < 0 ? trimmed : trimmed.substring(0, cut).trimRight();
  final rest = cut < 0 ? '' : trimmed.substring(cut);
  String flat(String s) => s
      .substring(0, s.length < 200 ? s.length : 200)
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  const most = 40;
  if (line.characters.length <= most) return (line, flat(rest));
  final start = line.characters.take(most).string;
  final space = start.lastIndexOf(' ');
  final title = space > 0 ? start.substring(0, space) : start;
  return ('$title…', flat('${line.substring(title.length)} $rest'));
}

/// A note in two lines: its title, then its date and how it goes on.
class NoteRow extends StatelessWidget {
  const NoteRow({
    super.key,
    required this.note,
    required this.first,
    required this.last,
    required this.onTap,
  });

  final Note note;
  final bool first;
  final bool last;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (title, rest) = splitNote(note.text);
    return NoteRowFrame(
      first: first,
      last: last,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: CupertinoColors.white,
            ),
          ),
          const SizedBox(height: 2),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: DateFormat.MMMd().format(note.updatedAt),
                  style: const TextStyle(color: Color(0xFFC7C7CC)),
                ),
                if (rest.isNotEmpty) TextSpan(text: '  $rest'),
              ],
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13,
              color: CupertinoColors.systemGrey,
            ),
          ),
        ],
      ),
    );
  }
}

/// One row of a rounded list, with a hairline above all but the [first].
class NoteRowFrame extends StatelessWidget {
  const NoteRowFrame({
    super.key,
    required this.first,
    required this.last,
    required this.onTap,
    required this.child,
  });

  final bool first;
  final bool last;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.vertical(
          top: first ? const Radius.circular(10) : Radius.zero,
          bottom: last ? const Radius.circular(10) : Radius.zero,
        ),
      ),
      child: Column(
        children: [
          if (!first)
            const Padding(
              padding: EdgeInsetsDirectional.only(start: 14),
              child: SizedBox(
                width: double.infinity,
                height: 0.5,
                child: ColoredBox(color: Color(0xFF48484A)),
              ),
            ),
          Container(
            width: double.infinity,
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            alignment: AlignmentDirectional.centerStart,
            child: child,
          ),
        ],
      ),
    ),
  );
}

/// Add with no [note]; read, edit or delete with one. Whether [book]
/// changed.
Future<bool> editNote(BuildContext context, NoteBook book, [Note? note]) async {
  final l10n = AppLocalizations.of(context)!;
  final controller = TextEditingController(text: note?.text ?? '');
  final action = await showCupertinoModalPopup<String>(
    context: context,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
      ),
      child: Container(
        constraints: BoxConstraints(
          maxHeight:
              MediaQuery.sizeOf(sheetContext).height -
              MediaQuery.viewInsetsOf(sheetContext).bottom -
              MediaQuery.viewPaddingOf(sheetContext).top -
              12,
        ),
        decoration: const BoxDecoration(
          color: Color(0xFF1C1C1E),
          borderRadius: BorderRadius.vertical(top: Radius.circular(14)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    CupertinoButton(
                      padding: EdgeInsets.zero,
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      child: Text(l10n.actionCancel),
                    ),
                    Expanded(
                      child: Text(
                        note == null
                            ? l10n.hiddenNotesAdd
                            : l10n.hiddenNotesEdit,
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: CupertinoColors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    CupertinoButton(
                      padding: EdgeInsets.zero,
                      onPressed: () => Navigator.of(sheetContext).pop('save'),
                      child: Text(l10n.settingsSaveButton),
                    ),
                  ],
                ),
                Flexible(
                  child: CupertinoTextField(
                    key: const ValueKey('hiddenNoteField'),
                    controller: controller,
                    // An existing one opens to be read.
                    autofocus: note == null,
                    minLines: 4,
                    maxLines: null,
                    placeholder: l10n.hiddenNotesPlaceholder,
                  ),
                ),
                if (note != null && linksIn(note.text).isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 96),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(top: 8),
                      child: LinkList(note.text),
                    ),
                  ),
                if (note != null)
                  CupertinoButton(
                    onPressed: () => Navigator.of(sheetContext).pop('delete'),
                    child: Text(
                      l10n.actionDelete,
                      style: const TextStyle(color: CupertinoColors.systemRed),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  final text = controller.text.trim();
  controller.dispose();
  if (action == 'save' && text.isNotEmpty) {
    await book.save(text, existing: note);
  } else if (action == 'delete' && note != null) {
    await book.delete(note.id);
  } else {
    return false;
  }
  return true;
}
