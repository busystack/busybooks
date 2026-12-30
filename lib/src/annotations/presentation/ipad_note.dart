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
  int revision = 0;
  bool loaded = false;
  bool get current =>
      widget.id == widget.owner._id && widget.owner._annotation != null;
  @override
  void dispose() {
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

  void read() {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => editing = false);
    send('read');
  }

  @override
  Widget build(BuildContext context) {
    final drafts = ref.watch(annotationDraftsProvider);
    ref.watch(workspaceControllerProvider.select((s) => s.annotations));
    if (!current) return const SizedBox.shrink();
    final annotation = widget.owner._annotation!;
    final value = drafts.effectiveNote(annotation);
    if (!loaded) {
      text.text = value;
      loaded = true;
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
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 6, 12, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Semantics(
                      header: true,
                      child: Text(
                        widget.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                  ),
                  BusyBooksHeaderIconButton(
                    tooltip: l.close,
                    icon: BusyBooksGlyphs.close,
                    onPressed: () => send('dismiss'),
                  ),
                ],
              ),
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
                  Text(
                    annotationPreview(annotation.text),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: BusyBooksSurfaceColors.of(context).mutedForeground,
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
                  children: [
                    for (final color in AnnotationColor.values)
                      BusyBooksHeaderIconButton(
                        tooltip: annotationColorLabel(l, color),
                        selected: annotation.color == color,
                        icon: annotation.color == color
                            ? BusyBooksGlyphs.checkedBox
                            : BusyBooksGlyphs.task,
                        foregroundColor: annotationHighlightColor(color),
                        onPressed: () => send('color:${color.name}'),
                      ),
                  ],
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (editing)
                    action(
                      MaterialLocalizations.of(context).okButtonLabel,
                      read,
                    )
                  else ...[
                    action(value.trim().isEmpty ? l.addNote : l.editNote, () {
                      text.value = TextEditingValue(
                        text: value,
                        selection: TextSelection.collapsed(
                          offset: value.length,
                        ),
                      );
                      setState(() => editing = true);
                      send('edit');
                    }),
                    if (value.isNotEmpty)
                      action(l.deleteNote, () => send('deleteNote')),
                    BusyBooksPushButton.destructive(
                      context: context,
                      onPressed: () => send('deleteAnnotation'),
                      child: Text(l.deleteAnnotation),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
