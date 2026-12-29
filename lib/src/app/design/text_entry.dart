// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:yaru/yaru.dart';

import '../../platform/app_platform.dart';
import 'material.dart';
import 'native_menu.dart';

/// Input decoration inherited by controls hosted in a grouped-list row.
///
/// The grouped list owns the surface, outline, padding, and separators. Yaru
/// and Flutter continue to own editing behavior without painting a second
/// Material input surface inside the native desktop row.
InputDecorationThemeData busyBooksGroupedInputDecorationTheme(
  BuildContext context,
) {
  final theme = Theme.of(context);
  final labelColor = theme.colorScheme.onSurfaceVariant;
  final labelStyle = theme.textTheme.bodyMedium?.copyWith(color: labelColor);

  return theme.inputDecorationTheme.copyWith(
    filled: false,
    fillColor: Colors.transparent,
    hoverColor: Colors.transparent,
    border: InputBorder.none,
    enabledBorder: InputBorder.none,
    focusedBorder: InputBorder.none,
    disabledBorder: InputBorder.none,
    errorBorder: InputBorder.none,
    focusedErrorBorder: InputBorder.none,
    contentPadding: EdgeInsets.zero,
    labelStyle: labelStyle,
    floatingLabelStyle: labelStyle,
    floatingLabelBehavior: FloatingLabelBehavior.auto,
  );
}

InputDecoration busyBooksGroupedTextFieldDecoration(
  BuildContext context, {
  required String labelText,
  String? hintText,
  String? errorText,
  bool alignLabelWithHint = false,
}) {
  final decoration = InputDecoration(
    labelText: labelText,
    hintText: hintText,
    errorText: errorText,
    alignLabelWithHint: alignLabelWithHint,
  );
  final defaults = busyBooksGroupedInputDecorationTheme(context);
  final resolved = decoration.applyDefaults(defaults);
  if (errorText == null) {
    return resolved;
  }
  final errorLabelStyle = Theme.of(context).textTheme.bodyMedium
      ?.copyWith(color: Theme.of(context).colorScheme.error);
  return resolved.copyWith(
    labelStyle: errorLabelStyle,
    floatingLabelStyle: errorLabelStyle,
  );
}

/// A text entry hosted by the native grouped-list form surface.
///
/// The row owns the background, outline, padding, and separators while
/// [TextFormField] continues to own editing, validation, and focus behavior.
class BusyBooksGroupedTextEntry extends StatefulWidget {
  const BusyBooksGroupedTextEntry({
    super.key,
    required this.label,
    this.controller,
    this.initialValue,
    this.errorText,
    this.hintText,
    this.enabled = true,
    this.readOnly = false,
    this.autofocus = false,
    this.focusNode,
    this.keyboardType,
    this.inputFormatters,
    this.minLines = 1,
    this.maxLines = 1,
    this.textInputAction,
    this.textDirection,
    this.textStyle,
    this.alignLabelWithHint = false,
    this.obscureText = false,
    this.enableSuggestions = true,
    this.autocorrect = true,
    this.trailing,
    this.onChanged,
    this.onSubmitted,
  }) : assert(controller == null || initialValue == null),
       assert(minLines > 0),
       assert(maxLines >= minLines);

  final String label;
  final TextEditingController? controller;
  final String? initialValue;
  final String? errorText;
  final String? hintText;
  final bool enabled;
  final bool readOnly;
  final bool autofocus;
  final FocusNode? focusNode;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;
  final int minLines;
  final int maxLines;
  final TextInputAction? textInputAction;
  final TextDirection? textDirection;
  final TextStyle? textStyle;
  final bool alignLabelWithHint;
  final bool obscureText;
  final bool enableSuggestions;
  final bool autocorrect;
  final Widget? trailing;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<BusyBooksGroupedTextEntry> createState() =>
      _BusyBooksGroupedTextEntryState();
}

class _BusyBooksGroupedTextEntryState extends State<BusyBooksGroupedTextEntry> {
  final _fieldKey = GlobalKey<FormFieldState<String>>();

