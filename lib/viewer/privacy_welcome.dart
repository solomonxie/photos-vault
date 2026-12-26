import 'package:flutter/cupertino.dart';
import 'package:url_launcher/url_launcher.dart';

import '../demo/demo_flag.dart';
import '../l10n/app_localizations.dart';
import '../storage/asset_record_store.dart';

const privacySeenKey = 'privacy_welcome_seen';
const _sourceHost = 'github.com/solomonxie/photos-vault';

Future<void> openSourceCode() async {
  try {
    await launchUrl(
      Uri.https('github.com', '/solomonxie/photos-vault'),
      mode: LaunchMode.externalApplication,
    );
  } catch (_) {}
}

/// Once per install; completes when the sheet is gone.
Future<void> offerPrivacyWelcome(
  BuildContext context,
  AssetRecordStore store,
) async {
  if (DemoFlag.active) return;
  try {
    if (await store.getAppState(privacySeenKey) != null) return;
    if (!context.mounted) return;
    await showPrivacyWelcome(context);
    await store.setAppState(privacySeenKey, '1');
  } catch (_) {
    // Never why the library doesn't load.
  }
}

Future<void> showPrivacyWelcome(BuildContext context) =>
    showCupertinoSheet<void>(
      context: context,
      showDragHandle: true,
      scrollableBuilder: (_, controller) =>
          PrivacyWelcomeSheet(controller: controller),
    );

class PrivacyWelcomeSheet extends StatelessWidget {
  const PrivacyWelcomeSheet({super.key, this.controller});

  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return CupertinoPageScaffold(
      backgroundColor: const Color(0xFF1C1C24),
      child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView(
                controller: controller,
                padding: const EdgeInsets.fromLTRB(22, 26, 22, 8),
                children: [
                  const Center(
                    child: _Badge(
                      CupertinoIcons.lock_fill,
                      CupertinoColors.systemGreen,
                      size: 56,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    l10n.privacyWelcomeTitle,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      height: 1.2,
                      color: CupertinoColors.white,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    l10n.privacyWelcomeSubtitle,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 13.5,
                      color: CupertinoColors.systemGrey,
                    ),
                  ),
                  const SizedBox(height: 20),
                  _Item(
                    CupertinoIcons.device_phone_portrait,
                    CupertinoColors.systemBlue,
                    l10n.privacyWelcomeDeviceTitle,
                    l10n.privacyWelcomeDeviceBody,
                  ),
                  _Item(
                    CupertinoIcons.cloud_fill,
                    CupertinoColors.systemPurple,
                    l10n.privacyWelcomeCloudTitle,
                    l10n.privacyWelcomeCloudBody,
                  ),
                  _Item(
                    CupertinoIcons.globe,
                    CupertinoColors.systemYellow,
                    l10n.privacyWelcomeMapsTitle,
                    l10n.privacyWelcomeMapsBody,
                  ),
                  _Item(
                    CupertinoIcons.chevron_left_slash_chevron_right,
                    CupertinoColors.systemGreen,
                    l10n.privacyWelcomeSourceTitle,
                    l10n.privacyWelcomeSourceBody,
                    link: true,
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 8, 22, 16),
              child: SizedBox(
                width: double.infinity,
                child: CupertinoButton.filled(
                  key: const ValueKey('privacyGotIt'),
                  borderRadius: const BorderRadius.all(Radius.circular(14)),
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(
                    l10n.privacyWelcomeButton,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: CupertinoColors.white,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.icon, this.color, {this.size = 30});

  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.18),
      borderRadius: BorderRadius.circular(size * 0.29),
    ),
    child: Icon(icon, size: size * 0.55, color: color),
  );
}

class _Item extends StatelessWidget {
  const _Item(
    this.icon,
    this.color,
    this.title,
    this.body, {
    this.link = false,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String body;
  final bool link;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Badge(icon, color),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: CupertinoColors.white,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                body,
                style: const TextStyle(
                  fontSize: 13.5,
                  height: 1.35,
                  color: CupertinoColors.systemGrey,
                ),
              ),
              if (link)
                CupertinoButton(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(0, 32),
                  alignment: Alignment.centerLeft,
                  onPressed: openSourceCode,
                  child: const Text(
                    _sourceHost,
                    style: TextStyle(fontSize: 13.5),
                  ),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}
