//! Git operations: repo init, fetch, push, merge, status, history.

use crate::AppEnv;
use base64::{engine::general_purpose::STANDARD_NO_PAD, Engine as _};
use git2::{
    build::CheckoutBuilder, AnnotatedCommit, CertificateCheckStatus, Cred, CredentialType,
    Direction, FetchOptions, IndexAddOption, Oid, PushOptions, RemoteCallbacks, Repository,
    ResetType, Signature, Sort, StatusOptions,
};
use serde::{Deserialize, Serialize};
use std::{
    fs,
    net::{IpAddr, TcpStream, ToSocketAddrs},
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

use crate::adapters::iroh_sync::{repair_phone_proxy, SyncJournal};
use crate::ports::git_sync::GitSyncGateway;
use crate::{is_system_folder_rel_path, ORDER_FILE, PROTECTED_SYSTEM_FOLDERS, SYSTEM_FOLDER};

mod ssh_keys;
pub use ssh_keys::{
    delete_ssh_keypair, generate_ssh_keypair, read_ssh_public_key, ssh_private_key_if_exists,
    ssh_public_key_if_exists,
};

// ── Types ──────────────────────────────────────────────────────────────────────

/// Git sync status snapshot returned to the frontend.
#[derive(Serialize)]
pub struct GitSyncStatus {
    pub git_available: bool,
    pub repo_initialized: bool,
    pub current_branch: Option<String>,
    pub remote_url: Option<String>,
    pub has_uncommitted_changes: bool,
    pub push_required: bool,
    pub ahead: usize,
    pub behind: usize,
    pub notes_root: String,
}

/// Single commit entry in the git history list.
#[derive(Serialize)]
pub struct GitCommitHistoryEntry {
    pub id: String,
    pub short_id: String,
    pub summary: String,
    pub author: String,
    pub authored_ms: Option<i64>,
    pub sync_state: String,
    pub is_head: bool,
}

/// Arguments for connecting to a remote git repository.
#[derive(Deserialize)]
pub struct ConnectGitArgs {
    pub remote_url: Option<String>,
    pub branch: Option<String>,
    pub username: Option<String>,
    pub password: Option<String>,
}

/// Arguments for a fetch-merge-push sync cycle.
#[derive(Deserialize)]
pub struct GitSyncArgs {
    pub branch: Option<String>,
    pub username: Option<String>,
    pub password: Option<String>,
}

/// Arguments for creating a local checkpoint commit without syncing.
#[derive(Deserialize)]
pub struct GitCommitArgs {
    pub message: Option<String>,
    pub branch: Option<String>,
}

/// Arguments for committing and pushing local changes.
#[derive(Deserialize)]
pub struct GitPushArgs {
    pub message: Option<String>,
    pub branch: Option<String>,
    pub username: Option<String>,
    pub password: Option<String>,
}

/// One authenticated fetch/merge/send workflow; UI work is separate.
#[derive(Deserialize)]
pub struct GitSyncCycleArgs {
    pub remote_url: Option<String>,
    pub branch: Option<String>,
    pub username: Option<String>,
    pub password: Option<String>,
    pub message: Option<String>,
}

#[derive(Serialize)]
pub struct GitSyncCycleResult {
    pub status: GitSyncStatus,
    /// Diff after committing local edits, before/after applying the remote.
    pub changed_paths: Vec<String>,
    pub reset_required: bool,
    pub tree_patch: Vec<GitSyncFolderPatch>,
    pub entries: Vec<crate::NoteEntry>,
    pub removed_paths: Vec<String>,
    /// A successful pull must still reach the UI if sending subsequently fails.
    pub push_error: Option<String>,
}

#[derive(Serialize)]
pub struct GitSyncFolderPatch {
    pub path: String,
    pub exists: bool,
    pub folder_order: Vec<String>,
    pub note_order: Vec<String>,
}

/// Read only ancestor existence and small order files for changed notes. No
/// listing/stat of unchanged notes, including the entire Stream collection.
fn changed_folder_patch(root: &Path, paths: &[String]) -> Vec<GitSyncFolderPatch> {
    let mut folders = std::collections::BTreeSet::new();
    for path in paths {
        let is_order = Path::new(path).file_name().and_then(|s| s.to_str()) == Some(ORDER_FILE);
        if !path.ends_with(".md") && !is_order {
            continue;
        }
        let mut folder = Path::new(path).parent();
        while let Some(value) = folder {
            let rel = value.to_string_lossy().to_string();
            folders.insert(rel);
            folder = value.parent();
        }
    }
    folders
        .into_iter()
        .map(|path| {
            let dir = root.join(&path);
            let order = crate::read_order_file(&dir);
            GitSyncFolderPatch {
                path,
                exists: dir.is_dir(),
                folder_order: order.folder_order,
                note_order: order.note_order,
            }
        })
        .collect()
}

#[derive(Clone)]
pub struct TrustedSshHostKey {
    host: String,
    sha256: String,
}

/// Arguments for fetching commit history.
#[derive(Deserialize)]
pub struct GitHistoryArgs {
    pub limit: Option<usize>,
}

/// Core Git sync gateway. libgit2 operations, SSH key lookup, and notes
/// root resolution remain in this outer adapter.
pub struct GitSyncAdapter {
    app: AppEnv,
}

struct GitPhaseTimer {
    phase: &'static str,
    started_at: Instant,
}

impl GitPhaseTimer {
    fn start(phase: &'static str) -> Self {
        eprintln!("[git] {phase}: started");
        Self {
            phase,
            started_at: Instant::now(),
        }
    }
}

impl Drop for GitPhaseTimer {
    fn drop(&mut self) {
        eprintln!(
            "[git] {}: finished in {}ms",
            self.phase,
            self.started_at.elapsed().as_millis()
        );
    }
}

impl GitSyncAdapter {
    pub fn new(app: AppEnv) -> Self {
        Self { app }
    }

    pub fn sync_cycle(&self, args: GitSyncCycleArgs) -> Result<GitSyncCycleResult, String> {
        let _timing = GitPhaseTimer::start("sync cycle total");
        let (root, settings) = self.resolve_settings();
        let journal = if settings.git_iroh_ticket.is_empty() {
            SyncJournal::default()
        } else {
            SyncJournal::new(&self.app)
        };
        let repo = ensure_git_repo(&root)?;
        let branch = args
            .branch
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or(&settings.git_branch);
        let branch = resolve_target_branch(&repo, Some(branch.to_string()));
        let reset_required =
            git_current_branch(&repo).as_deref() != Some(&branch) || !git_head_has_commit(&repo);
        let remote_url = args
            .remote_url
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or(&settings.git_remote_url);
        if !remote_url.is_empty() {
            ensure_origin_remote(&repo, remote_url)?;
        }
        if let Some(url) = git_remote_url(&repo) {
            if let Err((error, outcome)) = probe_remote_url_with_outcome(&url) {
                journal.record("phone Git connection", outcome, None);
                if settings.git_iroh_ticket.is_empty() {
                    return Err(error);
                }
                let Some(repaired_url) = repair_phone_proxy(&url, &settings.git_iroh_ticket)?
                else {
                    return Err(error);
                };
                if repaired_url != url {
                    ensure_origin_remote(&repo, &repaired_url)?;
                }
                if let Err((error, outcome)) = probe_remote_url_with_outcome(&repaired_url) {
                    journal.record("phone Git retry", outcome, None);
                    return Err(error);
                }
                journal.record("phone Git retry", "proxy reachable", None);
            }
        }
        let username = args
            .username
            .as_deref()
            .filter(|s| !s.is_empty())
            .or_else(|| {
                (!settings.git_username.is_empty()).then_some(settings.git_username.as_str())
            });
        let password = args
            .password
            .as_deref()
            .filter(|s| !s.is_empty())
            .or_else(|| {
                (!settings.git_password.is_empty()).then_some(settings.git_password.as_str())
            });
        let message = args
            .message
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(&settings.git_commit_message);
        let message = if message.trim().is_empty() {
            "Sync notes"
        } else {
            message
        };
        let private_key = ssh_private_key_if_exists(&self.app);
        let public_key = ssh_public_key_if_exists(&self.app);
        let pin = trusted_ssh_host_key_from_settings(&settings);
        // Authenticate before committing, preserving offline coalescing.
        journal.record("phone Git fetch", "started", None);
        let fetch_started = Instant::now();
        let fetched = perform_fetch(
            &repo,
            &branch,
            username,
            password,
            private_key.clone(),
            public_key.clone(),
            pin.clone(),
        );
        journal.record(
            "phone Git fetch",
            if fetched.is_ok() {
                "completed"
            } else {
                "returned an error"
            },
            Some(fetch_started.elapsed()),
        );
        let fetched = match fetched {
            Ok(commit) => Some(commit),
            Err(error) if error.to_lowercase().contains("couldn't find remote ref") => None,
            // libgit2's local transport successfully fetches an empty remote,
            // then reports its empty FETCH_HEAD as a corrupted reference.
            Err(error)
                if error.contains("FETCH_HEAD")
                    && repo
                        .find_reference(&format!("refs/remotes/origin/{branch}"))
                        .is_err()
                    && fs::read_to_string(repo.path().join("FETCH_HEAD"))
                        .is_ok_and(|head| head.trim().is_empty()) =>
            {
                None
            }
            Err(error) => return Err(error),
        };
        let (changed_paths, tree_patch, entries, removed_paths, send_required) =
            crate::application::workspace::with_workspace_write(&root, || {
                let _timing = GitPhaseTimer::start("sync local commit and merge");
                prepare_bootstrap_worktree_for_sync(&root, &repo, &branch)?;
                switch_or_prepare_branch(&repo, &branch)?;
                commit_all_changes(&repo, message, &branch)?;
                let before = repo.head().ok().and_then(|head| head.target());
                if let Some(ref fetched) = fetched {
                    let (analysis, _) = repo.merge_analysis(&[fetched]).map_err(map_git_error)?;
                    if analysis.is_fast_forward() {
                        fast_forward_to(&repo, &branch, fetched)?;
                    } else if analysis.is_normal() {
                        merge_fetched_commit(&repo, &branch, fetched)?;
                    } else if !analysis.is_up_to_date() {
                        return Err("Local and remote history could not be merged.".to_string());
                    }
                }
                let after = repo.head().ok().and_then(|head| head.target());
                if fetched.is_some() {
                    repo.find_branch(&branch, git2::BranchType::Local)
                        .map_err(map_git_error)?
                        .set_upstream(Some(&format!("origin/{branch}")))
                        .map_err(map_git_error)?;
                }
                let paths = changed_tree_paths(&repo, before, after)?;
                let send_required =
                    after.is_some() && after != fetched.as_ref().map(|commit| commit.id());
                let tree_patch = changed_folder_patch(&root, &paths);
                let mut entries = Vec::new();
                let mut removed_paths = Vec::new();
                for path in &paths {
                    if !path.ends_with(".md") {
                        continue;
                    }
                    match fs::metadata(root.join(path)) {
                        Ok(metadata) if metadata.is_file() => entries.push(crate::NoteEntry {
                            name: Path::new(path)
                                .file_name()
                                .unwrap()
                                .to_string_lossy()
                                .to_string(),
                            path: path.clone(),
                            version: Some(crate::adapters::notes::note_file_version(&metadata)),
                        }),
                        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                            removed_paths.push(path.clone())
                        }
                        Err(error) => return Err(error.to_string()),
                        _ => {}
                    }
                }
                Ok((paths, tree_patch, entries, removed_paths, send_required))
            })?;
        // Do not scan/commit again during send: edits arriving after the local
        // phase stay dirty, and the shell owes another cycle for those edits.
        let push_error = if send_required {
            let started = Instant::now();
            let error = remote_push(
                &repo,
                &branch,
                message,
                username,
                password,
                private_key,
                public_key,
                pin,
                false,
            )
            .err();
            journal.record(
                "phone Git push",
                if error.is_none() {
                    "completed"
                } else {
                    "failed"
                },
                Some(started.elapsed()),
            );
            error
        } else {
            None
        };
        let status = {
            let _timing = GitPhaseTimer::start("sync final status");
            build_git_status(&root)
        };
        Ok(GitSyncCycleResult {
            status,
            changed_paths,
            reset_required,
            tree_patch,
            entries,
            removed_paths,
            push_error,
        })
    }

    fn resolve_settings(&self) -> (PathBuf, crate::ProfileSettings) {
        let root = crate::ensured_notes_root(&self.app).unwrap_or_default();
        let settings = crate::load_profile_settings(&root);
        (root, settings)
    }
}

impl GitSyncGateway for GitSyncAdapter {
    type Status = GitSyncStatus;
    type HistoryArgs = GitHistoryArgs;
    type History = GitCommitHistoryEntry;
    type ConnectArgs = ConnectGitArgs;
    type PullArgs = GitSyncArgs;
    type CommitArgs = GitCommitArgs;
    type PushArgs = GitPushArgs;
    type CycleArgs = GitSyncCycleArgs;
    type CycleResult = GitSyncCycleResult;

