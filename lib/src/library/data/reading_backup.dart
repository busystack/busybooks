import 'dart:convert';
import 'dart:typed_data';

const readingBackupSchema = 3;
const maximumBackupRecords = 100000;
const maximumBackupManifestBytes = 128 * 1024 * 1024;

void validateBackupResources({int? recordCount, int? encodedBytes}) {
  if (recordCount != null && recordCount > maximumBackupRecords) {
    throw const FormatException(
      'Reading-data backup exceeds 100,000 combined records',
    );
  }
  if (encodedBytes != null && encodedBytes > maximumBackupManifestBytes) {
    throw const FormatException(
      'Reading-data backup exceeds 128 MiB of encoded data',
    );
  }
}

/// Encodes one row at a time. The same byte limit applies to the framing,
/// preferences, and every UTF-8 chunk, including escaped note text.
final class ReadingBackupEncoder {
  ReadingBackupEncoder() {
    _sink.add(
      utf8.encode(
        '{"type":"busybooks-reading-data","schema":$readingBackupSchema,"records":[',
      ),
    );
  }
  final _sink = _ManifestSink();
  int _count = 0;

  void add(Map<String, dynamic> record) {
    validateBackupResources(recordCount: ++_count);
    if (_count > 1) _sink.add(const [44]); // comma
    _encode(record);
  }

  void _encode(Map<String, dynamic> value) {
    final encoder = JsonUtf8Encoder(
      null,
      null,
      4096,
    ).startChunkedConversion(_sink);
    encoder.add(value);
    encoder.close();
  }

  Uint8List finish(Map<String, dynamic> preferences) {
    _sink.add(utf8.encode('],"preferences":'));
    _encode(preferences);
    _sink.add(const [125]); // closing brace
    return _sink.bytes.takeBytes();
  }
}

class _ManifestSink implements Sink<List<int>> {
  final bytes = BytesBuilder(copy: false);
  int length = 0;
  @override
  void add(List<int> data) {
    length += data.length;
    validateBackupResources(encodedBytes: length);
    bytes.add(data);
  }

  @override
  void close() {}
}
