import "dart:io";
import "dart:typed_data";

/// Seconds between the MP4 epoch (1904-01-01 UTC) and the Unix epoch.
const _mp4EpochOffset = 2082844800;

/// Upper bound on the size of a `moov` box we are willing to read into memory.
const _maxMoovSize = 64 * 1024 * 1024;

/// Box types that may start an MP4 / QuickTime file.
const _leadingBoxTypes = {"ftyp", "moov", "mdat", "free", "skip", "wide"};

/// Whether [file] is an MP4 / QuickTime file whose movie header has no usable
/// creation date.
///
/// Android's media scanner takes a video's DATE_TAKEN from this date and
/// leaves it empty when the date is zero or the Unix epoch, which is what
/// WhatsApp writes. Galleries then show such videos at the time they were
/// saved to the device.
Future<bool> isMp4CreationDateMissing(File file) async {
  final raf = await file.open();
  try {
    final fields = await _readHeaderTimes(raf);
    if (fields == null) return false;
    final movie = fields.where((f) => f.isMovieHeader);
    return movie.isNotEmpty && movie.first.creationIsMissing;
  } finally {
    await raf.close();
  }
}

/// Writes [date] as the creation and modification time of every movie, track
/// and media header in [file] that has no usable creation date, in place.
///
/// Only header fields are rewritten, so the file keeps its size and the media
/// data is untouched. Returns whether the file was changed.
Future<bool> fillMissingMp4CreationDate(File file, DateTime date) async {
  final seconds = date.toUtc().millisecondsSinceEpoch ~/ 1000 + _mp4EpochOffset;
  // FileMode.append opens for reading and writing without truncating.
  final raf = await file.open(mode: FileMode.append);
  try {
    final fields = await _readHeaderTimes(raf);
    if (fields == null) return false;
    final missing = fields.where((f) => f.creationIsMissing).toList();
    if (missing.isEmpty) return false;
    if (missing.any((f) => !f.is64Bit && seconds > 0xFFFFFFFF)) return false;
    for (final field in missing) {
      final bytes = ByteData(field.is64Bit ? 16 : 8);
      if (field.is64Bit) {
        bytes.setUint64(0, seconds);
        bytes.setUint64(8, seconds);
      } else {
        bytes.setUint32(0, seconds);
        bytes.setUint32(4, seconds);
      }
      await raf.setPosition(field.offset);
      await raf.writeFrom(bytes.buffer.asUint8List());
    }
    return true;
  } finally {
    await raf.close();
  }
}

class _HeaderTime {
  /// File offset of the creation time, which the modification time follows.
  final int offset;
  final bool is64Bit;
  final bool isMovieHeader;
  final int creationTime;

  _HeaderTime(this.offset, this.is64Bit, this.isMovieHeader, this.creationTime);

  bool get creationIsMissing => creationTime <= _mp4EpochOffset;
}

/// Returns the creation time fields of the `mvhd`, `tkhd` and `mdhd` boxes,
/// or null if [raf] is not an MP4 / QuickTime file we can read.
Future<List<_HeaderTime>?> _readHeaderTimes(RandomAccessFile raf) async {
  final length = await raf.length();
  var offset = 0;
  var first = true;
  while (offset + 8 <= length) {
    await raf.setPosition(offset);
    final header = ByteData.sublistView(
      await raf.read(offset + 16 <= length ? 16 : 8),
    );
    var size = header.getUint32(0);
    final type = String.fromCharCodes(
      header.buffer.asUint8List(header.offsetInBytes + 4, 4),
    );
    if (first && !_leadingBoxTypes.contains(type)) return null;
    first = false;
    var headerSize = 8;
    if (size == 1) {
      if (header.lengthInBytes < 16) return null;
      size = header.getUint64(8);
      headerSize = 16;
    } else if (size == 0) {
      size = length - offset;
    }
    if (size < headerSize || offset + size > length) return null;
    if (type == "moov") {
      if (size > _maxMoovSize) return null;
      await raf.setPosition(offset);
      final moov = ByteData.sublistView(await raf.read(size));
      final fields = <_HeaderTime>[];
      _collectHeaderTimes(moov, headerSize, size, offset, fields);
      return fields;
    }
    offset += size;
  }
  return null;
}

void _collectHeaderTimes(
  ByteData data,
  int start,
  int end,
  int fileOffset,
  List<_HeaderTime> fields,
) {
  var offset = start;
  while (offset + 8 <= end) {
    var size = data.getUint32(offset);
    final type = String.fromCharCodes(
      data.buffer.asUint8List(data.offsetInBytes + offset + 4, 4),
    );
    var headerSize = 8;
    if (size == 1) {
      if (offset + 16 > end) return;
      size = data.getUint64(offset + 8);
      headerSize = 16;
    } else if (size == 0) {
      size = end - offset;
    }
    if (size < headerSize || offset + size > end) return;
    if (type == "trak" || type == "mdia") {
      _collectHeaderTimes(
        data,
        offset + headerSize,
        offset + size,
        fileOffset,
        fields,
      );
    } else if (type == "mvhd" || type == "tkhd" || type == "mdhd") {
      final body = offset + headerSize;
      final is64Bit = data.getUint8(body) == 1;
      final timeOffset = body + 4;
      if (timeOffset + (is64Bit ? 16 : 8) <= offset + size) {
        fields.add(
          _HeaderTime(
            fileOffset + timeOffset,
            is64Bit,
            type == "mvhd",
            is64Bit ? data.getUint64(timeOffset) : data.getUint32(timeOffset),
          ),
        );
      }
    }
    offset += size;
  }
}
