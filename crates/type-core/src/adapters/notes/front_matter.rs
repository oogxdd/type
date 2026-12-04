//! Front-matter writes. Parsing and rendering live in `type_note::front_matter`.

use std::{fs, path::Path};

use crate::encrypt_note_body_for_write;

use super::NoteFrontMatter;

pub use type_note::front_matter::{parse_note_front_matter, render_note_with_front_matter};

/// Write a note to disk, encrypting the body if security is enabled.
pub fn write_note_with_front_matter(
    path: &Path,
    meta: &NoteFrontMatter,
    body: &str,
) -> Result<(), String> {
    crate::application::workspace::with_workspace_write(
        path.parent().ok_or("Missing note folder.")?,
        || write_note_with_front_matter_unlocked(path, meta, body),
    )
}

fn write_note_with_front_matter_unlocked(
    path: &Path,
    meta: &NoteFrontMatter,
    body: &str,
) -> Result<(), String> {
    let body_to_write = encrypt_note_body_for_write(body)?;
    let serialized = render_note_with_front_matter(meta, &body_to_write);
    fs::write(path, serialized).map_err(|error| error.to_string())
}

/// Header-only writes must not add separator blank lines or re-encrypt the body.
pub(super) fn write_note_metadata(path: &Path, meta: &NoteFrontMatter) -> Result<(), String> {
    let raw = fs::read_to_string(path).map_err(|e| e.to_string())?;
    let body = [("---\n", "\n---\n"), ("---\r\n", "\r\n---\r\n")].iter()
        .find_map(|(opening, closing)| raw.strip_prefix(opening).and_then(|rest| {
            rest.find(closing).map(|index| &rest[index + closing.len()..])
        })).unwrap_or(&raw);
    let mut header = render_note_with_front_matter(meta, "");
    header.pop(); // renderer's extra blank separator already belongs to the persisted body
    header.push_str(body);
    fs::write(path, header).map_err(|e| e.to_string())
}
