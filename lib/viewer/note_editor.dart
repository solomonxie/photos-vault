import 'package:flutter/cupertino.dart';

import '../l10n/app_localizations.dart';
import '../storage/note.dart';
import 'link_text.dart';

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