    fn sync_cycle(&self, args: Self::CycleArgs) -> Result<Self::CycleResult, String> {
        GitSyncAdapter::sync_cycle(self, args)
    }

    fn generate_ssh_key(&self) -> Result<String, String> {
        generate_ssh_keypair(&self.app)
    }

    fn ssh_public_key(&self) -> Result<Option<String>, String> {
        read_ssh_public_key(&self.app)
    }

    fn delete_ssh_key(&self) -> Result<(), String> {
        delete_ssh_keypair(&self.app)
    }

    fn status(&self) -> Result<Self::Status, String> {
        let (root, _) = self.resolve_settings();
        Ok(build_git_status(&root))
    }

    fn history(&self, args: Option<Self::HistoryArgs>) -> Result<Vec<Self::History>, String> {
        let (root, _) = self.resolve_settings();
        let limit = args.and_then(|value| value.limit).unwrap_or(40);
        build_git_history(&root, limit)
    }

    fn connect(&self, args: Self::ConnectArgs) -> Result<Self::Status, String> {
        let (root, settings) = self.resolve_settings();

        let remote_url = args
            .remote_url
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or(settings.git_remote_url.as_str());
        if remote_url.is_empty() {
            return Err("Remote URL is required.".to_string());
        }

        let branch = args
            .branch
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or(settings.git_branch.as_str());

        let username = args
            .username
            .as_deref()
            .filter(|s| !s.is_empty())
            .or_else(|| {
                if !settings.git_username.is_empty() {
                    Some(settings.git_username.as_str())
                } else {
                    None
                }
            });

        let password = args
            .password
            .as_deref()
            .filter(|s| !s.is_empty())
            .or_else(|| {
                if !settings.git_password.is_empty() {
                    Some(settings.git_password.as_str())
                } else {
                    None
                }
            });

        let repo = ensure_git_repo(&root)?;
        // Record the remote before anything that can fail, so a half-finished
        // connect (network down, permission prompt pending, …) leaves a state
        // the next pull/push can recover from instead of a repo with no origin.
        ensure_origin_remote(&repo, remote_url)?;
        let target_branch = resolve_target_branch(&repo, Some(branch.to_string()));
        probe_remote_url(remote_url)?;
        let ssh_priv = ssh_private_key_if_exists(&self.app);
        let ssh_pub = ssh_public_key_if_exists(&self.app);
        let trusted_host_key = trusted_ssh_host_key_from_settings(&settings);
        let fetched = match perform_fetch(
            &repo,
            &target_branch,
            username,
            password,
            ssh_priv,
            ssh_pub,
            trusted_host_key,
        ) {
            Ok(commit) => Some(commit),
            Err(error) => {
                let lower = error.to_lowercase();
                if lower.contains("couldn't find remote ref") {
                    None
                } else {
                    return Err(error);
                }
            }
        };
        crate::application::workspace::with_workspace_write(&root, || {
            prepare_bootstrap_worktree_for_sync(&root, &repo, &target_branch)?;
            switch_or_prepare_branch(&repo, &target_branch)?;
            if let Some(fetched_commit) = fetched {
                let analysis = repo
                    .merge_analysis(&[&fetched_commit])
                    .map_err(map_git_error)?
                    .0;
                if analysis.is_fast_forward() || analysis.is_up_to_date() {
                    fast_forward_to(&repo, &target_branch, &fetched_commit)?;
                }
            }
            Ok(build_git_status(&root))
        })
    }

    fn pull(&self, args: Self::PullArgs) -> Result<Self::Status, String> {
        let _timing = GitPhaseTimer::start("pull total");
        let (root, settings) = self.resolve_settings();
        if !git_repo_initialized(&root) {
            return Err("Repository is not initialized. Connect a remote first.".to_string());
        }

        let branch = args
            .branch
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or(settings.git_branch.as_str());

        let username = args
            .username
            .as_deref()
            .filter(|s| !s.is_empty())
            .or_else(|| {
                if !settings.git_username.is_empty() {
                    Some(settings.git_username.as_str())
                } else {
                    None
                }
            });

        let password = args
            .password
            .as_deref()
            .filter(|s| !s.is_empty())
            .or_else(|| {
                if !settings.git_password.is_empty() {
                    Some(settings.git_password.as_str())
                } else {
                    None
                }
            });

        let repo = open_repo(&root)?;
        let target_branch = resolve_target_branch(&repo, Some(branch.to_string()));
        if let Some(remote_url) = git_remote_url(&repo) {
            probe_remote_url(&remote_url)?;
        }
        let ssh_priv = ssh_private_key_if_exists(&self.app);
        let ssh_pub = ssh_public_key_if_exists(&self.app);
        let trusted_host_key = trusted_ssh_host_key_from_settings(&settings);
        let fetched = perform_fetch(
            &repo,
            &target_branch,
            username,
            password,
            ssh_priv,
            ssh_pub,
            trusted_host_key,
        )?;
        crate::application::workspace::with_workspace_write(&root, || {
            // Fetch authenticates the real peer before creating local history. A
            // reachable phone loopback proxy is not proof the desktop is online.
            prepare_bootstrap_worktree_for_sync(&root, &repo, &target_branch)?;
            // Files are the source of truth and merges never block: pending local
            // edits are committed (exactly like push does) instead of failing the
            // pull, so the one-button pull-then-push sync just works.
            let message = if settings.git_commit_message.trim().is_empty() {
                "Sync notes"
            } else {
                settings.git_commit_message.as_str()
            };
            // This helper already checks for changes; an outer check repeats the
            // complete worktree scan (including legacy tracked recordings).
            commit_all_changes(&repo, message, &target_branch)?;
            switch_or_prepare_branch(&repo, &target_branch)?;
            let (analysis, _) = repo.merge_analysis(&[&fetched]).map_err(map_git_error)?;
            if analysis.is_up_to_date() {
                return Ok(build_git_status(&root));
            }
            if analysis.is_fast_forward() {
                fast_forward_to(&repo, &target_branch, &fetched)?;
                return Ok(build_git_status(&root));
            }
            if analysis.is_normal() {
                merge_fetched_commit(&repo, &target_branch, &fetched)?;
                return Ok(build_git_status(&root));
            }
            Err("Pull failed because local and remote history could not be merged.".to_string())
        })
    }

    fn commit(&self, args: Self::CommitArgs) -> Result<Self::Status, String> {
        let (root, settings) = self.resolve_settings();
        crate::application::workspace::with_workspace_write(&root, || {
            let repo = ensure_git_repo(&root)?;
            let branch = args
                .branch
                .as_deref()
                .filter(|value| !value.trim().is_empty())
                .unwrap_or(settings.git_branch.as_str());
            let target_branch = resolve_target_branch(&repo, Some(branch.to_string()));
            switch_or_prepare_branch(&repo, &target_branch)?;

            let message = args
                .message
                .as_deref()
                .filter(|value| !value.trim().is_empty())
                .unwrap_or("Checkpoint");
            commit_all_changes(&repo, message, &target_branch)?;
            Ok(build_git_status(&root))
        })
    }

    fn push(&self, args: Self::PushArgs) -> Result<Self::Status, String> {
        let _timing = GitPhaseTimer::start("push total");
        let (root, settings) = self.resolve_settings();
        if !git_repo_initialized(&root) {
            return Err("Repository is not initialized. Connect a remote first.".to_string());
        }

        let branch = args
            .branch
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or(settings.git_branch.as_str());

        let username = args
            .username
            .as_deref()
            .filter(|s| !s.is_empty())
            .or_else(|| {
                if !settings.git_username.is_empty() {
                    Some(settings.git_username.as_str())
                } else {
                    None
                }
            });

        let password = args
            .password
            .as_deref()
            .filter(|s| !s.is_empty())
            .or_else(|| {
                if !settings.git_password.is_empty() {
                    Some(settings.git_password.as_str())
                } else {
                    None
                }
            });

        let commit_message = args
            .message
            .as_deref()
            .filter(|s| !s.is_empty())
            .unwrap_or(settings.git_commit_message.as_str());

        let repo = open_repo(&root)?;
        let target_branch = resolve_target_branch(&repo, Some(branch.to_string()));
        crate::application::workspace::with_workspace_write(&root, || {
            switch_or_prepare_branch(&repo, &target_branch)
        })?;

        let status_before_push = build_git_status(&root);
        if !status_before_push.push_required {
            return Ok(status_before_push);
        }
        if let Some(remote_url) = git_remote_url(&repo) {
            probe_remote_url(&remote_url)?;
        }
        let ssh_priv = ssh_private_key_if_exists(&self.app);
        let ssh_pub = ssh_public_key_if_exists(&self.app);
        let trusted_host_key = trusted_ssh_host_key_from_settings(&settings);
        remote_push(
            &repo,
            &target_branch,
            commit_message,
            username,
            password,
            ssh_priv,
            ssh_pub,
            trusted_host_key,
            true,
        )?;
        Ok(build_git_status(&root))
    }
}

fn remote_push(
    repo: &Repository,
    branch: &str,
    commit_message: &str,
    username: Option<&str>,
    password: Option<&str>,
    ssh_private_key: Option<PathBuf>,
    ssh_public_key: Option<PathBuf>,
    trusted_host_key: Option<TrustedSshHostKey>,
    commit_pending: bool,
) -> Result<(), String> {
    let started_at = Instant::now();
    let mut callbacks = build_callbacks(
        username,
        password,
        ssh_private_key.clone(),
        ssh_public_key.clone(),
        trusted_host_key.clone(),
    );
    // libgit2's push returns Ok even when the server refuses the ref update
    // (e.g. receive.denyCurrentBranch with a dirty desktop tree) unless the
    // per-ref status is checked here — without this a rejected push looks
    // like a successful sync.
    callbacks.push_update_reference(|refname, status| {
        if let Some(message) = status {
            eprintln!("[git] push rejected for {refname}: {message}");
            return Err(git2::Error::from_str(&format!(
                "The server refused the push ({message}). If the desktop notes changed at the same time, sync once from the desktop and try again."
            )));
        }
        Ok(())
    });
    callbacks.push_transfer_progress(|current, total, bytes| {
        update_transfer_progress(|progress| {
            progress.phase = "pushing".to_string();
            progress.objects_done = current as u32;
            progress.objects_total = total as u32;
            progress.bytes = bytes as u64;
        });
    });
    let mut push_options = PushOptions::new();
    push_options.remote_callbacks(callbacks);
    let mut remote = repo.find_remote("origin").map_err(map_git_error)?;
    eprintln!(
        "[git] pushing '{branch}' to {}",
        redact_remote_url_for_log(remote.url().unwrap_or("<invalid url>"))
    );
    let mut connection = remote
        .connect_auth(
            Direction::Push,
            Some(build_callbacks(
                username,
                password,
                ssh_private_key,
                ssh_public_key,
                trusted_host_key,
            )),
            None,
        )
        .map_err(map_git_error)?;
    eprintln!(
        "[git] push connection ready in {}ms",
        started_at.elapsed().as_millis()
    );
    let commit_started_at = Instant::now();
    // Authenticate first: offline auto-sync attempts must not accumulate a
    // commit for every saved note. Manual checkpoints remain independent.
    let root = repo.workdir().ok_or("Repository has no working folder.")?;
    if commit_pending {
        crate::application::workspace::with_workspace_write(root, || {
            commit_all_changes(repo, commit_message, branch)
        })?;
    }
    eprintln!(
        "[git] push local commit finished in {}ms",
        commit_started_at.elapsed().as_millis()
    );
    update_transfer_progress(|progress| {
        *progress = GitTransferProgress {
            phase: "pushing".to_string(),
            ..GitTransferProgress::default()
        };
    });
    let push_result = connection.remote().push(
        &[&format!("refs/heads/{0}:refs/heads/{0}", branch)],
        Some(&mut push_options),
    );
    reset_transfer_progress();
    push_result.map_err(|error| {
        let message = map_git_error(error);
        eprintln!("[git] push failed: {message}");
        message
    })?;
    eprintln!(
        "[git] push complete in {}ms",
        started_at.elapsed().as_millis()
    );
    let mut local = repo
        .find_branch(branch, git2::BranchType::Local)
        .map_err(map_git_error)?;
    local
        .set_upstream(Some(&format!("origin/{}", branch)))
        .map_err(map_git_error)?;
    Ok(())
}