  @override
  Widget build(BuildContext context) {
    final row = _buildRow(context);
    if (!hasDesktopHost || !widget.enabled || widget.onSubmitted == null) {
      return row;
    }
    // Linux physical key events are not always translated into the text-input
    // action that drives TextFormField.onFieldSubmitted. Keep that callback for
    // IME actions and bind the desktop Enter keys explicitly as well.
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): _submit,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _submit,
      },
      child: row,
    );
  }

  Widget _buildRow(BuildContext context) {
    return YaruListTile.square(
      title: TextFormField(
        contextMenuBuilder: busyBooksTextContextMenu,
        key: _fieldKey,
        controller: widget.controller,
        initialValue: widget.initialValue,
        enabled: widget.enabled,
        readOnly: widget.readOnly,
        autofocus: widget.autofocus,
        focusNode: widget.focusNode,
        keyboardType: widget.keyboardType,
        inputFormatters: widget.inputFormatters,
        minLines: widget.minLines,
        maxLines: widget.maxLines,
        textInputAction: widget.textInputAction,
        textDirection: widget.textDirection,
        obscureText: widget.obscureText,
        enableSuggestions: widget.enableSuggestions,
        autocorrect: widget.autocorrect,
        style: widget.textStyle,
        onChanged: widget.enabled ? widget.onChanged : null,
        onFieldSubmitted: widget.enabled ? widget.onSubmitted : null,
        decoration: busyBooksGroupedTextFieldDecoration(
          context,
          labelText: widget.label,
          hintText: widget.hintText,
          errorText: widget.errorText,
          alignLabelWithHint: widget.alignLabelWithHint,
        ),
      ),
      trailing: widget.trailing,
    );
  }

  void _submit() {
    final composing = widget.controller?.value.composing;
    if (widget.readOnly ||
        !widget.enabled ||
        composing != null && composing.isValid && !composing.isCollapsed) {
      return;
    }
    final value =
        widget.controller?.text ??
        _fieldKey.currentState?.value ??
        widget.initialValue ??
        '';
    widget.onSubmitted?.call(value);
  }
}

/// Desktop editing uses the native menu host. iPad uses the adaptive selection toolbar.
Widget busyBooksTextContextMenu(
  BuildContext context,
  EditableTextState editable,
) => isIPad
    ? AdaptiveTextSelectionToolbar.editableText(editableTextState: editable)
    : _BusyBooksTextContextMenu(editable: editable);

class _BusyBooksTextContextMenu extends StatefulWidget {
  const _BusyBooksTextContextMenu({required this.editable});
  final EditableTextState editable;
  @override
  State<_BusyBooksTextContextMenu> createState() =>
      _BusyBooksTextContextMenuState();
}

class _BusyBooksTextContextMenuState extends State<_BusyBooksTextContextMenu> {
  final _menu = BusyBooksMenuSession();
  late final TextEditingValue _value;
  @override
  void initState() {
    super.initState();
    _value = widget.editable.textEditingValue;
    widget.editable.widget.controller.addListener(_changed);
    widget.editable.widget.focusNode.addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_show()));
  }

  void _changed() {
    if (widget.editable.textEditingValue != _value ||
        !widget.editable.widget.focusNode.hasFocus) {
      unawaited(_menu.dismiss());
    }
  }

  @override
  void dispose() {
    widget.editable.widget.controller.removeListener(_changed);
    widget.editable.widget.focusNode.removeListener(_changed);
    unawaited(_menu.dismiss());
    super.dispose();
  }

  Future<void> _show() async {
    if (!mounted || !widget.editable.mounted) return;
    final items = widget.editable.contextMenuButtonItems;
    final anchor = widget.editable.contextMenuAnchors.primaryAnchor;
    final selected = await showBusyBooksMenu<int>(
      context: context,
      session: _menu,
      focusFirst: true,
      anchorPoint: anchor,
      items: [
        for (final (index, item) in items.indexed)
          BusyBooksPopupMenuItem(
            value: index,
            label: AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
            enabled: item.onPressed != null,
          ),
      ],
    );
    if (!mounted || !widget.editable.mounted) return;
    if (!_menu.dismissed &&
        selected != null &&
        widget.editable.textEditingValue == _value &&
        widget.editable.widget.focusNode.hasFocus) {
      items[selected].onPressed?.call();
    }
    widget.editable.hideToolbar();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
