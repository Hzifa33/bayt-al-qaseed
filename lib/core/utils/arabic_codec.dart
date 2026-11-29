import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Lossless 1-byte Arabic codec matching `tool/merge_databases.py`.
///
/// Encoding layout:
/// - `0x00..0x7E` -> ASCII directly (including `\t` and `\n`)
/// - `0x80..0xFF` -> Arabic Unicode block `U+0600..U+067F`
/// - `0x7F <len> <utf8...>` -> escape sequence for any other Unicode codepoint
class ArabicCodec {
  ArabicCodec._();

  static String unpack(Uint8List data, [int offset = 0, int? length]) {
    final end = length == null ? data.length : offset + length;
    if (offset < 0 || end > data.length || offset >= end) {
      return '';
    }
    final sb = StringBuffer();
    var i = offset;
    while (i < end) {
      final b = data[i];
      if (b < 0x7F) {
        sb.writeCharCode(b);
        i++;
      } else if (b >= 0x80) {
        sb.writeCharCode(0x0600 + (b & 0x7F));
        i++;
      } else {
        if (i + 1 >= end) break;
        final ln = data[i + 1];
        final sliceEnd = (i + 2 + ln <= end) ? i + 2 + ln : end;
        sb.write(utf8.decode(Uint8List.sublistView(data, i + 2, sliceEnd)));
        i = sliceEnd;
      }
    }
    return sb.toString();
  }

  static Uint8List decompressZlib(Uint8List compressed) {
    final decoded = zlib.decode(compressed);
    return decoded is Uint8List ? decoded : Uint8List.fromList(decoded);
  }

  /// Decodes a `content_blocks.data` blob: returns directly for raw 1-byte
  /// packed blocks (v9+) or inflates legacy per-block zlib blobs (v6-v8).
  static Uint8List decodeBlock(Uint8List rawBlob, {required bool isRaw}) {
    if (isRaw) return rawBlob;
    return decompressZlib(rawBlob);
  }

  static String decodeCompressedText(Uint8List? compressed) {
    if (compressed == null || compressed.isEmpty) return '';
    return unpack(decompressZlib(compressed));
  }
}

/// Small bounded LRU cache for decompressed `content_blocks` (~16 blocks ≈ 2.5 MB RAM).
class BlockLruCache {
  BlockLruCache({this.capacity = 16});

  final int capacity;
  final LinkedHashMap<int, Uint8List> _map = LinkedHashMap<int, Uint8List>();

  Uint8List? get(int blockId) {
    final val = _map.remove(blockId);
    if (val != null) {
      _map[blockId] = val;
    }
    return val;
  }

  void put(int blockId, Uint8List data) {
    _map.remove(blockId);
    _map[blockId] = data;
    while (_map.length > capacity) {
      _map.remove(_map.keys.first);
    }
  }

  void clear() => _map.clear();
}

/// Zero-allocation 1-byte Arabic search prefilter operating directly on raw
/// decoded `content_blocks` bytes before allocating Dart UTF-16 strings or
/// parsing `List<Verse>`.
///
/// Mirrors `ArabicNormalizer.normalize()` 100% identically so it is a
/// mathematically sound necessary-condition filter (zero false negatives).
class ArabicPackedMatcher {
  static const int _kSkip = 0x00;
  static const int _kEscape = 0x01;
  static const int _kSpace = 0x20;
  static const int _kNewline = 0x0A;

  static final Uint8List _normTable = _buildNormTable();

  static Uint8List _buildNormTable() {
    final t = Uint8List(256);
    // Default everything to space separator.
    t.fillRange(0, 256, _kSpace);

    // ASCII digits '0'..'9'
    for (var c = 0x30; c <= 0x39; c++) {
      t[c] = c;
    }
    // Escape sentinel
    t[0x7F] = _kEscape;

    // Arabic base letters U+0621..U+064A -> 0xA1..0xCA
    for (var cp = 0x0621; cp <= 0x064A; cp++) {
      t[0x80 | (cp - 0x0600)] = 0x80 | (cp - 0x0600);
    }

    // Skip diacritics (tashkeel), tatweel, and Arabic Letter Mark (U+061C)
    for (var cp = 0x0610; cp <= 0x061A; cp++) {
      t[0x80 | (cp - 0x0600)] = _kSkip;
    }
    t[0x80 | (0x061C - 0x0600)] = _kSkip;
    t[0x80 | (0x0640 - 0x0600)] = _kSkip;
    for (var cp = 0x064B; cp <= 0x065F; cp++) {
      t[0x80 | (cp - 0x0600)] = _kSkip;
    }
    t[0x80 | (0x0670 - 0x0600)] = _kSkip;

    // Unify Alef forms: أ إ آ ٱ -> ا (0xA7)
    t[0x80 | (0x0622 - 0x0600)] = 0xA7;
    t[0x80 | (0x0623 - 0x0600)] = 0xA7;
    t[0x80 | (0x0625 - 0x0600)] = 0xA7;
    t[0x80 | (0x0671 - 0x0600)] = 0xA7;

    // Unify Alef Maqsura: ى -> ي (0xCA)
    t[0x80 | (0x0649 - 0x0600)] = 0xCA;

    // Unify Taa Marbuta: ة -> ه (0xC7)
    t[0x80 | (0x0629 - 0x0600)] = 0xC7;

    return t;
  }

