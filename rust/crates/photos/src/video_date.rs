use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Seek, SeekFrom, Write};
use std::ops::Range;
use std::path::Path;

const MP4_EPOCH_OFFSET: u64 = 2_082_844_800;
const MAX_MOOV_SIZE: u64 = 64 * 1024 * 1024;
const LEADING_BOX_TYPES: [[u8; 4]; 6] =
    [*b"ftyp", *b"moov", *b"mdat", *b"free", *b"skip", *b"wide"];

struct BoxHeader {
    kind: [u8; 4],
    header_len: u64,
    size: u64,
}

struct HeaderTime {
    offset: u64,
    wide: bool,
    movie: bool,
    creation: u64,
}

impl HeaderTime {
    fn is_missing(&self) -> bool {
        self.creation <= MP4_EPOCH_OFFSET
    }
}

pub fn creation_date_missing<R: Read + Seek>(source: &mut R) -> io::Result<bool> {
    Ok(read_header_times(source)?
        .and_then(|times| times.into_iter().find(|time| time.movie))
        .is_some_and(|time| time.is_missing()))
}

pub fn fill_missing_creation_date<F: Read + Write + Seek>(
    file: &mut F,
    created_at_micros: i64,
) -> io::Result<bool> {
    let Some(seconds) = mp4_seconds(created_at_micros) else {
        return Ok(false);
    };
    let Some(times) = read_header_times(file)? else {
        return Ok(false);
    };
    let missing: Vec<_> = times.into_iter().filter(HeaderTime::is_missing).collect();
    if missing.is_empty() {
        return Ok(false);
    }
    let narrow = u32::try_from(seconds).ok();
    if narrow.is_none() && missing.iter().any(|time| !time.wide) {
        return Ok(false);
    }
    for time in &missing {
        file.seek(SeekFrom::Start(time.offset))?;
        match narrow {
            Some(narrow) if !time.wide => {
                file.write_all(&narrow.to_be_bytes())?;
                file.write_all(&narrow.to_be_bytes())?;
            }
            _ => {
                file.write_all(&seconds.to_be_bytes())?;
                file.write_all(&seconds.to_be_bytes())?;
            }
        }
    }
    file.flush()?;
    Ok(true)
}

pub fn copy_with_creation_date(
    source: &Path,
    destination: &Path,
    created_at_micros: i64,
) -> io::Result<bool> {
    if mp4_seconds(created_at_micros).is_none() {
        return Ok(false);
    }
    let mut input = File::open(source)?;
    if !creation_date_missing(&mut input)? {
        return Ok(false);
    }
    input.rewind()?;
    let mut output = OpenOptions::new()
        .read(true)
        .write(true)
        .create_new(true)
        .open(destination)?;
    let result = write_dated_copy(&mut input, &mut output, created_at_micros);
    drop(output);
    if !matches!(result, Ok(true)) {
        let _ = fs::remove_file(destination);
    }
    result
}

fn write_dated_copy(
    input: &mut File,
    output: &mut File,
    created_at_micros: i64,
) -> io::Result<bool> {
    io::copy(input, output)?;
    let filled = fill_missing_creation_date(output, created_at_micros)?;
    if filled {
        output.sync_all()?;
    }
    Ok(filled)
}

fn mp4_seconds(created_at_micros: i64) -> Option<u64> {
    let unix_seconds = u64::try_from(created_at_micros.div_euclid(1_000_000)).ok()?;
    if unix_seconds == 0 {
        return None;
    }
    unix_seconds.checked_add(MP4_EPOCH_OFFSET)
}

fn read_header_times<R: Read + Seek>(source: &mut R) -> io::Result<Option<Vec<HeaderTime>>> {
    let len = source.seek(SeekFrom::End(0))?;
    let mut offset = 0;
    while len - offset >= 8 {
        source.seek(SeekFrom::Start(offset))?;
        let mut bytes = [0; 16];
        let read = if len - offset >= 16 { 16 } else { 8 };
        source.read_exact(&mut bytes[..read])?;
        let Some(header) = parse_box(&bytes[..read], len - offset) else {
            return Ok(None);
        };
        if offset == 0 && !LEADING_BOX_TYPES.contains(&header.kind) {
            return Ok(None);
        }
        if &header.kind == b"moov" {
            if header.size > MAX_MOOV_SIZE {
                return Ok(None);
            }
            let (Ok(size), Ok(header_len)) = (
                usize::try_from(header.size),
                usize::try_from(header.header_len),
            ) else {
                return Ok(None);
            };
            let mut moov = vec![0; size];
            source.seek(SeekFrom::Start(offset))?;
            source.read_exact(&mut moov)?;
            let mut times = Vec::new();
            collect_header_times(&moov, header_len..size, *b"moov", offset, &mut times);
            return Ok(Some(times));
        }
        offset += header.size;
    }
    Ok(None)
}

