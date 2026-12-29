# Changelog

All notable changes to OmaNotes will be documented in this file.

## [1.5.0] - 2026-12-29

### Fixed
- **Omarchy 4.6 / Qt 6.12 compatibility (`Panel.qml`)**: Added `import qs.Commons as Commons`, replaced all bare `Color.*` references and legacy palette keys (`surface`, `border`, `muted`) with standardized theme tokens (`vertical`, `barSize`, `foreground`, `accent`, `urgent`, `warning`, `textSecondary`, `textTertiary`, `subtleFill`, `hoverFill`, `selectedFill`, `fontFamily`), eliminated hardcoded surface/text hex colors and `/home/ozdil` fallback path, and used `barForeground` for active/inactive bar icon coloring.
- **Panel UI completeness (`Panel.qml`)**: Implemented the previously missing Archived view, added search input, navigation tabs (`Notes` / `Archived` / `Settings`), archive and clear-completed actions on cards, loading/error/empty states, text wrapping/elision/clipping fixes, clean keyboard navigation (`Escape`, `Up`/`Down`, `Enter`), and `PanelKeyCatcher.blocked` while typing in inputs. Replaced nested `parent.parent.parent` delegate lookups with explicit `required property` IDs.
- **Stdin framing hang (`src/main.rs`)**: Upgraded `read_framed_stdin` and `read_password_stdin` to bounded incremental line framing so single-line open-pipe writes from Quickshell return immediately without blocking for EOF while still supporting multiline EOF JSON payloads.
- **UTF-8 panic (`src/main.rs`)**: Fixed byte-index slicing panic on multi-byte clipboard titles (e.g., Turkish characters and emoji) in `--add-clipboard`.
- **Standalone dashboard checklist toggle (`qml/MainWindow.qml`)**: Fixed `--toggle-item` flag mismatch to `--toggle-check`, added `decodeURIComponent` path resolution, error/loading banner, checklist search matching, hover states, and stale selection cleanup.
- **Standalone theme loader (`qml/theme/Theme.qml`)**: Fixed `Qt.rgba` string-channel bug by converting parsed values via `Qt.color()` inside `try/catch`, added luminance-based light-theme detection when `mode` is absent, respected `XDG_STATE_HOME`, fixed unquoted hex TOML parsing, and standardized on `"JetBrainsMono Nerd Font"`.
- **Launcher (`omanotes-dashboard`)**: Preserved Omarchy/Wayland/XDG/locale environment variables across `env -i`, tried `omarchy-shell ozdil.omanotes toggle` before `quickshell ipc call`, added `--standalone` and `--cli` modes, and resolved `qml/shell.qml` from plugin installation paths when invoked via `~/.local/bin`.

### Security
- **Secret zeroization (`src/crypto.rs`, `src/sync.rs`, `src/main.rs`)**: Added volatile-write zeroization wrappers (`ZeroizingKey`, `ZeroizingPassword`, `ZeroizingVec`) and wiped HMAC/PBKDF2/stdin scratch buffers; validated salt length and encrypt-side KDF policy bounds.
- **Storage hardening (`src/storage.rs`)**: Replaced `.exists()` pre-checks with `symlink_metadata` so dangling symlinks and symlinked directories are strictly rejected, removed the predictable `/tmp` fallback in favor of `XDG_DATA_HOME`/`XDG_STATE_HOME`/`HOME` absolute paths, created temp files with `create_new(true)` + `O_NOFOLLOW` + parent dir `fsync`, enforced `0600` on open file descriptors (avoiding path-based chmod TOCTOU), and made `O_NOFOLLOW` architecture-aware.
- **Cloud sync hardening (`src/sync.rs`)**: Validated remotes against CLI flag injection, control characters, and plaintext `http://` URLs (including Git `origin` checks), expanded `~/`, passed `--` to `rclone copyto`, replaced `fs::copy` with atomic `0600` non-symlink writes, propagated `git add`/`commit`/`pull` errors, added `O_NOFOLLOW` on staging files, and persisted pulled vault salt.
- **Input hardening (`qml/BoundedPasswordInput.qml`, `qml/BoundedTextInput.qml`)**: Enforced UTF-8 byte counting, stripped C0/DEL/C1 control characters, avoided splitting UTF-16 surrogate pairs, cleared password/paste buffers on close/overflow/exit/destruction, and preserved the Qt 6.9 `textEdited()` guard.
- **Installer hardening (`build.sh`, `uninstall.sh`)**: Verified target ownership before compiling, serialized `install_manifest.json` with Python `json.dump`, cleaned temporary manifests on error, and constrained `uninstall.sh` removals strictly to regular files directly inside `~/.local/bin`.
- **Metadata & CI**: Removed self-declared `"verified": true` flag and badge; updated `manifest.json` (`barWidget` defaults/schema for `autoRefreshSec`), `Cargo.toml`, `Cargo.lock`, and `PKGBUILD` to `1.5.0`; added `.github/workflows/ci.yml` running Clippy, `cargo test --locked`, Python unittests, and `shellcheck`.
- The standalone dashboard (`qml/MainWindow.qml`) renders every label, including imported note titles, content and checklist text, as plain text. With Qt's default `AutoText`, image markup in an imported note could start an automatic external download with no size limit.

## [1.4.0] - 2026-10-05

### Added
- User-space uninstallation script (`uninstall.sh`) with ownership and SHA-256 verification (Rule 7 standard).
- Installation manifest generator (`install_manifest.json`) in `~/.local/state/omarchy/omanotes/` with 0600 file permissions and 0700 directory permissions.
- Pre-installation ownership verification: automatic refusal when target binaries in `~/.local/bin` are symlinks, untracked foreign files, or modified.
- Automated Python test suite for installer and uninstaller lifecycle verification (`tests/test_installer_manifest.py`).

### Fixed
- Fixed critical script startup failure in `omanotes-dashboard` where `DIR` was referenced before initialization under `set -u` (`DIR: unbound variable`).
- Standardized bounded input reading in `src/main.rs`: upgraded `read_framed_stdin` and `read_password_stdin` to use `take(MAX_PAYLOAD_BYTES + 1)` and `read_to_end`, supporting multiline/formatted JSON payloads while enforcing strict 256 KiB DoS limits.
- Fixed typography standard in `Panel.qml`: converted direct `Style.font.family` instances to `root.fontFamily` fallback chain (`JetBrainsMono Nerd Font, JetBrains Mono, monospace`).
- Replaced dingbat close symbol (`✕`) with Nerd Font glyph (`\uf00d`) in `Panel.qml` modal to comply with Zero Emoji policy.
- Removed unicode emojis from `README.md`.
- Updated CLI usage documentation in `README.md` and `README.tr.md` to show secure framed JSON input over stdin.
- Fixed code formatting with `cargo fmt`.

### Security
- Reinforced HANCORE argument and process group protections.
- Retained full Argon2id v2 KDF (RFC 9106, 64 MiB m_cost, 3 iterations) and AES-256-GCM zero-knowledge encryption with backward compatibility for PBKDF2 v1 envelopes.

## [1.3.1] - 2026-10-02

### Added
- Standardized dynamic manifest modal dialog in Quickshell panel.
- Verified Omarchy plugin badge and metadata alignment.

## [1.3.0] - 2026-09-29

### Added
- Argon2id v2 KDF upgrade with memory-hard password hashing.
- Legacy PBKDF2 v1 migration layer for stored vaults.
- Multi-cloud synchronization with rclone and Git vault.
