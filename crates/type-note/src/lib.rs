//! The Type note format, with no I/O: note data types, the front-matter
//! header, `key:: value` properties, tag names and list previews.
//!
//! This crate is the bottom layer: it depends on no other Type crate, and
//! nothing here touches the filesystem, the clock or the network. See
//! docs/architecture/12-modular-core.md.

pub mod front_matter;
pub mod note_preview;
pub mod notes;
pub mod properties;
pub mod tag_registry;