fn parse_box(bytes: &[u8], remaining: u64) -> Option<BoxHeader> {
    let size = u32::from_be_bytes(bytes.get(..4)?.try_into().ok()?);
    let kind = bytes.get(4..8)?.try_into().ok()?;
    let (header_len, size) = match size {
        0 => (8, remaining),
        1 => (16, u64::from_be_bytes(bytes.get(8..16)?.try_into().ok()?)),
        size => (8, u64::from(size)),
    };
    (header_len <= size && size <= remaining).then_some(BoxHeader {
        kind,
        header_len,
        size,
    })
}

fn child_boxes(data: &[u8], range: Range<usize>) -> Vec<([u8; 4], Range<usize>)> {
    let mut boxes = Vec::new();
    let mut offset = range.start;
    while let Some(bytes) = data.get(offset..range.end) {
        let Some(header) = parse_box(bytes, bytes.len() as u64) else {
            break;
        };
        let (Ok(size), Ok(header_len)) = (
            usize::try_from(header.size),
            usize::try_from(header.header_len),
        ) else {
            break;
        };
        boxes.push((header.kind, offset + header_len..offset + size));
        offset += size;
    }
    boxes
}

fn collect_header_times(
    data: &[u8],
    range: Range<usize>,
    parent: [u8; 4],
    file_offset: u64,
    times: &mut Vec<HeaderTime>,
) {
    for (kind, child) in child_boxes(data, range) {
        match (&parent, &kind) {
            (b"moov", b"trak") | (b"trak", b"mdia") => {
                collect_header_times(data, child, kind, file_offset, times);
            }
            (b"moov", b"mvhd") | (b"trak", b"tkhd") | (b"mdia", b"mdhd") => {
                times.extend(header_time(data, child, &kind == b"mvhd", file_offset));
            }
            _ => {}
        }
    }
}

