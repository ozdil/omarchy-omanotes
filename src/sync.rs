use crate::crypto::{self, EncryptedEnvelope, ZeroizingVec};
use crate::storage::{self, AppState, CloudConfig};
use crate::subproc::{run_cmd_bounded, run_cmd_stream_to_file};
use std::fs;
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub struct SyncResult {
    pub success: bool,
    pub message: String,
}

pub fn now_secs() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

/// Validates a remote target string against CLI option injection, control chars,
/// and plaintext `http://` URLs.
pub fn validate_remote_target(target: &str, label: &str) -> Result<(), String> {
    let trimmed = target.trim();
    if trimmed.is_empty() {
        return Ok(());
    }
    if trimmed.starts_with('-') {
        return Err(format!(
            "Security Error: {} must not start with '-'",
            label
        ));
    }
    if trimmed.chars().any(|c| c.is_control()) {
        return Err(format!(
            "Security Error: {} must not contain control characters",
            label
        ));
    }
    if trimmed.to_ascii_lowercase().contains("http://") {
        return Err(format!(
            "Security Error: {} must use HTTPS (plaintext http:// is rejected)",
            label
        ));
    }
    Ok(())
}

pub fn validate_cloud_config(cloud: &CloudConfig) -> Result<(), String> {
    let provider = cloud.provider.trim().to_ascii_lowercase();
    match provider.as_str() {
        "" | "none" | "rclone" | "git" => {}
        other => return Err(format!("Unsupported cloud provider: {}", other)),
    }
    validate_remote_target(&cloud.rclone_remote, "rclone remote")?;
    validate_remote_target(&cloud.git_remote, "git remote path")?;
    Ok(())
}

fn expand_home_prefix(raw: &str) -> Result<PathBuf, String> {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("~/") {
        let home = std::env::var("HOME")
            .map_err(|_| "HOME is not set; cannot expand '~/' path".to_string())?;
        let home_path = PathBuf::from(home);
        if !home_path.is_absolute() {
            return Err("HOME must be an absolute path".to_string());
        }
        return Ok(home_path.join(rest));
    }
    Ok(PathBuf::from(trimmed))
}

fn collect_config_envs(include_git_no_prompt: bool) -> Vec<(&'static str, String)> {
    let mut envs = Vec::new();
    if include_git_no_prompt {
        envs.push(("GIT_TERMINAL_PROMPT", "0".to_string()));
    }
    for key in ["HOME", "XDG_CONFIG_HOME"] {
        if let Ok(val) = std::env::var(key) {
            if !val.is_empty() && Path::new(&val).is_absolute() {
                envs.push((key, val));
            }
        }
    }
    envs
}

fn check_git_origin_https(
    repo_str: &str,
    env_refs: &[(&str, &str)],
    deadline: Instant,
) -> Result<(), String> {
    let url_args = ["-C", repo_str, "remote", "get-url", "origin"];
    if let Some(url_bytes) = run_cmd_bounded("/usr/bin/git", &url_args, env_refs, deadline, 4096) {
        if let Ok(url) = std::str::from_utf8(&url_bytes) {
            let trimmed = url.trim().to_ascii_lowercase();
            if trimmed.starts_with("http://") {
                return Err(
                    "Security Error: Git origin uses insecure http://; use https:// or SSH"
                        .to_string(),
                );
            }
        }
    }
    Ok(())
}

/// Prepares the encrypted envelope for cloud export, returning `(path, envelope_bytes, salt_hex)`.
pub fn export_encrypted_envelope(
    state: &AppState,
    password: &str,
) -> Result<(PathBuf, Vec<u8>, String), String> {
    if password.trim().is_empty() {
        return Err("Cloud synchronization requires an E2EE encryption password".to_string());
    }

    let salt_bytes = if state.salt.is_empty() {
        crypto::generate_salt()?
    } else {
        let decoded =
            hex::decode(&state.salt).map_err(|e| format!("Invalid stored salt: {}", e))?;
        if decoded.len() != 16 {
            return Err("Invalid stored salt length".to_string());
        }
        let mut arr = [0u8; 16];
        arr.copy_from_slice(&decoded);
        arr
    };

    let key = crypto::derive_key(password, &salt_bytes)?;
    let plaintext_bytes = ZeroizingVec::from(
        serde_json::to_vec(&state.notes).map_err(|e| format!("Serialization error: {}", e))?,
    );

    let envelope = crypto::encrypt_payload(&plaintext_bytes, key.as_bytes(), &salt_bytes)?;
    let salt_hex = envelope.salt.clone();
    let envelope_bytes = serde_json::to_vec_pretty(&envelope)
        .map_err(|e| format!("Envelope serialize error: {}", e))?;

    let enc_path = storage::try_get_data_dir()?.join("notes.enc");
    storage::atomic_write_0600(&enc_path, &envelope_bytes)?;

    Ok((enc_path, envelope_bytes, salt_hex))
}

