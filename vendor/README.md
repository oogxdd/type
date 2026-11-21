# Patched dependencies

## `netdev-0.45.0`

Upstream crates.io source (commit in `.cargo_vcs_info.json`), wired in with
`[patch.crates-io]` in the root `Cargo.toml`. Only change:
`src/os/ios/network.rs` resolves `nw_path_is_ultra_constrained` with `dlsym`
instead of importing it. That function exists only on iOS 26+, and a direct
import makes dyld refuse to launch the iOS apps on older systems. Where it is
missing the path is reported as not ultra-constrained. Nothing in the crate
reads that field today.

Remove this patch once the netdev version that iroh's `netwatch` pulls in no
longer imports the symbol directly, then check `apps/ios` still launches on the
oldest supported iOS.
