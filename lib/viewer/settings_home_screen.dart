import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';

import '../l10n/app_localizations.dart';
import '../upload/sync_job.dart';
import 'privacy_welcome.dart';

CupertinoListTile settingsRow({
  required IconData icon,
  required Color color,
  required String title,
  int? count,
  bool busy = false,
  VoidCallback? onTap,
}) {
  return CupertinoListTile(
    leading: Container(
      width: 29,
      height: 29,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Icon(icon, color: CupertinoColors.white, size: 17),
    ),
    title: Text(title),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (busy) ...[
          const CupertinoActivityIndicator(radius: 7),
          const SizedBox(width: 6),
        ],
        if (count != null)
          Text(
            '$count',
            style: const TextStyle(color: CupertinoColors.systemGrey),
          ),
        const SizedBox(width: 4),
        const Icon(
          CupertinoIcons.chevron_forward,
          size: 18,
          color: CupertinoColors.systemGrey2,
        ),
      ],
    ),
    onTap: onTap,
  );
}

enum BackupState { backedUp, uploading, paused, none }

class BackupStatus {
  const BackupStatus(this.state, [this.left = 0]);

  final BackupState state;
  final int left;

  @override
  bool operator ==(Object other) =>
      other is BackupStatus && other.state == state && other.left == left;

  @override
  int get hashCode => Object.hash(state, left);

  factory BackupStatus.of({
    required List<SyncJob> jobs,
    required bool paused,
    required bool? hasBucket,
  }) {
    if (hasBucket == false) return const BackupStatus(BackupState.none);
    final left = jobs
        .where(
          (j) =>
              j.kind == SyncJobKind.uploadOriginal &&
              (j.status == SyncJobStatus.pending ||
                  j.status == SyncJobStatus.running),
        )
        .length;
    if (left > 0) {
      return BackupStatus(
        paused ? BackupState.paused : BackupState.uploading,
        left,
      );
    }
    return const BackupStatus(BackupState.backedUp);
  }

  Color get color => switch (state) {
    BackupState.backedUp => CupertinoColors.systemGreen,
    BackupState.uploading => CupertinoColors.systemBlue,
    BackupState.paused => CupertinoColors.systemOrange,
    BackupState.none => CupertinoColors.systemRed,
  };

  String label(AppLocalizations l10n) => switch (state) {
    BackupState.backedUp => l10n.backupStatusDone,
    BackupState.uploading => l10n.backupStatusLeft(left),
    BackupState.paused => l10n.backupStatusPaused,
    BackupState.none => l10n.backupStatusNone,
  };

  String detail(AppLocalizations l10n) => switch (state) {
    BackupState.backedUp => l10n.backupStatusDoneBody,
    BackupState.uploading => l10n.backupStatusLeftBody(left),
    BackupState.paused => l10n.backupStatusPausedBody(left),
    BackupState.none => l10n.backupStatusNoneBody,
  };
}

class SettingsHomeScreen extends StatefulWidget {
  const SettingsHomeScreen({
    super.key,
    required this.status,
    required this.suggestionsLeft,
    required this.onCloud,
    required this.onSuggestions,
    required this.onLanguage,
    required this.onDeveloper,
    required this.onSafety,
    required this.removing,
    required this.onRemoveAll,
    required this.onDemoToggle,
    this.onDemoReset,
    required this.demoActive,
  });

  final ValueListenable<BackupStatus> status;
  final ValueListenable<int?> suggestionsLeft;
  final VoidCallback onCloud;
  final VoidCallback onSuggestions;
  final VoidCallback onLanguage;
  final VoidCallback onDeveloper;
  final VoidCallback onSafety;
  final ValueListenable<bool> removing;
  final VoidCallback onRemoveAll;
  final VoidCallback onDemoToggle;
  final VoidCallback? onDemoReset;
  final bool demoActive;

  @override
  State<SettingsHomeScreen> createState() => _SettingsHomeScreenState();
}

