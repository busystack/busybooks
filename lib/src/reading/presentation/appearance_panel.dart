import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/app_settings.dart';
import '../../platform/app_platform.dart';
import '../../app/busybooks_design.dart';
import '../../app/localization.dart';
import '../../core/reading_preferences.dart';
import '../../core/typography.dart';
import '../application/reader_controller.dart';
import '../fonts/reading_font_service.dart';
import 'appearance_labels.dart';
import 'font_chooser.dart';

/// Advanced/default typography controls for Settings. Preference ownership
/// and renderer updates remain with the calling presentation/controller.
class ReadingAppearanceControls extends StatefulWidget {
  const ReadingAppearanceControls({
    super.key,
    required this.preferences,
    required this.rules,
    this.fonts,
    required this.onChanged,
    required this.onReset,
    required this.onSaveDefaults,
    this.settingsHeader,
    this.defaults = false,
    this.noText = false,
  });
  final Map<String, dynamic> preferences;
  final AppearanceRules rules;
  final ReadingFontService? fonts;
  final Widget? settingsHeader;
  final bool defaults, noText;
  final Future<void> Function(Map<String, dynamic>) onChanged;
  final Future<void> Function() onReset, onSaveDefaults;
  @override
  State<ReadingAppearanceControls> createState() =>
      _ReadingAppearanceControlsState();
}

class _ReadingAppearanceControlsState extends State<ReadingAppearanceControls> {
  bool advanced = false, choosingFont = false;
  bool operationFailed = false;
  final _fontFocus = FocusNode(debugLabel: 'Font family');
  FontAvailability? _availability;
  int _resolutionRequest = 0, _chooserRevision = 0;
  ReadingFontService get _fonts => widget.fonts ?? ReadingFontService.instance;
  @override
  void initState() {
    super.initState();
    _checkFont();
  }

  @override
  void didUpdateWidget(covariant ReadingAppearanceControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (FontChoice.parse(oldWidget.preferences['font']) !=
            FontChoice.parse(widget.preferences['font']) ||
        oldWidget.fonts != widget.fonts ||
        oldWidget.rules.typography.fontFamily !=
            widget.rules.typography.fontFamily) {
      _checkFont();
    }
    if (!widget.rules.typography.fontFamily && choosingFont) _closeChooser();
  }

  void _checkFont() {
    final request = ++_resolutionRequest;
    final choice =
        FontChoice.parse(widget.preferences['font']) ?? FontChoice.serif;
    _availability = null;
    if (!isIPad &&
        widget.rules.typography.fontFamily &&
        choice.family != null) {
      unawaited(
        _fonts.resolve(choice).then((value) {
          if (mounted && request == _resolutionRequest) {
            setState(() => _availability = value.availability);
          }
        }),
      );
    }
  }