/// Tree diff excludes local-only commits and includes conflict siblings. No
/// worktree traversal or rename detection: moves arrive as removal + addition.
fn changed_tree_paths(
    repo: &Repository,
    before: Option<Oid>,
    after: Option<Oid>,
) -> Result<Vec<String>, String> {
    if before == after {
        return Ok(Vec::new());
    }
    let tree = |oid: Option<Oid>| -> Result<Option<git2::Tree<'_>>, String> {
        oid.map(|id| {
            repo.find_commit(id)
                .and_then(|commit| commit.tree())
                .map_err(map_git_error)
        })
        .transpose()
    };
    let before = tree(before)?;
    let after = tree(after)?;
    let diff = repo
        .diff_tree_to_tree(before.as_ref(), after.as_ref(), None)
        .map_err(map_git_error)?;
    let mut paths = std::collections::BTreeSet::new();
    for delta in diff.deltas() {
        for file in [delta.old_file(), delta.new_file()] {
            if let Some(path) = file.path().and_then(|path| path.to_str()) {
                paths.insert(path.to_string());
            }
        }
    }
    Ok(paths.into_iter().collect())
}

// ── Core helpers ───────────────────────────────────────────────────────────────

/// Convert a git2 error into a user-facing string.
pub fn map_git_error(error: git2::Error) -> String {
    error.message().to_string()
}

fn redact_remote_url_for_log(remote: &str) -> String {
    let Some(scheme_end) = remote.find("://") else {
        return remote.to_string();
    };
    let scheme = &remote[..scheme_end + 3];
    let rest = &remote[scheme_end + 3..];
    let Some(at) = rest.find('@') else {
        return remote.to_string();
    };
    let userinfo = &rest[..at];
    let host_and_path = &rest[at + 1..];
    let redacted = if scheme.eq_ignore_ascii_case("ssh://")
        && userinfo.to_ascii_lowercase().starts_with("pair-")
    {
        "pair-<token>"
    } else if userinfo.contains(':') {
        "<credentials>"
    } else {
        userinfo
    };
    format!("{scheme}{redacted}@{host_and_path}")
}

fn redact_username_for_log(username: &str) -> String {
    if username.to_ascii_lowercase().starts_with("pair-") {
        "pair-<token>".to_string()
    } else {
        username.to_string()
    }
}

/// Open an existing git repository at the given path.
pub fn open_repo(root: &Path) -> Result<Repository, String> {
    Repository::open(root).map_err(map_git_error)
}

/// Check whether a `.git` directory exists at the given path.
pub fn git_repo_initialized(root: &Path) -> bool {
    Repository::open(root).is_ok()
}

/// Get the name of the current HEAD branch, if any.
pub fn git_current_branch(repo: &Repository) -> Option<String> {
    let head = repo.head().ok()?;
    if !head.is_branch() {
        return None;
    }
    head.shorthand().map(|value| value.to_string())
}

/// Get the URL of the "origin" remote, if configured.
pub fn git_remote_url(repo: &Repository) -> Option<String> {
    let remote = repo.find_remote("origin").ok()?;
    remote.url().map(|value| value.to_string())
}

/// True if the working tree has uncommitted changes.
pub fn git_has_changes(repo: &Repository) -> bool {
    let started_at = Instant::now();
    let mut status_opts = StatusOptions::new();
    status_opts
        .include_untracked(true)
        .recurse_untracked_dirs(true)
        .renames_head_to_index(true)
        // Persist refreshed stat information only after libgit2 verifies that
        // the content is unchanged. Otherwise every reopened command re-hashes
        // the same files. This does not stage edits or bypass content checks.
        .update_index(true);
    let statuses = repo.statuses(Some(&mut status_opts)).or_else(|_| {
        // Another Git writer can hold index.lock. Status must still detect
        // dirty files when its optional stat-cache write cannot acquire it.
        status_opts.update_index(false);
        repo.statuses(Some(&mut status_opts))
    });
    let Ok(statuses) = statuses else {
        return false;
    };
    let index = repo.index().ok();
    let dirty = statuses.iter().any(|entry| {
        // libgit2 reports a missing skip-worktree file as WT_DELETED even
        // though native Git correctly treats it as clean. Mobile audio cache
        // eviction relies on that bit, so mirror Git's behavior here and
        // avoid an empty auto-sync commit for every archived recording.
        if entry.status() == git2::Status::WT_DELETED {
            let skipped = entry
                .path()
                .and_then(|path| index.as_ref()?.get_path(Path::new(path), 0))
                .map(|index_entry| {
                    index_entry.flags_extended & git2::IndexEntryExtendedFlag::SKIP_WORKTREE.bits()
                        != 0
                })
                .unwrap_or(false);
            if skipped {
                return false;
            }
        }
        true
    });
    eprintln!(
        "[git] local status scan finished in {}ms; entries={} dirty={dirty}",
        started_at.elapsed().as_millis(),
        statuses.len()
    );
    dirty
}

// ── Timestamp cache ────────────────────────────────────────────────────────────

// ── Bootstrap detection ────────────────────────────────────────────────────────

fn git_head_has_commit(repo: &Repository) -> bool {
    repo.head().ok().and_then(|head| head.target()).is_some()
}

fn dir_is_empty(path: &Path) -> Result<bool, String> {
    let mut items = fs::read_dir(path).map_err(|err| err.to_string())?;
    Ok(items.next().is_none())
}

/// True when the root holds nothing but what `ensure_system_folders` just
/// created: the `_system` container with empty children, plus a root order
/// file. Anything else means the device has real local content.
fn worktree_has_only_bootstrap_artifacts(root: &Path) -> Result<bool, String> {
    for entry in fs::read_dir(root).map_err(|err| err.to_string())? {
        let entry = entry.map_err(|err| err.to_string())?;
        let name = entry.file_name().to_string_lossy().to_string();
        if name == ".git" {
            continue;
        }
        let path = entry.path();
        let metadata = entry.metadata().map_err(|err| err.to_string())?;
        if metadata.is_file() {
            if name != ORDER_FILE {
                return Ok(false);
            }
            continue;
        }
        if metadata.is_dir() && name == SYSTEM_FOLDER {
            for child in fs::read_dir(&path).map_err(|err| err.to_string())? {
                let child = child.map_err(|err| err.to_string())?;
                let child_name = child.file_name().to_string_lossy().to_string();
                if child_name == ORDER_FILE {
                    continue;
                }
                let child_rel = format!("{}/{}", SYSTEM_FOLDER, child_name);
                if !is_system_folder_rel_path(&child_rel) || !dir_is_empty(&child.path())? {
                    return Ok(false);
                }
            }
            continue;
        }
        return Ok(false);
    }
    Ok(true)
}

fn clear_bootstrap_artifacts(root: &Path) -> Result<(), String> {
    let order_path = root.join(ORDER_FILE);
    if order_path.exists() {
        fs::remove_file(&order_path).map_err(|err| err.to_string())?;
    }
    // Deepest first, so `_system` itself is empty by the time it is reached.
    for folder in PROTECTED_SYSTEM_FOLDERS
        .iter()
        .filter(|folder| **folder != SYSTEM_FOLDER)
        .chain(std::iter::once(&SYSTEM_FOLDER))
    {
        let path = root.join(folder);
        if path.exists() && dir_is_empty(&path)? {
            fs::remove_dir(&path).map_err(|err| err.to_string())?;
        }
    }
    Ok(())
}

/// Prepare a never-synced worktree (unborn HEAD) for its first sync: freshly
/// bootstrapped empty system folders are removed so the remote content wins;
/// real local notes (e.g. captured on the phone before the first pairing) are
/// committed so the first pull merges the two sets instead of refusing to
/// connect — there is nothing a user could "push first" on a device that has
/// never synced.
pub fn prepare_bootstrap_worktree_for_sync(
    root: &Path,
    repo: &Repository,
    branch: &str,
) -> Result<(), String> {
    if git_head_has_commit(repo) || !git_has_changes(repo) {
        return Ok(());
    }
    if worktree_has_only_bootstrap_artifacts(root)? {
        clear_bootstrap_artifacts(root)?;
        return Ok(());
    }
    commit_all_changes(repo, "Notes from this device", branch)?;
    Ok(())
}

// ── Ahead / behind ─────────────────────────────────────────────────────────────

fn git_ahead_behind(repo: &Repository, branch: Option<&str>) -> (usize, usize) {
    let branch_name = match branch {
        Some(value) => value,
        None => return (0, 0),
    };
    let local = match repo.find_branch(branch_name, git2::BranchType::Local) {
        Ok(branch) => branch,
        Err(_) => return (0, 0),
    };
    let upstream = match local.upstream() {
        Ok(branch) => branch,
        Err(_) => return (0, 0),
    };
    let local_oid = match local.get().target() {
        Some(value) => value,
        None => return (0, 0),
    };
    let upstream_oid = match upstream.get().target() {
        Some(value) => value,
        None => return (0, 0),
    };
    repo.graph_ahead_behind(local_oid, upstream_oid)
        .unwrap_or((0, 0))
}

fn git_branch_has_local_commit(repo: &Repository, branch: Option<&str>) -> bool {
    let Some(branch_name) = branch else {
        return false;
    };
    repo.find_branch(branch_name, git2::BranchType::Local)
        .ok()
        .and_then(|branch_ref| branch_ref.get().target())
        .is_some()
}

fn git_branch_has_upstream(repo: &Repository, branch: Option<&str>) -> bool {
    let Some(branch_name) = branch else {
        return false;
    };
    repo.find_branch(branch_name, git2::BranchType::Local)
        .ok()
        .and_then(|branch_ref| branch_ref.upstream().ok())
        .is_some()
}

// ── Status & history ───────────────────────────────────────────────────────────

/// Build a comprehensive git sync status snapshot for the frontend.
pub fn build_git_status(root: &Path) -> GitSyncStatus {
    let repo = Repository::open(root).ok();
    let repo_initialized = repo.is_some();
    let current_branch = repo.as_ref().and_then(git_current_branch);
    let remote_url = repo.as_ref().and_then(git_remote_url);
    let has_uncommitted_changes = repo.as_ref().is_some_and(git_has_changes);
    let (ahead, behind) = repo
        .as_ref()
        .map(|repository| git_ahead_behind(repository, current_branch.as_deref()))
        .unwrap_or((0, 0));
    let push_required = repo
        .as_ref()
        .map(|repository| {
            if has_uncommitted_changes || ahead > 0 {
                return true;
            }
            let branch = current_branch.as_deref();
            let has_local_commit = git_branch_has_local_commit(repository, branch);
            let has_upstream = git_branch_has_upstream(repository, branch);
            has_local_commit && !has_upstream
        })
        .unwrap_or(false);
    GitSyncStatus {
        git_available: true,
        repo_initialized,
        current_branch,
        remote_url,
        has_uncommitted_changes,
        push_required,
        ahead,
        behind,
        notes_root: root.to_string_lossy().to_string(),
    }
}

fn git_upstream_oid(repo: &Repository, branch: Option<&str>) -> Option<Oid> {
    let branch_name = branch?;
    repo.find_branch(branch_name, git2::BranchType::Local)
        .ok()
        .and_then(|local| local.upstream().ok())
        .and_then(|upstream| upstream.get().target())
}

/// Build the commit history list with sync state indicators.
pub fn build_git_history(root: &Path, limit: usize) -> Result<Vec<GitCommitHistoryEntry>, String> {
    if !git_repo_initialized(root) {
        return Ok(Vec::new());
    }
    let repo = open_repo(root)?;
    let head_oid = match repo.head().ok().and_then(|head| head.target()) {
        Some(oid) => oid,
        None => return Ok(Vec::new()),
    };
    let branch = git_current_branch(&repo);
    let upstream_oid = git_upstream_oid(&repo, branch.as_deref());

    let mut revwalk = repo.revwalk().map_err(map_git_error)?;
    revwalk
        .set_sorting(Sort::TOPOLOGICAL | Sort::TIME)
        .map_err(map_git_error)?;
    revwalk.push(head_oid).map_err(map_git_error)?;

    let mut entries = Vec::new();
    let max_items = limit.clamp(1, 200);
    for oid_result in revwalk.take(max_items) {
        let oid = oid_result.map_err(map_git_error)?;
        let commit = repo.find_commit(oid).map_err(map_git_error)?;
        let summary = commit
            .summary()
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .unwrap_or("No commit message")
            .to_string();
        let author_signature = commit.author();
        let author = author_signature
            .name()
            .or_else(|| author_signature.email())
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .unwrap_or("Unknown author")
            .to_string();
        let authored_ms = commit.time().seconds().checked_mul(1_000);
        let sync_state = if let Some(upstream) = upstream_oid {
            if oid == upstream || repo.graph_descendant_of(upstream, oid).unwrap_or(false) {
                "synced"
            } else {
                "local"
            }
        } else {
            "local"
        };
        let id = oid.to_string();
        let short_id = id.chars().take(8).collect::<String>();
        entries.push(GitCommitHistoryEntry {
            id,
            short_id,
            summary,
            author,
            authored_ms,
            sync_state: sync_state.to_string(),
            is_head: oid == head_oid,
        });
    }
    Ok(entries)
}

// ── Repo setup ─────────────────────────────────────────────────────────────────

