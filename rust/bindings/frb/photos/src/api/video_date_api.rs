use std::path::Path;

use ente_photos::video_date::copy_with_creation_date;

pub fn copy_video_with_creation_date(
    source_path: String,
    destination_path: String,
    created_at_micros: i64,
) -> Result<bool, String> {
    copy_with_creation_date(
        Path::new(&source_path),
        Path::new(&destination_path),
        created_at_micros,
    )
    .map_err(|err| format!("failed to write video creation date: {err}"))
}
