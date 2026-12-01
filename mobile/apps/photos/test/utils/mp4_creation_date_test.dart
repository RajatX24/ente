import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:photos/utils/mp4_creation_date.dart';

const _mp4EpochOffset = 2082844800;

Uint8List _box(String type, List<int> payload) {
  final data = ByteData(8 + payload.length);
  data.setUint32(0, 8 + payload.length);
  for (var i = 0; i < 4; i++) {
    data.setUint8(4 + i, type.codeUnitAt(i));
  }
  final bytes = data.buffer.asUint8List();
  bytes.setRange(8, bytes.length, payload);
  return bytes;
}

/// A full box with version 0 (32-bit times) or 1 (64-bit times), followed by
/// a few bytes standing in for the rest of the header.
Uint8List _timeBox(String type, int version, int creation) {
  final data = ByteData(version == 1 ? 24 : 16);
  data.setUint8(0, version);
  if (version == 1) {
    data.setUint64(4, creation);
    data.setUint64(12, creation);
  } else {
    data.setUint32(4, creation);
    data.setUint32(8, creation);
  }
  return _box(type, data.buffer.asUint8List());
}

Uint8List _mp4({
  required int movieCreation,
  int trackCreation = _mp4EpochOffset,
  bool moovLast = false,
}) {
  final ftyp = _box("ftyp", "isom\x00\x00\x02\x00".codeUnits);
  final mdat = _box("mdat", List.filled(64, 7));
  final moov = _box("moov", [
    ..._timeBox("mvhd", 0, movieCreation),
    ..._box("trak", [
      ..._timeBox("tkhd", 0, trackCreation),
      ..._box("mdia", _timeBox("mdhd", 1, trackCreation)),
    ]),
  ]);
  return Uint8List.fromList(
    moovLast ? [...ftyp, ...mdat, ...moov] : [...ftyp, ...moov, ...mdat],
  );
}

List<int> _creationTimes(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final times = <int>[];
  for (final type in ["mvhd", "tkhd", "mdhd"]) {
    final at = String.fromCharCodes(bytes).indexOf(type);
    final body = at + 4;
    times.add(
      data.getUint8(body) == 1
          ? data.getUint64(body + 4)
          : data.getUint32(body + 4),
    );
  }
  return times;
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp("mp4_creation_date_test");
  });

  tearDown(() async {
    await dir.delete(recursive: true);
  });

  Future<File> write(List<int> bytes) =>
      File("${dir.path}/video.mp4").writeAsBytes(bytes);

  final date = DateTime.utc(2021, 3, 20, 10, 30);
  final expected = date.millisecondsSinceEpoch ~/ 1000 + _mp4EpochOffset;

  for (final moovLast in [false, true]) {
    test("fills a Unix epoch placeholder date (moovLast: $moovLast)", () async {
      final original = _mp4(movieCreation: _mp4EpochOffset, moovLast: moovLast);
      final file = await write(original);

      expect(await isMp4CreationDateMissing(file), isTrue);
      expect(await fillMissingMp4CreationDate(file, date), isTrue);

      final patched = await file.readAsBytes();
      expect(patched.length, original.length);
      expect(_creationTimes(patched), [expected, expected, expected]);
      expect(await isMp4CreationDateMissing(file), isFalse);
    });
  }

  test("fills a zero date", () async {
    final file = await write(_mp4(movieCreation: 0, trackCreation: 0));

    expect(await isMp4CreationDateMissing(file), isTrue);
    expect(await fillMissingMp4CreationDate(file, date), isTrue);
    expect(_creationTimes(await file.readAsBytes()), [
      expected,
      expected,
      expected,
    ]);
  });

  test("leaves a real date untouched", () async {
    final real =
        DateTime.utc(2026, 11, 25).millisecondsSinceEpoch ~/ 1000 +
        _mp4EpochOffset;
    final original = _mp4(movieCreation: real, trackCreation: real);
    final file = await write(original);

    expect(await isMp4CreationDateMissing(file), isFalse);
    expect(await fillMissingMp4CreationDate(file, date), isFalse);
    expect(await file.readAsBytes(), original);
  });

  test("ignores files that are not MP4", () async {
    final original = [0x1A, 0x45, 0xDF, 0xA3, ...List.filled(60, 0)];
    final file = await write(original);

    expect(await isMp4CreationDateMissing(file), isFalse);
    expect(await fillMissingMp4CreationDate(file, date), isFalse);
    expect(await file.readAsBytes(), original);
  });

  test("ignores truncated files", () async {
    final full = _mp4(movieCreation: 0, moovLast: true);
    final file = await write(full.sublist(0, full.length - 40));

    expect(await isMp4CreationDateMissing(file), isFalse);
    expect(await fillMissingMp4CreationDate(file, date), isFalse);
  });
}