/// Open an existing repo or initialize a new one. Also makes sure the
/// device-local sync settings never enter the synced history.
pub fn ensure_git_repo(root: &Path) -> Result<Repository, String> {
    let repo = match Repository::open(root) {
        Ok(repo) => repo,
        Err(_) => Repository::init(root).map_err(map_git_error)?,
    };
    ensure_device_settings_excluded(&repo);
    if !crate::load_profile_settings(root)
        .git_iroh_ticket
        .trim()
        .is_empty()
    {
        set_audio_git_exclusion(&repo, true)?;
    }
    Ok(repo)
}

/// Append device-only metadata to `.git/info/exclude` (repo-local, not synced)
/// so credentials, pinned host keys, and cache state stay off the remote.
/// Best-effort: sync must not fail over an exclude file.
pub(crate) fn ensure_device_settings_excluded(repo: &Repository) {
    let patterns = [
        crate::DEVICE_SETTINGS_EXCLUDE_PATTERN,
        crate::AUDIO_CACHE_EXCLUDE_PATTERN,
    ];
    let exclude_path = repo.path().join("info").join("exclude");
    let existing = fs::read_to_string(&exclude_path).unwrap_or_default();
    let missing = patterns
        .into_iter()
        .filter(|pattern| !existing.lines().any(|line| line.trim() == *pattern))
        .collect::<Vec<_>>();
    if missing.is_empty() {
        return;
    }
    if let Some(parent) = exclude_path.parent() {
        let _ = fs::create_dir_all(parent);
    }
    let newline = if existing.is_empty() || existing.ends_with('\n') {
        ""
    } else {
        "\n"
    };
    let additions = missing.join("\n");
    let _ = fs::write(&exclude_path, format!("{existing}{newline}{additions}\n"));
}

/// Keep out-of-band Iroh audio out of Git so evicting it actually releases
/// phone storage instead of leaving a reachable blob in `.git/objects`.
pub fn set_audio_git_exclusion(repo: &Repository, enabled: bool) -> Result<(), String> {
    let exclude_path = repo.path().join("info").join("exclude");
    let existing = fs::read_to_string(&exclude_path).unwrap_or_default();
    let patterns = crate::AUDIO_GIT_EXCLUDE_PATTERNS;
    let mut lines = existing
        .lines()
        .filter(|line| {
            let line = line.trim();
            !patterns.contains(&line) && !crate::LEGACY_AUDIO_GIT_EXCLUDE_PATTERNS.contains(&line)
        })
        .map(ToOwned::to_owned)
        .collect::<Vec<_>>();
    if enabled {
        lines.extend(patterns.into_iter().map(ToOwned::to_owned));
    }
    if let Some(parent) = exclude_path.parent() {
        fs::create_dir_all(parent).map_err(map_git_error_io)?;
    }
    let updated = format!("{}\n", lines.join("\n"));
    if updated == existing {
        return Ok(());
    }
    fs::write(exclude_path, updated).map_err(map_git_error_io)
}

fn map_git_error_io(error: std::io::Error) -> String {
    error.to_string()
}

/// Resolve the target branch name: use provided value, current HEAD, or "main".
pub fn resolve_target_branch(repo: &Repository, branch: Option<String>) -> String {
    let requested = branch
        .as_ref()
        .map(|value| value.trim())
        .filter(|value| !value.is_empty())
        .map(|value| value.to_string());
    if let Some(value) = requested {
        return value;
    }
    git_current_branch(repo).unwrap_or_else(|| "main".to_string())
}

/// Build git2 callbacks with optional credentials.
///
/// When `ssh_private_key` is provided the callback will try key-file auth
/// before falling back to the SSH agent.
pub fn build_callbacks(
    username: Option<&str>,
    password: Option<&str>,
    ssh_private_key: Option<PathBuf>,
    ssh_public_key: Option<PathBuf>,
    trusted_host_key: Option<TrustedSshHostKey>,
) -> RemoteCallbacks<'static> {
    let user = username.map(str::to_string);
    let pass = password.map(str::to_string);
    let mut callbacks = RemoteCallbacks::new();
    let trusted = trusted_host_key.clone();
    callbacks.certificate_check(move |cert, hostname| {
        // No pin that applies to this host: trust local-network hosts on first
        // use (manual setup has no fingerprint to pin, and phones carry no
        // known_hosts, so passthrough would reject every LAN server); anything
        // else keeps libgit2's default known-hosts behavior.
        let applicable = trusted
            .as_ref()
            .filter(|pinned| ssh_host_matches(hostname, &pinned.host));
        let Some(trusted) = applicable else {
            if is_local_hostname(hostname) {
                return Ok(CertificateCheckStatus::CertificateOk);
            }
            return Ok(CertificateCheckStatus::CertificatePassthrough);
        };
        let Some(host_key) = cert.as_hostkey() else {
            return Err(git2::Error::from_str(
                "The local sync server did not present an SSH host key.",
            ));
        };
        let Some(hash) = host_key.hash_sha256() else {
            return Err(git2::Error::from_str(
                "The local sync server host key could not be verified.",
            ));
        };
        let actual = format!("SHA256:{}", STANDARD_NO_PAD.encode(hash));
        if normalize_ssh_fingerprint(&actual) == normalize_ssh_fingerprint(&trusted.sha256) {
            Ok(CertificateCheckStatus::CertificateOk)
        } else {
            Err(git2::Error::from_str(
                "The local sync server host key changed. Stop the desktop server, restart it, and scan the new QR code before syncing.",
            ))
        }
    });
    // libgit2 calls the credentials callback again every time the server
    // rejects the offered credential, so each invocation must offer the *next*
    // candidate — returning the same key forever turns a rejected pairing into
    // an infinite auth loop with a permanently spinning UI.
    //
    // The candidates already offered are tracked by identity (bitmask), not by
    // a positional attempt counter: `allowed` changes between invocations (the
    // URL-has-no-username flow starts with a USERNAME-only round), and counting
    // positions against a shifting set skipped the key file entirely, breaking
    // every ssh:// remote written without a username.
    const TRIED_KEY_FILE: u8 = 1 << 0;
    const TRIED_AGENT: u8 = 1 << 1;
    const TRIED_USERPASS: u8 = 1 << 2;
    const TRIED_DEFAULT: u8 = 1 << 3;
    let tried = std::cell::Cell::new(0u8);
    callbacks.credentials(move |_url, username_from_url, allowed| {
        let ssh_user = username_from_url.or(user.as_deref()).unwrap_or("git");
        // A plain username query (URL without a username) is a session hint,
        // not an authentication attempt — answer it without consuming one.
        if allowed.contains(CredentialType::USERNAME) {
            eprintln!(
                "[git] auth: answering username query with '{}'",
                redact_username_for_log(ssh_user)
            );
            return Cred::username(ssh_user);
        }
        let mark = |bit: u8| -> bool {
            let already = tried.get();
            if already & bit != 0 {
                return false;
            }
            tried.set(already | bit);
            true
        };
        if allowed.contains(CredentialType::SSH_KEY) {
            if ssh_private_key.is_some() && mark(TRIED_KEY_FILE) {
                let private_key = ssh_private_key.as_ref().unwrap();
                eprintln!(
                    "[git] auth: offering ssh key file as '{}'",
                    redact_username_for_log(ssh_user)
                );
                match Cred::ssh_key(ssh_user, ssh_public_key.as_deref(), private_key, None) {
                    Ok(cred) => return Ok(cred),
                    Err(error) => {
                        // Unreadable key file: fall through to the next candidate.
                        eprintln!("[git] auth: could not load ssh key file: {error}");
                    }
                }
            }
            if mark(TRIED_AGENT) {
                eprintln!(
                    "[git] auth: offering ssh agent as '{}'",
                    redact_username_for_log(ssh_user)
                );
                if let Ok(cred) = Cred::ssh_key_from_agent(ssh_user) {
                    return Ok(cred);
                }
            }
        }
        if allowed.contains(CredentialType::USER_PASS_PLAINTEXT) {
            if let (Some(user), Some(pass)) = (user.as_deref(), pass.as_deref()) {
                if mark(TRIED_USERPASS) {
                    eprintln!(
                        "[git] auth: offering username/password as '{}'",
                        redact_username_for_log(user)
                    );
                    return Cred::userpass_plaintext(user, pass);
                }
            }
        }
        if allowed.contains(CredentialType::DEFAULT) && mark(TRIED_DEFAULT) {
            eprintln!("[git] auth: offering default credentials");
            return Cred::default();
        }
        if tried.get() == 0 {
            eprintln!("[git] auth failed: no usable credentials for this remote");
            return Err(git2::Error::from_str(
                "No matching Git credentials available for this remote.",
            ));
        }
        eprintln!("[git] auth failed: server rejected every offered credential");
        Err(git2::Error::from_str(
            "The server rejected this device's key. For local sync this means the phone is not paired (or the pairing code expired) — scan the QR code in desktop Settings → Sync again.",
        ))
    });
    callbacks
}

/// Create or update the "origin" remote to point at the given URL.
pub fn ensure_origin_remote(repo: &Repository, remote_url: &str) -> Result<(), String> {
    let url = remote_url.trim();
    if url.is_empty() {
        return Err("Remote repository URL is required.".to_string());
    }
    match repo.find_remote("origin") {
        Ok(_) => repo.remote_set_url("origin", url).map_err(map_git_error)?,
        Err(_) => {
            repo.remote("origin", url).map_err(map_git_error)?;
        }
    }
    Ok(())
}

/// Switch to the target branch, creating it if it doesn't exist.
pub fn switch_or_prepare_branch(repo: &Repository, branch: &str) -> Result<(), String> {
    let root = repo.workdir().ok_or("A notes worktree is required.")?;
    crate::application::workspace::with_workspace_write(root, || {
        switch_or_prepare_branch_unlocked(repo, branch)
    })
}

fn switch_or_prepare_branch_unlocked(repo: &Repository, branch: &str) -> Result<(), String> {
    let _timing = GitPhaseTimer::start("branch preparation");
    let name = branch.trim();
    if name.is_empty() {
        return Ok(());
    }
    let local_ref = format!("refs/heads/{}", name);
    if !repo.head_detached().map_err(map_git_error)?
        && repo.head().ok().as_ref().and_then(|head| head.name()) == Some(local_ref.as_str())
    {
        // Sync normally remains on this branch. A safe checkout still walks
        // the whole worktree, and is unnecessary without a branch change.
        return Ok(());
    }
    if let Ok(reference) = repo.find_reference(&local_ref) {
        let commit = reference.peel_to_commit().map_err(map_git_error)?;
        // Keep the current HEAD as the safe-checkout baseline until the
        // target tree is installed. Changing HEAD first makes libgit2 treat
        // the old index as staged differences against the new branch.
        repo.checkout_tree(commit.as_object(), Some(CheckoutBuilder::new().safe()))
            .map_err(map_git_error)?;
        repo.set_head(&local_ref).map_err(map_git_error)?;
        return Ok(());
    }
    if let Ok(head) = repo.head() {
        if let Some(head_oid) = head.target() {
            let commit = repo.find_commit(head_oid).map_err(map_git_error)?;
            repo.branch(name, &commit, false).map_err(map_git_error)?;
            repo.set_head(&local_ref).map_err(map_git_error)?;
            return Ok(());
        }
    }
    repo.set_head(&local_ref).map_err(map_git_error)
}

fn default_signature(repo: &Repository) -> Result<Signature<'_>, String> {
    if let Ok(sig) = repo.signature() {
        return Ok(sig);
    }
    Signature::now("Type Notes Sync", "sync@local").map_err(map_git_error)
}

/// Commit only the incoming page. Caller holds the workspace write lock.
/// Preserve unrelated staged entries, including on an unborn branch.
pub(crate) fn commit_capture(root: &Path, relative: &Path) -> Result<(), String> {
    let repo = Repository::open(root).map_err(map_git_error)?;
    let mut index = repo.index().map_err(map_git_error)?;
    if repo.state() != git2::RepositoryState::Clean
        || index.has_conflicts()
        || repo.head_detached().map_err(map_git_error)?
    {
        return Err("Finish the desktop Git operation before sending captures.".into());
    }
    let parent = match repo.head() {
        Ok(head) => Some(head.peel_to_commit().map_err(map_git_error)?),
        Err(error) if error.code() == git2::ErrorCode::UnbornBranch => None,
        Err(error) => return Err(map_git_error(error)),
    };
    let mut capture_index = git2::Index::new().map_err(map_git_error)?;
    if let Some(parent) = &parent {
        capture_index
            .read_tree(&parent.tree().map_err(map_git_error)?)
            .map_err(map_git_error)?;
    }
    index.add_path(relative).map_err(map_git_error)?;
    let entry = index
        .get_path(relative, 0)
        .ok_or("Missing capture index entry.")?;
    capture_index.add(&entry).map_err(map_git_error)?;
    let tree_id = capture_index.write_tree_to(&repo).map_err(map_git_error)?;
    index.write().map_err(map_git_error)?;
    if parent
        .as_ref()
        .is_some_and(|commit| commit.tree_id() == tree_id)
    {
        return Ok(());
    }
    let tree = repo.find_tree(tree_id).map_err(map_git_error)?;
    let signature = default_signature(&repo)?;
    let parents: Vec<_> = parent.iter().collect();
    repo.commit(
        Some("HEAD"),
        &signature,
        &signature,
        "Receive iOS capture",
        &tree,
        &parents,
    )
    .map_err(map_git_error)?;
    Ok(())
}

