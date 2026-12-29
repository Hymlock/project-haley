// A workflow travels inside the PNG pictures it made, as ComfyUI does: a
// tEXt chunk named "haley.workflow" holds the Studio JSON. Opening such a
// picture in the Studio (Workflows → Import from a picture) restores the graph.
// Pure Dart; pictures that are not PNG pass through unchanged.
import 'dart:convert';
import 'dart:typed_data';

const workflowKey = 'haley.workflow';
const _sig = [137, 80, 78, 71, 13, 10, 26, 10];

bool isPng(Uint8List b) {
  if (b.length < 8) return false;
  for (var i = 0; i < 8; i++) {
    if (b[i] != _sig[i]) return false;
  }
  return true;
}

final List<int> _crcTable = List<int>.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
  }
  return c;
});

int _crc(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

/// Returns the PNG with [json] stored after its header (an older copy is replaced).
Uint8List embedWorkflow(Uint8List png, String json) {
  if (!isPng(png) || png.length < 33) return png;
  final clean = _withoutWorkflow(png);
  final data = [...latin1.encode(workflowKey), 0, ...utf8.encode(json)];
  final type = ascii.encode('tEXt');
  final chunk = BytesBuilder()
    ..add(_u32(data.length))
    ..add(type)
    ..add(data)
    ..add(_u32(_crc([...type, ...data])));
  // Signature (8) + IHDR chunk (4 + 4 + 13 + 4 = 25).
  return (BytesBuilder()
        ..add(clean.sublist(0, 33))
        ..add(chunk.toBytes())
        ..add(clean.sublist(33)))
      .toBytes();
}

/// The workflow JSON stored in a PNG by [embedWorkflow], or null.
String? readWorkflow(Uint8List png) {
  if (!isPng(png)) return null;
  for (final c in _chunks(png)) {
    if (c.type != 'tEXt') continue;
    final d = png.sublist(c.data, c.data + c.length);
    final zero = d.indexOf(0);
    if (zero < 0 || latin1.decode(d.sublist(0, zero)) != workflowKey) continue;
    try {
      return utf8.decode(d.sublist(zero + 1));
    } on FormatException {
      return null;
    }
  }
  return null;
}

Uint8List _withoutWorkflow(Uint8List png) {
  final out = BytesBuilder()..add(png.sublist(0, 8));
  for (final c in _chunks(png)) {
    final start = c.data - 8, end = c.data + c.length + 4;
    if (c.type == 'tEXt') {
      final d = png.sublist(c.data, c.data + c.length);
      final zero = d.indexOf(0);
      if (zero >= 0 && latin1.decode(d.sublist(0, zero)) == workflowKey) continue;
    }
    out.add(png.sublist(start, end));
  }
  return out.toBytes();
}

Iterable<({String type, int data, int length})> _chunks(Uint8List png) sync* {
  final view = ByteData.sublistView(png);
  var at = 8;
  while (at + 12 <= png.length) {
    final length = view.getUint32(at);
    if (at + 12 + length > png.length) return;
    final type = ascii.decode(png.sublist(at + 4, at + 8), allowInvalid: true);
    yield (type: type, data: at + 8, length: length);
    if (type == 'IEND') return;
    at += 12 + length;
  }
}

Uint8List _u32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v);
