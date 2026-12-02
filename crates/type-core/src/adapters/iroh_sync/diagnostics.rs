use crate::AppEnv;
use std::{fs, io::Write, path::PathBuf, sync::Mutex, time::Duration};
use time::{format_description::well_known::Rfc3339, OffsetDateTime};

const MAX_EVENTS: usize = 128;
const FILE_NAME: &str = "sync-diagnostics.log";
static WRITE_LOCK: Mutex<()> = Mutex::new(());

#[derive(Clone, Default)]
pub(crate) struct SyncJournal(Option<PathBuf>);

impl SyncJournal {
    pub(crate) fn new(app: &AppEnv) -> Self {
        Self(Some(app.app_data_dir.join("iroh").join(FILE_NAME)))
    }

    // Callers supply fixed labels, with optional timing and public endpoint IDs
    // supplied separately. Never store error strings, URLs or note paths.
    pub(crate) fn record(
        &self,
        stage: &'static str,
        outcome: &'static str,
        elapsed: Option<Duration>,
    ) {
        self.record_event(stage, outcome, elapsed, None);
    }

    pub(super) fn record_endpoint(
        &self,
        stage: &'static str,
        outcome: &'static str,
        id: iroh::EndpointId,
        elapsed: Option<Duration>,
    ) {
        self.record_event(stage, outcome, elapsed, Some(id));
    }

    fn record_event(
        &self,
        stage: &'static str,
        outcome: &'static str,
        elapsed: Option<Duration>,
        id: Option<iroh::EndpointId>,
    ) {
        let Some(path) = &self.0 else { return };
        let Ok(_guard) = WRITE_LOCK.lock() else {
            return;
        };
        let Some(parent) = path.parent() else { return };
        let Ok(timestamp) = OffsetDateTime::now_utc().format(&Rfc3339) else {
            return;
        };
        let previous = fs::read_to_string(path).unwrap_or_default();
        let lines = previous.lines();
        let skip = lines.clone().count().saturating_sub(MAX_EVENTS - 1);
        let result = (|| -> std::io::Result<()> {
            fs::create_dir_all(parent)?;
            let mut file = tempfile::NamedTempFile::new_in(parent)?;
            for line in lines.skip(skip) {
                writeln!(file, "{line}")?;
            }
            write!(file, "{timestamp} {stage}: {outcome}")?;
            if let Some(id) = id {
                write!(file, " [endpoint {}]", super::short_endpoint_id(&id))?;
            }
            if let Some(elapsed) = elapsed {
                write!(file, " ({} ms)", elapsed.as_millis())?;
            }
            writeln!(file)?;
            file.persist(path)?;
            Ok(())
        })();
        if result.is_err() {
            eprintln!("[iroh-sync] could not save diagnostic event");
        }
    }

    pub(crate) fn read(&self) -> Option<String> {
        self.0
            .as_ref()
            .and_then(|path| fs::read_to_string(path).ok())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn journal_survives_reopening_and_keeps_latest_events() {
        let folder = tempfile::tempdir().unwrap();
        let app = AppEnv::new(folder.path().to_path_buf());
        let journal = SyncJournal::new(&app);
        journal.record("test", "first", None);
        for _ in 0..MAX_EVENTS {
            journal.record("test", "later", Some(Duration::from_millis(7)));
        }
        let report = SyncJournal::new(&app).read().unwrap();
        assert_eq!(report.lines().count(), MAX_EVENTS);
        assert!(!report.contains("first"));
        assert!(report
            .lines()
            .all(|line| line.ends_with("test: later (7 ms)")));
    }
}
