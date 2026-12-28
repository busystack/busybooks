// Adapted from BusyMark (BusyStack, Apache-2.0); modified for BusyBooks.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// A layout-aware logical key, independent of localized presentation text.
@immutable
class BusyBooksKeyBinding {
  const BusyBooksKeyBinding(
    this.key, {
    this.control = false,
    this.shift = false,
    this.alt = false,
    this.meta = false,
  });
  final LogicalKeyboardKey key;
  final bool control, shift, alt, meta;

  static final modifierKeys = {
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.control,
    LogicalKeyboardKey.shift,
    LogicalKeyboardKey.alt,
    LogicalKeyboardKey.meta,
    LogicalKeyboardKey.altGraph,
    LogicalKeyboardKey.compose,
  };

  static BusyBooksKeyBinding? fromJson(Object? value) {
    if (value is! Map) return null;
    final id = value['key'];
    if (id is! int || id < 0 || id > 0x2ffffffff) return null;
    for (final name in ['control', 'shift', 'alt', 'meta']) {
      if (value[name] != null && value[name] is! bool) return null;
    }
    final known = LogicalKeyboardKey.findKeyByKeyId(id);
    if (known == null && !_printableScalar(id)) return null;
    final key = known ?? LogicalKeyboardKey(id);
    if (modifierKeys.contains(key) || key == LogicalKeyboardKey.unidentified) {
      return null;
    }
    return BusyBooksKeyBinding(
      key,
      control: value['control'] == true,
      shift: value['shift'] == true,
      alt: value['alt'] == true,
      meta: value['meta'] == true,
    );
  }

  /// DOM key values follow the active layout. Only use a physical code to
  /// disambiguate keypad keys and the shifted form of a punctuation key.
  static BusyBooksKeyBinding? fromNativeEvent(Map<String, dynamic> event) {
    final key = event['key'], code = event['code'];
    if (key is! String ||
        key.isEmpty ||
        key.length > 40 ||
        code != null && (code is! String || code.length > 40) ||
        event['isComposing'] == true ||
        event['altGraph'] == true) {
      return null;
    }
    for (final flag in [
      'control',
      'alt',
      'shift',
      'meta',
      'repeat',
      'isComposing',
      'altGraph',
    ]) {
      if (event.containsKey(flag) && event[flag] is! bool) return null;
    }
    final logical = _nativeLogicalKey(
      key,
      code as String?,
      event['shift'] == true,
    );
    if (logical == null) return null;
    return BusyBooksKeyBinding(
      logical,
      control: event['control'] == true,
      alt: event['alt'] == true,
      shift: event['shift'] == true,
      meta: event['meta'] == true,
    );
  }

  factory BusyBooksKeyBinding.fromActivator(SingleActivator value) =>
      BusyBooksKeyBinding(
        value.trigger,
        control: value.control,
        shift: value.shift,
        alt: value.alt,
        meta: value.meta,
      );

  bool get modified => control || alt || meta;
  bool get isFunctionKey =>
      key.keyId >= LogicalKeyboardKey.f1.keyId &&
      key.keyId <= LogicalKeyboardKey.f24.keyId;
  bool get isEditingShortcut =>
      control &&
      !alt &&
      !meta &&
      const [
        LogicalKeyboardKey.keyA,
        LogicalKeyboardKey.keyC,
        LogicalKeyboardKey.keyV,
        LogicalKeyboardKey.keyX,
        LogicalKeyboardKey.keyZ,
        LogicalKeyboardKey.keyY,
        LogicalKeyboardKey.insert,
      ].contains(key);

  factory BusyBooksKeyBinding.current(LogicalKeyboardKey key) {
    final keyboard = HardwareKeyboard.instance;
    return BusyBooksKeyBinding(
      key,
      control: keyboard.isControlPressed,
      shift: keyboard.isShiftPressed,
      alt: keyboard.isAltPressed,
      meta: keyboard.isMetaPressed,
    );
  }

  static BusyBooksKeyBinding? fromEvent(KeyEvent event) {
    if (event is! KeyDownEvent ||
        modifierKeys.contains(event.logicalKey) ||
        event.logicalKey == LogicalKeyboardKey.unidentified) {
      return null;
    }
    final binding = BusyBooksKeyBinding.current(event.logicalKey);
    return fromJson(binding.toJson());
  }

