//! Ctrl+D / Ctrl+U in a sidebar tree: half a viewport, as in the Vim editor,
//! or from one group (day, folder) to the next. Both keep the moved selection
//! on screen and never wrap around.
use gpui_kit::{
    Context, Pixels, ScrollStrategy,
    component::tree::{TreeEntry, TreeState},
    px,
};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SidebarPaging {
    #[default]
    HalfPage,
    Groups,
}

impl SidebarPaging {
    pub fn label(self) -> &'static str {
        match self {
            Self::HalfPage => "Half page",
            Self::Groups => "Day / folder",
        }
    }
    pub fn other(self) -> Self {
        match self {
            Self::HalfPage => Self::Groups,
            Self::Groups => Self::HalfPage,
        }
    }
}

/// `rows` down or up from `current`, clamped to the list.
pub fn half_page(current: usize, len: usize, rows: usize, down: bool) -> usize {
    if len == 0 {
        return 0;
    }
    if down {
        current.saturating_add(rows).min(len - 1)
    } else {
        current.min(len - 1).saturating_sub(rows)
    }
}

/// The next group start below `current`, or the closest one above it, like
/// Vim's paragraph motions: the last/first row once no group remains.
pub fn group(stops: &[bool], current: usize, down: bool) -> usize {
    if stops.is_empty() {
        return 0;
    }
    if down {
        (current + 1..stops.len())
            .find(|&ix| stops[ix])
            .unwrap_or(stops.len() - 1)
    } else {
        (0..current.min(stops.len()))
            .rev()
            .find(|&ix| stops[ix])
            .unwrap_or(0)
    }
}

/// The topmost visible row and how many rows fit, from the last layout.
fn viewport(tree: &TreeState, len: usize) -> Option<(usize, usize)> {
    let state = tree.scroll_handle().0.borrow();
    let size = state.last_item_size?;
    if len == 0 {
        return None;
    }
    let row: Pixels = size.contents.height / len as f32;
    if row <= px(0.) {
        return None;
    }
    let rows = (size.item.height / row).floor().max(1.) as usize;
    let top = (-state.base_handle.offset().y / row).floor().max(0.) as usize;
    Some((top, rows))
}

/// Moves the selection one step and returns the new row, if any row exists.
/// `stop` marks group starts for [`SidebarPaging::Groups`].
pub fn page(
    tree: &mut TreeState,
    mode: SidebarPaging,
    down: bool,
    stop: impl Fn(&TreeEntry) -> bool,
    cx: &mut Context<TreeState>,
) -> Option<usize> {
    let mut len = 0;
    while tree.entry(len).is_some() {
        len += 1;
    }
    if len == 0 {
        return None;
    }
    let current = tree.selected_index().unwrap_or(0).min(len - 1);
    let view = viewport(tree, len);
    let next = match mode {
        SidebarPaging::HalfPage => {
            let rows = view.map(|(_, rows)| (rows / 2).max(1)).unwrap_or(10);
            let next = half_page(current, len, rows, down);
            match view {
                // Scroll with the selection, as Ctrl-D does in the editor.
                Some((top, rows_visible)) if (top..top + rows_visible).contains(&current) => {
                    let moved = next.abs_diff(current);
                    let top = if down {
                        top + moved
                    } else {
                        top.saturating_sub(moved)
                    };
                    tree.scroll_handle()
                        .scroll_to_item_strict(top.min(len - 1), ScrollStrategy::Top);
                }
                _ => tree.scroll_to_item(next, ScrollStrategy::Nearest),
            }
            next
        }
        SidebarPaging::Groups => {
            let stops: Vec<bool> = (0..len)
                .map(|ix| tree.entry(ix).is_some_and(&stop))
                .collect();
            let next = group(&stops, current, down);
            // A group off screen opens at the top, so its rows are visible.
            tree.scroll_to_item(next, ScrollStrategy::Top);
            next
        }
    };
    tree.set_selected_index(Some(next), cx);
    Some(next)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn half_page_clamps_without_wrapping() {
        assert_eq!(half_page(0, 30, 8, true), 8);
        assert_eq!(half_page(25, 30, 8, true), 29);
        assert_eq!(half_page(29, 30, 8, true), 29);
        assert_eq!(half_page(5, 30, 8, false), 0);
        assert_eq!(half_page(20, 30, 8, false), 12);
        assert_eq!(half_page(0, 0, 8, true), 0);
    }

    #[test]
    fn groups_move_between_starts_and_end_at_the_edges() {
        // Rows: [Today] a b [Yesterday] c [Folder] d
        let stops = [true, false, false, true, false, true, false];
        assert_eq!(group(&stops, 1, true), 3);
        assert_eq!(group(&stops, 3, true), 5);
        assert_eq!(group(&stops, 5, true), 6);
        assert_eq!(group(&stops, 6, true), 6);
        // Up goes to the current group's start first, then the previous one.
        assert_eq!(group(&stops, 4, false), 3);
        assert_eq!(group(&stops, 3, false), 0);
        assert_eq!(group(&stops, 0, false), 0);
        assert_eq!(group(&[false, false], 1, false), 0);
        assert_eq!(group(&[], 0, true), 0);
    }

    #[test]
    fn preference_spelling_is_stable() {
        assert_eq!(
            serde_json::to_string(&SidebarPaging::Groups).unwrap(),
            "\"groups\""
        );
        assert_eq!(
            serde_json::from_str::<SidebarPaging>("\"half_page\"").unwrap(),
            SidebarPaging::HalfPage
        );
    }
}
