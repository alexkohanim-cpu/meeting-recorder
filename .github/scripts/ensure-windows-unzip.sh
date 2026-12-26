#!/usr/bin/env bash
set -euo pipefail

# flutter-action still uses unzip to unpack the Windows SDK on a cold cache.
# Recent hosted images ship bsdtar but no longer include unzip in Git Bash.
if command -v unzip >/dev/null; then
  exit 0
fi

shim_dir="$RUNNER_TEMP/meeting-recorder-zip"
mkdir -p "$shim_dir"
cat > "$shim_dir/unzip" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 5 || $1 != -q || $2 != -o || $4 != -d ]]; then
  echo "Expected unzip -q -o ARCHIVE -d DIRECTORY" >&2
  exit 2
fi
windows_dir="$(cygpath -u "$WINDIR")"
exec "$windows_dir/System32/tar.exe" -xf "$3" -C "$5"
SHIM
chmod +x "$shim_dir/unzip"
printf '%s\n' "$(cygpath -w "$shim_dir")" >> "$GITHUB_PATH"