/// Stage all changes and create a commit on the given branch.
pub fn commit_all_changes(
    repo: &Repository,
    message: &str,
    branch: &str,
) -> Result<Option<Oid>, String> {
    let root = repo.workdir().ok_or("A notes worktree is required.")?;
    crate::application::workspace::with_workspace_write(root, || {
        commit_all_changes_unlocked(repo, message, branch)
    })
}

fn commit_all_changes_unlocked(
    repo: &Repository,
    message: &str,
    branch: &str,
) -> Result<Option<Oid>, String> {
    let _timing = GitPhaseTimer::start("local commit");
    if !git_has_changes(repo) {
        return Ok(None);
    }
    let mut index = repo.index().map_err(map_git_error)?;
    index
        .add_all(["*"].iter(), IndexAddOption::DEFAULT, None)
        .map_err(map_git_error)?;
    index.write().map_err(map_git_error)?;
    let tree_id = index.write_tree().map_err(map_git_error)?;
    let tree = repo.find_tree(tree_id).map_err(map_git_error)?;
    let sig = default_signature(repo)?;
    let update_ref = format!("refs/heads/{}", branch);
    let oid = match repo.head() {
        Ok(head) => {
            if let Some(head_oid) = head.target() {
                let parent = repo.find_commit(head_oid).map_err(map_git_error)?;
                repo.commit(Some(&update_ref), &sig, &sig, message, &tree, &[&parent])
                    .map_err(map_git_error)?
            } else {
                repo.commit(Some(&update_ref), &sig, &sig, message, &tree, &[])
                    .map_err(map_git_error)?
            }
        }
        Err(_) => repo
            .commit(Some(&update_ref), &sig, &sig, message, &tree, &[])
            .map_err(map_git_error)?,
    };
    repo.set_head(&update_ref).map_err(map_git_error)?;
    Ok(Some(oid))
}

fn trusted_ssh_host_key_from_settings(
    settings: &crate::ProfileSettings,
) -> Option<TrustedSshHostKey> {
    let host = settings.git_trusted_ssh_host.trim();
    let sha256 = settings.git_trusted_ssh_host_key_sha256.trim();
    if host.is_empty() || sha256.is_empty() {
        return None;
    }
    Some(TrustedSshHostKey {
        host: host.to_string(),
        sha256: sha256.to_string(),
    })
}

fn normalize_ssh_fingerprint(value: &str) -> String {
    value
        .trim()
        .strip_prefix("SHA256:")
        .unwrap_or(value.trim())
        .trim_end_matches('=')
        .to_string()
}

fn ssh_host_matches(actual: &str, expected: &str) -> bool {
    normalize_host_for_compare(actual) == normalize_host_for_compare(expected)
}

fn normalize_host_for_compare(value: &str) -> String {
    let trimmed = value.trim().trim_start_matches('[').trim_end_matches(']');
    if let Some((host, port)) = trimmed.rsplit_once(':') {
        if port.chars().all(|c| c.is_ascii_digit()) && !host.contains(':') {
            return host
                .trim_start_matches('[')
                .trim_end_matches(']')
                .to_ascii_lowercase();
        }
    }
    trimmed.to_ascii_lowercase()
}

fn probe_remote_url(remote_url: &str) -> Result<(), String> {
    probe_remote_url_with_outcome(remote_url).map_err(|(error, _)| error)
}

fn probe_remote_url_with_outcome(remote_url: &str) -> Result<(), (String, &'static str)> {
    let Some(target) = tcp_target_from_remote(remote_url) else {
        return Ok(());
    };
    // A LAN git:// remote is a leftover from the pre-SSH local sync server;
    // the port now answers SSH, so the git protocol would fail confusingly.
    if remote_url.trim().to_ascii_lowercase().starts_with("git://") && is_lan_host(&target.host) {
        return Err(
            ("This connection uses the old git:// local sync. The desktop now shares notes over SSH — scan the new QR code in desktop Settings → Sync.".to_string(), "legacy Git remote"),
        );
    }
    let addrs = target.to_socket_addrs().map_err(|error| {
        (
            network_probe_error(&target.host, target.port, Some(error)),
            "address lookup failed",
        )
    })?;
    let timeout = Duration::from_secs(4);
    let mut last_error = None;
    for addr in addrs {
        match TcpStream::connect_timeout(&addr, timeout) {
            Ok(_) => {
                eprintln!("[git] probe {}:{} ok", target.host, target.port);
                return Ok(());
            }
            Err(error) => last_error = Some(error),
        }
    }
    let outcome = match last_error.as_ref().map(std::io::Error::kind) {
        Some(std::io::ErrorKind::ConnectionRefused) => "TCP connection refused",
        Some(std::io::ErrorKind::TimedOut) => "TCP connection timed out",
        _ => "TCP connection failed",
    };
    let message = network_probe_error(&target.host, target.port, last_error);
    eprintln!(
        "[git] probe {}:{} failed: {message}",
        target.host, target.port
    );
    Err((message, outcome))
}

struct TcpTarget {
    host: String,
    port: u16,
}

impl ToSocketAddrs for TcpTarget {
    type Iter = std::vec::IntoIter<std::net::SocketAddr>;

    fn to_socket_addrs(&self) -> std::io::Result<Self::Iter> {
        (self.host.as_str(), self.port)
            .to_socket_addrs()
            .map(|iter| iter.collect::<Vec<_>>().into_iter())
    }
}

fn tcp_target_from_remote(remote_url: &str) -> Option<TcpTarget> {
    let value = remote_url.trim();
    if value.is_empty() || value.starts_with('/') || value.starts_with("file://") {
        return None;
    }
    let lower = value.to_ascii_lowercase();
    for (scheme, default_port) in [
        ("ssh://", 22),
        ("git://", 9418),
        ("https://", 443),
        ("http://", 80),
    ] {
        if lower.starts_with(scheme) {
            return tcp_target_from_url_authority(&value[scheme.len()..], default_port);
        }
    }
    tcp_target_from_scp_like(value)
}

fn tcp_target_from_url_authority(rest: &str, default_port: u16) -> Option<TcpTarget> {
    let authority = rest
        .split('/')
        .next()?
        .split('?')
        .next()?
        .split('#')
        .next()?;
    let host_port = authority.rsplit('@').next().unwrap_or(authority);
    parse_host_port(host_port, default_port)
}

fn tcp_target_from_scp_like(value: &str) -> Option<TcpTarget> {
    if value.contains("://") {
        return None;
    }
    let bytes = value.as_bytes();
    if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        return None;
    }
    let before_colon = value.split(':').next()?;
    if before_colon.contains('/') {
        return None;
    }
    let host = before_colon
        .rsplit('@')
        .next()
        .unwrap_or(before_colon)
        .trim();
    if host.is_empty() {
        None
    } else {
        Some(TcpTarget {
            host: host.to_string(),
            port: 22,
        })
    }
}

fn parse_host_port(value: &str, default_port: u16) -> Option<TcpTarget> {
    let trimmed = value.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(end) = trimmed
        .strip_prefix('[')
        .and_then(|v| v.find(']').map(|idx| idx + 1))
    {
        let host = &trimmed[1..end];
        let port = trimmed
            .get(end + 1..)
            .and_then(|suffix| suffix.strip_prefix(':'))
            .and_then(|port| port.parse().ok())
            .unwrap_or(default_port);
        return Some(TcpTarget {
            host: host.to_string(),
            port,
        });
    }
    if let Some((host, port)) = trimmed.rsplit_once(':') {
        if !host.contains(':') {
            return Some(TcpTarget {
                host: host.to_string(),
                port: port.parse().unwrap_or(default_port),
            });
        }
    }
    Some(TcpTarget {
        host: trimmed.to_string(),
        port: default_port,
    })
}

fn network_probe_error(host: &str, port: u16, error: Option<std::io::Error>) -> String {
    // A loopback sync remote is this device's own direct-sync proxy, not the
    // computer. Telling the user to check their Wi-Fi here sends them looking
    // in entirely the wrong place — the proxy simply is not running.
    let local_hint = if is_loopback_host(host) {
        " The direct-sync proxy is not running on this device. Open the Sync screen and connect again."
    } else if is_lan_host(host) || host.ends_with(".local") {
        " Check that the desktop sync server is running, both devices are on the same Wi-Fi or hotspot, and Local Network access is allowed in iOS Settings."
    } else {
        " Check the network connection, remote URL, and credentials."
    };
    match error {
        Some(error) if error.kind() == std::io::ErrorKind::TimedOut => {
            format!("Connection to {host}:{port} timed out after 4 seconds.{local_hint}")
        }
        Some(error) if error.kind() == std::io::ErrorKind::ConnectionRefused => {
            format!("No sync server answered at {host}:{port} (connection refused).{local_hint}")
        }
        Some(error) => format!("Remote {host}:{port} is unreachable: {error}.{local_hint}"),
        None => format!("Remote {host}:{port} is unreachable.{local_hint}"),
    }
}

fn is_lan_host(host: &str) -> bool {
    match host.parse::<IpAddr>() {
        Ok(IpAddr::V4(ip)) => ip.is_private() || ip.is_link_local() || ip.is_loopback(),
        Ok(IpAddr::V6(ip)) => ip.is_loopback() || ip.is_unicast_link_local(),
        Err(_) => false,
    }
}

/// A loopback remote means the direct-sync proxy, never another machine. Note
/// [`is_lan_host`] also matches loopback, so check this one first.
fn is_loopback_host(host: &str) -> bool {
    match host.parse::<IpAddr>() {
        Ok(ip) => ip.is_loopback(),
        Err(_) => host.eq_ignore_ascii_case("localhost"),
    }
}

/// Like [`is_lan_host`] but tolerant of the `[host]:port` forms libgit2 hands
/// to the certificate callback, and counting mDNS `.local` names as local.
fn is_local_hostname(hostname: &str) -> bool {
    let normalized = normalize_host_for_compare(hostname);
    is_lan_host(&normalized) || normalized.ends_with(".local")
}

// ── Transfer progress ──────────────────────────────────────────────────────────

/// Live progress of the current fetch/push, published for UI polling (the
/// same snapshot-poll pattern the Apple Notes importer uses — no events).
#[derive(Serialize, Clone, Default)]
pub struct GitTransferProgress {
    /// "idle" | "receiving" | "indexing" | "pushing"
    pub phase: String,
    pub objects_done: u32,
    pub objects_total: u32,
    pub bytes: u64,
    /// Latest textual progress line reported by the remote, if any.
    pub remote_text: String,
}

static TRANSFER_PROGRESS: std::sync::Mutex<Option<GitTransferProgress>> =
    std::sync::Mutex::new(None);

/// Current transfer progress; `phase == "idle"` when nothing is in flight.
pub fn git_transfer_progress_snapshot() -> GitTransferProgress {
    TRANSFER_PROGRESS
        .lock()
        .ok()
        .and_then(|guard| guard.clone())
        .unwrap_or_else(|| GitTransferProgress {
            phase: "idle".to_string(),
            ..GitTransferProgress::default()
        })
}

fn update_transfer_progress(update: impl FnOnce(&mut GitTransferProgress)) {
    if let Ok(mut guard) = TRANSFER_PROGRESS.lock() {
        let mut progress = guard.take().unwrap_or_default();
        update(&mut progress);
        *guard = Some(progress);
    }
}

fn reset_transfer_progress() {
    if let Ok(mut guard) = TRANSFER_PROGRESS.lock() {
        *guard = Some(GitTransferProgress {
            phase: "idle".to_string(),
            ..GitTransferProgress::default()
        });
    }
}

// ── Fetch / merge ──────────────────────────────────────────────────────────────