class _SettingsHomeScreenState extends State<SettingsHomeScreen> {
  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    const sectionDecoration = BoxDecoration(
      color: Color(0xFF2C2C2E),
      borderRadius: BorderRadius.all(Radius.circular(10)),
    );
    Widget section(String header, List<Widget> children) =>
        CupertinoListSection.insetGrouped(
          header: Text(header),
          backgroundColor: const Color(0xFF1C1C1E),
          decoration: sectionDecoration,
          children: children,
        );

    return CupertinoPageScaffold(
      backgroundColor: const Color(0xFF1C1C1E),
      child: CustomScrollView(
        slivers: [
          CupertinoSliverNavigationBar(
            largeTitle: Text(l10n.settingsHomeTitle),
          ),
          SliverToBoxAdapter(
            child: ValueListenableBuilder<BackupStatus>(
              valueListenable: widget.status,
              builder: (context, status, _) =>
                  _StatusCard(status: status, onTap: widget.onCloud),
            ),
          ),
          SliverToBoxAdapter(
            child: section(l10n.settingsGroupBackup, [
              ValueListenableBuilder<int?>(
                valueListenable: widget.suggestionsLeft,
                builder: (context, left, _) => settingsRow(
                  icon: CupertinoIcons.chart_pie_fill,
                  color: CupertinoColors.systemOrange,
                  title: l10n.collectionsStorageRow,
                  count: left,
                  busy: left != null,
                  onTap: widget.onSuggestions,
                ),
              ),
              settingsRow(
                icon: CupertinoIcons.archivebox_fill,
                color: CupertinoColors.systemTeal,
                title: l10n.collectionsCloudSettingsRow,
                onTap: widget.onCloud,
              ),
            ]),
          ),
          SliverToBoxAdapter(
            child: section(l10n.settingsGroupApp, [
              settingsRow(
                icon: CupertinoIcons.globe,
                color: CupertinoColors.systemBlue,
                title: l10n.collectionsLanguageRow,
                onTap: widget.onLanguage,
              ),
              settingsRow(
                icon: CupertinoIcons.hammer_fill,
                color: CupertinoColors.systemIndigo,
                title: l10n.collectionsDeveloperRow,
                onTap: widget.onDeveloper,
              ),
            ]),
          ),
          SliverToBoxAdapter(
            child: CupertinoListSection.insetGrouped(
              backgroundColor: const Color(0xFF1C1C1E),
              decoration: sectionDecoration,
              footer: Text(
                l10n.settingsOpenSourceFooter,
                style: const TextStyle(
                  fontSize: 13,
                  color: CupertinoColors.systemGrey,
                ),
              ),
              children: [
                settingsRow(
                  icon: CupertinoIcons.lock_fill,
                  color: CupertinoColors.systemGreen,
                  title: l10n.settingsPrivacyRow,
                  onTap: () => showPrivacyWelcome(context),
                ),
                settingsRow(
                  icon: CupertinoIcons.chevron_left_slash_chevron_right,
                  color: CupertinoColors.systemGrey,
                  title: l10n.settingsSourceCodeRow,
                  onTap: openSourceCode,
                ),
              ],
            ),
          ),
          SliverToBoxAdapter(child: SectionHeader(title: l10n.privacyHeading)),
          const SliverToBoxAdapter(child: PrivacyNote()),
          SliverToBoxAdapter(child: WhereCard(onTap: widget.onSafety)),
          SliverToBoxAdapter(
            child: ValueListenableBuilder<bool>(
              valueListenable: widget.removing,
              builder: (context, busy, _) => RemoveAllDataButton(
                busy: busy,
                onPressed: widget.onRemoveAll,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Center(
              child: CupertinoButton(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                minimumSize: Size.zero,
                onPressed: widget.onDemoToggle,
                child: Text(
                  widget.demoActive
                      ? l10n.demoModeExitRow
                      : l10n.demoModeEnterRow,
                  style: const TextStyle(color: CupertinoColors.systemGrey),
                ),
              ),
            ),
          ),
          if (widget.demoActive && widget.onDemoReset != null)
            SliverToBoxAdapter(
              child: Center(
                child: CupertinoButton(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  minimumSize: Size.zero,
                  onPressed: widget.onDemoReset,
                  child: Text(
                    l10n.settingsDemoResetRow,
                    style: const TextStyle(color: CupertinoColors.systemGrey),
                  ),
                ),
              ),
            ),
          const SliverToBoxAdapter(child: SizedBox(height: 40)),
        ],
      ),
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.status, required this.onTap});

  final BackupStatus status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return GestureDetector(
      key: const ValueKey('settingsStatusCard'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
        padding: const EdgeInsets.all(14),
        decoration: const BoxDecoration(
          color: Color(0xFF2C2C2E),
          borderRadius: BorderRadius.all(Radius.circular(10)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    status.label(l10n),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: status.color,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    status.detail(l10n),
                    style: const TextStyle(
                      fontSize: 13,
                      color: CupertinoColors.systemGrey,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              CupertinoIcons.chevron_right,
              size: 15,
              color: CupertinoColors.systemGrey2,
            ),
          ],
        ),
      ),
    );
  }
}

