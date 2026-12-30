part of 'annotation_popover.dart';

/// The route owns only transient editing state. Commands and all durability
/// decisions stay with the captured annotation presentation and draft service.
class _Note extends ConsumerStatefulWidget {
  const _Note({
    super.key,
    required this.owner,
    required this.id,
    required this.title,
    required this.anchor,
  });
  final AnnotationPopoverPresentation owner;
  final int id;
  final String title;
  final Rect anchor;
  @override
  ConsumerState<_Note> createState() => _NoteState();
}

class _NoteState extends ConsumerState<_Note> {
  late Rect anchor = widget.anchor;
  late final text = TextEditingController();
  late bool editing = widget.owner._editing;
  VoidCallback? closeActions;
  int revision = 0;
  bool loaded = false;
  bool get current =>
      widget.id == widget.owner._id && widget.owner._annotation != null;
  @override
  void dispose() {
    closeActions?.call();
    text.dispose();
    super.dispose();
  }

  void move(Rect rect) {
    if (current && anchor != rect) setState(() => anchor = rect);
  }

  bool restore(int expected, String value, bool keepEditing) {
    if (!current || expected != revision) return false;
    setState(() {
      text.text = value;
      editing = keepEditing;
    });
    return true;
  }

  void send(String action, {String? value}) {
    if (!current) return;
    unawaited(
      runAppAction(
        context,
        () => widget.owner._event(
          MethodCall('event', {
            'id': widget.id,
            'action': action,
            if (value != null) ...{'value': value, 'inputRevision': ++revision},
          }),
        ),
      ),
    );
  }

  Future<void> more(BuildContext button, bool hasNote) async {
    if (!current || closeActions != null) return;
    final box = button.findRenderObject()! as RenderBox;
    final l = context.l10n;
    final result = await showIPadMenu<String>(
      context,
      box.localToGlobal(Offset.zero) & box.size,
      [
        if (hasNote)
          BusyBooksPopupMenuItem(
            value: 'deleteNote',
            label: l.deleteNote,
            destructive: true,
          ),
        BusyBooksPopupMenuItem(
          value: 'deleteAnnotation',
          label: l.deleteAnnotation,
          icon: BusyBooksGlyphs.delete,
          destructive: true,
        ),
      ],
      own: (cancel) => closeActions = cancel,
      focusFirst: true,
    );
    closeActions = null;
    if (mounted && current && result != null) send(result);
  }

