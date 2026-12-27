import 'dart:collection';

/// Snapshot the variable-shaped parts of a publication at the wire boundary.
/// A shallow unmodifiable view would still share nested PDF boxes and links.
Map<String, dynamic> immutableJson(Map value) =>
    value is _FrozenJson ? value : _FrozenJson(value);

// Only this constructor owns the backing map. Reusing an already frozen
// record keeps incremental outline updates from cloning every destination.
final class _FrozenJson extends UnmodifiableMapView<String, dynamic> {
  _FrozenJson(Map value)
    : super({
        for (final entry in value.entries)
          entry.key as String: _freeze(entry.value),
      });
}

Object? _freeze(Object? value) => switch (value) {
  Map m => immutableJson(m),
  List l => List<dynamic>.unmodifiable(l.map(_freeze)),
  null || bool() || num() || String() => value,
  _ => throw FormatException('Unsupported JSON value: ${value.runtimeType}'),
};

List<Map<String, dynamic>> immutableRecords(List records) =>
    List.unmodifiable(records.cast<Map>().map(immutableJson));