  /// Packs an already-normalized Arabic string (output of `ArabicNormalizer.normalize`)
  /// into the 1-byte normalized alphabet used by [_normTable].
  static Uint8List packNormalized(String normalized) {
    final len = normalized.length;
    final out = Uint8List(len);
    for (var i = 0; i < len; i++) {
      final c = normalized.codeUnitAt(i);
      if (c == 0x20 || (c >= 0x30 && c <= 0x39)) {
        out[i] = c;
      } else if (c >= 0x0621 && c <= 0x064A) {
        out[i] = 0x80 | (c - 0x0600);
      } else {
        out[i] = _kSpace;
      }
    }
    return out;
  }

  Uint8List _buf = Uint8List(4096);
  final List<int> _lineStarts = List<int>.filled(256, 0, growable: true);

  void _ensureCapacity(int needed) {
    if (_buf.length >= needed) return;
    var cap = _buf.length;
    while (cap < needed) {
      cap <<= 1;
    }
    _buf = Uint8List(cap);
  }

  /// Normalizes `block[offset .. offset + length]` into `_buf`, returning the
  /// normalized length. When [preserveNewlines] is true, `\n` boundaries are
  /// recorded in `_lineStarts` (and still emitted as `_kSpace` in `_buf`).
  int _normalizeIntoBuffer(
    Uint8List block,
    int offset,
    int length, {
    required bool preserveNewlines,
  }) {
    final end = offset + length;
    if (offset < 0 || end > block.length || offset >= end) return 0;

    // Worst case: every 3-byte Lam-Alef escape could expand to 2 bytes (smaller),
    // so `length + 4` is always sufficient.
    _ensureCapacity(length + 4);
    final out = _buf;
    final tbl = _normTable;
    var outLen = 0;
    var lastWasSpace = true;
    var lineCount = 0;
    if (preserveNewlines) {
      _lineStarts[0] = 0;
      lineCount = 1;
    }

    var i = offset;
    while (i < end) {
      final b = block[i];
      if (preserveNewlines && b == _kNewline) {
        if (!lastWasSpace) {
          out[outLen++] = _kSpace;
          lastWasSpace = true;
        }
        if (lineCount >= _lineStarts.length) {
          _lineStarts.add(outLen);
        } else {
          _lineStarts[lineCount] = outLen;
        }
        lineCount++;
        i++;
        continue;
      }

      final mapped = tbl[b];
      if (mapped == _kSkip) {
        i++;
        continue;
      }
      if (mapped == _kSpace) {
        if (!lastWasSpace) {
          out[outLen++] = _kSpace;
          lastWasSpace = true;
        }
        i++;
        continue;
      }
      if (mapped != _kEscape) {
        out[outLen++] = mapped;
        lastWasSpace = false;
        i++;
        continue;
      }

      // Handle 0x7F <len> <utf8...> escape inline.
      if (i + 1 >= end) break;
      final ln = block[i + 1];
      final escStart = i + 2;
      final escEnd = escStart + ln;
      i = escEnd <= end ? escEnd : end;
      if (escEnd > end) break;

      if (ln == 2) {
        final b0 = block[escStart];
        final b1 = block[escStart + 1];
        if (b0 == 0xDB && b1 == 0x8C) {
          // Farsi Yeh (U+06CC) -> ي (0xCA)
          out[outLen++] = 0xCA;
          lastWasSpace = false;
          continue;
        }
        if (b0 == 0xDA && b1 == 0xA9) {
          // Farsi Kaf (U+06A9) -> ك (0xC3)
          out[outLen++] = 0xC3;
          lastWasSpace = false;
          continue;
        }
        if (b0 == 0xDB && b1 >= 0x96 && b1 <= 0xAD) {
          // Quranic diacritics U+06D6..U+06ED -> skip
          continue;
        }
      } else if (ln == 3) {
        final b0 = block[escStart];
        final b1 = block[escStart + 1];
        final b2 = block[escStart + 2];
        if (b0 == 0xE2 &&
            ((b1 == 0x80 &&
                    ((b2 >= 0x8B && b2 <= 0x8F) ||
                        (b2 >= 0xAA && b2 <= 0xAE))) ||
                (b1 == 0x81 && b2 >= 0xA6 && b2 <= 0xA9))) {
          // Zero-width / bidi invisible format marks -> skip
          continue;
        }
        if (b0 == 0xEF && b1 == 0xBB) {
          if (b2 == 0xBF) {
            // U+FEFF BOM -> skip
            continue;
          }
          if (b2 >= 0xB5 && b2 <= 0xBC) {
            // Lam-Alef presentation ligatures U+FEF5..U+FEFC -> لا
            out[outLen++] = 0xC4;
            out[outLen++] = 0xA7;
            lastWasSpace = false;
            continue;
          }
        }
      }

      if (!lastWasSpace) {
        out[outLen++] = _kSpace;
        lastWasSpace = true;
      }
    }

    if (preserveNewlines) {
      if (lineCount >= _lineStarts.length) {
        _lineStarts.add(outLen);
      } else {
        _lineStarts[lineCount] = outLen;
      }
      _lastLineCount = lineCount;
      return outLen;
    }
    if (outLen > 0 && out[outLen - 1] == _kSpace) {
      outLen--;
    }
    return outLen;
  }