  void read() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => editing = false);
    send('read');
  }

  @override
  Widget build(BuildContext context) {
    final id = widget.owner._annotationId;
    ref.watch(
      annotationDraftsProvider.select(
        (s) => (
          s.drafts[id]?.error,
          editing ? null : s.drafts[id]?.text,
          s.sources[id]?.id,
        ),
      ),
    );
    ref.watch(
      workspaceControllerProvider.select((s) {
        final saved = s.annotations.where((a) => a.id == id).firstOrNull;
        return (saved?.id, saved?.color, editing ? null : saved?.note);
      }),
    );
    final drafts = ref.read(annotationDraftsProvider);
    if (!current) return const SizedBox.shrink();
    final annotation = widget.owner._annotation!;
    final value = drafts.effectiveNote(annotation);
    if (!loaded) {
      text.text = value;
      loaded = true;
    }
    final hasNote = value.trim().isNotEmpty;
    void edit() {
      text.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
      setState(() => editing = true);
      send('edit');
    }

    final failed = drafts.drafts[annotation.id]?.error != null;
    final l = context.l10n;
    final overlay =
        Navigator.of(context).overlay!.context.findRenderObject()! as RenderBox;
    final local = anchor.shift(-overlay.localToGlobal(Offset.zero));
    Widget action(String label, VoidCallback press) =>
        BusyBooksPushButton.standard(onPressed: press, child: Text(label));
    return IPadContextSurface(
      anchor: local,
      width: 396,
      child: Focus(
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent ||
              event.logicalKey != LogicalKeyboardKey.escape) {
            return KeyEventResult.ignored;
          }
          if (!text.value.composing.isCollapsed) return KeyEventResult.handled;
          if (editing) {
            read();
          } else {
            send('dismiss');
          }
          return KeyEventResult.handled;
        },
        child: CustomScrollView(
          shrinkWrap: true,
          slivers: [
            // The caret can scroll a long editor while the keyboard rises.
            // Keep completion and dismissal outside that scrolling content.
            PinnedHeaderSliver(
              child: ColoredBox(
                color: BusyBooksSurfaceColors.of(context).popover,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 6, 12, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            widget.title,
                            maxLines: editing ? 1 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                      ),
                      if (editing)
                        action(
                          MaterialLocalizations.of(context).okButtonLabel,
                          read,
                        )
                      else ...[
                        if (hasNote)
                          BusyBooksHeaderIconButton(
                            tooltip: l.editNote,
                            icon: BusyBooksGlyphs.edit,
                            onPressed: edit,
                          ),
                        Builder(
                          builder: (button) => BusyBooksHeaderIconButton(
                            tooltip: l.moreActions,
                            icon: BusyBooksGlyphs.menuHorizontal,
                            onPressed: () => more(button, value.isNotEmpty),
                          ),
                        ),
                      ],
                      BusyBooksHeaderIconButton(
                        tooltip: l.close,
                        icon: BusyBooksGlyphs.close,
                        onPressed: () => send('dismiss'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 12, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (widget.owner._unavailable)
                      Text(l.annotationLocationUnavailable),
                    if (editing)
                      BusyBooksGroupedTextEntry(
                        controller: text,
                        label: l.note,
                        autofocus: true,
                        keyboardType: TextInputType.multiline,
                        textInputAction: TextInputAction.newline,
                        minLines: 2,
                        maxLines: 6,
                        alignLabelWithHint: true,
                        inputFormatters: [
                          TextInputFormatter.withFunction(
                            (old, next) =>
                                validAnnotationText(next.text) ? next : old,
                          ),
                        ],
                        onChanged: (value) => send('change', value: value),
                      )
                    else ...[
                      if (annotation.text.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(top: 6, bottom: 8),
                          padding: const EdgeInsetsDirectional.only(start: 12),
                          decoration: BoxDecoration(
                            border: BorderDirectional(
                              start: BorderSide(
                                color: annotationHighlightColor(
                                  annotation.color,
                                ),
                                width: 4,
                              ),
                            ),
                          ),
                          child: Text(
                            annotationPreview(annotation.text),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodyLarge,
                          ),
                        ),
                      if (value.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(value),
                        ),
                    ],
                    if (failed) ...[
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          l.noteSaveFailed,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          action(l.retry, () => send('retry')),
                          action(l.discard, () => send('discard')),
                        ],
                      ),
                    ],
                    if (!editing && annotation.kind != AnnotationKind.bookmark)
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        children: [
                          Text(
                            annotation.kind == AnnotationKind.region
                                ? l.regionColor
                                : l.highlightColor,
                            style: Theme.of(context).textTheme.labelLarge
                                ?.copyWith(
                                  color: BusyBooksSurfaceColors.of(context)
                                      .mutedForeground,
                                ),
                          ),
                          Wrap(
                            children: [
                              for (final color in AnnotationColor.values)
                                AnnotationSwatch(
                                  label: annotationColorLabel(l, color),
                                  color: color,
                                  selected: annotation.color == color,
                                  onTap: () {
                                    if (annotation.color != color) {
                                      send('color:${color.name}');
                                    }
                                  },
                                ),
                            ],
                          ),
                        ],
                      ),
                    if (!editing && !hasNote) ...[
                      const SizedBox(height: 8),
                      BusyBooksPushButton.standardIcon(
                        icon: const Icon(BusyBooksGlyphs.edit, size: 18),
                        label: Text(l.addNote),
                        onPressed: edit,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