/// Last thing on the page, after everything configurable above it: what the
/// app does with your photos, said once and in full.
class PrivacyNote extends StatelessWidget {
  const PrivacyNote({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      padding: const EdgeInsets.all(16),
      decoration: const BoxDecoration(
        color: Color(0xFF2C2C2E),
        borderRadius: BorderRadius.all(Radius.circular(10)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n.privacyTitle,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.privacyBody,
            style: const TextStyle(
              fontSize: 13,
              height: 1.4,
              color: CupertinoColors.systemGrey,
            ),
          ),
        ],
      ),
    );
  }
}

/// Where Your Photos Are, as a card of its own under the privacy note:
/// the way to check every copy the note talks about.
class WhereCard extends StatelessWidget {
  const WhereCard({super.key, required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: CupertinoButton(
        key: const ValueKey('where-your-photos-are'),
        padding: const EdgeInsets.all(14),
        color: const Color(0xFF2C2C2E),
        borderRadius: const BorderRadius.all(Radius.circular(10)),
        onPressed: onTap,
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: CupertinoColors.systemGreen.withValues(alpha: 0.2),
                borderRadius: BorderRadius.circular(9),
              ),
              child: const Icon(
                CupertinoIcons.checkmark_shield_fill,
                size: 20,
                color: CupertinoColors.systemGreen,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.collectionsSafetyRow,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                      color: CupertinoColors.white,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    l10n.privacyCheckRow,
                    style: const TextStyle(
                      fontSize: 13,
                      color: CupertinoColors.systemGrey,
                    ),
                  ),
                ],
              ),
            ),
            const Icon(
              CupertinoIcons.chevron_right,
              size: 15,
              color: CupertinoColors.systemGrey2,
            ),
          ],
        ),
      ),
    );
  }
}

/// Remove All App Data, at the very foot of the page.
///
/// A bare red text button rather than a row in a list: it is not one of the
/// things the page offers, it is the way out of all of them, and giving it a
/// row would put it in reach of a thumb scrolling past.
class RemoveAllDataButton extends StatelessWidget {
  const RemoveAllDataButton({
    super.key,
    required this.busy,
    required this.onPressed,
  });

  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Padding(
      padding: const EdgeInsets.only(top: 24),
      child: Center(
        child: CupertinoButton(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          minimumSize: Size.zero,
          onPressed: busy ? null : onPressed,
          child: busy
              ? const CupertinoActivityIndicator(radius: 9)
              : Text(
                  l10n.settingsRemoveAllAppDataButton,
                  style: const TextStyle(color: CupertinoColors.systemRed),
                ),
        ),
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 32, 16, 8),
      child: Text(
        title,
        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 22),
      ),
    );
  }
}

/// Albums, People, Places — each a section of the page, not a subsection of
/// one. They used to sit under a "Collections" heading that named a category
/// nobody was looking for: you look for people, or for a place, and the
