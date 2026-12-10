use chrono::{DateTime, SecondsFormat, Utc};
use regex::Regex;
use serde_json::{json, Value};
use std::{
    fs::{self, File, OpenOptions},
    io::{self, BufRead, BufReader, Write},
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicU64, Ordering},
        Arc, Mutex,
    },
    time::{Instant, SystemTime},
};

const MAX_LOG_BYTES: u64 = 2 * 1024 * 1024;
const ARCHIVES: usize = 3;
const MAX_MESSAGE_BYTES: usize = 8192;

#[derive(Clone)]
pub(crate) struct AppLog(Arc<LogState>);

struct LogState {
    directory: PathBuf,
    session: String,
    next_operation: AtomicU64,
    file_lock: Mutex<()>,
}

#[derive(Clone)]
pub(crate) struct Operation {
    log: AppLog,
    id: u64,
    name: String,
    start: Instant,
}

impl AppLog {
    pub(crate) fn new(directory: PathBuf) -> Self {
        let log = Self(Arc::new(LogState {
            directory,
            session: format!("{}-{}", timestamp(), std::process::id()),
            next_operation: AtomicU64::new(1),
            file_lock: Mutex::new(()),
        }));
        log.event("INFO", "desktop", "startup", "Midminton started.");
        log
    }

    pub(crate) fn directory(&self) -> &Path {
        &self.0.directory
    }

    pub(crate) fn begin(&self, name: &str) -> Operation {
        let operation = Operation {
            log: self.clone(),
            id: self.0.next_operation.fetch_add(1, Ordering::Relaxed),
            name: name.to_owned(),
            start: Instant::now(),
        };
        operation.write("INFO", "desktop", "Started");
        operation
    }

    pub(crate) fn event(&self, level: &str, source: &str, action: &str, message: &str) {
        self.try_append(self.record(level, source, action, None, message));
    }

    pub(crate) fn panic(&self, message: &str) {
        // A panic could occur while this thread already holds the file lock.
        if let Ok(_guard) = self.0.file_lock.try_lock() {
            let record = self.record("ERROR", "desktop", "panic", None, message);
            let _ = self.write_locked(record);
        }
    }

    fn record(&self, level: &str, source: &str, action: &str, id: Option<u64>, message: &str) -> Value {
        let mut end = message.len().min(MAX_MESSAGE_BYTES);
        while !message.is_char_boundary(end) {
            end -= 1;
        }
        json!({
            "time": timestamp(), "session": self.0.session, "level": level,
            "source": source, "action": action, "operation": id,
            "message": &message[..end], "truncated": end < message.len(),
        })
    }

    fn try_append(&self, record: Value) {
        if let Err(error) = self.append(record) {
            eprintln!("Could not write the Midminton application log: {error}");
        }
    }

    fn append(&self, record: Value) -> io::Result<()> {
        let _guard = self.0.file_lock.lock().map_err(|_| io::Error::other("Log lock unavailable"))?;
        self.write_locked(record)
    }

