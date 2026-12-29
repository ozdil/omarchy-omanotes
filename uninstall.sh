#!/bin/bash -p
set -euo pipefail

echo "=== OmaNotes User-Space Removal Script ==="

BIN_DIR="${HOME}/.local/bin"
STATE_DIR="${HOME}/.local/state/omarchy/omanotes"
MANIFEST_FILE="${STATE_DIR}/install_manifest.json"

if [[ ! -f "${MANIFEST_FILE}" ]]; then
    echo "Notice: No OmaNotes installation manifest found at ${MANIFEST_FILE}."
    echo "Skipping ~/.local/bin deletion to preserve user-managed files."
else
    echo "Verifying OmaNotes ownership from install manifest..."
    # Parse installed files from manifest safely using Python json parser
    while IFS=$'\t' read -r file_path recorded_hash; do
        if [[ -z "${file_path}" || -z "${recorded_hash}" ]]; then
            continue
        fi

        # Only ever remove expected entries strictly inside ~/.local/bin
        if [[ "${file_path}" != "${BIN_DIR}/"* ]]; then
            echo "Warning: Ignoring out-of-scope manifest entry: ${file_path}" >&2
            continue
        fi
        base_name="${file_path#"${BIN_DIR}/"}"
        if [[ "${base_name}" == *"/"* || "${base_name}" == ".." || "${base_name}" == "." ]]; then
            echo "Warning: Ignoring unsafe manifest entry: ${file_path}" >&2
            continue
        fi

        if [[ -e "${file_path}" || -L "${file_path}" ]]; then
            if [[ -L "${file_path}" ]]; then
                echo "Warning: ${file_path} is a symlink. Skipping deletion to preserve user link." >&2
                continue
            fi
            if [[ ! -f "${file_path}" ]]; then
                echo "Warning: ${file_path} is not a regular file. Skipping deletion." >&2
                continue
            fi
            current_hash=$(/usr/bin/sha256sum "${file_path}" 2>/dev/null | /usr/bin/awk '{print $1}' || echo "")
            if [[ "${current_hash}" == "${recorded_hash}" ]]; then
                echo "Verified OmaNotes binary: ${file_path}. Removing..."
                /usr/bin/rm -f "${file_path}"
            else
                echo "Notice: ${file_path} does not match install hash (modified or replaced). Preserving file." >&2
            fi
        fi
    done < <(/usr/bin/python3 -c '
import json, sys
try:
    with open(sys.argv[1], "r", encoding="utf-8") as f:
        data = json.load(f)
        for path, digest in data.get("files", {}).items():
            print(f"{path}\t{digest}")
except Exception:
    pass
' "${MANIFEST_FILE}" 2>/dev/null || true)

    /usr/bin/rm -f "${MANIFEST_FILE}"
    echo "Installation manifest cleaned."
fi

echo "OmaNotes removal completed."