  SingleActivator get activator => SingleActivator(
    key,
    control: control,
    shift: shift,
    alt: alt,
    meta: meta,
    includeRepeats: false,
  );
  Map<String, Object> toJson() => {
    'key': key.keyId,
    'control': control,
    'shift': shift,
    'alt': alt,
    'meta': meta,
  };
  String get label => [
    if (control) 'Ctrl',
    if (alt) 'Alt',
    if (shift) 'Shift',
    if (meta) 'Super',
    key == LogicalKeyboardKey.escape ? 'Esc' : key.keyLabel,
  ].join('+');

  /// Native metadata uses GDK names for functional keys. Unicode scalar
  /// notation is resolved through GDK by the existing menu bridge.
  String get gtkAccelerator {
    final name =
        _gtkNames[key] ??
        (key.keyId < 0x100000000
            ? (!RegExp(r'^[a-zA-Z0-9]$').hasMatch(key.keyLabel)
                  ? 'U+${key.keyId.toRadixString(16).toUpperCase().padLeft(4, '0')}'
                  : key.keyLabel.toLowerCase())
            : key.keyLabel.replaceAll(' ', '_'));
    return '${control ? '<Primary>' : ''}${alt ? '<Alt>' : ''}'
        '${shift ? '<Shift>' : ''}${meta ? '<Super>' : ''}$name';
  }

  @override
  bool operator ==(Object other) =>
      other is BusyBooksKeyBinding &&
      key == other.key &&
      control == other.control &&
      shift == other.shift &&
      alt == other.alt &&
      meta == other.meta;
  @override
  int get hashCode => Object.hash(key, control, shift, alt, meta);
}

final _gtkNames = <LogicalKeyboardKey, String>{
  LogicalKeyboardKey.escape: 'Escape',
  LogicalKeyboardKey.enter: 'Return',
  LogicalKeyboardKey.arrowLeft: 'Left',
  LogicalKeyboardKey.arrowRight: 'Right',
  LogicalKeyboardKey.arrowUp: 'Up',
  LogicalKeyboardKey.arrowDown: 'Down',
  LogicalKeyboardKey.pageUp: 'Page_Up',
  LogicalKeyboardKey.pageDown: 'Page_Down',
  LogicalKeyboardKey.backspace: 'BackSpace',
  LogicalKeyboardKey.space: 'space',
  LogicalKeyboardKey.comma: 'comma',
  LogicalKeyboardKey.period: 'period',
  LogicalKeyboardKey.slash: 'slash',
  LogicalKeyboardKey.backslash: 'backslash',
  LogicalKeyboardKey.semicolon: 'semicolon',
  LogicalKeyboardKey.quote: 'apostrophe',
  LogicalKeyboardKey.bracketLeft: 'bracketleft',
  LogicalKeyboardKey.bracketRight: 'bracketright',
  LogicalKeyboardKey.minus: 'minus',
  LogicalKeyboardKey.equal: 'equal',
  LogicalKeyboardKey.backquote: 'grave',
  LogicalKeyboardKey.numpad0: 'KP_0',
  LogicalKeyboardKey.numpad1: 'KP_1',
  LogicalKeyboardKey.numpad2: 'KP_2',
  LogicalKeyboardKey.numpad3: 'KP_3',
  LogicalKeyboardKey.numpad4: 'KP_4',
  LogicalKeyboardKey.numpad5: 'KP_5',
  LogicalKeyboardKey.numpad6: 'KP_6',
  LogicalKeyboardKey.numpad7: 'KP_7',
  LogicalKeyboardKey.numpad8: 'KP_8',
  LogicalKeyboardKey.numpad9: 'KP_9',
  LogicalKeyboardKey.numpadEnter: 'KP_Enter',
  LogicalKeyboardKey.numpadAdd: 'KP_Add',
  LogicalKeyboardKey.numpadSubtract: 'KP_Subtract',
  LogicalKeyboardKey.numpadMultiply: 'KP_Multiply',
  LogicalKeyboardKey.numpadDivide: 'KP_Divide',
  LogicalKeyboardKey.numpadDecimal: 'KP_Decimal',
};