fn header_time(
    data: &[u8],
    range: Range<usize>,
    movie: bool,
    file_offset: u64,
) -> Option<HeaderTime> {
    let body = data.get(range.clone())?;
    let wide = *body.first()? == 1;
    let creation = if wide {
        u64::from_be_bytes(body.get(4..20)?.get(..8)?.try_into().ok()?)
    } else {
        u64::from(u32::from_be_bytes(
            body.get(4..12)?.get(..4)?.try_into().ok()?,
        ))
    };
    Some(HeaderTime {
        offset: file_offset + (range.start + 4) as u64,
        wide,
        movie,
        creation,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    const CAPTURED_AT_MICROS: i64 = 1_616_236_200_000_000;
    const EXPECTED: u64 = 1_616_236_200 + MP4_EPOCH_OFFSET;

    fn mp4_box(kind: [u8; 4], payload: &[u8]) -> Vec<u8> {
        let size = u32::try_from(8 + payload.len()).unwrap();
        let mut bytes = size.to_be_bytes().to_vec();
        bytes.extend_from_slice(&kind);
        bytes.extend_from_slice(payload);
        bytes
    }

    fn time_box(kind: [u8; 4], version: u8, creation: u64) -> Vec<u8> {
        let mut payload = vec![version, 0, 0, 0];
        if version == 1 {
            payload.extend_from_slice(&creation.to_be_bytes());
            payload.extend_from_slice(&creation.to_be_bytes());
        } else {
            let creation = u32::try_from(creation).unwrap();
            payload.extend_from_slice(&creation.to_be_bytes());
            payload.extend_from_slice(&creation.to_be_bytes());
        }
        payload.extend_from_slice(&[0; 4]);
        mp4_box(kind, &payload)
    }

    fn mp4(movie_creation: u64, track_creation: u64, moov_last: bool) -> Vec<u8> {
        let ftyp = mp4_box(*b"ftyp", b"isom\0\0\x02\0");
        let mdat = mp4_box(*b"mdat", &[7; 64]);
        let mdia = mp4_box(*b"mdia", &time_box(*b"mdhd", 1, track_creation));
        let trak = mp4_box(
            *b"trak",
            &[time_box(*b"tkhd", 0, track_creation), mdia].concat(),
        );
        let moov = mp4_box(
            *b"moov",
            &[time_box(*b"mvhd", 0, movie_creation), trak].concat(),
        );
        if moov_last {
            [ftyp, mdat, moov].concat()
        } else {
            [ftyp, moov, mdat].concat()
        }
    }

    fn creation_times(bytes: &[u8]) -> Vec<u64> {
        let mut cursor = Cursor::new(bytes);
        read_header_times(&mut cursor)
            .unwrap()
            .unwrap()
            .iter()
            .map(|time| time.creation)
            .collect()
    }

    #[test]
    fn fills_a_unix_epoch_placeholder() {
        for moov_last in [false, true] {
            let original = mp4(MP4_EPOCH_OFFSET, MP4_EPOCH_OFFSET, moov_last);
            let mut file = Cursor::new(original.clone());

            assert!(creation_date_missing(&mut file).unwrap());
            assert!(fill_missing_creation_date(&mut file, CAPTURED_AT_MICROS).unwrap());

            let patched = file.into_inner();
            assert_eq!(patched.len(), original.len());
            assert_eq!(creation_times(&patched), [EXPECTED; 3]);
            assert!(!creation_date_missing(&mut Cursor::new(patched)).unwrap());
        }
    }

    #[test]
    fn fills_a_zero_date() {
        let mut file = Cursor::new(mp4(0, 0, false));

        assert!(creation_date_missing(&mut file).unwrap());
        assert!(fill_missing_creation_date(&mut file, CAPTURED_AT_MICROS).unwrap());
        assert_eq!(creation_times(file.get_ref()), [EXPECTED; 3]);
    }

    #[test]
    fn leaves_a_real_date_untouched() {
        let real = 1_795_996_800 + MP4_EPOCH_OFFSET;
        let original = mp4(real, real, false);
        let mut file = Cursor::new(original.clone());

        assert!(!creation_date_missing(&mut file).unwrap());
        assert!(!fill_missing_creation_date(&mut file, CAPTURED_AT_MICROS).unwrap());
        assert_eq!(file.into_inner(), original);
    }

    #[test]
    fn ignores_files_that_are_not_mp4() {
        let original = [[0x1a, 0x45, 0xdf, 0xa3].as_slice(), &[0; 60]].concat();
        let mut file = Cursor::new(original.clone());

        assert!(!creation_date_missing(&mut file).unwrap());
        assert!(!fill_missing_creation_date(&mut file, CAPTURED_AT_MICROS).unwrap());
        assert_eq!(file.into_inner(), original);
    }

    #[test]
    fn ignores_truncated_files() {
        let full = mp4(0, 0, true);
        let mut file = Cursor::new(full[..full.len() - 40].to_vec());

        assert!(!creation_date_missing(&mut file).unwrap());
        assert!(!fill_missing_creation_date(&mut file, CAPTURED_AT_MICROS).unwrap());
    }

    #[test]
    fn ignores_capture_times_at_or_before_the_unix_epoch() {
        let mut file = Cursor::new(mp4(0, 0, false));

        assert!(!fill_missing_creation_date(&mut file, 0).unwrap());
        assert!(!fill_missing_creation_date(&mut file, -1_000_000).unwrap());
        assert_eq!(creation_times(file.get_ref()), [0; 3]);
    }

    #[test]
    fn copies_and_dates_an_undated_video() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("source.mp4");
        let destination = dir.path().join("dated.mp4");
        let original = mp4(MP4_EPOCH_OFFSET, MP4_EPOCH_OFFSET, true);
        fs::write(&source, &original).unwrap();

        assert!(copy_with_creation_date(&source, &destination, CAPTURED_AT_MICROS).unwrap());

        assert_eq!(fs::read(&source).unwrap(), original);
        assert_eq!(
            creation_times(&fs::read(&destination).unwrap()),
            [EXPECTED; 3]
        );
    }

    #[test]
    fn makes_no_copy_of_a_dated_video() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("source.mp4");
        let destination = dir.path().join("dated.mp4");
        let real = 1_795_996_800 + MP4_EPOCH_OFFSET;
        fs::write(&source, mp4(real, real, false)).unwrap();

        assert!(!copy_with_creation_date(&source, &destination, CAPTURED_AT_MICROS).unwrap());
        assert!(!destination.exists());
    }

    #[test]
    fn keeps_an_existing_destination() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("source.mp4");
        let destination = dir.path().join("dated.mp4");
        fs::write(&source, mp4(0, 0, false)).unwrap();
        fs::write(&destination, b"existing").unwrap();

        assert!(copy_with_creation_date(&source, &destination, CAPTURED_AT_MICROS).is_err());
        assert_eq!(fs::read(&destination).unwrap(), b"existing");
    }
}