  void _closeChooser() {
    _chooserRevision++;
    setState(() => choosingFont = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _fontFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _resolutionRequest++;
    _fontFocus.dispose();
    super.dispose();
  }

  Future<void> _perform(Future<void> Function() operation) async {
    try {
      await operation();
      if (mounted && operationFailed) setState(() => operationFailed = false);
    } catch (_) {
      if (mounted) setState(() => operationFailed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.preferences, l = context.l10n;
    final font = FontChoice.parse(p['font']) ?? FontChoice.serif;
    final chooserRevision = _chooserRevision;
    if (choosingFont && widget.rules.typography.fontFamily) {
      return ReadingFontChooser(
        service: _fonts,
        selected: font,
        preferences: p,
        onDismiss: _closeChooser,
        onSelected: (choice) async {
          await widget.onChanged(appearanceChange('font', choice.toJson()));
          if (mounted && choosingFont && chooserRevision == _chooserRevision) {
            _closeChooser();
          }
        },
      );
    }
    final rules = widget.rules;
    void set(String key, Object value) => unawaited(
      _perform(() => widget.onChanged(appearanceChange(key, value))),
    );

    Widget number(AppearanceMetric field) {
      final current = p[field.name] as num;
      return BusyBooksComboRow<num>(
        title: field.title(l),
        values: field.choices(current),
        selected: current,
        labelFor: (v) => field.label(l, v),
        onSelected: (v) => set(field.name, v),
      );
    }

    Widget choices(AppearanceOption field) => BusyBooksComboRow<String>(
      title: field.title(l),
      values: field.choices,
      selected: p[field.name] as String,
      labelFor: (v) => field.label(l, v),
      onSelected: (v) => set(field.name, v),
    );

    return ListView(
      padding: BusyBooksInsets.settingsPage,
      children: [
        if (widget.settingsHeader != null) widget.settingsHeader!,
        if (operationFailed)
          BusyBooksBanner(
            key: const ValueKey('appearance-write-error'),
            title: l.writeFailed,
          ),
        if (rules.profile == ReadingProfile.pdf &&
            !widget.defaults &&
            widget.noText)
          Text(l.noText),
        if (rules.publisher)
          BusyBooksGroupedList(
            filled: true,
            children: [
              BusyBooksSwitchRow(
                title: l.publisher,
                value: p['publisher'] == true,
                onChanged: (v) => set('publisher', v),
              ),
              if (widget.rules.typography.fontFamily && isIPad)
                BusyBooksComboRow<FontChoice>(
                  title: l.fontFamily,
                  values: FontChoice.generics,
                  selected: font.family == null ? font : FontChoice.serif,
                  labelFor: (value) => fontChoiceLabel(context, value),
                  onSelected: (value) => set('font', value.toJson()),
                )
              else if (widget.rules.typography.fontFamily)
                BusyBooksActionRow(
                  key: const ValueKey('font-family'),
                  focusNode: _fontFocus,
                  title: l.fontFamily,
                  subtitle: fontChoiceLabel(context, font),
                  onTap: () {
                    setState(() {
                      choosingFont = true;
                      _chooserRevision++;
                    });
                  },
                ),
              if (p['publisher'] == true)
                Padding(
                  padding: const EdgeInsets.all(BusyBooksSpacing.sm),
                  child: Text(
                    l.publisherFontActive,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              if (p['publisher'] != true &&
                  _availability != null &&
                  _availability != FontAvailability.available)
                Padding(
                  padding: const EdgeInsets.all(BusyBooksSpacing.sm),
                  child: Text(
                    _availability == FontAvailability.discoveryFailed
                        ? l.fontCatalogueFailed
                        : l.fontUnavailable,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              if (rules.typography.textMetrics) number(AppearanceMetric.size),
            ],
          ),
        BusyBooksGroupedList(
          filled: true,
          children: [
            if (rules.pageColor) choices(AppearanceOption.color),
            if (rules.flow) choices(AppearanceOption.flow),
            if (rules.direction) choices(AppearanceOption.direction),
            BusyBooksSwitchRow(
              title: l.twoPages,
              value: p['spread'] == true,
              onChanged: (v) => set('spread', v),
            ),
            if (rules.zoom) choices(AppearanceOption.zoom),
            if (rules.rotation)
              BusyBooksComboRow<num>(
                title: l.rotation,
                values: pageRotations,
                selected: p['rotation'] as num,
                labelFor: (v) => '${v.toInt()}°',
                onSelected: (v) => set('rotation', v),
              ),
          ],
        ),
        if (rules.typography.textMetrics)
          BusyBooksGroupedList(
            filled: true,
            children: [
              BusyBooksSwitchRow(
                title: l.moreTypography,
                value: advanced,
                onChanged: (v) => setState(() => advanced = v),
              ),
              if (advanced) ...[
                number(AppearanceMetric.weight),
                number(AppearanceMetric.line),
                number(AppearanceMetric.paragraph),
                number(AppearanceMetric.margin),
                number(AppearanceMetric.width),
                choices(AppearanceOption.align),
                BusyBooksSwitchRow(
                  title: l.hyphenation,
                  value: p['hyphenate'] != false,
                  onChanged: (v) => set('hyphenate', v),
                ),
              ],
            ],
          )
        else
          Padding(
            padding: const EdgeInsets.all(BusyBooksSpacing.sm),
            child: Text(
              l.fixedAppearanceHelp,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        BusyBooksGroupedList(
          filled: true,
          children: [
            if (!widget.defaults)
              BusyBooksActionRow(
                key: const ValueKey('appearance-save-defaults'),
                title: l.saveDefaults,
                onTap: () => _perform(widget.onSaveDefaults),
              ),
            BusyBooksActionRow(
              key: const ValueKey('appearance-reset'),
              title: widget.defaults ? l.reset : l.resetBook,
              onTap: () => _perform(widget.onReset),
            ),
          ],
        ),
        if (rules.typography.textMetrics)
          Padding(
            padding: const EdgeInsets.all(BusyBooksSpacing.sm),
            child: Text(
              l.generatedPages,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}

class AppearancePanel extends ConsumerStatefulWidget {
  const AppearancePanel({super.key, this.defaults = false, this.scopeControl});
  final Widget? scopeControl;
  final bool defaults;
  @override
  ConsumerState<AppearancePanel> createState() => _AppearancePanelState();
}

class _AppearancePanelState extends ConsumerState<AppearancePanel> {
  ReadingProfile _profile = ReadingProfile.reflowable;

  @override
  Widget build(BuildContext context) {
    final renderer = ref.watch(readerControllerProvider);
    final settings = ref.watch(appSettingsControllerProvider);
    final controller = ref.read(appSettingsControllerProvider.notifier);
    final reader = ref.read(readerControllerProvider.notifier);
    final defaults = widget.defaults;
    final rules = defaults
        ? AppearanceRules.defaults(_profile)
        : reader.appearanceRules;
    final profile = rules.profile;
    final l = context.l10n;
    return ReadingAppearanceControls(
      key: ValueKey((profile, defaults, defaults ? null : renderer.bookId)),
      settingsHeader: isIPad && !defaults
          ? null
          : BusyBooksGroupedList(
              key: const ValueKey('reading-settings-scope'),
              title: l.reading,
              filled: true,
              children: [
                if (widget.scopeControl != null) widget.scopeControl!,
                if (defaults)
                  BusyBooksComboRow<ReadingProfile>(
                    title: l.reading,
                    values: ReadingProfile.values,
                    selected: profile,
                    labelFor: (v) => switch (v) {
                      ReadingProfile.pdf => l.pdfDefaults,
                      ReadingProfile.comic => l.comicDefaults,
                      ReadingProfile.reflowable => l.reflowableDefaults,
                    },
                    onSelected: (v) => setState(() => _profile = v),
                  ),
              ],
            ),
      preferences: defaults
          ? settings.appearanceFor(profile)
          : reader.appearance,
      rules: rules,
      fonts: isIPad ? null : ref.read(readingFontServiceProvider),
      defaults: defaults,
      noText: !defaults && reader.currentPageHasNoText,
      onChanged: (changes) => defaults
          ? controller.updateReadingDefaults(profile, {
              ...ref.read(appSettingsControllerProvider).appearanceFor(profile),
              ...changes,
            })
          : reader.setAppearance(changes),
      onReset: () => defaults
          ? controller.updateReadingDefaults(profile, profile.defaults)
          : reader.resetAppearance(),
      onSaveDefaults: () => reader.setAppearance({}, defaults: true),
    );
  }
}
