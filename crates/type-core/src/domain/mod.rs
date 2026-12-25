//! Note data types now live in the `type-note` crate; these re-exports keep
//! the `type_core::domain::…` paths.

pub use type_note::{note_preview, notes, tag_registry};

pub mod mailbox_sync;
