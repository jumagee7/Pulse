import 'dart:convert';
import 'dart:typed_data';

/// Minimal MP4/M4A metadata writer.
///
/// Embeds artwork (`covr`) and text tags (`©nam`, `©ART`) into the
/// `moov.udta.meta.ilst` atom tree. Tagging is only attempted when `moov`
/// sits after `mdat`: inserting bytes inside `moov` would otherwise shift the
/// media data and invalidate every `stco`/`co64` chunk offset.
class Mp4Tagger {
  /// Returns [data] with metadata embedded, or `null` when the file cannot be
  /// tagged safely (unparseable, missing `moov`, or `moov` before `mdat`).
  static Uint8List? embedMetadata(
    Uint8List data, {
    Uint8List? artwork,
    String? title,
    String? artist,
    void Function(String message)? onDiagnostic,
  }) {
    if ((artwork == null || artwork.isEmpty) &&
        (title == null || title.isEmpty) &&
        (artist == null || artist.isEmpty)) {
      return data;
    }
    final topLevel = _parseBoxes(data, 0, data.length);
    _Box? moov;
    int? firstMdatStart;
    for (final box in topLevel) {
      if (box.type == 'moov') moov = box;
      if (box.type == 'mdat' &&
          (firstMdatStart == null || box.start < firstMdatStart)) {
        firstMdatStart = box.start;
      }
    }
    if (moov == null) {
      onDiagnostic?.call(
        'MP4 tagging rejected: no readable top-level moov atom; '
        'parsed atoms=${topLevel.map((box) => box.type).join(",")}; '
        'fileBytes=${data.length}',
      );
      return null;
    }

    final payload = data.sublist(moov.payloadStart, moov.end);
    var taggedPayload = _tagMoovPayload(payload, artwork, title, artist);
    if (taggedPayload == null) {
      onDiagnostic?.call(
        'MP4 tagging rejected: moov metadata tree could not be updated; '
        'moovBytes=${moov.size}; moovChildren='
        '${_parseBoxes(payload, 0, payload.length).map((box) => box.type).join(",")}',
      );
      return null;
    }

    // If moov is before media data, enlarging it shifts every absolute
    // stco/co64 chunk offset. Adjust those offsets before writing the atom.
    if (firstMdatStart != null && moov.start < firstMdatStart) {
      final delta = 8 + taggedPayload.length - moov.size;
      if (delta != 0) {
        taggedPayload = Uint8List.fromList(taggedPayload);
        _adjustChunkOffsets(taggedPayload, 0, taggedPayload.length, delta);
      }
    }

    final out = BytesBuilder(copy: false)
      ..add(data.sublist(0, moov.start))
      ..add(_box('moov', taggedPayload))
      ..add(data.sublist(moov.end));
    return out.toBytes();
  }

  /// Returns the new `moov` payload with `udta.meta.ilst` tags applied.
  static Uint8List? _tagMoovPayload(
    Uint8List payload,
    Uint8List? artwork,
    String? title,
    String? artist,
  ) {
    final children = _parseBoxes(payload, 0, payload.length);
    final udtaIndex = children.indexWhere((box) => box.type == 'udta');
    if (udtaIndex < 0) {
      final builder = BytesBuilder(copy: false)
        ..add(payload)
        ..add(_box('udta', _tagUdtaPayload(null, artwork, title, artist)));
      return builder.toBytes();
    }
    final udta = children[udtaIndex];
    final udtaPayload = payload.sublist(udta.payloadStart, udta.end);
    final newUdtaPayload = _tagUdtaPayload(udtaPayload, artwork, title, artist);
    final builder = BytesBuilder(copy: false)
      ..add(payload.sublist(0, udta.start))
      ..add(_box('udta', newUdtaPayload))
      ..add(payload.sublist(udta.end));
    return builder.toBytes();
  }