    fn write_locked(&self, record: Value) -> io::Result<()> {
        fs::create_dir_all(self.directory())?;
        let mut line = serde_json::to_vec(&record).map_err(io::Error::other)?;
        line.push(b'\n');
        let active = self.log_path(0);
        match fs::metadata(&active) {
            Ok(metadata) if metadata.len() + line.len() as u64 > MAX_LOG_BYTES => {
                // A reader on Windows may briefly hold an archive open. Keep logging if rotation is blocked.
                if let Err(error) = self.rotate() {
                    eprintln!("Could not rotate the Midminton application log: {error}");
                }
            }
            Ok(_) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
        OpenOptions::new().create(true).append(true).open(active)?.write_all(&line)
    }

    fn log_path(&self, archive: usize) -> PathBuf {
        if archive == 0 {
            self.directory().join("midminton.log")
        } else {
            self.directory().join(format!("midminton.log.{archive}"))
        }
    }

    fn rotate(&self) -> io::Result<()> {
        match fs::remove_file(self.log_path(ARCHIVES)) {
            Ok(()) => {}
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(error) => return Err(error),
        }
        for archive in (0..ARCHIVES).rev() {
            match fs::rename(self.log_path(archive), self.log_path(archive + 1)) {
                Ok(()) => {}
                Err(error) if error.kind() == io::ErrorKind::NotFound => {}
                Err(error) => return Err(error),
            }
        }
        Ok(())
    }

    pub(crate) fn save_support_log(&self) -> io::Result<PathBuf> {
        let _guard = self.0.file_lock.lock().map_err(|_| io::Error::other("Log lock unavailable"))?;
        let redactor = support_redactor();
        let path = self.directory().join("midminton-support.jsonl");
        let mut output = io::BufWriter::new(File::create(&path)?);
        for archive in (0..=ARCHIVES).rev() {
            let file = match File::open(self.log_path(archive)) {
                Ok(file) => file,
                Err(error) if error.kind() == io::ErrorKind::NotFound => continue,
                Err(error) => return Err(error),
            };
            for line in BufReader::new(file).lines() {
                let line = line?;
                let Ok(mut record) = serde_json::from_str::<Value>(&line) else {
                    // A crash can leave a partial final record. Never copy unparsed text.
                    continue;
                };
                if let Some(message) = record["message"].as_str() {
                    record["message"] = json!(redact_message(&redactor, message));
                    serde_json::to_writer(&mut output, &record).map_err(io::Error::other)?;
                    output.write_all(b"\n")?;
                }
            }
        }
        output.flush()?;
        Ok(path)
    }
}

impl Operation {
    pub(crate) fn write(&self, level: &str, source: &str, message: &str) {
        self.log.try_append(self.log.record(level, source, &self.name, Some(self.id), message));
    }

    pub(crate) fn finish<T>(&self, result: Result<T, String>) -> Result<T, String> {
        let elapsed = self.start.elapsed().as_millis();
        match &result {
            Ok(_) => self.write("INFO", "desktop", &format!("Finished in {elapsed} ms")),
            Err(error) => self.write("ERROR", "desktop", &format!("Failed after {elapsed} ms: {error}")),
        }
        result
    }
}

fn timestamp() -> String {
    DateTime::<Utc>::from(SystemTime::now()).to_rfc3339_opts(SecondsFormat::Millis, true)
}

fn support_redactor() -> Regex {
    Regex::new(
        r#"(?i)(?:^|[^a-z0-9])[a-z]:[\\/]|\\\\|file:(?:/|%2f)|https?://asset\.localhost/|(?:^|[\s'"(])/(?:users|home|mnt|tmp|private)/|[a-z]%3a(?:%2f|%5c)|(?:authorization|password|api[-_ ]?key|token|secret)\s*[:=]|https?://[^/\s]+@|gh[pousr]_[a-z0-9]{20,}|github_pat_[a-z0-9_]+"#,
    )
    .expect("Support log redaction pattern must be valid")
}

fn redact_message(redactor: &Regex, message: &str) -> String {
    message.lines().map(|line| {
        if redactor.is_match(line) { "[redacted: local path or credential]" } else { line }
    }).collect::<Vec<_>>().join("\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn support_copy_redacts_paths_without_removing_path_free_diagnostics() {
        let text = "Probe failed [WinError 2]\n\
                    [WinError 2]: 'C:\\Users\\Example\\Match.mp4'\n\
                    project at \\\\example\\private\\match.mp4\n\
                    error: http://asset.localhost/C%3A%5CUsers%5CExample\n\
                    error: file:///C:/Users/Example/Match.mp4\n\
                    https://example.com/help";
        let safe = redact_message(&support_redactor(), text);
        assert!(!safe.contains("Match.mp4") && !safe.contains("private") && !safe.contains("%5C"));
        assert!(safe.starts_with("Probe failed [WinError 2]\n"));
        assert!(safe.ends_with("https://example.com/help"));
        assert_eq!(safe.matches("[redacted: local path or credential]").count(), 4);
    }
}