/// Fetch from "origin" and return the annotated commit for the target branch.
pub fn perform_fetch<'a>(
    repo: &'a Repository,
    branch: &str,
    username: Option<&str>,
    password: Option<&str>,
    ssh_private_key: Option<PathBuf>,
    ssh_public_key: Option<PathBuf>,
    trusted_host_key: Option<TrustedSshHostKey>,
) -> Result<AnnotatedCommit<'a>, String> {
    let started_at = Instant::now();
    let mut remote = repo.find_remote("origin").map_err(map_git_error)?;
    eprintln!(
        "[git] fetching '{branch}' from {}",
        redact_remote_url_for_log(remote.url().unwrap_or("<invalid url>"))
    );
    let mut callbacks = build_callbacks(
        username,
        password,
        ssh_private_key,
        ssh_public_key,
        trusted_host_key,
    );
    callbacks.transfer_progress(|stats| {
        let receiving = stats.received_objects() < stats.total_objects();
        update_transfer_progress(|progress| {
            progress.phase = if receiving { "receiving" } else { "indexing" }.to_string();
            progress.objects_done = if receiving {
                stats.received_objects()
            } else {
                stats.indexed_objects()
            } as u32;
            progress.objects_total = stats.total_objects() as u32;
            progress.bytes = stats.received_bytes() as u64;
        });
        true
    });
    callbacks.sideband_progress(|line| {
        let text = String::from_utf8_lossy(line).trim().to_string();
        if !text.is_empty() {
            update_transfer_progress(|progress| progress.remote_text = text);
        }
        true
    });
    let mut fetch_options = FetchOptions::new();
    fetch_options.remote_callbacks(callbacks);
    update_transfer_progress(|progress| {
        *progress = GitTransferProgress {
            phase: "receiving".to_string(),
            ..GitTransferProgress::default()
        };
    });
    let fetch_result = remote.fetch(&[branch], Some(&mut fetch_options), None);
    reset_transfer_progress();
    fetch_result.map_err(|error| {
        let message = map_git_error(error);
        eprintln!("[git] fetch failed: {message}");
        message
    })?;
    eprintln!(
        "[git] fetch complete in {}ms",
        started_at.elapsed().as_millis()
    );
    let fetch_head = repo.find_reference("FETCH_HEAD").map_err(map_git_error)?;
    repo.reference_to_annotated_commit(&fetch_head)
        .map_err(map_git_error)
}

/// Fast-forward the local branch to match the fetched commit.
pub fn fast_forward_to(
    repo: &Repository,
    branch: &str,
    fetch_commit: &AnnotatedCommit<'_>,
) -> Result<(), String> {
    let root = repo.workdir().ok_or("A notes worktree is required.")?;
    crate::application::workspace::with_workspace_write(root, || {
        fast_forward_to_unlocked(repo, branch, fetch_commit)
    })
}

fn fast_forward_to_unlocked(
    repo: &Repository,
    branch: &str,
    fetch_commit: &AnnotatedCommit<'_>,
) -> Result<(), String> {
    let _timing = GitPhaseTimer::start("fast-forward checkout");
    let target_oid = fetch_commit.id();
    let local_ref_name = format!("refs/heads/{}", branch);
    if repo.head().ok().and_then(|head| head.target()) == Some(target_oid) {
        return Ok(());
    }
    // Keep the old HEAD as checkout's baseline. Updating the branch first
    // makes unchanged old index entries look staged against the new commit;
    // libgit2 may preserve them, including the absence of incoming notes.
    let commit = repo.find_commit(target_oid).map_err(map_git_error)?;
    repo.checkout_tree(commit.as_object(), Some(CheckoutBuilder::new().safe()))
        .map_err(map_git_error)?;
    match repo.find_reference(&local_ref_name) {
        Ok(mut local_ref) => {
            local_ref
                .set_target(target_oid, "Fast-forward")
                .map_err(map_git_error)?;
        }
        Err(_) => {
            repo.branch(branch, &commit, false).map_err(map_git_error)?;
        }
    }
    repo.set_head(&local_ref_name).map_err(map_git_error)?;
    Ok(())
}

/// Build a `.conflict` sibling path: `dir/note.md` → `dir/note.conflict.md`.
fn make_conflict_path(rel_path: &str) -> String {
    let p = Path::new(rel_path);
    let stem = p
        .file_stem()
        .map(|s| s.to_string_lossy())
        .unwrap_or_default();
    let new_name = match p.extension().map(|s| s.to_string_lossy()) {
        Some(ext) => format!("{stem}.conflict.{ext}"),
        None => format!("{stem}.conflict"),
    };
    p.with_file_name(new_name).to_string_lossy().to_string()
}

/// Merge a fetched commit, saving `.conflict` files when there are conflicts.
pub fn merge_fetched_commit(
    repo: &Repository,
    branch: &str,
    fetched_commit: &AnnotatedCommit<'_>,
) -> Result<(), String> {
    let root = repo.workdir().ok_or("A notes worktree is required.")?;
    crate::application::workspace::with_workspace_write(root, || {
        merge_fetched_commit_unlocked(repo, branch, fetched_commit)
    })
}