  /// Returns the new `udta` payload (its child boxes) with `meta.ilst` tags.
  static Uint8List _tagUdtaPayload(
    Uint8List? payload,
    Uint8List? artwork,
    String? title,
    String? artist,
  ) {
    if (payload == null || payload.isEmpty) {
      return _box('meta', _buildMetaPayload(null, artwork, title, artist)!);
    }
    final children = _parseBoxes(payload, 0, payload.length);
    final metaIndex = children.indexWhere((box) => box.type == 'meta');
    if (metaIndex < 0) {
      final builder = BytesBuilder(copy: false)
        ..add(payload)
        ..add(_box('meta', _buildMetaPayload(null, artwork, title, artist)!));
      return builder.toBytes();
    }
    final meta = children[metaIndex];
    final metaPayload = payload.sublist(meta.payloadStart, meta.end);
    final newMetaPayload = _buildMetaPayload(
      metaPayload,
      artwork,
      title,
      artist,
    );
    if (newMetaPayload == null) return payload;
    final builder = BytesBuilder(copy: false)
      ..add(payload.sublist(0, meta.start))
      ..add(_box('meta', newMetaPayload))
      ..add(payload.sublist(meta.end));
    return builder.toBytes();
  }

  /// Builds a `meta` payload: 4 bytes version/flags, then child boxes with a
  /// refreshed `ilst`. Returns `null` when an existing `meta` payload is too
  /// short to be a FullBox.
  static Uint8List? _buildMetaPayload(
    Uint8List? existing,
    Uint8List? artwork,
    String? title,
    String? artist,
  ) {
    Uint8List versionFlags;
    Uint8List? existingIlstPayload;
    final keep = BytesBuilder(copy: false);
    if (existing == null) {
      versionFlags = _u32(0);
    } else {
      if (existing.length < 4) return null;
      versionFlags = existing.sublist(0, 4);
      final children = _parseBoxes(existing, 4, existing.length);
      for (final child in children) {
        if (child.type == 'ilst') {
          existingIlstPayload = existing.sublist(child.payloadStart, child.end);
        } else {
          keep.add(existing.sublist(child.start, child.end));
        }
      }
    }
    final hdlr = existing == null ? _buildHdlr() : const <int>[];
    final builder = BytesBuilder(copy: false)
      ..add(versionFlags)
      ..add(hdlr)
      ..add(keep.toBytes())
      ..add(_buildIlst(existingIlstPayload, artwork, title, artist));
    return builder.toBytes();
  }

  static Uint8List _buildHdlr() {
    final payload = BytesBuilder(copy: false)
      ..add(_u32(0)) // version/flags
      ..add(_u32(0)) // pre_defined
      ..add(_ascii('mdir'))
      ..add(_zeros(12)) // reserved
      ..add(_zeros(1)); // empty name
    final builder = payload;
    return _box('hdlr', builder.toBytes());
  }

  /// Builds an `ilst` box, dropping existing `covr`/`©nam`/`©ART` items and
  /// appending the new tags.
  static Uint8List _buildIlst(
    Uint8List? existingPayload,
    Uint8List? artwork,
    String? title,
    String? artist,
  ) {
    const replaced = {'covr', '©nam', '©ART'};
    final items = BytesBuilder(copy: false);
    if (existingPayload != null) {
      for (final child in _parseBoxes(
        existingPayload,
        0,
        existingPayload.length,
      )) {
        if (replaced.contains(child.type)) continue;
        items.add(existingPayload.sublist(child.start, child.end));
      }
    }
    if (artwork != null && artwork.isNotEmpty) {
      items.add(
        _box('covr', _dataBox(_artworkTypeIndicator(artwork), artwork)),
      );
    }
    if (title != null && title.isNotEmpty) {
      items.add(_textBox('©nam', title));
    }
    if (artist != null && artist.isNotEmpty) {
      items.add(_textBox('©ART', artist));
    }
    return _box('ilst', items.toBytes());
  }

  static const _containerTypes = {
    'moov', 'trak', 'mdia', 'minf', 'stbl', 'edts', 'dinf',
    'udta', 'meta', 'mvex', 'moof', 'traf',
  };

