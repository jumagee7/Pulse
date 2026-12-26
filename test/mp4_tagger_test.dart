import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pulse/services/mp4_tagger.dart';

Uint8List _box(String type, List<int> payload) {
  final builder = BytesBuilder(copy: false)
    ..add([
      ((8 + payload.length) >> 24) & 0xFF,
      ((8 + payload.length) >> 16) & 0xFF,
      ((8 + payload.length) >> 8) & 0xFF,
      (8 + payload.length) & 0xFF,
    ])
    ..add(type.codeUnits)
    ..add(payload);
  return builder.toBytes();
}

List<int> _u32(int value) => [
  (value >> 24) & 0xFF,
  (value >> 16) & 0xFF,
  (value >> 8) & 0xFF,
  value & 0xFF,
];

Uint8List _sampleFile({required bool moovAfterMdat}) {
  final ftyp = _box(
    'ftyp',
    ascii.encode('isom') + _u32(0) + ascii.encode('isom'),
  );
  final mdat = _box('mdat', ascii.encode('FAKEMEDIA'));
  final mvhd = _box('mvhd', List<int>.filled(100, 0));
  final hdlr = _box('hdlr', [
    ..._u32(0),
    ..._u32(0),
    ...ascii.encode('mdir'),
    ...List.filled(13, 0),
  ]);
  final oldName = _box(
    '©nam',
    _box('data', [
      ..._u32(1),
      ...List.filled(4, 0),
      ...ascii.encode('Old Title'),
    ]),
  );
  final ilst = _box('ilst', oldName);
  final meta = _box('meta', [..._u32(0), ...hdlr, ...ilst]);
  final udta = _box('udta', meta);
  final moov = _box('moov', [...mvhd, ...udta]);
  final builder = BytesBuilder(copy: false);
  if (moovAfterMdat) {
    builder
      ..add(ftyp)
      ..add(mdat)
      ..add(moov);
  } else {
    builder
      ..add(ftyp)
      ..add(moov)
      ..add(mdat);
  }
  return builder.toBytes();
}

void main() {
  final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);

  test('embeds covr artwork and text tags when moov follows mdat', () {
    final tagged = Mp4Tagger.embedMetadata(
      _sampleFile(moovAfterMdat: true),
      artwork: jpeg,
      title: 'New Title',
      artist: 'New Artist',
    );
    expect(tagged, isNotNull);
    final text = latin1.decode(tagged!);
    expect(text, contains('covr'));
    expect(text, contains('©nam'));
    expect(text, contains('©ART'));
    expect(text, contains('New Title'));
    expect(text, contains('New Artist'));
    expect(text, isNot(contains('Old Title')));
    expect(text, contains('FAKEMEDIA'));
  });

  test('embeds tags and preserves media offsets when moov precedes mdat', () {
    final tagged = Mp4Tagger.embedMetadata(
      _sampleFile(moovAfterMdat: false),
      artwork: jpeg,
      title: 'T',
    );
    expect(tagged, isNotNull);
    expect(latin1.decode(tagged!), contains('covr'));
    expect(latin1.decode(tagged), contains('T'));
    expect(latin1.decode(tagged), contains('FAKEMEDIA'));
  });

  test('creates udta/meta/ilst when missing', () {
    final bare = _box('moov', _box('mvhd', List<int>.filled(8, 0)));
    final builder = BytesBuilder(copy: false)
      ..add(_box('ftyp', ascii.encode('isom')))
      ..add(_box('mdat', ascii.encode('X')))
      ..add(bare);
    final file = builder.toBytes();
    final tagged = Mp4Tagger.embedMetadata(file, artwork: jpeg, title: 'Solo');
    expect(tagged, isNotNull);
    expect(latin1.decode(tagged!), contains('covr'));
    expect(latin1.decode(tagged), contains('Solo'));
  });

  test('returns input unchanged when there is nothing to embed', () {
    final file = _sampleFile(moovAfterMdat: true);
    expect(Mp4Tagger.embedMetadata(file), same(file));
  });
}
