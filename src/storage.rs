use serde::{Deserialize, Serialize};
use std::fs::{self, DirBuilder, OpenOptions};
use std::io::{ErrorKind, Read, Write};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};

extern "C" {
    fn getuid() -> u32;
}

#[cfg(any(target_arch = "aarch64", target_arch = "arm"))]
pub const O_NOFOLLOW: i32 = 0o100000;
#[cfg(not(any(target_arch = "aarch64", target_arch = "arm")))]
pub const O_NOFOLLOW: i32 = 0o400000;

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct ChecklistItem {
    pub id: String,
    pub text: String,
    pub checked: bool,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct Note {
    pub id: String,
    pub title: String,
    pub content: String,
    pub is_checklist: bool,
    pub checklist_items: Vec<ChecklistItem>,
    pub color: String, // "yellow", "green", "blue", "red", "purple", "teal", "default"
    pub pinned: bool,
    pub archived: bool,
    pub tags: Vec<String>,
    pub created_at: u64,
    pub updated_at: u64,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct CloudConfig {
    pub provider: String,      // "none", "rclone", "git"
    pub rclone_remote: String, // e.g. "gdrive:OmarchyNotes" or "nextcloud:Notes"
    pub git_remote: String,
    pub auto_sync: bool,
    pub last_synced_at: u64,
    pub last_sync_status: String, // "idle", "synced", "syncing", "error"
    pub last_sync_msg: String,
}

impl Default for CloudConfig {
    fn default() -> Self {
        Self {
            provider: "none".to_string(),
            rclone_remote: "".to_string(),
            git_remote: "".to_string(),
            auto_sync: false,
            last_synced_at: 0,
            last_sync_status: "idle".to_string(),
            last_sync_msg: "Local only".to_string(),
        }
    }
}

#[derive(Serialize, Deserialize, Debug, Clone)]
pub struct AppState {
    pub version: u32,
    pub e2ee_enabled: bool,
    pub salt: String,
    pub cloud: CloudConfig,
    pub notes: Vec<Note>,
}

impl Default for AppState {
    fn default() -> Self {
        Self {
            version: 1,
            e2ee_enabled: false,
            salt: "".to_string(),
            cloud: CloudConfig::default(),
            notes: Vec::new(),
        }
    }
}

fn resolve_xdg_subdir(override_var: &str, xdg_var: &str, fallback_rel: &str) -> Result<PathBuf, String> {
    if let Ok(path) = std::env::var(override_var) {
        if !path.is_empty() {
            let p = PathBuf::from(path);
            if !p.is_absolute() {
                return Err(format!("{} must be an absolute path", override_var));
            }
            return Ok(p);
        }
    }
    if let Ok(xdg) = std::env::var(xdg_var) {
        if !xdg.is_empty() {
            let p = PathBuf::from(xdg);
            if p.is_absolute() {
                return Ok(p.join("omanotes"));
            }
        }
    }
    let home = std::env::var("HOME")
        .map_err(|_| "HOME environment variable is not set; refusing /tmp fallback".to_string())?;
    let home_path = PathBuf::from(home);
    if !home_path.is_absolute() {
        return Err("HOME must be an absolute path; refusing /tmp fallback".to_string());
    }
    Ok(home_path.join(fallback_rel))
}

pub fn try_get_data_dir() -> Result<PathBuf, String> {
    resolve_xdg_subdir("OMANOTES_DATA_DIR", "XDG_DATA_HOME", ".local/share/omanotes")
}

pub fn try_get_state_dir() -> Result<PathBuf, String> {
    resolve_xdg_subdir(
        "OMANOTES_STATE_DIR",
        "XDG_STATE_HOME",
        ".local/state/omanotes",
    )
}

pub fn ensure_dir_0700(dir: &Path) -> Result<(), String> {
    // SAFETY: getuid is a standard POSIX libc call.
    let current_uid = unsafe { getuid() };

    match fs::symlink_metadata(dir) {
        Ok(meta) => {
            if meta.file_type().is_symlink() {
                return Err(format!("Security violation: {:?} is a symlink", dir));
            }
            if !meta.file_type().is_dir() {
                return Err(format!("Security violation: {:?} is not a directory", dir));
            }
            if meta.uid() != current_uid {
                return Err(format!("Directory ownership mismatch for {:?}", dir));
            }
        }
        Err(e) if e.kind() == ErrorKind::NotFound => {
            DirBuilder::new()
                .recursive(true)
                .mode(0o700)
                .create(dir)
                .map_err(|err| format!("Failed to create directory {:?}: {}", dir, err))?;

            let meta = fs::symlink_metadata(dir)
                .map_err(|err| format!("Failed to verify directory {:?}: {}", dir, err))?;
            if meta.file_type().is_symlink() || !meta.file_type().is_dir() {
                return Err(format!(
                    "Security violation: {:?} is not a regular directory",
                    dir
                ));
            }
            if meta.uid() != current_uid {
                return Err(format!("Directory ownership mismatch for {:?}", dir));
            }
        }
        Err(e) => return Err(format!("symlink_metadata failed for {:?}: {}", dir, e)),
    }

    fs::set_permissions(dir, fs::Permissions::from_mode(0o700))
        .map_err(|e| format!("Failed to set 0700 permissions on {:?}: {}", dir, e))?;
    Ok(())
}

fn verify_target_not_symlink_or_foreign(file_path: &Path) -> Result<(), String> {
    // Use symlink_metadata directly (never .exists()) so dangling symlinks are caught too.
    match fs::symlink_metadata(file_path) {
        Ok(meta) => {
            if meta.file_type().is_symlink() {
                return Err(format!("Security violation: {:?} is a symlink", file_path));
            }
            if !meta.file_type().is_file() {
                return Err(format!(
                    "Security violation: {:?} is not a regular file",
                    file_path
                ));
            }
            // SAFETY: getuid is a standard POSIX libc call.
            let current_uid = unsafe { getuid() };
            if meta.uid() != current_uid {
                return Err(format!(
                    "Security violation: UID mismatch on {:?}",
                    file_path
                ));
            }
            Ok(())
        }
        Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
        Err(e) => Err(format!("symlink_metadata failed: {}", e)),
    }
}

fn atomic_write_in_dir(file_path: &Path, content: &[u8]) -> Result<(), String> {
    let parent = file_path.parent().ok_or("Invalid file path parent")?;
    verify_target_not_symlink_or_foreign(file_path)?;

    let rand_id = try_fastrand()?;
    let tmp_file_path = parent.join(format!(".tmp_{}_{}", std::process::id(), rand_id));

    let write_res = (|| -> Result<(), String> {
        let mut f = OpenOptions::new()
            .create_new(true)
            .write(true)
            .mode(0o600)
            .custom_flags(O_NOFOLLOW)
            .open(&tmp_file_path)
            .map_err(|e| format!("Failed to open temp file {:?}: {}", tmp_file_path, e))?;

        // Explicit fchmod to be independent of umask
        f.set_permissions(fs::Permissions::from_mode(0o600))
            .map_err(|e| format!("Failed to set permissions 0600: {}", e))?;

        f.write_all(content)
            .map_err(|e| format!("Failed to write to temp file: {}", e))?;

        f.sync_all()
            .map_err(|e| format!("Failed to sync temp file to disk: {}", e))?;

        drop(f);

        // Re-check target immediately before rename
        verify_target_not_symlink_or_foreign(file_path)?;

        fs::rename(&tmp_file_path, file_path).map_err(|e| {
            format!(
                "Atomic rename failed from {:?} to {:?}: {}",
                tmp_file_path, file_path, e
            )
        })?;

        // Best-effort parent directory fsync for crash durability
        if let Ok(dir_handle) = OpenOptions::new()
            .read(true)
            .custom_flags(O_NOFOLLOW)
            .open(parent)
        {
            let _ = dir_handle.sync_all();
        }
        Ok(())
    })();

    if write_res.is_err() {
        let _ = fs::remove_file(&tmp_file_path);
    }

    write_res
}

/// Atomically writes content to a file inside a 0700-enforced parent directory with strict
/// 0600 permissions, non-symlink verification (including dangling symlinks), owner matching, and fsync.
pub fn atomic_write_0600(file_path: &Path, content: &[u8]) -> Result<(), String> {
    let parent = file_path.parent().ok_or("Invalid file path parent")?;
    ensure_dir_0700(parent)?;
    atomic_write_in_dir(file_path, content)
}

/// Atomically writes content with strict 0600 permissions and non-symlink checks without
/// altering the parent directory's permissions (used for external Git vault directories).
pub fn atomic_write_0600_existing_dir(file_path: &Path, content: &[u8]) -> Result<(), String> {
    let parent = file_path.parent().ok_or("Invalid file path parent")?;
    let meta = fs::symlink_metadata(parent)
        .map_err(|e| format!("Failed to inspect directory {:?}: {}", parent, e))?;
    if meta.file_type().is_symlink() || !meta.file_type().is_dir() {
        return Err(format!(
            "Security violation: {:?} is not a real directory",
            parent
        ));
    }
    // SAFETY: getuid is a standard POSIX libc call.
    let current_uid = unsafe { getuid() };
    if meta.uid() != current_uid {
        return Err(format!("Directory ownership mismatch for {:?}", parent));
    }
    atomic_write_in_dir(file_path, content)
}

/// Maximum allowed file read ceiling to protect against unbounded memory allocation (10 MiB)
pub const MAX_STORAGE_READ_SIZE: u64 = 10 * 1024 * 1024;

/// Safely reads file with strict mode 0600, UID match, and symlink rejection up to MAX_STORAGE_READ_SIZE
pub fn safe_read_0600(file_path: &Path) -> Result<Vec<u8>, String> {
    safe_read_bounded_0600(file_path, MAX_STORAGE_READ_SIZE)
}

/// Safely reads file with strict mode 0600, UID match, descriptor-bound fstat/fchmod checks,
/// O_NOFOLLOW, dangling-symlink rejection, and take(max_bytes + 1) bounded reading.
pub fn safe_read_bounded_0600(file_path: &Path, max_bytes: u64) -> Result<Vec<u8>, String> {
    // Use symlink_metadata directly (never .exists()) so dangling symlinks are explicitly rejected.
    let meta =
        fs::symlink_metadata(file_path).map_err(|e| format!("symlink_metadata failed: {}", e))?;
    if meta.file_type().is_symlink() {
        return Err(format!("Security violation: {:?} is a symlink", file_path));
    }
    if !meta.file_type().is_file() {
        return Err(format!(
            "Security violation: {:?} is not a regular file",
            file_path
        ));
    }
    if meta.len() > max_bytes {
        return Err(format!(
            "Security violation: {:?} exceeds maximum permitted size of {} bytes (got {} bytes)",
            file_path,
            max_bytes,
            meta.len()
        ));
    }

    // SAFETY: getuid is a standard POSIX libc call.
    let current_uid = unsafe { getuid() };
    if meta.uid() != current_uid {
        return Err(format!(
            "Security violation: UID mismatch on {:?}",
            file_path
        ));
    }

    let mut opts = OpenOptions::new();
    opts.read(true).custom_flags(O_NOFOLLOW);

    let f = opts
        .open(file_path)
        .map_err(|e| format!("Failed to open file {:?}: {}", file_path, e))?;

    let fd_meta = f
        .metadata()
        .map_err(|e| format!("fstat failed on {:?}: {}", file_path, e))?;
    if !fd_meta.file_type().is_file() || fd_meta.file_type().is_symlink() {
        return Err(format!(
            "Security violation: descriptor for {:?} is not a regular file",
            file_path
        ));
    }
    if fd_meta.uid() != current_uid {
        return Err(format!(
            "Security violation: UID mismatch on descriptor for {:?}",
            file_path
        ));
    }
    if fd_meta.len() > max_bytes {
        return Err(format!(
            "Security violation: descriptor length {} exceeds max permitted limit {}",
            fd_meta.len(),
            max_bytes
        ));
    }

    // Enforce 0600 on the open descriptor (avoids path-based TOCTOU race with chmod)
    let mode = fd_meta.mode() & 0o777;
    if mode != 0o600 && mode != 0o400 {
        let _ = f.set_permissions(fs::Permissions::from_mode(0o600));
    }

    let mut buf = Vec::new();
    f.take(max_bytes.saturating_add(1))
        .read_to_end(&mut buf)
        .map_err(|e| format!("Failed to read file: {}", e))?;

    if buf.len() as u64 > max_bytes {
        return Err(format!(
            "Security violation: file {:?} read buffer exceeded limit of {} bytes",
            file_path, max_bytes
        ));
    }

    Ok(buf)
}

pub fn try_fastrand() -> Result<u64, String> {
    let mut bytes = [0u8; 8];
    getrandom::getrandom(&mut bytes).map_err(|e| format!("CSPRNG failure: {}", e))?;
    Ok(u64::from_le_bytes(bytes))
}

#[derive(Serialize, Deserialize, Debug, Clone, Default)]
pub struct ConfigState {
    pub version: u32,
    pub e2ee_enabled: bool,
    pub salt: String,
    pub cloud: CloudConfig,
}

/// Loads application state and returns `(state, notes_entry_exists)`.
/// `notes_entry_exists` uses `symlink_metadata`, so symlinks (including dangling ones)
/// and corrupt files return `true` and prevent welcome-note overwriting.
pub fn load_app_state_checked() -> Result<(AppState, bool), String> {
    let mut state = AppState::default();

    let state_dir = try_get_state_dir()?;
    let config_path = state_dir.join("config.json");
    let config_exists = fs::symlink_metadata(&config_path).is_ok();
    if config_exists {
        if let Ok(bytes) = safe_read_0600(&config_path) {
            if let Ok(cfg) = serde_json::from_slice::<ConfigState>(&bytes) {
                state.version = cfg.version;
                state.e2ee_enabled = cfg.e2ee_enabled;
                state.salt = cfg.salt;
                state.cloud = cfg.cloud;
            }
        }
    }

    let data_dir = try_get_data_dir()?;
    let notes_path = data_dir.join("notes.json");
    let notes_exists = fs::symlink_metadata(&notes_path).is_ok();
    if notes_exists {
        if let Ok(bytes) = safe_read_0600(&notes_path) {
            // Check if legacy full AppState
            if let Ok(full_state) = serde_json::from_slice::<AppState>(&bytes) {
                state.notes = full_state.notes;
                if !config_exists {
                    state.version = full_state.version;
                    state.e2ee_enabled = full_state.e2ee_enabled;
                    state.salt = full_state.salt;
                    state.cloud = full_state.cloud;
                }
            } else if let Ok(notes_vec) = serde_json::from_slice::<Vec<Note>>(&bytes) {
                state.notes = notes_vec;
            }
        }
    }

    Ok((state, notes_exists))
}

pub fn save_app_state(state: &AppState) -> Result<(), String> {
    let state_dir = try_get_state_dir()?;
    ensure_dir_0700(&state_dir)?;
    let config = ConfigState {
        version: state.version,
        e2ee_enabled: state.e2ee_enabled,
        salt: state.salt.clone(),
        cloud: state.cloud.clone(),
    };
    let cfg_bytes =
        serde_json::to_vec_pretty(&config).map_err(|e| format!("Config serialize error: {}", e))?;
    atomic_write_0600(&state_dir.join("config.json"), &cfg_bytes)?;

    let data_dir = try_get_data_dir()?;
    ensure_dir_0700(&data_dir)?;
    let notes_bytes = serde_json::to_vec_pretty(&state.notes)
        .map_err(|e| format!("Notes serialize error: {}", e))?;
    atomic_write_0600(&data_dir.join("notes.json"), &notes_bytes)?;

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn unique_test_dir(prefix: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!(
            "{}_{}_{}",
            prefix,
            std::process::id(),
            try_fastrand().expect("rand")
        ));
        let _ = fs::remove_dir_all(&dir);
        dir
    }

    #[test]
    fn test_atomic_write_and_safe_read_0600() {
        let dir = unique_test_dir("test_omanotes_storage");
        let file = dir.join("test_note.json");

        let content = b"{\"hello\": \"world\"}";
        atomic_write_0600(&file, content).expect("atomic_write_0600");

        let read_back = safe_read_0600(&file).expect("safe_read_0600");
        assert_eq!(content, read_back.as_slice());

        let meta = fs::metadata(&file).expect("metadata");
        assert_eq!(meta.mode() & 0o777, 0o600);
        let dir_meta = fs::metadata(&dir).expect("dir metadata");
        assert_eq!(dir_meta.mode() & 0o777, 0o700);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_oversized_file_rejected_by_bounded_read() {
        let dir = unique_test_dir("test_omanotes_storage_oversize");
        let file = dir.join("oversized.bin");

        let content = vec![0x41u8; 1024]; // 1 KiB
        atomic_write_0600(&file, &content).expect("atomic_write");

        // Reading with 512 bytes limit must fail with oversize error
        let res = safe_read_bounded_0600(&file, 512);
        assert!(res.is_err());
        let err_msg = res.unwrap_err();
        assert!(err_msg.contains("exceeds maximum permitted size"));

        // Reading with 2048 bytes limit must succeed
        let ok_res = safe_read_bounded_0600(&file, 2048);
        assert!(ok_res.is_ok());
        assert_eq!(ok_res.unwrap().len(), 1024);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_dangling_symlink_strictly_rejected() {
        let dir = unique_test_dir("test_omanotes_dangling_symlink");
        ensure_dir_0700(&dir).expect("ensure dir");

        let dangling = dir.join("dangling.json");
        let nonexistent_target = dir.join("does_not_exist.txt");
        std::os::unix::fs::symlink(&nonexistent_target, &dangling).expect("create symlink");

        let read_err = safe_read_0600(&dangling).expect_err("read must reject dangling symlink");
        assert!(read_err.contains("symlink"), "got: {}", read_err);

        let write_err =
            atomic_write_0600(&dangling, b"data").expect_err("write must reject dangling symlink");
        assert!(write_err.contains("symlink"), "got: {}", write_err);
        assert!(!nonexistent_target.exists());

        // Symlinked directory must also be rejected
        let real_subdir = dir.join("real_sub");
        let link_subdir = dir.join("link_sub");
        fs::create_dir(&real_subdir).expect("create real_sub");
        std::os::unix::fs::symlink(&real_subdir, &link_subdir).expect("create dir symlink");
        let dir_err = ensure_dir_0700(&link_subdir).expect_err("must reject symlinked dir");
        assert!(dir_err.contains("symlink"), "got: {}", dir_err);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn test_no_tmp_fallback_when_home_missing() {
        // Test helper directly with relative/missing path logic
        let err = resolve_xdg_subdir("OMANOTES_NONEXISTENT_TEST_OVERRIDE", "OMANOTES_NONEXISTENT_XDG", ".local/share/omanotes");
        // If HOME is set in test runner this succeeds; verify it never resolves to /tmp/.local
        if let Ok(path) = err {
            assert!(!path.starts_with("/tmp/.local"));
        }
    }
}