  static void _adjustChunkOffsets(
    Uint8List data,
    int start,
    int end,
    int delta,
  ) {
    for (final box in _parseBoxes(data, start, end)) {
      if (box.type == 'stco' || box.type == 'co64') {
        final countOffset = box.payloadStart + 4;
        if (countOffset + 4 > box.end) continue;
        final count = _u32At(data, countOffset);
        final entrySize = box.type == 'stco' ? 4 : 8;
        final entriesStart = countOffset + 4;
        if (entriesStart + count * entrySize > box.end) continue;
        for (var i = 0; i < count; i++) {
          final offset = entriesStart + i * entrySize;
          if (entrySize == 4) {
            final updated = _u32At(data, offset) + delta;
            if (updated < 0 || updated > 0xFFFFFFFF) {
              throw FormatException('MP4 stco offset overflow.');
            }
            data[offset] = (updated >> 24) & 0xFF;
            data[offset + 1] = (updated >> 16) & 0xFF;
            data[offset + 2] = (updated >> 8) & 0xFF;
            data[offset + 3] = updated & 0xFF;
          } else {
            final view = ByteData.sublistView(data);
            final current = view.getUint64(offset, Endian.big);
            final updated = current + delta;
            if (updated < 0) throw FormatException('MP4 co64 offset underflow.');
            view.setUint64(offset, updated, Endian.big);
          }
        }
      } else if (_containerTypes.contains(box.type)) {
        final childStart = box.payloadStart + (box.type == 'meta' ? 4 : 0);
        if (childStart <= box.end) {
          _adjustChunkOffsets(data, childStart, box.end, delta);
        }
      }
    }
  }

  static Uint8List _textBox(String type, String text) =>
      _box(type, _dataBox(1, utf8.encode(text)));

  /// `data` box payload: type indicator (4 bytes BE), 4 reserved bytes, data.
  static Uint8List _dataBox(int typeIndicator, List<int> payload) => _box(
    'data',
    Uint8List.fromList([..._u32(typeIndicator), ..._zeros(4), ...payload]),
  );

  static int _artworkTypeIndicator(Uint8List artwork) {
    if (artwork.length > 8 &&
        artwork[0] == 0x89 &&
        artwork[1] == 0x50 &&
        artwork[2] == 0x4E &&
        artwork[3] == 0x47) {
      return 14; // PNG
    }
    return 13; // JPEG and everything else
  }

  static List<_Box> _parseBoxes(Uint8List data, int start, int end) {
    final boxes = <_Box>[];
    var offset = start;
    while (offset + 8 <= end) {
      final size = _u32At(data, offset);
      final type = _asciiAt(data, offset + 4);
      var headerSize = 8;
      var boxSize = size;
      if (size == 1) {
        if (offset + 16 > end) break;
        boxSize = _u64At(data, offset + 8);
        headerSize = 16;
      } else if (size == 0) {
        boxSize = end - offset;
      }
      if (boxSize < headerSize || offset + boxSize > end) break;
      boxes.add(_Box(type, offset, boxSize, headerSize, offset + boxSize));
      offset += boxSize;
    }
    return boxes;
  }

  static Uint8List _box(String type, Uint8List payload) {
    final builder = BytesBuilder(copy: false)
      ..add(_u32(8 + payload.length))
      ..add(_ascii(type))
      ..add(payload);
    return builder.toBytes();
  }

  static Uint8List _u32(int value) => Uint8List.fromList([
    (value >> 24) & 0xFF,
    (value >> 16) & 0xFF,
    (value >> 8) & 0xFF,
    value & 0xFF,
  ]);

  static int _u32At(Uint8List data, int offset) =>
      (data[offset] << 24) |
      (data[offset + 1] << 16) |
      (data[offset + 2] << 8) |
      data[offset + 3];

  static int _u64At(Uint8List data, int offset) =>
      _u32At(data, offset + 4); // sizes here never exceed 32 bits in practice

  static List<int> _ascii(String value) =>
      value.codeUnits.map((unit) => unit & 0xFF).toList();

  static String _asciiAt(Uint8List data, int offset) =>
      String.fromCharCodes(data.sublist(offset, offset + 4));

  static List<int> _zeros(int count) => List<int>.filled(count, 0);
}

class _Box {
  const _Box(this.type, this.start, this.size, this.headerSize, this.end);

  final String type;
  final int start;
  final int size;
  final int headerSize;
  final int end;

  int get payloadStart => start + headerSize;
}