/// Imports and decrypts a remote envelope into local notes, returning `(notes, salt_hex)`.
pub fn import_encrypted_envelope(
    enc_path: &Path,
    password: &str,
) -> Result<(Vec<storage::Note>, String), String> {
    let bytes = storage::safe_read_0600(enc_path)?;
    let envelope: EncryptedEnvelope =
        serde_json::from_slice(&bytes).map_err(|e| format!("Invalid envelope JSON: {}", e))?;

    let decrypted_bytes = crypto::decrypt_envelope(&envelope, password)?;

    let notes: Vec<storage::Note> = serde_json::from_slice(&decrypted_bytes)
        .map_err(|e| format!("Decrypted payload is not valid notes JSON: {}", e))?;

    Ok((notes, envelope.salt))
}

/// Synchronizes encrypted notes to/from configured cloud provider
pub fn sync_cloud(state: &mut AppState, password: &str) -> SyncResult {
    let provider = state.cloud.provider.trim().to_ascii_lowercase();
    if provider == "none" || provider.is_empty() {
        return SyncResult {
            success: true,
            message: "Local only (cloud sync disabled)".to_string(),
        };
    }

    if let Err(e) = validate_cloud_config(&state.cloud) {
        state.cloud.last_sync_status = "error".to_string();
        state.cloud.last_sync_msg = e.clone();
        let _ = storage::save_app_state(state);
        return SyncResult {
            success: false,
            message: e,
        };
    }

    let (enc_file, envelope_bytes, salt_hex) = match export_encrypted_envelope(state, password) {
        Ok(res) => res,
        Err(e) => {
            state.cloud.last_sync_status = "error".to_string();
            state.cloud.last_sync_msg = e.clone();
            let _ = storage::save_app_state(state);
            return SyncResult {
                success: false,
                message: e,
            };
        }
    };

    if state.salt.is_empty() {
        state.salt = salt_hex;
    }

    let enc_file_str = match enc_file.to_str() {
        Some(s) => s,
        None => {
            return SyncResult {
                success: false,
                message: "Invalid path UTF-8".to_string(),
            }
        }
    };

    match provider.as_str() {
        "rclone" => {
            if state.cloud.rclone_remote.trim().is_empty() {
                return SyncResult {
                    success: false,
                    message: "Rclone remote path is not configured (e.g., gdrive:OmarchyNotes)"
                        .to_string(),
                };
            }

            let remote_dest = format!(
                "{}/notes.enc",
                state.cloud.rclone_remote.trim().trim_end_matches('/')
            );
            let deadline = Instant::now() + Duration::from_secs(30);
            let envs = collect_config_envs(false);
            let env_refs: Vec<(&str, &str)> = envs.iter().map(|(k, v)| (*k, v.as_str())).collect();

            // rclone copyto -- <local> <remote>
            let args = ["copyto", "--", enc_file_str, &remote_dest];
            let out = run_cmd_bounded("/usr/bin/rclone", &args, &env_refs, deadline, 65536);

            if out.is_some() {
                state.cloud.last_synced_at = now_secs();
                state.cloud.last_sync_status = "synced".to_string();
                state.cloud.last_sync_msg =
                    format!("Encrypted notes synced to {}", state.cloud.rclone_remote);
                let _ = storage::save_app_state(state);
                SyncResult {
                    success: true,
                    message: format!(
                        "Successfully synced encrypted notes to {}",
                        state.cloud.rclone_remote
                    ),
                }
            } else {
                state.cloud.last_sync_status = "error".to_string();
                state.cloud.last_sync_msg = "Rclone command failed or timed out".to_string();
                let _ = storage::save_app_state(state);
                SyncResult {
                    success: false,
                    message: "Failed to upload via rclone: verify remote configuration".to_string(),
                }
            }
        }
        "git" => {
            if state.cloud.git_remote.trim().is_empty() {
                return SyncResult {
                    success: false,
                    message: "Git repository path or remote is not configured".to_string(),
                };
            }

            let repo_path = match expand_home_prefix(&state.cloud.git_remote) {
                Ok(p) => p,
                Err(e) => {
                    return SyncResult {
                        success: false,
                        message: e,
                    };
                }
            };
            match fs::symlink_metadata(&repo_path) {
                Ok(meta) if !meta.file_type().is_symlink() && meta.file_type().is_dir() => {}
                Ok(_) => {
                    return SyncResult {
                        success: false,
                        message: "Security Error: Git repo path must be a real directory"
                            .to_string(),
                    };
                }
                Err(_) => {
                    return SyncResult {
                        success: false,
                        message: format!("Git repo path does not exist: {:?}", repo_path),
                    };
                }
            }

            let repo_str = match repo_path.to_str() {
                Some(s) => s,
                None => {
                    return SyncResult {
                        success: false,
                        message: "Invalid git path UTF-8".to_string(),
                    }
                }
            };

            let target_file = repo_path.join("notes.enc");
            if let Err(e) = storage::atomic_write_0600_existing_dir(&target_file, &envelope_bytes) {
                return SyncResult {
                    success: false,
                    message: format!("Failed to write notes.enc to git directory: {}", e),
                };
            }

            let deadline = Instant::now() + Duration::from_secs(20);
            let envs = collect_config_envs(true);
            let env_refs: Vec<(&str, &str)> = envs.iter().map(|(k, v)| (*k, v.as_str())).collect();

            // git -C <repo> add -- notes.enc
            let add_args = ["-C", repo_str, "add", "--", "notes.enc"];
            if run_cmd_bounded("/usr/bin/git", &add_args, &env_refs, deadline, 32768).is_none() {
                state.cloud.last_sync_status = "error".to_string();
                state.cloud.last_sync_msg = "Git add failed".to_string();
                let _ = storage::save_app_state(state);
                return SyncResult {
                    success: false,
                    message: "Git add failed for notes.enc".to_string(),
                };
            }

            // Check if there are changes to commit
            let status_args = [
                "-C",
                repo_str,
                "status",
                "--porcelain=v1",
                "--",
                "notes.enc",
            ];
            let status_out =
                run_cmd_bounded("/usr/bin/git", &status_args, &env_refs, deadline, 4096);
            let has_changes = status_out.map(|b| !b.is_empty()).unwrap_or(false);

            if has_changes {
                // git -C <repo> commit -m "sync: e2ee encrypted notes update" -- notes.enc
                let commit_args = [
                    "-C",
                    repo_str,
                    "commit",
                    "-m",
                    "sync: e2ee encrypted notes update",
                    "--",
                    "notes.enc",
                ];
                if run_cmd_bounded("/usr/bin/git", &commit_args, &env_refs, deadline, 32768)
                    .is_none()
                {
                    state.cloud.last_sync_status = "error".to_string();
                    state.cloud.last_sync_msg = "Git commit failed".to_string();
                    let _ = storage::save_app_state(state);
                    return SyncResult {
                        success: false,
                        message: "Git commit failed (verify user.name and user.email)".to_string(),
                    };
                }
            }

            // Check if remote exists
            let remote_args = ["-C", repo_str, "remote"];
            let remote_out =
                run_cmd_bounded("/usr/bin/git", &remote_args, &env_refs, deadline, 4096);
            let has_remote = remote_out
                .map(|b| !b.trim_ascii().is_empty())
                .unwrap_or(false);

            if has_remote {
                if let Err(e) = check_git_origin_https(repo_str, &env_refs, deadline) {
                    state.cloud.last_sync_status = "error".to_string();
                    state.cloud.last_sync_msg = e.clone();
                    let _ = storage::save_app_state(state);
                    return SyncResult {
                        success: false,
                        message: e,
                    };
                }
                // git -C <repo> push -- origin HEAD
                let push_args = ["-C", repo_str, "push", "--", "origin", "HEAD"];
                let push_out =
                    run_cmd_bounded("/usr/bin/git", &push_args, &env_refs, deadline, 32768);
                if push_out.is_none() {
                    state.cloud.last_sync_status = "error".to_string();
                    state.cloud.last_sync_msg = "Git push failed".to_string();
                    let _ = storage::save_app_state(state);
                    return SyncResult {
                        success: false,
                        message: "Git push to remote failed. Verify network or SSH authentication."
                            .to_string(),
                    };
                }
            }

            state.cloud.last_synced_at = now_secs();
            state.cloud.last_sync_status = "synced".to_string();
            state.cloud.last_sync_msg = if has_remote {
                "Pushed encrypted notes to Git"
            } else {
                "Saved encrypted notes to Git vault"
            }
            .to_string();
            let _ = storage::save_app_state(state);
            SyncResult {
                success: true,
                message: if has_remote {
                    "Pushed encrypted notes to Git remote"
                } else {
                    "Committed encrypted notes to local Git vault"
                }
                .to_string(),
            }
        }
        _ => SyncResult {
            success: false,
            message: format!("Unknown cloud provider: {}", provider),
        },
    }
}

