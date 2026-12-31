import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../book_workspace/application/book_presentation.dart';
import '../platform/app_platform.dart';
import '../reading/application/reader_controller.dart';
import '../reading/presentation/appearance_panel.dart';
import '../search/book_search_session.dart';
import '../search/book_search_widgets.dart';
import 'app_navigation.dart';
import 'app_settings.dart';
import 'busybooks_design.dart';
import 'busybooks_glyphs.dart';
import 'busybooks_main_menu.dart';
import 'linux/linux_header_style.dart';
import 'linux/linux_page_frame.dart';
import 'keyboard_shortcuts_settings.dart';
import 'localization.dart';
import 'product_actions.dart';
import 'settings_page.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({
    super.key,
    this.initialPage = SettingsPage.general,
    this.bookPreferences = false,
  });
  final SettingsPage initialPage;
  final bool bookPreferences;
  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

String settingsPageLabel(BuildContext context, SettingsPage page) =>
    switch (page) {
      SettingsPage.general => context.l10n.general,
      SettingsPage.reading => context.l10n.reading,
      SettingsPage.accessibility => context.l10n.accessibility,
      SettingsPage.shortcuts => context.l10n.keyboardShortcuts,
      SettingsPage.data => context.l10n.data,
    };
IconData _settingsPageIcon(SettingsPage page) => switch (page) {
  SettingsPage.general => BusyBooksGlyphs.settings,
  SettingsPage.reading => BusyBooksGlyphs.font,
  SettingsPage.accessibility => BusyBooksGlyphs.info,
  SettingsPage.shortcuts => BusyBooksGlyphs.keyboard,
  SettingsPage.data => BusyBooksGlyphs.save,
};

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  List<SettingsPage> get _pages => hasDesktopHost
      ? SettingsPage.values
      : const [
          SettingsPage.general,
          SettingsPage.reading,
          SettingsPage.accessibility,
          SettingsPage.data,
        ];
  late SettingsPage _page = _pages.contains(widget.initialPage)
      ? widget.initialPage
      : SettingsPage.general;
  late bool _bookPreferences = widget.bookPreferences;
  @override
  Widget build(BuildContext context) {
    final l = context.l10n,
        settings = ref.watch(appSettingsControllerProvider),
        controller = ref.read(appSettingsControllerProvider.notifier),
        colors = BusyBooksSurfaceColors.of(context),
        search = hasDesktopHost
            ? ref.watch(bookSearchSessionProvider)
            : const BookSearchState();
    final wide =
        MediaQuery.sizeOf(context).width >=
        BusyBooksSizes.settingsSidebarBreakpoint;
    final renderer = hasDesktopHost
            ? ref.watch(readerControllerProvider)
            : null,
        returnTo = ref
            .read(appRouterProvider)
            .routeInformationProvider
            .value
            .uri
            .queryParameters['returnTo'];
    final currentBook =
        renderer != null &&
            renderer.bookId != null &&
            bookIdForRoute(safeSettingsReturnTarget(returnTo)) ==
                renderer.bookId
        ? ref.read(readerControllerProvider.notifier).book
        : null;
    final body = switch (_page) {
      SettingsPage.reading => AppearancePanel(
        defaults: !_bookPreferences || currentBook == null,
        scopeControl: currentBook == null
            ? null
            : BusyBooksComboRow<bool>(
                title: l.reading,
                values: const [false, true],
                selected: _bookPreferences,
                labelFor: (value) =>
                    value ? currentBook.title : l.readingDefaults,
                onSelected: (value) => setState(() => _bookPreferences = value),
              ),
      ),
      SettingsPage.shortcuts => const KeyboardShortcutsSettings(),
      SettingsPage.data => ListView(
        padding: BusyBooksInsets.settingsPage,
        children: [
          BusyBooksGroupedList(
            title: l.backupAndRestore,
            description: l.backupHelp,
            filled: true,
            children: [
              BusyBooksActionRow(
                title: l.backup,
                leading: const Icon(BusyBooksGlyphs.save),
                onTap: () => backupReadingData(context),
              ),
              BusyBooksActionRow(
                title: l.restore,
                leading: const Icon(BusyBooksGlyphs.documentOpen),
                onTap: () => backupReadingData(context, restore: true),
              ),
            ],
          ),
        ],
      ),
      SettingsPage.accessibility => ListView(
        padding: BusyBooksInsets.settingsPage,
        children: [
          BusyBooksGroupedList(
            title: l.accessibility,
            filled: true,
            children: [
              BusyBooksActionRow(
                title: l.reducedMotion,
                subtitle:
                    '${l.systemControlled} · ${MediaQuery.disableAnimationsOf(context) ? l.motionReduced : l.motionEnabled}',
              ),
            ],
          ),
        ],
      ),
      SettingsPage.general => ListView(
        padding: BusyBooksInsets.settingsPage,
        children: [
          BusyBooksGroupedList(
            title: l.general,
            filled: true,
            children: [
              BusyBooksComboRow<String>(
                title: l.theme,
                values: const ['system', 'light', 'dark'],
                selected: settings.data['theme'] as String,
                labelFor: (value) => switch (value) {
                  'light' => l.light,
                  'dark' => l.dark,
                  _ => l.system,
                },
                onSelected: (value) => runAppAction(
                  context,
                  () => controller.update({'theme': value}),
                ),
              ),
              BusyBooksComboRow<String>(
                title: l.appLanguage,
                values: const ['system', 'en', 'de'],
                selected: settings.data['locale'] as String? ?? 'system',
                labelFor: (value) => value == 'system'
                    ? l.system
                    : value == 'de'
                    ? 'Deutsch'
                    : 'English',
                onSelected: (value) => runAppAction(
                  context,
                  () => controller.update({
                    'locale': value == 'system' ? null : value,
                  }),
                ),
              ),
            ],
          ),
        ],
      ),
    };
    void back() {
      final uri = ref
          .read(appRouterProvider)
          .routeInformationProvider
          .value
          .uri;
      context.go(safeSettingsReturnTarget(uri.queryParameters['returnTo']));
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) back();
      },
      child: Scaffold(
        backgroundColor: colors.view,
        body: LinuxPageFrame(
          sidebarAvailable: wide || search.active,
          sidebarExpanded: true,
          sidebarOverlay: !wide,
          onSidebarDismiss: search.active
              ? () => ref.read(bookSearchSessionProvider.notifier).close()
              : null,
          sidebarHeader: const BusyBooksLinuxBrandHeader(),
          sidebarBody: BookSearchSidebarHost(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                BusyBooksSidebarPanelHeader(title: l.settings),
                Expanded(
                  child: BusyBooksSidebarNavigation(
                    children: [
                      for (final page in _pages)
                        BusyBooksSidebarNavigationTile(
                          selected: _page == page,
                          leading: Icon(_settingsPageIcon(page)),
                          title: Text(settingsPageLabel(context, page)),
                          onTap: () => setState(() => _page = page),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          header: BusyBooksLinuxHeaderLayout(
            leading: BusyBooksLinuxHeaderControlGroup(
              children: [
                BusyBooksHeaderIconButton(
                  tooltip: l.back,
                  icon: BusyBooksGlyphs.back,
                  onPressed: back,
                ),
              ],
            ),
            centerAllocation: search.active
                ? BusyBooksLinuxHeaderCenterAllocation.fillBetweenControls
                : BusyBooksLinuxHeaderCenterAllocation.centeredBetweenControls,
            title: search.active
                ? const BookSearchHeaderField()
                : BusyBooksLinuxHeaderTitle(settingsPageLabel(context, _page)),
            trailing: const BusyBooksLinuxHeaderControlGroup(
              children: [BusyBooksMainMenuButton()],
            ),
          ),
          body: ColoredBox(
            key: const ValueKey('settings-content-surface'),
            color: colors.view,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!wide)
                  Padding(
                    padding: const EdgeInsets.all(BusyBooksSpacing.md),
                    child: BusyBooksPopupSelector<SettingsPage>(
                      key: const ValueKey('settings-page-selector'),
                      fullWidth: true,
                      value: _page,
                      label: settingsPageLabel(context, _page),
                      tooltip: l.settings,
                      options: [
                        for (final page in _pages)
                          BusyBooksPopupSelectorOption(
                            value: page,
                            label: settingsPageLabel(context, page),
                          ),
                      ],
                      onSelected: (page) => setState(() => _page = page),
                    ),
                  ),
                Expanded(
                  child: BusyBooksClamp(
                    maxWidth: BusyBooksSizes.settingsWidth,
                    scrollable: false,
                    margin: EdgeInsets.zero,
                    padding: EdgeInsets.zero,
                    child: body,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
