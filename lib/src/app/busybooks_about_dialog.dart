// Adapted from BusyMark's About dialog and informational identity (Apache-2.0).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../platform/app_platform.dart';
import 'app_metadata.dart';
import 'busybooks_design.dart';
import 'busybooks_dialogs.dart';
import 'busybooks_glyphs.dart';
import 'localization.dart';
import 'product_actions.dart';

const _websiteUrl = 'https://busystack.org';
const _repositoryUrl = 'https://github.com/busystack/busybooks';
const _licenseUrl = 'https://www.apache.org/licenses/LICENSE-2.0';
const _wikimediaPrivacyUrl =
    'https://foundation.wikimedia.org/wiki/Privacy_policy';

bool _addedReaderLicenses = false;

void _showLicenses(BuildContext context) {
  if (!_addedReaderLicenses) {
    LicenseRegistry.addLicense(() async* {
      for (final path in ['LICENSE', 'NOTICE']) {
        yield LicenseEntryWithLineBreaks([
          'BusyBooks',
        ], await rootBundle.loadString(path));
      }
      const fontLicenses = {
        'Material Icons': 'MaterialIcons-LICENSE.txt',
        'Yaru icons': 'Yaru-icons-LICENSE.txt',
        'Ubuntu fonts': 'Ubuntu-fonts-LICENSE.txt',
      };
      for (final entry in fontLicenses.entries) {
        yield LicenseEntryWithLineBreaks([
          entry.key,
        ], await rootBundle.loadString('assets/legal/${entry.value}'));
      }
      final manifest = await AssetManifest.loadFromAssetBundle(rootBundle);
      for (final path in manifest.listAssets()) {
        final parts = path.split('/');
        if (path.startsWith('assets/reader/vendor/') &&
            parts.last.startsWith('LICENSE')) {
          yield LicenseEntryWithLineBreaks([
            parts[3],
          ], await rootBundle.loadString(path));
        }
      }
    });
    _addedReaderLicenses = true;
  }
  showLicensePage(
    context: context,
    applicationName: context.l10n.appTitle,
    applicationVersion: busyBooksAppVersion,
  );
}

Future<void> showBusyBooksAboutDialog(BuildContext context) =>
    showBusyBooksModalDialog<void>(
      context,
      builder: (_) => const _BusyBooksAboutDialog(),
    );

Future<void> _showPrivacyPolicy(BuildContext context) async {
  final language = Localizations.localeOf(context).languageCode;
  final policy = await rootBundle.loadString(
    'assets/legal/privacy_${language == 'de' ? 'de' : 'en'}.txt',
  );
  if (!context.mounted) return;
  final l = context.l10n;
  await showBusyBooksModalDialog<void>(
    context,
    builder: (context) => BusyBooksDialogShell(
      title: l.aboutPrivacyPolicy,
      maxWidth: 560,
      header: BusyBooksDialogTitleBar(closeSemanticLabel: l.close),
      actions: [
        BusyBooksDialogButton(
          label: l.close,
          onPressed: () => Navigator.pop(context),
        ),
      ],
      children: [
        Text(policy.trim()),
        BusyBooksActionRow(
          title: l.aboutWikimediaPrivacy,
          trailing: const Icon(BusyBooksGlyphs.externalLink),
          onTap: () => unawaited(
            runAppAction(context, () async {
              await launchUrl(
                Uri.parse(_wikimediaPrivacyUrl),
                mode: LaunchMode.externalApplication,
              );
            }),
          ),
        ),
      ],
    ),
  );
}

class _BusyBooksAboutDialog extends StatelessWidget {
  const _BusyBooksAboutDialog();

  @override
  Widget build(BuildContext context) {
    final colors = BusyBooksSurfaceColors.of(context);
    final textTheme = Theme.of(context).textTheme;
    final l = context.l10n;
    Widget link(String title, String subtitle, IconData icon, String url) =>
        BusyBooksActionRow(
          title: title,
          subtitle: subtitle,
          leading: Icon(icon),
          trailing: const Icon(BusyBooksGlyphs.externalLink),
          onTap: () => unawaited(
            runAppAction(context, () async {
              await launchUrl(
                Uri.parse(url),
                mode: LaunchMode.externalApplication,
              );
            }),
          ),
        );
    return BusyBooksDialogShell(
      title: l.aboutBusyBooks,
      maxWidth: 420,
      actions: [
        if (isIPad)
          BusyBooksDialogButton(
            label: l.close,
            onPressed: () => Navigator.pop(context),
          ),
      ],
      header: BusyBooksDialogTitleBar(closeSemanticLabel: l.close),
      children: [
        BusyBooksDialogIdentity(
          title: l.appTitle,
          visual: Semantics(
            image: true,
            label: l.appTitle,
            child: ExcludeSemantics(
              child: Image.asset(
                'assets/branding/busybooks_logo.png',
                fit: BoxFit.contain,
              ),
            ),
          ),
        ),
        const SizedBox(height: BusyBooksSpacing.xs),
        Text(
          l.aboutTagline,
          textAlign: TextAlign.center,
          style: textTheme.bodyMedium?.copyWith(color: colors.mutedForeground),
        ),
        const SizedBox(height: BusyBooksSpacing.sm),
        const _AboutVersionTag(version: busyBooksAppVersion),
        BusyBooksGroupedList(
          title: l.aboutAppInformation,
          filled: true,
          children: [
            if (isIPad) ...[
              BusyBooksActionRow(
                title: l.aboutLicenseLabel,
                subtitle: l.aboutLicenseName,
                leading: const Icon(BusyBooksGlyphs.info),
                onTap: () => _showLicenses(context),
              ),
              BusyBooksActionRow(
                title: l.aboutPrivacyPolicy,
                leading: const Icon(BusyBooksGlyphs.info),
                onTap: () => unawaited(
                  runAppAction(context, () => _showPrivacyPolicy(context)),
                ),
              ),
            ] else
              link(
                l.aboutLicenseLabel,
                l.aboutLicenseName,
                BusyBooksGlyphs.info,
                _licenseUrl,
              ),
            link(
              l.aboutWebsite,
              _websiteUrl,
              BusyBooksGlyphs.home,
              _websiteUrl,
            ),
          ],
        ),
        BusyBooksGroupedList(
          title: l.aboutSourceCode,
          filled: true,
          children: [
            link(
              'busybooks · $busyBooksAppVersion',
              _repositoryUrl,
              BusyBooksGlyphs.code,
              _repositoryUrl,
            ),
          ],
        ),
      ],
    );
  }
}

class _AboutVersionTag extends StatelessWidget {
  const _AboutVersionTag({required this.version});

  final String version;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Center(
      child: DecoratedBox(
        key: const ValueKey('about-version-tag'),
        decoration: BoxDecoration(
          color: colorScheme.primary,
          borderRadius: BorderRadius.circular(BusyBooksRadius.pill),
          border: Border.all(color: colorScheme.primary),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: BusyBooksSpacing.md,
            vertical: BusyBooksSpacing.xs,
          ),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              version,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelMedium?.copyWith(
                color: colorScheme.onPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