const _nativeKeys = <String, LogicalKeyboardKey>{
  'Escape': LogicalKeyboardKey.escape,
  'Enter': LogicalKeyboardKey.enter,
  'Tab': LogicalKeyboardKey.tab,
  'Backspace': LogicalKeyboardKey.backspace,
  'Delete': LogicalKeyboardKey.delete,
  'Insert': LogicalKeyboardKey.insert,
  'Home': LogicalKeyboardKey.home,
  'End': LogicalKeyboardKey.end,
  'ArrowLeft': LogicalKeyboardKey.arrowLeft,
  'ArrowRight': LogicalKeyboardKey.arrowRight,
  'ArrowUp': LogicalKeyboardKey.arrowUp,
  'ArrowDown': LogicalKeyboardKey.arrowDown,
  'PageUp': LogicalKeyboardKey.pageUp,
  'PageDown': LogicalKeyboardKey.pageDown,
  'Pause': LogicalKeyboardKey.pause,
  'PrintScreen': LogicalKeyboardKey.printScreen,
};

const _keypad = <String, LogicalKeyboardKey>{
  'NumpadEnter': LogicalKeyboardKey.numpadEnter,
  'NumpadAdd': LogicalKeyboardKey.numpadAdd,
  'NumpadSubtract': LogicalKeyboardKey.numpadSubtract,
  'NumpadMultiply': LogicalKeyboardKey.numpadMultiply,
  'NumpadDivide': LogicalKeyboardKey.numpadDivide,
  'NumpadDecimal': LogicalKeyboardKey.numpadDecimal,
  'NumpadEqual': LogicalKeyboardKey.numpadEqual,
  'NumpadComma': LogicalKeyboardKey.numpadComma,
};

final _functionKey = RegExp(r'^F([1-9]|1[0-9]|2[0-4])$');
final _keypadDigit = RegExp(r'^Numpad([0-9])$');

LogicalKeyboardKey? _nativeLogicalKey(String key, String? code, bool shift) {
  if (code != null && code.startsWith('Numpad')) {
    if (_keypad[code] case final logical?) return logical;
    final digit = _keypadDigit.firstMatch(code)?[1];
    if (digit != null && key == digit) {
      return LogicalKeyboardKey.findKeyByKeyId(
        LogicalKeyboardKey.numpad0.keyId + int.parse(digit),
      );
    }
  }
  if (_nativeKeys[key] case final logical?) return logical;
  if (_functionKey.firstMatch(key)?[1] case final number?) {
    return LogicalKeyboardKey.findKeyByKeyId(
      LogicalKeyboardKey.f1.keyId + int.parse(number) - 1,
    );
  }
  if (_shiftedSymbols[code] case (final shifted, final base)
      when shift && shifted == key) {
    return base;
  }
  final scalar = key.toLowerCase().runes.singleOrNull;
  return scalar != null && _printableScalar(scalar)
      ? LogicalKeyboardKey(scalar)
      : null;
}

bool _printableScalar(int id) =>
    id >= 0x20 &&
    id <= 0x10ffff &&
    !(id >= 0x7f && id <= 0x9f) &&
    !(id >= 0xd800 && id <= 0xdfff);

const _shiftedSymbols = {
  'Backquote': ('~', LogicalKeyboardKey.backquote),
  'Digit1': ('!', LogicalKeyboardKey.digit1),
  'Digit2': ('@', LogicalKeyboardKey.digit2),
  'Digit3': ('#', LogicalKeyboardKey.digit3),
  'Digit4': (r'$', LogicalKeyboardKey.digit4),
  'Digit5': ('%', LogicalKeyboardKey.digit5),
  'Digit6': ('^', LogicalKeyboardKey.digit6),
  'Digit7': ('&', LogicalKeyboardKey.digit7),
  'Digit8': ('*', LogicalKeyboardKey.digit8),
  'Digit9': ('(', LogicalKeyboardKey.digit9),
  'Digit0': (')', LogicalKeyboardKey.digit0),
  'Minus': ('_', LogicalKeyboardKey.minus),
  'Equal': ('+', LogicalKeyboardKey.equal),
  'BracketLeft': ('{', LogicalKeyboardKey.bracketLeft),
  'BracketRight': ('}', LogicalKeyboardKey.bracketRight),
  'Backslash': ('|', LogicalKeyboardKey.backslash),
  'Semicolon': (':', LogicalKeyboardKey.semicolon),
  'Quote': ('"', LogicalKeyboardKey.quote),
  'Comma': ('<', LogicalKeyboardKey.comma),
  'Period': ('>', LogicalKeyboardKey.period),
  'Slash': ('?', LogicalKeyboardKey.slash),
};
