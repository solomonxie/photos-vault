import 'dart:ui' show ImageFilter;

import 'package:flutter/cupertino.dart';

import '../l10n/app_localizations.dart';

class SelectionItem {
  const SelectionItem(this.label, this.onPressed, {this.key, this.icon});

  final String label;
  final VoidCallback onPressed;
  final Key? key;
  final IconData? icon;
}

class SelectionSubmenu {
  const SelectionSubmenu(this.label, this.icon, this.items, {this.key});

  final String label;
  final IconData icon;
  final List<SelectionItem> items;
  final Key? key;
}

/// What More opens: [top] as an icon row, [page] for what only this screen
/// can do, [submenus] for the rarer edits, [rest] as plain rows.
class SelectionMenu {
  const SelectionMenu({
    this.top = const [],
    this.page = const [],
    this.submenus = const [],
    this.rest = const [],
  });

  final List<SelectionItem> top;
  final List<SelectionItem> page;
  final List<SelectionSubmenu> submenus;
  final List<SelectionItem> rest;
}

/// The bar every select mode shows: Hide · Delete · More. What
/// only one screen can do goes in [more], first; the sheet is the one place
/// the screens differ.
class SelectionBar extends StatelessWidget {
  const SelectionBar({
    super.key,
    required this.keyPrefix,
    required this.count,
    required this.onHide,
    required this.onDelete,
    required this.menu,
    this.hint,
  });

  final String keyPrefix;
  final int count;
  final VoidCallback onHide;
  final VoidCallback onDelete;
  final SelectionMenu menu;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    Widget action(
      String id,
      IconData icon,
      String label,
      VoidCallback on, {
      Color? color,
    }) => Expanded(
      child: CupertinoButton(
        key: ValueKey('$keyPrefix${id}Selected'),
        padding: const EdgeInsets.symmetric(vertical: 8),
        onPressed: count == 0 ? null : on,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 24, color: count == 0 ? null : color),
            const SizedBox(height: 3),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: count == 0 ? null : color),
            ),
          ],
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: CupertinoColors.systemBackground.resolveFrom(context),
        border: Border(
          top: BorderSide(
            color: CupertinoColors.separator.resolveFrom(context),
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  count == 0 && hint != null
                      ? hint!
                      : l10n.selectionTitle(count),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
            Row(
              children: [
                action(
                  'Hide',
                  CupertinoIcons.eye_slash,
                  l10n.libraryHide,
                  onHide,
                ),
                action(
                  'Delete',
                  CupertinoIcons.trash,
                  l10n.selectionDelete,
                  onDelete,
                  color: CupertinoColors.systemRed,
                ),
                action(
                  'More',
                  CupertinoIcons.ellipsis_circle,
                  l10n.selectionMore,
                  () => _showMore(context, l10n),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showMore(BuildContext context, AppLocalizations l10n) {
    showCupertinoModalPopup<void>(
      context: context,
      barrierColor: const Color(0x33000000),
      builder: (sheet) => SafeArea(
        child: Align(
          alignment: Alignment.bottomRight,
          child: Padding(
            padding: const EdgeInsets.only(right: 10, bottom: 96),
            child: _MoreMenu(
              menu: menu,
              close: () => Navigator.of(sheet).pop(),
            ),
          ),
        ),
      ),
    );
  }
}

class _MoreMenu extends StatefulWidget {
  const _MoreMenu({required this.menu, required this.close});

  final SelectionMenu menu;
  final VoidCallback close;

  @override
  State<_MoreMenu> createState() => _MoreMenuState();
}

class _MoreMenuState extends State<_MoreMenu> {
  SelectionSubmenu? _open;

  void _run(SelectionItem item) {
    widget.close();
    item.onPressed();
  }

  Widget _row(
    IconData? icon,
    String label,
    VoidCallback onTap, {
    Key? key,
    bool chevron = false,
  }) => CupertinoButton(
    key: key,
    minimumSize: Size.zero,
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
    onPressed: onTap,
    child: Row(
      children: [
        SizedBox(
          width: 22,
          child: icon == null
              ? null
              : Icon(icon, size: 19, color: CupertinoColors.white),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontSize: 16, color: CupertinoColors.white),
          ),
        ),
        if (chevron)
          const Icon(
            CupertinoIcons.chevron_right,
            size: 14,
            color: CupertinoColors.systemGrey,
          ),
      ],
    ),
  );

  Widget _divider() => Container(height: 0.5, color: const Color(0x22FFFFFF));

  List<Widget> _items(List<SelectionItem> items) => [
    for (final item in items) ...[
      _row(item.icon, item.label, () => _run(item), key: item.key),
      _divider(),
    ],
  ];

  @override
  Widget build(BuildContext context) {
    final menu = widget.menu;
    final open = _open;
    final children = <Widget>[];
    if (open != null) {
      children
        ..add(
          _row(
            CupertinoIcons.chevron_left,
            open.label,
            () => setState(() => _open = null),
          ),
        )
        ..add(_divider())
        ..addAll(_items(open.items));
    } else {
      if (menu.top.isNotEmpty) {
        children
          ..add(
            Row(
              children: [
                for (final item in menu.top)
                  Expanded(
                    child: CupertinoButton(
                      key: item.key,
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(
                        vertical: 12,
                        horizontal: 2,
                      ),
                      onPressed: () => _run(item),
                      child: Column(
                        children: [
                          Icon(
                            item.icon,
                            size: 24,
                            color: CupertinoColors.white,
                          ),
                          const SizedBox(height: 5),
                          Text(
                            item.label,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 11,
                              color: CupertinoColors.white,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          )
          ..add(_divider());
      }
      children.addAll(_items(menu.page));
      for (final sub in menu.submenus) {
        children
          ..add(
            _row(
              sub.icon,
              sub.label,
              () => setState(() => _open = sub),
              key: sub.key,
              chevron: true,
            ),
          )
          ..add(_divider());
      }
      children.addAll(_items(menu.rest));
    }
    if (children.isNotEmpty) children.removeLast();
    return ClipRRect(
      borderRadius: BorderRadius.circular(22),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: Container(
          width: 244,
          color: const Color(0xE62A2A2C),
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      ),
    );
  }
}