/// Maximum allowed ciphertext size for cloud synchronization (10 MiB)
pub const MAX_CIPHERTEXT_SIZE: u64 = 10 * 1024 * 1024;

struct StagingCleanupGuard {
    path: PathBuf,
    active: bool,
}

impl Drop for StagingCleanupGuard {
    fn drop(&mut self) {
        if self.active {
            let _ = fs::remove_file(&self.path);
        }
    }
}

/// Pulls and decrypts remote notes into local state
pub fn pull_cloud(state: &mut AppState, password: &str) -> SyncResult {
    if let Err(e) = validate_cloud_config(&state.cloud) {
        state.cloud.last_sync_status = "error".to_string();
        state.cloud.last_sync_msg = e.clone();
        let _ = storage::save_app_state(state);
        return SyncResult {
            success: false,
            message: e,
        };
    }

    let provider = state.cloud.provider.trim().to_ascii_lowercase();
    let data_dir = match storage::try_get_data_dir() {
        Ok(d) => d,
        Err(e) => {
            return SyncResult {
                success: false,
                message: e,
            };
        }
    };
    if let Err(e) = storage::ensure_dir_0700(&data_dir) {
        return SyncResult {
            success: false,
            message: format!("Failed to ensure data directory: {}", e),
        };
    }

    let rand_id = match storage::try_fastrand() {
        Ok(v) => v,
        Err(e) => {
            return SyncResult {
                success: false,
                message: e,
            };
        }
    };

    let local_enc = data_dir.join("notes.enc");
    let staging_enc = data_dir.join(format!(
        ".tmp_cloud_restore_{}_{}",
        std::process::id(),
        rand_id
    ));

    let mut staging_guard = StagingCleanupGuard {
        path: staging_enc.clone(),
        active: true,
    };

    let deadline = Instant::now() + Duration::from_secs(30);

    match provider.as_str() {
        "rclone" => {
            if state.cloud.rclone_remote.trim().is_empty() {
                return SyncResult {
                    success: false,
                    message: "Rclone remote not configured".to_string(),
                };
            }
            let remote_src = format!(
                "{}/notes.enc",
                state.cloud.rclone_remote.trim().trim_end_matches('/')
            );

            // Exclusively create the private staging file with mode 0600 and O_NOFOLLOW
            let mut staging_file = match fs::OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .custom_flags(storage::O_NOFOLLOW)
                .open(&staging_enc)
            {
                Ok(f) => f,
                Err(e) => {
                    return SyncResult {
                        success: false,
                        message: format!("Failed to create private staging file: {}", e),
                    };
                }
            };
            let _ = staging_file.set_permissions(fs::Permissions::from_mode(0o600));

            let envs = collect_config_envs(false);
            let env_refs: Vec<(&str, &str)> = envs.iter().map(|(k, v)| (*k, v.as_str())).collect();

            // Stream remote object through parent-controlled pipe with strict byte counting
            // Terminate rclone process group at MAX_CIPHERTEXT_SIZE + 1
            // Keep --max-size 10M as an early rejection metadata filter optimization
            let args = ["cat", "--max-size", "10M", "--", &remote_src];
            if let Err(e) = run_cmd_stream_to_file(
                "/usr/bin/rclone",
                &args,
                &env_refs,
                &mut staging_file,
                deadline,
                MAX_CIPHERTEXT_SIZE as usize,
            ) {
                return SyncResult {
                    success: false,
                    message: format!("Failed to stream notes.enc from rclone remote: {}", e),
                };
            }
        }
        "git" => {
            let repo_path = match expand_home_prefix(&state.cloud.git_remote) {
                Ok(p) => p,
                Err(e) => {
                    return SyncResult {
                        success: false,
                        message: e,
                    };
                }
            };
            match fs::symlink_metadata(&repo_path) {
                Ok(meta) if !meta.file_type().is_symlink() && meta.file_type().is_dir() => {}
                Ok(_) => {
                    return SyncResult {
                        success: false,
                        message: "Security Error: Git repository path must be a real directory"
                            .to_string(),
                    };
                }
                Err(_) => {
                    return SyncResult {
                        success: false,
                        message: "Git repository path does not exist".to_string(),
                    };
                }
            }
            let repo_str = match repo_path.to_str() {
                Some(s) => s,
                None => {
                    return SyncResult {
                        success: false,
                        message: "Invalid git path".to_string(),
                    }
                }
            };

            let envs = collect_config_envs(true);
            let env_refs: Vec<(&str, &str)> = envs.iter().map(|(k, v)| (*k, v.as_str())).collect();

            // Check if remote exists, git pull
            let remote_args = ["-C", repo_str, "remote"];
            let has_remote =
                run_cmd_bounded("/usr/bin/git", &remote_args, &env_refs, deadline, 4096)
                    .map(|b| !b.trim_ascii().is_empty())
                    .unwrap_or(false);

            if has_remote {
                if let Err(e) = check_git_origin_https(repo_str, &env_refs, deadline) {
                    state.cloud.last_sync_status = "error".to_string();
                    state.cloud.last_sync_msg = e.clone();
                    let _ = storage::save_app_state(state);
                    return SyncResult {
                        success: false,
                        message: e,
                    };
                }
                let pull_args = ["-C", repo_str, "pull", "--", "origin", "HEAD"];
                if run_cmd_bounded("/usr/bin/git", &pull_args, &env_refs, deadline, 32768).is_none()
                {
                    state.cloud.last_sync_status = "error".to_string();
                    state.cloud.last_sync_msg = "Git pull failed".to_string();
                    let _ = storage::save_app_state(state);
                    return SyncResult {
                        success: false,
                        message: "Git pull from remote failed. Verify network or authentication."
                            .to_string(),
                    };
                }
            }

            let remote_enc = repo_path.join("notes.enc");
            // Read directly without .exists() pre-check so dangling symlinks are rejected
            let bytes = match storage::safe_read_bounded_0600(&remote_enc, MAX_CIPHERTEXT_SIZE) {
                Ok(b) => b,
                Err(e) => {
                    return SyncResult {
                        success: false,
                        message: format!("Git vault notes.enc rejected: {}", e),
                    };
                }
            };

            if let Err(e) = storage::atomic_write_0600(&staging_enc, &bytes) {
                return SyncResult {
                    success: false,
                    message: format!("Failed to stage git notes: {}", e),
                };
            }
        }
        _ => {
            return SyncResult {
                success: false,
                message: "No cloud provider configured for pull".to_string(),
            };
        }
    }

    // Ensure staging file has strict 0600 permissions
    let _ = fs::set_permissions(&staging_enc, fs::Permissions::from_mode(0o600));

    // Verify bounded staging file before atomically publishing as notes.enc
    let (notes, pulled_salt) = match import_encrypted_envelope(&staging_enc, password) {
        Ok(res) => res,
        Err(e) => {
            state.cloud.last_sync_status = "error".to_string();
            state.cloud.last_sync_msg = format!("Decryption error on pull: {}", e);
            let _ = storage::save_app_state(state);
            return SyncResult {
                success: false,
                message: format!("Decryption error: {}", e),
            };
        }
    };

    // Reject pre-existing symlink at local notes.enc before publishing
    match fs::symlink_metadata(&local_enc) {
        Ok(meta) if meta.file_type().is_symlink() => {
            return SyncResult {
                success: false,
                message: "Security violation: local notes.enc is a symlink".to_string(),
            };
        }
        Ok(_) | Err(_) => {}
    }

    // Atomically publish validated staging file to local notes.enc
    if let Err(e) = fs::rename(&staging_enc, &local_enc) {
        return SyncResult {
            success: false,
            message: format!("Failed to atomically publish notes.enc: {}", e),
        };
    }

    // Defuse staging cleanup guard now that atomic publication succeeded
    staging_guard.active = false;

    state.notes = notes;
    if !pulled_salt.is_empty() {
        state.salt = pulled_salt;
        state.e2ee_enabled = true;
    }
    state.cloud.last_synced_at = now_secs();
    state.cloud.last_sync_status = "synced".to_string();
    state.cloud.last_sync_msg = "Successfully pulled and decrypted notes from cloud".to_string();
    if let Err(e) = storage::save_app_state(state) {
        return SyncResult {
            success: false,
            message: format!("Failed to save restored notes: {}", e),
        };
    }
    SyncResult {
        success: true,
        message: "Successfully pulled and decrypted notes from cloud".to_string(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_validate_remote_target_hardening() {
        assert!(validate_remote_target("gdrive:OmarchyNotes", "rclone").is_ok());
        assert!(validate_remote_target("~/Documents/notes-vault", "git").is_ok());
        assert!(validate_remote_target("/tmp/my-vault", "git").is_ok());

        assert!(validate_remote_target("--config=/evil", "rclone").is_err());
        assert!(validate_remote_target("-e ssh", "git").is_err());
        assert!(validate_remote_target("http://insecure.example/notes", "rclone").is_err());
        assert!(validate_remote_target("bad\nremote", "rclone").is_err());
        assert!(validate_remote_target("bad\0remote", "git").is_err());
    }
}