fn merge_fetched_commit_unlocked(
    repo: &Repository,
    branch: &str,
    fetched_commit: &AnnotatedCommit<'_>,
) -> Result<(), String> {
    let _timing = GitPhaseTimer::start("merge and checkout");
    let pre_merge_head = repo
        .head()
        .map_err(map_git_error)?
        .peel_to_commit()
        .map_err(map_git_error)?;

    let mut checkout_options = CheckoutBuilder::new();
    checkout_options.safe();
    repo.merge(&[fetched_commit], None, Some(&mut checkout_options))
        .map_err(map_git_error)?;

    let merge_result = (|| -> Result<(), String> {
        let head_commit = repo
            .head()
            .map_err(map_git_error)?
            .peel_to_commit()
            .map_err(map_git_error)?;
        let remote_commit = repo
            .find_commit(fetched_commit.id())
            .map_err(map_git_error)?;
        let mut index = repo.index().map_err(map_git_error)?;

        if index.has_conflicts() {
            let workdir = repo
                .workdir()
                .ok_or_else(|| "Repository has no working directory.".to_string())?;

            // Collect conflict entries first (can't mutate index while iterating).
            let conflict_entries: Vec<_> = index
                .conflicts()
                .map_err(map_git_error)?
                .filter_map(|r| r.ok())
                .collect();

            let mut resolved_paths = Vec::new();

            for entry in &conflict_entries {
                let rel_path = entry
                    .our
                    .as_ref()
                    .or(entry.their.as_ref())
                    .or(entry.ancestor.as_ref())
                    .and_then(|e| std::str::from_utf8(&e.path).ok())
                    .map(|s| s.to_string());
                let Some(rel_path) = rel_path else {
                    continue;
                };

                match (&entry.our, &entry.their) {
                    (Some(ours), Some(theirs)) => {
                        // Both sides modified — keep ours, save theirs as .conflict.
                        let their_blob = repo.find_blob(theirs.id).map_err(map_git_error)?;
                        let conflict_rel = make_conflict_path(&rel_path);
                        let conflict_abs = workdir.join(&conflict_rel);
                        if let Some(parent) = conflict_abs.parent() {
                            let _ = fs::create_dir_all(parent);
                        }
                        fs::write(&conflict_abs, their_blob.content())
                            .map_err(|e| e.to_string())?;

                        let our_blob = repo.find_blob(ours.id).map_err(map_git_error)?;
                        fs::write(workdir.join(&rel_path), our_blob.content())
                            .map_err(|e| e.to_string())?;
                    }
                    (Some(ours), None) => {
                        // They deleted, we modified — keep ours.
                        let our_blob = repo.find_blob(ours.id).map_err(map_git_error)?;
                        fs::write(workdir.join(&rel_path), our_blob.content())
                            .map_err(|e| e.to_string())?;
                    }
                    (None, Some(theirs)) => {
                        // We deleted, they modified — take theirs.
                        let their_blob = repo.find_blob(theirs.id).map_err(map_git_error)?;
                        let full_path = workdir.join(&rel_path);
                        if let Some(parent) = full_path.parent() {
                            let _ = fs::create_dir_all(parent);
                        }
                        fs::write(&full_path, their_blob.content()).map_err(|e| e.to_string())?;
                    }
                    (None, None) => continue,
                }

                resolved_paths.push(rel_path);
            }

            // Resolve each conflict in the index and stage files.
            for rel_path in &resolved_paths {
                index
                    .conflict_remove(Path::new(rel_path))
                    .map_err(map_git_error)?;
                if workdir.join(rel_path).exists() {
                    index.add_path(Path::new(rel_path)).map_err(map_git_error)?;
                }
                let conflict_rel = make_conflict_path(rel_path);
                if workdir.join(&conflict_rel).exists() {
                    index
                        .add_path(Path::new(&conflict_rel))
                        .map_err(map_git_error)?;
                }
            }

            index.write().map_err(map_git_error)?;

            if !resolved_paths.is_empty() {
                println!(
                    "[git] Resolved {} conflict(s) with .conflict files: {}",
                    resolved_paths.len(),
                    resolved_paths.join(", ")
                );
            }
        }

        let tree_id = index.write_tree_to(repo).map_err(map_git_error)?;
        let tree = repo.find_tree(tree_id).map_err(map_git_error)?;
        let signature = default_signature(repo)?;
        let message = format!("Merge origin/{branch} into {branch}");
        repo.commit(
            Some("HEAD"),
            &signature,
            &signature,
            &message,
            &tree,
            &[&head_commit, &remote_commit],
        )
        .map_err(map_git_error)?;
        repo.checkout_head(Some(CheckoutBuilder::new().safe()))
            .map_err(map_git_error)?;
        Ok(())
    })();

    match merge_result {
        Ok(()) => {
            repo.cleanup_state().map_err(map_git_error)?;
            Ok(())
        }
        Err(error_message) => {
            let cleanup_error = repo.cleanup_state().map_err(map_git_error).err();
            let reset_error = repo
                .reset(pre_merge_head.as_object(), ResetType::Hard, None)
                .map_err(map_git_error)
                .err();
            if cleanup_error.is_none() && reset_error.is_none() {
                return Err(error_message);
            }
            let mut extras = Vec::new();
            if let Some(value) = cleanup_error {
                extras.push(format!("cleanup_state failed: {value}"));
            }
            if let Some(value) = reset_error {
                extras.push(format!("reset failed: {value}"));
            }
            Err(format!(
                "{error_message} Automatic rollback failed: {}",
                extras.join("; ")
            ))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn status_refreshes_stale_stat_cache_without_staging_edits() {
        let root = std::env::temp_dir().join(format!("type-status-cache-{}", uuid::Uuid::now_v7()));
        fs::create_dir_all(&root).unwrap();
        let repo = ensure_git_repo(&root).unwrap();
        fs::write(root.join("note.md"), "original\n").unwrap();
        let head = commit_all_changes(&repo, "initial", "main")
            .unwrap()
            .unwrap();
        let mut index = repo.index().unwrap();
        let mut entry = index.get_path(Path::new("note.md"), 0).unwrap();
        let original_oid = entry.id;
        entry.mtime = git2::IndexTime::new(1, 0);
        entry.ctime = git2::IndexTime::new(1, 0);
        index.add(&entry).unwrap();
        index.write().unwrap();
        drop(index);
        drop(repo);

        let repo = open_repo(&root).unwrap();
        assert!(!git_has_changes(&repo));
        let refreshed = open_repo(&root)
            .unwrap()
            .index()
            .unwrap()
            .get_path(Path::new("note.md"), 0)
            .unwrap();
        assert_ne!(
            refreshed.mtime,
            git2::IndexTime::new(1, 0),
            "clean file stat cache must persist across commands"
        );
        assert_eq!(refreshed.id, original_oid);
        assert_eq!(repo.head().unwrap().target(), Some(head));

        fs::write(root.join("note.md"), "modified\n").unwrap();
        assert!(
            git_has_changes(&repo),
            "same-length edits must still be detected"
        );
        assert_eq!(
            repo.index()
                .unwrap()
                .get_path(Path::new("note.md"), 0)
                .unwrap()
                .id,
            original_oid
        );
        fs::write(root.join("new.md"), "untracked\n").unwrap();
        assert!(git_has_changes(&repo));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn status_detects_edits_when_stat_cache_write_is_locked() {
        let root = std::env::temp_dir().join(format!("type-status-lock-{}", uuid::Uuid::now_v7()));
        fs::create_dir_all(&root).unwrap();
        let repo = ensure_git_repo(&root).unwrap();
        fs::write(root.join("clean.md"), "unchanged\n").unwrap();
        fs::write(root.join("dirty.md"), "original\n").unwrap();
        commit_all_changes(&repo, "initial", "main").unwrap();
        let mut index = repo.index().unwrap();
        let mut entry = index.get_path(Path::new("clean.md"), 0).unwrap();
        entry.mtime = git2::IndexTime::new(1, 0);
        entry.ctime = git2::IndexTime::new(1, 0);
        index.add(&entry).unwrap();
        index.write().unwrap();
        fs::write(root.join("dirty.md"), "modified\n").unwrap();
        fs::write(
            repo.path().join("index.lock"),
            "synthetic external writer\n",
        )
        .unwrap();
        let repo = open_repo(&root).unwrap();
        assert!(
            git_has_changes(&repo),
            "cache write failure must not report edits as clean"
        );
        assert!(repo.path().join("index.lock").is_file());
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn status_cache_refresh_preserves_missing_skip_worktree_audio() {
        let root = std::env::temp_dir().join(format!("type-status-skip-{}", uuid::Uuid::now_v7()));
        fs::create_dir_all(root.join("_system/_recordings")).unwrap();
        let repo = ensure_git_repo(&root).unwrap();
        fs::write(root.join("note.md"), "original\n").unwrap();
        let audio_path = Path::new("_system/_recordings/audio.m4a");
        fs::write(root.join(audio_path), "legacy audio bytes\n").unwrap();
        commit_all_changes(&repo, "initial", "main").unwrap();
        let mut index = repo.index().unwrap();
        let mut audio = index.get_path(audio_path, 0).unwrap();
        audio.flags |= git2::IndexEntryFlag::EXTENDED.bits();
        audio.flags_extended |= git2::IndexEntryExtendedFlag::SKIP_WORKTREE.bits();
        index.add(&audio).unwrap();
        let mut note = index.get_path(Path::new("note.md"), 0).unwrap();
        note.mtime = git2::IndexTime::new(1, 0);
        note.ctime = git2::IndexTime::new(1, 0);
        index.add(&note).unwrap();
        index.write().unwrap();
        fs::remove_file(root.join(audio_path)).unwrap();
        let repo = open_repo(&root).unwrap();
        assert!(!git_has_changes(&repo));
        let audio = repo.index().unwrap().get_path(audio_path, 0).unwrap();
        assert_ne!(
            audio.flags_extended & git2::IndexEntryExtendedFlag::SKIP_WORKTREE.bits(),
            0
        );
        fs::write(root.join("note.md"), "modified\n").unwrap();
        assert!(git_has_changes(&repo));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn remaining_on_current_branch_preserves_worktree_and_index() {
        let root = std::env::temp_dir().join(format!("type-same-branch-{}", uuid::Uuid::now_v7()));
        fs::create_dir_all(&root).unwrap();
        let repo = ensure_git_repo(&root).unwrap();
        fs::write(root.join("note.md"), "initial\n").unwrap();
        fs::write(root.join("delete.md"), "delete me\n").unwrap();
        let head = commit_all_changes(&repo, "initial", "main")
            .unwrap()
            .unwrap();
        let mut index = repo.index().unwrap();
        fs::write(root.join("note.md"), "staged\n").unwrap();
        index.add_path(Path::new("note.md")).unwrap();
        index.write().unwrap();
        let index_bytes = fs::read(repo.path().join("index")).unwrap();
        fs::write(root.join("note.md"), "unstaged\n").unwrap();
        fs::remove_file(root.join("delete.md")).unwrap();
        switch_or_prepare_branch(&repo, "main").unwrap();
        assert_eq!(
            fs::read_to_string(root.join("note.md")).unwrap(),
            "unstaged\n"
        );
        assert!(!root.join("delete.md").exists());
        assert_eq!(fs::read(repo.path().join("index")).unwrap(), index_bytes);
        assert_eq!(repo.head().unwrap().target(), Some(head));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn switching_branches_still_checks_out_target_and_handles_unborn_head() {
        let root =
            std::env::temp_dir().join(format!("type-branch-switch-{}", uuid::Uuid::now_v7()));
        fs::create_dir_all(&root).unwrap();
        let repo = ensure_git_repo(&root).unwrap();
        switch_or_prepare_branch(&repo, "main").unwrap();
        fs::write(root.join("note.md"), "initial\n").unwrap();
        let initial = commit_all_changes(&repo, "initial", "main")
            .unwrap()
            .unwrap();
        repo.branch("other", &repo.find_commit(initial).unwrap(), false)
            .unwrap();
        fs::write(root.join("note.md"), "main version\n").unwrap();
        commit_all_changes(&repo, "main edit", "main").unwrap();
        switch_or_prepare_branch(&repo, "other").unwrap();
        assert_eq!(
            fs::read_to_string(root.join("note.md")).unwrap(),
            "initial\n"
        );
        assert_eq!(repo.head().unwrap().name(), Some("refs/heads/other"));
        fs::write(root.join("note.md"), "unsaved other edit\n").unwrap();
        assert!(switch_or_prepare_branch(&repo, "main").is_err());
        assert_eq!(repo.head().unwrap().name(), Some("refs/heads/other"));
        assert_eq!(
            fs::read_to_string(root.join("note.md")).unwrap(),
            "unsaved other edit\n"
        );
        fs::write(root.join("note.md"), "initial\n").unwrap();
        repo.set_head_detached(initial).unwrap();
        switch_or_prepare_branch(&repo, "main").unwrap();
        assert_eq!(
            fs::read_to_string(root.join("note.md")).unwrap(),
            "main version\n"
        );
        assert!(!repo.head_detached().unwrap());
        fs::remove_dir_all(root).unwrap();
    }

    fn target(remote: &str) -> Option<(String, u16)> {
        tcp_target_from_remote(remote).map(|value| (value.host, value.port))
    }

    #[test]
    fn parses_network_remotes_for_probe() {
        assert_eq!(
            target("ssh://pair-token@192.168.1.10:9418/Notes"),
            Some(("192.168.1.10".to_string(), 9418))
        );
        assert_eq!(
            target("git://10.0.0.2/Notes"),
            Some(("10.0.0.2".to_string(), 9418))
        );
        assert_eq!(
            target("https://github.com/acme/notes.git"),
            Some(("github.com".to_string(), 443))
        );
        assert_eq!(
            target("git@github.com:acme/notes.git"),
            Some(("github.com".to_string(), 22))
        );
    }

    #[test]
    fn skips_local_file_remotes_for_probe() {
        assert_eq!(target("/Users/me/notes"), None);
        assert_eq!(target("file:///Users/me/notes"), None);
        assert_eq!(target(r"C:\Users\me\notes"), None);
    }

    #[test]
    fn lan_git_remotes_are_rejected_with_guidance() {
        let error = probe_remote_url("git://192.168.1.10/notes").unwrap_err();
        assert!(error.contains("scan the new QR code"), "got: {error}");
    }

    #[test]
    fn a_loopback_remote_blames_the_proxy_not_the_wifi() {
        // The phone's sync remote is its own direct-sync proxy on loopback.
        // "Check you are on the same Wi-Fi" would be the wrong instruction.
        let error = network_probe_error("127.0.0.1", 19_418, None);
        assert!(error.contains("direct-sync proxy"), "got: {error}");
        assert!(!error.contains("same Wi-Fi"), "got: {error}");

        let lan = network_probe_error("192.168.1.10", 9418, None);
        assert!(lan.contains("same Wi-Fi"), "got: {lan}");
    }

    #[test]
    fn local_hostnames_are_detected() {
        assert!(is_local_hostname("192.168.1.10"));
        assert!(is_local_hostname("[10.0.0.2]:9418"));
        assert!(is_local_hostname("mac-mini.local"));
        assert!(!is_local_hostname("github.com"));
        assert!(!is_local_hostname("8.8.8.8"));
    }

    #[test]
    fn redacts_pairing_tokens_and_credentials_in_git_logs() {
        assert_eq!(
            redact_remote_url_for_log("ssh://pair-deadbeef@192.168.1.10:9418/Notes"),
            "ssh://pair-<token>@192.168.1.10:9418/Notes"
        );
        assert_eq!(
            redact_remote_url_for_log("https://user:secret@example.com/notes.git"),
            "https://<credentials>@example.com/notes.git"
        );
        assert_eq!(
            redact_remote_url_for_log("ssh://git@github.com/acme/notes.git"),
            "ssh://git@github.com/acme/notes.git"
        );
        assert_eq!(redact_username_for_log("pair-deadbeef"), "pair-<token>");
    }

    /// The first-pairing scenario: the phone already holds captured notes
    /// (unborn HEAD + real files) and the desktop repo has its own history.
    /// Connect must commit the phone notes instead of refusing, and the first
    /// pull must merge the two unrelated histories into a union of notes.
    #[test]
    fn first_sync_merges_phone_notes_with_desktop_notes() {
        let base = std::env::temp_dir().join(format!("type-first-sync-{}", uuid::Uuid::now_v7()));

        let desktop = base.join("desktop");
        fs::create_dir_all(desktop.join("_system/stream")).unwrap();
        fs::write(
            desktop.join("_system/stream").join("desktop-note.md"),
            "desktop\n",
        )
        .unwrap();
        let desktop_repo = ensure_git_repo(&desktop).unwrap();
        commit_all_changes(&desktop_repo, "init", "main").unwrap();

        let phone = base.join("phone");
        fs::create_dir_all(phone.join("_system/stream")).unwrap();
        fs::create_dir_all(phone.join("_system/archive")).unwrap();
        fs::write(
            phone.join("_system/stream").join("phone-note.md"),
            "phone\n",
        )
        .unwrap();
        let phone_repo = ensure_git_repo(&phone).unwrap();

        prepare_bootstrap_worktree_for_sync(&phone, &phone_repo, "main").unwrap();
        assert!(
            git_head_has_commit(&phone_repo),
            "existing notes should be committed, not rejected"
        );

        ensure_origin_remote(&phone_repo, desktop.to_str().unwrap()).unwrap();
        switch_or_prepare_branch(&phone_repo, "main").unwrap();
        let fetched = perform_fetch(&phone_repo, "main", None, None, None, None, None).unwrap();
        let analysis = phone_repo.merge_analysis(&[&fetched]).unwrap().0;
        assert!(
            analysis.is_normal(),
            "unrelated histories should need a merge"
        );
        merge_fetched_commit(&phone_repo, "main", &fetched).unwrap();

        assert!(phone.join("_system/stream").join("phone-note.md").exists());
        assert!(
            phone
                .join("_system/stream")
                .join("desktop-note.md")
                .exists(),
            "first pull should bring the desktop notes in"
        );

        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn ensure_git_repo_excludes_device_settings_once() {
        let root = std::env::temp_dir().join(format!("type-git-exclude-{}", uuid::Uuid::now_v7()));
        fs::create_dir_all(&root).unwrap();

        let _ = ensure_git_repo(&root).unwrap();
        let _ = ensure_git_repo(&root).unwrap(); // idempotent
        let exclude = fs::read_to_string(root.join(".git").join("info").join("exclude")).unwrap();
        let hits = exclude
            .lines()
            .filter(|line| line.trim() == crate::DEVICE_SETTINGS_EXCLUDE_PATTERN)
            .count();
        assert_eq!(hits, 1);

        fs::remove_dir_all(&root).unwrap();
    }

    #[test]
    fn irohs_manual_checkpoint_excludes_new_audio() {
        let app_dir =
            std::env::temp_dir().join(format!("type-git-iroh-checkpoint-{}", uuid::Uuid::now_v7()));
        let app = AppEnv::new(&app_dir);
        let root = crate::ensured_notes_root(&app).unwrap();
        let mut settings = crate::load_profile_settings(&root);
        settings.git_iroh_ticket = "paired-ticket".into();
        crate::save_profile_settings(&root, &settings).unwrap();
        fs::write(root.join("_system/stream/note.md"), "recording note\n").unwrap();
        fs::write(root.join("_system/_recordings/audio.m4a"), "audio bytes").unwrap();
        GitSyncAdapter::new(app)
            .commit(GitCommitArgs {
                message: None,
                branch: None,
            })
            .unwrap();
        let repo = open_repo(&root).unwrap();
        let tree = repo.head().unwrap().peel_to_tree().unwrap();
        assert!(tree.get_path(Path::new("_system/stream/note.md")).is_ok());
        assert!(tree
            .get_path(Path::new("_system/_recordings/audio.m4a"))
            .is_err());
        assert!(root.join("_system/_recordings/audio.m4a").is_file());
        fs::remove_dir_all(app_dir).unwrap();
    }

    #[test]
    fn failed_network_attempts_do_not_commit_local_edits() {
        let app_dir =
            std::env::temp_dir().join(format!("type-git-offline-{}", uuid::Uuid::now_v7()));
        let app = AppEnv::new(&app_dir);
        let root = crate::ensured_notes_root(&app).unwrap();
        let repo = ensure_git_repo(&root).unwrap();
        fs::write(root.join("_system/stream/note.md"), "initial\n").unwrap();
        let initial = commit_all_changes(&repo, "initial", "main")
            .unwrap()
            .unwrap();
        // A missing file remote fails in libgit2, after any TCP preflight.
        ensure_origin_remote(&repo, app_dir.join("offline.git").to_str().unwrap()).unwrap();
        let adapter = GitSyncAdapter::new(app);
        for text in ["edit one\n", "edit two\n"] {
            fs::write(root.join("_system/stream/note.md"), text).unwrap();
            assert!(adapter
                .pull(GitSyncArgs {
                    branch: None,
                    username: None,
                    password: None
                })
                .is_err());
            assert!(adapter
                .push(GitPushArgs {
                    message: None,
                    branch: None,
                    username: None,
                    password: None
                })
                .is_err());
            assert_eq!(repo.head().unwrap().target(), Some(initial));
            assert_eq!(
                fs::read_to_string(root.join("_system/stream/note.md")).unwrap(),
                text
            );
            assert!(git_has_changes(&repo));
        }
        // Once the peer exists, accumulated edits become one local commit.
        let remote = Repository::init_bare(app_dir.join("offline.git")).unwrap();
        adapter
            .push(GitPushArgs {
                message: None,
                branch: None,
                username: None,
                password: None,
            })
            .unwrap();
        let head = repo.head().unwrap().peel_to_commit().unwrap();
        assert_eq!(head.parent_id(0).unwrap(), initial);
        assert_eq!(
            remote.find_reference("refs/heads/main").unwrap().target(),
            Some(head.id())
        );
        fs::remove_dir_all(app_dir).unwrap();
    }

    #[test]
    fn fetch_before_commit_still_merges_dirty_local_notes() {
        let app_dir =
            std::env::temp_dir().join(format!("type-git-dirty-pull-{}", uuid::Uuid::now_v7()));
        let app = AppEnv::new(&app_dir);
        let root = crate::ensured_notes_root(&app).unwrap();
        let repo = ensure_git_repo(&root).unwrap();
        fs::write(root.join("_system/stream/local.md"), "original\n").unwrap();
        commit_all_changes(&repo, "local", "main").unwrap();
        fs::write(root.join("_system/stream/local.md"), "edited offline\n").unwrap();
        let desktop = app_dir.join("desktop");
        fs::create_dir_all(desktop.join("_system/stream")).unwrap();
        fs::write(desktop.join("_system/stream/desktop.md"), "remote note\n").unwrap();
        let remote = ensure_git_repo(&desktop).unwrap();
        commit_all_changes(&remote, "remote", "main").unwrap();
        ensure_origin_remote(&repo, desktop.to_str().unwrap()).unwrap();
        GitSyncAdapter::new(app)
            .pull(GitSyncArgs {
                branch: Some("main".into()),
                username: None,
                password: None,
            })
            .unwrap();
        assert_eq!(
            fs::read_to_string(root.join("_system/stream/local.md")).unwrap(),
            "edited offline\n"
        );
        assert_eq!(
            fs::read_to_string(root.join("_system/stream/desktop.md")).unwrap(),
            "remote note\n"
        );
        assert_eq!(
            repo.head()
                .unwrap()
                .peel_to_commit()
                .unwrap()
                .parent_count(),
            2
        );
        assert!(!git_has_changes(&repo));
        fs::remove_dir_all(app_dir).unwrap();
    }

    #[test]
    fn new_phone_profile_connects_to_existing_history_without_old_commits() {
        let app_dir =
            std::env::temp_dir().join(format!("type-new-phone-profile-{}", uuid::Uuid::now_v7()));
        let app = AppEnv::new(&app_dir);
        let old_root = crate::ensured_notes_root(&app).unwrap();
        fs::write(
            old_root.join("_system/stream/old-only.md"),
            "old phone history",
        )
        .unwrap();
        let old_repo = ensure_git_repo(&old_root).unwrap();
        let old_head = commit_all_changes(&old_repo, "old", "main")
            .unwrap()
            .unwrap();

        let desktop = app_dir.join("desktop");
        fs::create_dir_all(desktop.join("_system/stream")).unwrap();
        fs::write(desktop.join("_system/stream/synced.md"), "desktop note").unwrap();
        let desktop_repo = ensure_git_repo(&desktop).unwrap();
        let desktop_head = commit_all_changes(&desktop_repo, "desktop", "main")
            .unwrap()
            .unwrap();

        crate::create_profile_state(&app, "Fresh phone", None).unwrap();
        let fresh_root = crate::ensured_notes_root(&app).unwrap();
        assert_ne!(fresh_root, old_root);
        assert!(crate::load_profile_settings(&fresh_root)
            .git_remote_url
            .is_empty());
        // Same exclusion setup used by the QR flow before connect.
        crate::set_mobile_audio_git_exclusion(&app, true).unwrap();
        let adapter = GitSyncAdapter::new(app);
        adapter
            .connect(ConnectGitArgs {
                remote_url: Some(desktop.to_string_lossy().into_owned()),
                branch: Some("main".into()),
                username: None,
                password: None,
            })
            .unwrap();
        adapter
            .pull(GitSyncArgs {
                branch: Some("main".into()),
                username: None,
                password: None,
            })
            .unwrap();
        let fresh_repo = open_repo(&fresh_root).unwrap();
        let fresh_head = fresh_repo.head().unwrap().target().unwrap();
        // Fresh profile metadata may produce a local bootstrap/merge commit.
        assert!(
            fresh_head == desktop_head
                || fresh_repo
                    .graph_descendant_of(fresh_head, desktop_head)
                    .unwrap()
        );
        assert!(fresh_repo.find_commit(old_head).is_err());
        assert_eq!(
            fs::read_to_string(fresh_root.join("_system/stream/synced.md")).unwrap(),
            "desktop note"
        );
        assert!(!fresh_root.join("_system/stream/old-only.md").exists());
        assert_eq!(old_repo.head().unwrap().target(), Some(old_head));
        assert!(old_root.join("_system/stream/old-only.md").is_file());
        fs::remove_dir_all(app_dir).unwrap();
    }

    #[test]
    fn failed_first_connection_leaves_captured_notes_uncommitted() {
        let app_dir =
            std::env::temp_dir().join(format!("type-git-offline-connect-{}", uuid::Uuid::now_v7()));
        let app = AppEnv::new(&app_dir);
        let root = crate::ensured_notes_root(&app).unwrap();
        fs::write(root.join("_system/stream/captured.md"), "keep this\n").unwrap();
        let adapter = GitSyncAdapter::new(app);
        assert!(adapter
            .connect(ConnectGitArgs {
                remote_url: Some(app_dir.join("offline.git").to_string_lossy().into_owned()),
                branch: Some("main".into()),
                username: None,
                password: None,
            })
            .is_err());
        let repo = open_repo(&root).unwrap();
        assert!(!git_head_has_commit(&repo));
        assert_eq!(
            fs::read_to_string(root.join("_system/stream/captured.md")).unwrap(),
            "keep this\n"
        );
        fs::remove_dir_all(app_dir).unwrap();
    }

    #[test]
    fn local_checkpoint_initializes_repo_without_a_remote() {
        let app_dir =
            std::env::temp_dir().join(format!("type-git-checkpoint-{}", uuid::Uuid::now_v7()));
        let app = AppEnv::new(&app_dir);
        let root = crate::ensured_notes_root(&app).unwrap();
        fs::write(
            root.join("_system/stream").join("checkpoint.md"),
            "before editing\n",
        )
        .unwrap();

        let adapter = GitSyncAdapter::new(app);
        let status = adapter
            .commit(GitCommitArgs {
                message: Some("Before rewrite".to_string()),
                branch: None,
            })
            .unwrap();

        assert!(status.repo_initialized);
        assert!(status.remote_url.is_none());
        assert!(!status.has_uncommitted_changes);
        assert!(status.push_required);
        let history = build_git_history(&root, 1).unwrap();
        assert_eq!(history[0].summary, "Before rewrite");
        assert_eq!(history[0].sync_state, "local");
        let repo = open_repo(&root).unwrap();
        assert_eq!(
            commit_all_changes(&repo, "Duplicate", "main").unwrap(),
            None
        );
        assert_eq!(build_git_history(&root, 10).unwrap().len(), 1);

        fs::remove_dir_all(&app_dir).unwrap();
    }
    fn cycle_args(remote: &Path) -> GitSyncCycleArgs {
        GitSyncCycleArgs {
            remote_url: Some(remote.to_string_lossy().to_string()),
            branch: Some("main".into()),
            username: None,
            password: None,
            message: None,
        }
    }

    #[test]
    fn unified_cycle_diffs_remote_application_not_local_commits() {
        let dir = std::env::temp_dir().join(format!("type-cycle-{}", uuid::Uuid::now_v7()));
        let desktop_app = AppEnv::new(dir.join("desktop-app"));
        let desktop_root = crate::ensured_notes_root(&desktop_app).unwrap();
        let desktop_repo = ensure_git_repo(&desktop_root).unwrap();
        for (name, body) in [
            ("same.md", "same"),
            ("deleted.md", "delete"),
            ("moved.md", "move"),
            ("edited.md", "before"),
        ] {
            fs::write(desktop_root.join(crate::STREAM_FOLDER).join(name), body).unwrap();
        }
        commit_all_changes(&desktop_repo, "initial", "main").unwrap();
        let remote = dir.join("remote.git");
        git2::build::RepoBuilder::new()
            .bare(true)
            .clone(desktop_root.to_str().unwrap(), &remote)
            .unwrap();
        ensure_origin_remote(&desktop_repo, remote.to_str().unwrap()).unwrap();
        let phone_app = AppEnv::new(dir.join("phone-app"));
        let phone_root = crate::ensured_notes_root(&phone_app).unwrap();
        let phone = GitSyncAdapter::new(phone_app);
        let first = phone.sync_cycle(cycle_args(&remote)).unwrap();
        assert!(first.reset_required);
        assert!(first.push_error.is_none());
        assert!(!first.status.push_required);
        let unchanged = phone.sync_cycle(cycle_args(&remote)).unwrap();
        assert!(unchanged.changed_paths.is_empty());
        assert!(unchanged.tree_patch.is_empty());
        assert!(!unchanged.reset_required);
        fs::write(
            phone_root.join(crate::STREAM_FOLDER).join("local-only.md"),
            "local edit",
        )
        .unwrap();
        let local = phone.sync_cycle(cycle_args(&remote)).unwrap();
        assert!(
            local.changed_paths.is_empty(),
            "a local commit must not trigger remote preview rebuilding"
        );
        assert!(local.push_error.is_none());
        let desktop = GitSyncAdapter::new(desktop_app);
        desktop
            .pull(GitSyncArgs {
                branch: Some("main".into()),
                username: None,
                password: None,
            })
            .unwrap();
        assert!(desktop_root
            .join(crate::STREAM_FOLDER)
            .join("local-only.md")
            .is_file());
        fs::remove_file(desktop_root.join(crate::STREAM_FOLDER).join("deleted.md")).unwrap();
        fs::write(
            desktop_root.join(crate::STREAM_FOLDER).join("edited.md"),
            "after",
        )
        .unwrap();
        fs::create_dir_all(desktop_root.join("Work/Nested")).unwrap();
        fs::rename(
            desktop_root.join(crate::STREAM_FOLDER).join("moved.md"),
            desktop_root.join("Work/Nested/moved.md"),
        )
        .unwrap();
        crate::write_order_file(
            &desktop_root.join("Work/Nested"),
            &crate::OrderFile {
                note_order: vec!["moved.md".into()],
                ..Default::default()
            },
        )
        .unwrap();
        desktop
            .push(GitPushArgs {
                message: None,
                branch: Some("main".into()),
                username: None,
                password: None,
            })
            .unwrap();
        fs::write(
            phone_root
                .join(crate::STREAM_FOLDER)
                .join("another-local.md"),
            "also local",
        )
        .unwrap();
        let incoming = phone.sync_cycle(cycle_args(&remote)).unwrap();
        assert!(incoming.push_error.is_none());
        assert!(!incoming
            .changed_paths
            .iter()
            .any(|path| path.contains("local")));
        assert!(incoming
            .changed_paths
            .contains(&"_system/stream/edited.md".into()));
        assert!(incoming
            .removed_paths
            .contains(&"_system/stream/deleted.md".into()));
        assert!(incoming
            .removed_paths
            .contains(&"_system/stream/moved.md".into()));
        assert!(incoming
            .entries
            .iter()
            .any(|entry| entry.path == "Work/Nested/moved.md"));
        assert_eq!(
            incoming
                .tree_patch
                .iter()
                .find(|folder| folder.path == "Work/Nested")
                .unwrap()
                .note_order,
            vec!["moved.md"]
        );
        assert!(!incoming.status.push_required);
        assert!(phone
            .sync_cycle(cycle_args(&remote))
            .unwrap()
            .changed_paths
            .is_empty());
        fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn unified_offline_cycle_does_not_commit_a_draft() {
        let dir = std::env::temp_dir().join(format!("type-cycle-offline-{}", uuid::Uuid::now_v7()));
        let app = AppEnv::new(&dir);
        let root = crate::ensured_notes_root(&app).unwrap();
        let repo = ensure_git_repo(&root).unwrap();
        fs::write(root.join(crate::STREAM_FOLDER).join("note.md"), "initial").unwrap();
        let initial = commit_all_changes(&repo, "initial", "main").unwrap();
        fs::write(
            root.join(crate::STREAM_FOLDER).join("note.md"),
            "unsynced draft",
        )
        .unwrap();
        let result = GitSyncAdapter::new(app).sync_cycle(cycle_args(&dir.join("offline.git")));
        assert!(result.is_err());
        assert_eq!(repo.head().unwrap().target(), initial);
        assert_eq!(
            fs::read_to_string(root.join(crate::STREAM_FOLDER).join("note.md")).unwrap(),
            "unsynced draft"
        );
        fs::remove_dir_all(dir).unwrap();
    }
}