  int _lastLineCount = 0;

  static bool _containsBytes(
    Uint8List hay,
    int start,
    int end,
    Uint8List needle, {
    required bool wholeWord,
  }) {
    final nLen = needle.length;
    if (nLen == 0) return true;
    final limit = end - nLen;
    if (limit < start) return false;
    final first = needle[0];

    outer:
    for (var i = start; i <= limit; i++) {
      if (hay[i] != first) continue;
      if (wholeWord && i > start && hay[i - 1] != _kSpace) continue;
      for (var j = 1; j < nLen; j++) {
        if (hay[i + j] != needle[j]) continue outer;
      }
      if (wholeWord) {
        final after = i + nLen;
        if (after < end && hay[after] != _kSpace) continue;
      }
      return true;
    }
    return false;
  }

  /// Necessary-condition check for `exactSequence` mode.
  /// Collapses `\n` to space so Mukhammas cross-line stanzas are never missed.
  bool couldMatchExactSequence(
    Uint8List block,
    int offset,
    int length,
    Uint8List packedPhrase, {
    required bool wholeWord,
  }) {
    final normLen = _normalizeIntoBuffer(
      block,
      offset,
      length,
      preserveNewlines: false,
    );
    if (normLen < packedPhrase.length) return false;
    return _containsBytes(
      _buf,
      0,
      normLen,
      packedPhrase,
      wholeWord: wholeWord,
    );
  }

  /// Necessary-condition check for `sameVerse` mode.
  /// Checks a 5-raw-line sliding window so standard couplets (1 line),
  /// 2-2-1 Mukhammas stanzas (3 lines), and 5x1 Mukhammas stanzas (5 lines)
  /// are never falsely rejected.
  bool couldMatchSameVerse(
    Uint8List block,
    int offset,
    int length,
    List<Uint8List> packedTokens, {
    required bool wholeWord,
  }) {
    if (packedTokens.isEmpty) return false;
    final normLen = _normalizeIntoBuffer(
      block,
      offset,
      length,
      preserveNewlines: true,
    );
    if (normLen == 0) return false;

    final lines = _lastLineCount;
    if (lines <= 5) {
      for (final tok in packedTokens) {
        if (!_containsBytes(_buf, 0, normLen, tok, wholeWord: wholeWord)) {
          return false;
        }
      }
      return true;
    }

    // Sliding window of 5 raw lines (guaranteed superset of any verse or Mukhammas stanza).
    final firstTok = packedTokens[0];
    const windowSpan = 5;
    for (var startLine = 0; startLine < lines; startLine++) {
      final wStart = _lineStarts[startLine];
      final endLine = (startLine + windowSpan <= lines)
          ? startLine + windowSpan
          : lines;
      final wEnd = _lineStarts[endLine];
      if (wEnd <= wStart) continue;
      if (!_containsBytes(_buf, wStart, wEnd, firstTok, wholeWord: wholeWord)) {
        continue;
      }
      var allFound = true;
      for (var k = 1; k < packedTokens.length; k++) {
        if (!_containsBytes(
          _buf,
          wStart,
          wEnd,
          packedTokens[k],
          wholeWord: wholeWord,
        )) {
          allFound = false;
          break;
        }
      }
      if (allFound) return true;
    }
    return false;
  }
}
