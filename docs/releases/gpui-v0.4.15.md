# Type 0.4.15

Native GPUI desktop release for macOS 12 or newer on Apple Silicon (M-series) Macs.

- Search: find notes by their full text with Cmd+Shift+F, the search icon next to the Stream / Folders filter or the command palette. All words must match, case-insensitively and in any language; use the arrows and Enter to open a result. Searching reads your notes on demand, keeps no index and makes no network requests.
- Sidebar: clicking a note opens it and keeps the sidebar focused, so j / k keep moving through the list. Enter or Ctrl+W moves into the note.
- Vim editing: a click in a note enters Insert at that spot; dragging or double-clicking selects text in Visual mode. Cmd-clicks on links still open them.
- Sidebar paging: Ctrl+D / Ctrl+U move half a page in the sidebar, as in the editor, or jump to the next / previous day in Stream and folder in Folders. Choose under Settings → Keyboard → Sidebar paging.
- Phone pairing: Settings → Sync can also show a Type Capture QR code for pairing the capture app on iPhone.

Apple Silicon build signed with Developer ID, notarized by Apple and delivered through the native GPUI updater. Intel Macs stay on 0.4.14. Linux and Windows builds are not included in this release.
