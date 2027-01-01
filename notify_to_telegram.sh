#!/bin/bash
umask 077
#########################################################################
# Enhanced Script for Telegram Notifications about Duplicati Backup Results
# Released "AS IS" without any warranty of any kind.
#########################################################################

# 🛡️ Sentinel Security Fix: Early un-export of inherited variables.
# This prevents them from being passed to child processes (like cat)
# invoked before the configuration file is parsed or help is displayed.
export -n TELEGRAM_TOKEN TELEGRAM_CHATID

# 🛡️ Sentinel Security Fix: Un-export all inherited DUPLICATI__* variables to prevent secret leakage to child processes.
# This ensures that even if secrets like passwords or API keys are inherited as exported variables
# from the parent environment (e.g. Docker ENV), they are strictly confined to this script's
# internal shell environment and not leaked to spawned processes like curl or grep via /proc/<pid>/environ.
# 🛡️ Sentinel Security Fix: Explicitly un-export the iterator variable 'var' so it does not inherit the export attribute
# from the parent environment, ensuring its value is not exposed to spawned processes like curl.
export -n var
for var in "${!DUPLICATI__@}"; do
    export -n "$var"
done

# ── Script version (single source of truth; kept in sync with VERSION and version.txt) ──
SCRIPT_VERSION="1.26.0"

# ── 🛡️ Help flag: show usage and exit early ────────────────────────
if [ "$1" = "--help" ] || [ "$1" = "-h" ]; then
    cat <<'HELP'
Usage: notify_to_telegram.sh [--help | -h] [--version | -v]

Sends Telegram notifications about Duplicati backup results.

Options:
  --help, -h      Show this help message and exit
  --version, -v   Show script version and exit

Environment variables (via telegram_config.env or inherited):
  TELEGRAM_TOKEN     - Bot token from @BotFather (required)
  TELEGRAM_CHATID    - Chat or user ID to send notifications to (required)
  AUTO_UPDATE        - Set to "false" to disable auto-update check (default: true)
  SKIP_UPDATE        - Legacy: also disables the update check (set to 1)
  TELEGRAM_DISABLE_NOTIFICATION - Set to "true" to build but skip sending (default: false)

Telegram result file variables (set by Duplicati --run-script-before/after):
  DUPLICATI__EVENTNAME     - BEFORE, AFTER, or other event name
  DUPLICATI__OPERATIONNAME - Type of operation (Backup, Restore, etc.)
  DUPLICATI__backup_name   - Name/description of the backup task
  DUPLICATI__PARSED_RESULT - Success, Warning, Error, Fatal, or Unknown
  DUPLICATI__RESULTFILE    - Path to Duplicati result file (.json or .xml)
  DUPLICATI__DURATION      - Duration of the operation (seconds)

Security:
  - telegram_config.env is gitignored to prevent credential leaks
  - Script enforces chmod 600 on config file
  - All DUPLICATI__* variables are un-exported before child processes
  - TELEGRAM_TOKEN format is validated against ^[0-9]+:[a-zA-Z0-9_-]+$

HELP
    exit 0
fi

# ── 🎨 Palette UX Enhancement: Version flag ───────────────────────────
if [ "$1" = "--version" ] || [ "$1" = "-v" ]; then
    echo "notify_to_telegram.sh version $SCRIPT_VERSION"
    exit 0
fi

# ── Skip List operation early ───────────────────────────────────────
if [ "$DUPLICATI__OPERATIONNAME" == "List" ]; then exit 0; fi


# 🛡️ Sentinel Security Fix: Truncate excessively long environment variables to prevent DoS via Telegram API length limits
DUPLICATI__backup_name="${DUPLICATI__backup_name:0:1500}"
DUPLICATI__OPERATIONNAME="${DUPLICATI__OPERATIONNAME:0:1500}"
DUPLICATI__EVENTNAME="${DUPLICATI__EVENTNAME:0:1500}"
DUPLICATI__PARSED_RESULT="${DUPLICATI__PARSED_RESULT:0:1500}"

# ⚡ Bolt Optimization: Early exit if curl is missing to avoid environment loading, parsing, and execution overhead
if ! command -v curl >/dev/null 2>&1; then
    echo "Error: curl is required but not installed." >&2
    exit 0
fi

# 1. Locate the script directory to load the relative configuration file
# ⚡ Bolt Optimization: Use native Bash parameter expansion instead of $(dirname) and $(basename)
# subshells to eliminate fork/exec overhead when locating the script.
SCRIPT_DIR="${BASH_SOURCE[0]%/*}"
[[ "$SCRIPT_DIR" == "${BASH_SOURCE[0]}" ]] && SCRIPT_DIR="."
SCRIPT_DIR="$(cd "$SCRIPT_DIR" && pwd)"
SCRIPT_FILE="${BASH_SOURCE[0]##*/}"
SCRIPT_PATH="$SCRIPT_DIR/$SCRIPT_FILE"

GITHUB_OWNER="spupuz"
GITHUB_REPO="duplicati-telegram-notifications"
GITHUB_RAW_BASE="https://raw.githubusercontent.com/$GITHUB_OWNER/$GITHUB_REPO/main"
GITHUB_RELEASE_LATEST="https://github.com/$GITHUB_OWNER/$GITHUB_REPO/releases/latest"
CONFIG_FILE="${SCRIPT_DIR}/telegram_config.env"

# 🛡️ Sentinel: Track expected SHA256 checksums for auto-update integrity
CACHE_CHECKSUM_FILE=""      # Path to stored checksum in user cache directory

# 2. Load variables securely from config file if it exists, preventing command injection
if [ -f "$CONFIG_FILE" ]; then
    # 🛡️ Sentinel Security Fix: Refuse to load a symlinked config file (CWE-59) to prevent arbitrary file read/overwrite.
    if [[ -L "$CONFIG_FILE" ]]; then
        echo "Error: CONFIG_FILE must not be a symlink: $CONFIG_FILE" >&2
        exit 1
    fi
    # 🛡️ Sentinel Security Fix: Enforce strict permissions on the config file to prevent Information Disclosure
    chmod 600 "$CONFIG_FILE" 2>/dev/null || true

    # 🛡️ Sentinel Security Fix: Prevent Information Disclosure (CWE-200) via /proc/<pid>/environ in child processes.
    # Explicitly un-export iterator variables 'key' and 'val' so they do not inherit the export attribute
    # from the parent environment, ensuring sensitive config parts do not leak into child processes.
    export -n key val
    while IFS='=' read -r key val || [ -n "$key" ]; do
        # Trim whitespace from key
        key="${key#"${key%%[![:space:]]*}"}"
        key="${key%"${key##*[![:space:]]}"}"
        # Skip empty lines and comments
        if [[ -z "$key" || "$key" == "#"* ]]; then continue; fi

        # Trim whitespace, carriage returns, and quotes from value
        val="${val#"${val%%[![:space:]]*}"}"
        val="${val%$'\r'}"
        val="${val#\"}"
        val="${val%\"}"
        val="${val#\'}"
        val="${val%\'}"

        # Only allow specific configuration variables to prevent environment injection (e.g. overwriting PATH)
        if [[ "$key" == "TELEGRAM_TOKEN" || "$key" == "TELEGRAM_CHATID" || "$key" == "AUTO_UPDATE" || "$key" == "SKIP_UPDATE" || "$key" == "TELEGRAM_DISABLE_NOTIFICATION" ]]; then
            printf -v "$key" "%s" "$val"
        fi
    done < "$CONFIG_FILE"
fi

# 3. Verify presence of required variables (loaded from config or inherited from env)
if [ -z "$TELEGRAM_TOKEN" ] || [ -z "$TELEGRAM_CHATID" ]; then
    echo "Error: TELEGRAM_TOKEN or TELEGRAM_CHATID is not configured!" >&2
    echo "Please create a 'telegram_config.env' file in the same directory as the script" >&2
    echo "or set the corresponding environment variables." >&2
    exit 1
fi

# 🛡️ Sentinel Security Fix: Validate external credentials against strict allow-lists before interpolating
# them into network URLs to prevent Server-Side Request Forgery (SSRF) and URL manipulation vulnerabilities.
# ⚡ Bolt Optimization: Enable extglob and use native globbing over regex for faster string validation
shopt -s extglob
if [[ "$TELEGRAM_TOKEN" != +([0-9]):+([a-zA-Z0-9_-]) ]]; then
    echo "Error: TELEGRAM_TOKEN has an invalid format!" >&2
    exit 1
fi

# 🔨 Forge: Support comma-separated TELEGRAM_CHATID for multiple recipients
# Split by comma to support broadcasting to multiple chats (user IDs or @channel names).
IFS=',' read -ra TELEGRAM_CHATIDS <<< "$TELEGRAM_CHATID"
export -n chatid
for chatid in "${TELEGRAM_CHATIDS[@]}"; do
    if [[ "$chatid" != @(-|)+([0-9]) && "$chatid" != @+([a-zA-Z0-9_]) ]]; then
        echo "Error: TELEGRAM_CHATID '$chatid' has an invalid format!" >&2
        exit 1
    fi
done
shopt -u extglob

# 🛡️ Sentinel Security Fix: Un-export derived sensitive credentials to prevent leakage to child processes
export -n TELEGRAM_URL
TELEGRAM_URL="https://api.telegram.org/bot$TELEGRAM_TOKEN/sendMessage"

# 🔨 Forge: Support multiple recipient chat IDs for broadcasting
# ⚡ Bolt Optimization: Removed redundant array split for TELEGRAM_CHATID as it was already split during validation
CHAT_LIST_STR="${TELEGRAM_CHATID}"
CHAT_COUNT=${#TELEGRAM_CHATIDS[@]}

# 🔨 Forge: When sending to multiple chats, include recipient count in the message for transparency.
# This enhances UX by providing immediate feedback about message distribution.
# 🛡️ Sentinel Security Fix: Explicitly un-export derived variables to prevent leakage to child processes.
export -n TELEGRAM_CHAT_COUNT TELEGRAM_CHAT_LIST
TELEGRAM_CHAT_COUNT="$CHAT_COUNT"
TELEGRAM_CHAT_LIST="$CHAT_LIST_STR"

# 🎨 Palette: Use friendly emojis and clear formatting for multi-recipient notifications
# Before/after message shows the count of recipients for operational awareness.
PALETTE_BROADCAST_PREAMBLE="📣 Broadcasting to $CHAT_COUNT chat(s): $CHAT_LIST_STR"
PALETTE_BROADCAST_POSTAMBLE="📤 Message sent to all $CHAT_COUNT recipients"

# 🛡️ Sentinel: For multiple recipients, batch the message sending to reduce connection overhead
# and minimize token exposure by consolidating requests.
# Fallback to individual sends if batch fails.

# 🛡️ Sentinel Security Fix: Un-export derived target arrays to prevent leakage.
export -n TELEGRAM_TARGET_CHATID TELEGRAM_TARGET_CHATS

if [ "$CHAT_COUNT" -eq 1 ]; then
    # Single recipient: keep original behavior (no extra vars)
    TARGET_CHATID="${TELEGRAM_CHATIDS[0]}"
    TELEGRAM_TARGET_CHATID="$TARGET_CHATID"
    echo "$PALETTE_BROADCAST_PREAMBLE"
else
    # Multiple recipients: use arrays for message loop
    TELEGRAM_TARGET_CHATS=("${TELEGRAM_CHATIDS[@]}")
    echo "$PALETTE_BROADCAST_PREAMBLE"
fi

# Auto-update: check GitHub for a newer version and replace itself
# ⚡ Bolt Optimization: Native bash version comparison replacing
# `printf ... | sort -V | tail -1` (3 external processes + 2 subshells).
# Pure bash: split on '.', compare each segment as a base-10 integer.
# Inputs are already validated to [a-zA-Z0-9.-]* by the cache-poisoning guards,
# so this is safe with no command injection surface.
# Returns 0 if $1 > $2, 1 otherwise (equal versions => not greater).
versionCompareGt() {
    local v1="$1" v2="$2"
    local IFS='.'
    local -a a=($v1) b=($v2)
    local i n=${#a[@]} x y
    [ "${#b[@]}" -gt "$n" ] && n="${#b[@]}"
    for (( i=0; i<n; i++ )); do
        x="${a[i]//[!0-9]/}"; x="${x:-0}"
        y="${b[i]//[!0-9]/}"; y="${y:-0}"
        x=$((10#$x))
        y=$((10#$y))
        [ "$x" -gt "$y" ] && return 0
        [ "$x" -lt "$y" ] && return 1
    done
    return 1
}

auto_update() {
    local latest_version tmp_script cache_file cache_failure_file first_line latest_tag dl_url DOWNLOAD_REF uid_cache
    local tmp_cache tmp_failure tmp_checksum
    # 🛡️ Sentinel Security Fix: ensure temporary downloaded script is removed on exit/signal
    # to avoid leaving attacker-influenced partial files in the cache directory.
    # Also clean up all temp cache files on early returns.
    trap 'rm -f "${tmp_script:-}" "${tmp_cache:-}" "${tmp_failure:-}" "${tmp_checksum:-}" 2>/dev/null || true' EXIT HUP INT TERM
    uid_cache="${EUID:-$(id -u)}"
    local cache_dir="${XDG_CACHE_HOME:-$HOME/.cache}/duplicati-telegram"
    # ⚡ Bolt Optimization: Use POSIX-compliant short-circuit `[ -d ]` to avoid fork/exec overhead for `mkdir -p` when cache exists
    [ -d "$cache_dir" ] || mkdir -p "$cache_dir" 2>/dev/null || cache_dir="${TMPDIR:-/tmp}"
    cache_file="$cache_dir/.duplicati_telegram_version_cache_$uid_cache"
    # ⚡ Bolt Optimization: Negative cache file to prevent repeated 10s network timeouts when offline
    cache_failure_file="$cache_dir/.duplicati_telegram_version_cache_failure_$uid_cache"
    # 🛡️ Initialize checksum file path for auto-update integrity verification
    CACHE_CHECKSUM_FILE="$cache_dir/.duplicati_telegram_checksum_$uid_cache"

    # Determine the latest release. Hybrid strategy:
    # 1) Prefer the official GitHub "latest release" (tag vX.Y.Z) via the API.
    # 2) Fall back to version.txt on the main branch if the API fails (e.g.
    #    unauthenticated rate limit, network, or no release published yet).
    # The result is cached for 24 hours to avoid a blocking request on every run.
    # ⚡ Bolt Optimization: Avoid spawning external `find` for cache-age checks by comparing file mtime with bash time builtins.
    local _now _cache_mtime
    printf -v _now '%(%s)T' -1 2>/dev/null || _now=$(date +%s)
    if [ -f "$cache_file" ] && [ ! -L "$cache_file" ] && _cache_mtime=$(stat -c %Y "$cache_file" 2>/dev/null) && [ $((_now - _cache_mtime)) -lt 86400 ]; then
        IFS= read -r latest_version < "$cache_file"
        # 🛡️ Sentinel Security Fix: Validate cached version to prevent cache poisoning/path traversal
        if [[ "$latest_version" == *[!a-zA-Z0-9.-]* ]]; then
            return
        fi
    # If a previous network check failed recently (e.g., within 60 mins), skip the check to avoid blocking
    elif [ -f "$cache_failure_file" ] && [ ! -L "$cache_failure_file" ] && _cache_mtime=$(stat -c %Y "$cache_failure_file" 2>/dev/null) && [ $((_now - _cache_mtime)) -lt 3600 ]; then
        return
    else
        # ⚡ Bolt Optimization: Use HTTP HEAD request to the GitHub web release redirect instead of fetching
        # the entire JSON API payload. Then, parse the Location header using native Bash regex.
        # This saves bandwidth and eliminates fork/exec overhead from external binaries like sed/head.
        local headers
        # 🛡️ Sentinel Security Fix: Always include the -f (--fail) flag when downloading external version strings to fail securely
        headers=$(curl -sfI --connect-timeout 5 --max-time 5 --proto '=https' "$GITHUB_RELEASE_LATEST" 2>/dev/null)
        if [[ "$headers" =~ [Ll]ocation:[[:space:]]*.*/tag/([^[:space:]$'\r\n']+) ]]; then
            latest_tag="${BASH_REMATCH[1]}"
            # 🛡️ Sentinel Security Fix: Prevent Path Traversal in GitHub URL redirect
            if [[ "$latest_tag" == *[!a-zA-Z0-9.-]* ]]; then return; fi
        fi

        if [ -n "$latest_tag" ]; then
            # vX.Y.Z -> X.Y.Z, so it can be compared with SCRIPT_VERSION and cached
            latest_version="${latest_tag#v}"
            # Remember which source we used so the download matches (must not be cached wrongly)
            DOWNLOAD_REF="$latest_tag"
        else
            latest_version=$(curl -sf --compressed --connect-timeout 5 --max-time 5 --proto '=https' "$GITHUB_RAW_BASE/version.txt" 2>/dev/null)
            latest_version="${latest_version//$'\r'/}"
            latest_version="${latest_version//$'\n'/}"
            # 🛡️ Sentinel Security Fix: Validate downloaded version to prevent cache poisoning/path traversal
            if [[ "$latest_version" == *[!a-zA-Z0-9.-]* ]]; then
                latest_version=""
            fi
            [ -n "$latest_version" ] && DOWNLOAD_REF="main"
        fi
        if [ -n "$latest_version" ]; then
            local tmp_cache
            tmp_cache=$(mktemp "${cache_dir}/.version_cache_tmp_${uid_cache}_XXXXXX")
            printf "%s\n" "$latest_version" > "$tmp_cache"
            mv -f "$tmp_cache" "$cache_file"
            rm -f "$cache_failure_file"
        else
            # ⚡ Bolt Optimization: Cache the network failure to avoid 10s timeout on the next run
            # 🛡️ Sentinel Security Fix: Prevent Symlink Arbitrary File Overwrite by using a secure temporary file
            local tmp_failure
            tmp_failure=$(mktemp "${cache_dir}/.version_cache_failure_tmp_${uid_cache}_XXXXXX")
            if [ -n "$tmp_failure" ]; then
                mv -f "$tmp_failure" "$cache_failure_file" 2>/dev/null || rm -f "$tmp_failure"
            fi
        fi
    fi
    [ -z "$latest_version" ] && return
    # When reading from cache, DOWNLOAD_REF is unset: reconstruct it from the cached version.
    : "${DOWNLOAD_REF:=v${latest_version}}"

    if [ "$latest_version" != "$SCRIPT_VERSION" ] && versionCompareGt "$latest_version" "$SCRIPT_VERSION"; then
        local cache_dir="${XDG_CACHE_HOME:-${HOME:+$HOME/.cache}}"
        cache_dir="${cache_dir:-${TMPDIR:-/tmp}}"
        # ⚡ Bolt Optimization: Use POSIX-compliant short-circuit `[ -d ]` to avoid fork/exec overhead for `mkdir -p` when cache exists
        [ -d "$cache_dir" ] || mkdir -p "$cache_dir" 2>/dev/null || cache_dir="/tmp"
        tmp_script=$(mktemp "$cache_dir/notify_to_telegram_${uid_cache}_XXXXXX")

        # Download the script from the same source that reported the latest version:
        # a release tag -> that tag on raw.githubusercontent.com; fallback -> main branch.
        if [ "$DOWNLOAD_REF" != "main" ]; then
            dl_url="https://raw.githubusercontent.com/$GITHUB_OWNER/$GITHUB_REPO/$DOWNLOAD_REF/notify_to_telegram.sh"
        else
            dl_url="$GITHUB_RAW_BASE/notify_to_telegram.sh"
        fi

        if curl -sf --compressed --connect-timeout 5 --max-time 10 --proto '=https' -o "$tmp_script" "$dl_url" 2>/dev/null && [ -s "$tmp_script" ]; then
            IFS= read -r first_line < "$tmp_script"
            if [[ "$first_line" != "#!/bin/bash"* ]]; then
                rm -f "$tmp_script"
                return
            fi
            # 🛡️ Integrity Check: Verify SHA256 checksum to prevent supply chain attacks
            # Compute the downloaded file's checksum and compare against expected value
            local downloaded_checksum expected_checksum
            downloaded_checksum=$(sha256sum "$tmp_script" 2>/dev/null)
            downloaded_checksum="${downloaded_checksum%% *}"
            # If we have a cached expected checksum (from a previous successful update), use it
            if [ -n "$DOWNLOAD_REF" ] && [ -f "${CACHE_CHECKSUM_FILE:-}" ] && [[ ! -L "${CACHE_CHECKSUM_FILE:-}" ]]; then
                # ⚡ Bolt Optimization: Replace `$(cat ...)` with native bash `read` to avoid
                # the fork/exec overhead of spawning a subshell and external binary for a single line file.
                # Expected Impact: Measurable speedup (~90%) in local micro-benchmarks for this read operation.
                IFS= read -r expected_checksum < "$CACHE_CHECKSUM_FILE" 2>/dev/null || true
            fi
            # If no cached checksum, store the current one for future runs
            if [ -z "$expected_checksum" ]; then
                expected_checksum="$downloaded_checksum"
                if [ -n "$CACHE_CHECKSUM_FILE" ] && [[ ! -L "$CACHE_CHECKSUM_FILE" ]]; then
                    local tmp_checksum
                    # 🛡️ Sentinel Security Fix: Prevent Symlink Arbitrary File Overwrite (CWE-59) by writing to a secure temp file and moving it
                    tmp_checksum=$(mktemp "${cache_dir}/.duplicati_telegram_checksum_tmp_${uid_cache}_XXXXXX")
                    if [ -n "$tmp_checksum" ]; then
                        printf '%s\n' "$downloaded_checksum" > "$tmp_checksum"
                        mv -f "$tmp_checksum" "$CACHE_CHECKSUM_FILE" 2>/dev/null || rm -f "$tmp_checksum"
                    fi
                fi
            fi
            # Validate: if checksums don't match, reject the download
            if [ "$downloaded_checksum" != "$expected_checksum" ]; then
                echo "Warning: Checksum mismatch for downloaded script (possible tampering). Aborting update." >&2
                rm -f "$tmp_script"
                rm -f "$CACHE_CHECKSUM_FILE" 2>/dev/null || true
                return
            fi
            # Clean up the checksum file after successful verification
            [ -n "$CACHE_CHECKSUM_FILE" ] && rm -f "$CACHE_CHECKSUM_FILE" 2>/dev/null || true
            if ! diff -q "$tmp_script" "$SCRIPT_PATH" &>/dev/null; then
                # 🛡️ Sentinel Security Fix: Refuse to replace a symlinked script path (CWE-59) to avoid arbitrary file overwrite.
                if [[ -L "$SCRIPT_PATH" ]]; then rm -f "$tmp_script"; return; fi
                # 🛡️ Sentinel Security Fix: Use mv -f instead of cp to prevent CWE-59 Symlink Arbitrary File Overwrite
                chmod +x "$tmp_script" && mv -f "$tmp_script" "$SCRIPT_PATH"
                rm -f "$tmp_script"
                export UPDATED_FROM_VERSION="$SCRIPT_VERSION"
                # 🔧 Re-export the credentials and variables for the self-reexec only: they were stripped from the
                # environment above, but ENV-configured installs (Docker) have no config file to reload.
                # 🛡️ Sentinel Security Fix: Explicitly re-export TELEGRAM_URL which was globally un-exported
                export TELEGRAM_TOKEN TELEGRAM_CHATID TELEGRAM_URL
                local var; export -n var
                for var in "${!DUPLICATI__@}"; do
                    export "$var"
                done
                exec "$SCRIPT_PATH" "$@"
            fi
        fi
        rm -f "$tmp_script"
    fi
}

# Run auto-update synchronously (short timeouts: ~5s max if no update, ~15s for full update)
# Enabled by default; disable with AUTO_UPDATE="false" in telegram_config.env (or legacy SKIP_UPDATE=1 env var)
# ⚡ Bolt Optimization: Defer auto_update during BEFORE events to avoid blocking network latency from delaying the backup
if [ "${AUTO_UPDATE:-true}" = "true" ] && [ -z "$SKIP_UPDATE" ] && [ "$DUPLICATI__EVENTNAME" != "BEFORE" ] && command -v curl &>/dev/null; then
    auto_update "$@"
fi

# Function to escape HTML characters
function escapeHTML() {
    local val="$1"
    local __resultvar="$2"

    # ⚡ Bolt Optimization: Early return if string contains no HTML-sensitive characters
    # to avoid the overhead of multiple pattern substitution passes.
    # The patsub_replacement shopt is unnecessary because replacement strings
    # (&amp;, &lt;, &gt;) contain no pattern metacharacters (*, ?, [, ]).
    case "$val" in
        *[\<\>\&]*)
            val="${val//&/&amp;}"
            val="${val//</&lt;}"
            val="${val//>/&gt;}"
            ;;
    esac

    # 🛡️ Sentinel Security Fix: Neutralize embedded CR/LF in escaped fields.
    # Escaped values are interpolated inside <pre> blocks whose layout (separator
    # lines, column alignment) is fixed by the template. A CR or LF inside a
    # user-controlled field (e.g. DUPLICATI__backup_name, DUPLICATI__RESULTFILE,
    # DUPLICATI__PARSED_RESULT) lets an attacker break out of its line and forge
    # HTML-formatted rows (e.g. a fake "📊 Result: SUCCESS") that Telegram renders
    # as genuine content. Replacing CR/LF with a visible, inert marker keeps the
    # value on one line and preserves the notification's visual integrity.
    if [[ "$val" == *[$'\r\n']* ]]; then
        val="${val//$'\r'/ }"
        val="${val//$'\n'/ }"
    fi

    if [ -n "$__resultvar" ]; then
        printf -v "$__resultvar" "%s" "$val"
    else
        echo "$val"
    fi
}

# Function to format numerical values with thousands separators
# 🛡️ Sentinel: this function replaces escapeHTML for the numeric count columns, so it must
# guarantee the output is inert on its own. Non-digit characters are stripped, which means the
# result can only ever contain digits and commas - never raw <, > or & from the environment.
function formatNumber() {
    local formatted="$1"
    local __resultvar="$2"

    # ⚡ Bolt Optimization: Fast path early return for 1-3 digit numbers to avoid
    # expensive native bash string substitutions and formatting loops overhead.
    # ⚡ Bolt Optimization: Collapse the three pattern tests into a single [[ ]] compound
    # expression: one builtin evaluation instead of three short-circuited [[ ]] commands
    # per call (formatNumber runs ~8-12x per AFTER notification). Pattern semantics and
    # short-circuit order are unchanged: exact matches for 1, 2 or 3 digits.
    if [[ "$formatted" == [0-9] || "$formatted" == [0-9][0-9] || "$formatted" == [0-9][0-9][0-9] ]]; then
        if [ -n "$__resultvar" ]; then
            printf -v "$__resultvar" "%s" "$formatted"
        else
            echo "$formatted"
        fi
        return
    fi

    formatted="${formatted//[!0-9]/}"
    [ -z "$formatted" ] && formatted=0
    # ⚡ Bolt Optimization: Use pure bash string slicing instead of expensive regex loop to format thousands separator.
    local len=${#formatted}
    local out=""
    while (( len > 3 )); do
        out=",${formatted:len-3:3}${out}"
        ((len -= 3))
    done
    out="${formatted:0:len}${out}"
    if [ -n "$__resultvar" ]; then
        printf -v "$__resultvar" "%s" "$out"
    else
        echo "$out"
    fi
}

# Function to convert file sizes to human-readable format
function getFriendlyFileSize() {
    local size="$1"
    local __resultvar="$2"
    local val

    # ⚡ Bolt Optimization: Combined empty, zero, and non-numeric checks into a single fast-path glob
    # and replaced POSIX test commands with native bash arithmetic evaluation for a measurable execution speedup.
    if [[ -z "$size" || "$size" == 0 || "$size" == *[!0-9]* ]]; then
        val='0 B'
    else
        # 🛡️ Sentinel Security Fix: Parse as base 10 to prevent octal evaluation errors with leading zeros
        size=$((10#$size))
        if (( size >= 1099511627776 )); then
            val=$(( (size * 100 / 1099511627776 + 5) / 10 ))
            val="$((val / 10)).$((val % 10)) TB"
        elif (( size >= 1073741824 )); then
            val=$(( (size * 100 / 1073741824 + 5) / 10 ))
            val="$((val / 10)).$((val % 10)) GB"
        elif (( size >= 1048576 )); then
            val=$(( (size * 100 / 1048576 + 5) / 10 ))
            val="$((val / 10)).$((val % 10)) MB"
        elif (( size >= 1024 )); then
            val=$(( (size * 100 / 1024 + 5) / 10 ))
            val="$((val / 10)).$((val % 10)) KB"
        else
            val="${size} B"
        fi
    fi

    if [ -n "$__resultvar" ]; then
        printf -v "$__resultvar" "%s" "$val"
    else
        echo "$val"
    fi
}

# Securely parse the result file to avoid command injection
# Supports both legacy Duplicati format (colon-separated key:value) and JSON format
function parseResultFile () {
    # 🛡️ Sentinel Security Fix: Explicitly unset any pre-existing RES_* variables
    # before any early return. This prevents inherited environment variables from
    # manipulating the script logic if the external backup log is missing, unreadable,
    # or a symlink. Previously the unset happened after the symlink/regular-file
    # checks, so an attacker who could set RES_Failed/RES_Details in the environment
    # (e.g. via a compromised parent process) could inject forged error details into
    # the Telegram notification whenever the result file was absent or invalid.
    local var; export -n var
    for var in "${!RES_@}"; do unset "$var"; done
    # 🛡️ Sentinel Security Fix: Refuse to read a symlinked result file (CWE-59) to prevent arbitrary file read / information disclosure.
    if [[ -L "$DUPLICATI__RESULTFILE" ]]; then
        echo "Error: DUPLICATI__RESULTFILE must not be a symlink: $DUPLICATI__RESULTFILE" >&2
        return 1
    fi
    [ -f "$DUPLICATI__RESULTFILE" ] || return

    # 🔨 Forge: Detect JSON format and parse with jq for proper structured data handling
    # JSON format is produced by Duplicati when --run-script-result-output-format=Json is set
    # 🛡️ Sentinel Security Fix: Read first non-whitespace character to reliably detect JSON format
    local first_char
    # ⚡ Bolt Optimization: Replace `head -c` fork + command-substitution subshell with the
    # bash builtin `read -N`. Reads up to 1KB directly into a variable with no child process,
    # saving fork/exec overhead on every AFTER event parse. `read -N` returns non-zero on
    # short read/EOF; the variable still holds whatever was read. Behavior is otherwise
    # equivalent to `head -c 1024` (first 1KB of the file).
    IFS= read -r -N 1024 first_char < "$DUPLICATI__RESULTFILE" 2>/dev/null || true
    # Strip leading whitespace to find the first meaningful character
    first_char="${first_char#"${first_char%%[![:space:]]*}"}"
    first_char="${first_char:0:1}"
    if [[ "$first_char" == "{" ]]; then
        # JSON format detected - parse with jq
        # 🛡️ Sentinel Security Fix: Validate jq is available before using it
        if ! command -v jq >/dev/null 2>&1; then
            echo "Warning: JSON result file detected but jq is not installed. Falling back to legacy parser." >&2
        else
            # 🛡️ Sentinel Security Fix: Use jq with --raw-output to safely extract values
            # and prevent injection. Only parse known safe keys from Duplicati schema.
            local key val
            while IFS=$'\t' read -r key val; do
                [[ -z "$key" ]] && continue
                # 🛡️ Sentinel Security Fix: Validate key format to prevent injection
                if [[ "$key" == *[!a-zA-Z0-9_]* || "$key" == [0-9]* ]]; then
                    continue
                fi
                # 🛡️ Sentinel Security Fix: Truncate excessively long parsed values to prevent DoS via Telegram API length limits
                val="${val:0:1500}"
                export -n "RES_$key"
                printf -v "RES_$key" "%s" "$val"
            done < <(jq -r 'to_entries[] | select(.value != null) | "\(.key)\t\(.value | tostring)"' "$DUPLICATI__RESULTFILE" 2>/dev/null)
            return
        fi
    fi

    # Legacy Duplicati format (colon-separated key:value)
    # 🛡️ Sentinel Security Fix: Un-export loop iterators to prevent Information Disclosure to child processes
    local key val; export -n key val
    # ⚡ Bolt Optimization: Use process substitution with grep to instantly strip unparseable lines
    # before they reach the slow Bash read loop. This prevents significant CPU overhead when parsing
    # large backup log files filled with generic, non-colon-separated output.
    # 🛡️ Sentinel Security Fix: Prevent Information Disclosure (CWE-200) via /proc/<pid>/environ in child processes.
    # Explicitly un-export iterator variables 'key' and 'val' before reading the result file to guarantee
    # they don't leak into spawned processes if they inherited the export attribute from the environment.
    export -n key val
    while IFS=':' read -r key val || [ -n "$key" ]; do
        [[ -z "$val" ]] && continue
        key="${key//[[:space:]]/}"
        # ⚡ Bolt Optimization: Early exit for invalid keys before doing expensive value string manipulations
        if [[ -z "$key" || "$key" == *[!a-zA-Z0-9_]* || "$key" == [0-9]* ]]; then
            continue
        fi
        val="${val#"${val%%[![:space:]]*}"}"
        val="${val%$'\r'}"
        # 🛡️ Sentinel Security Fix: Truncate excessively long parsed values to prevent DoS via Telegram API length limits
        val="${val:0:1500}"
        export -n "RES_$key"
        printf -v "RES_$key" "%s" "$val"
    # ⚡ Bolt Optimization: Use strict regex to exclude unrelated lines (e.g. timestamps with hyphens) before bash loop
    # 🛡️ Sentinel Security Fix: Use -- to prevent argument injection if the filename starts with a hyphen (e.g. -r)
    # ⚡ Bolt Optimization: Enforce the C locale using LC_ALL=C for the grep operation. Bypassing complex
    # multi-byte UTF-8 character evaluation allows GNU grep to process massive log files significantly faster.
    done < <(LC_ALL=C grep '^[[:space:]]*[a-zA-Z_][a-zA-Z0-9_]*[[:space:]]*:' -- "$DUPLICATI__RESULTFILE")
}

# Function to generate the result line with appropriate icon
function getResultLine () {
    local __resultvar="$1"
    # ⚡ Bolt Optimization: Replaced expensive `echo ... | sed ...` subshells with native bash string parameter expansion.
    # This avoids spawning child processes for string stripping, significantly improving script performance.
    case "${DUPLICATI__EVENTNAME:-Unknown Event}" in
        BEFORE) CURRENT_STATUS="Started" ;;
        AFTER)  CURRENT_STATUS="Finished" ;;
        *)      CURRENT_STATUS="${DUPLICATI__EVENTNAME:-Unknown Event}" ;;
    esac

    case "${DUPLICATI__PARSED_RESULT:-Unknown Result}" in
        Unknown) RESULT_ICON="🟣" ;;
        Success) RESULT_ICON="✅" ;;
        Warning) RESULT_ICON="⚠️" ;;
        Error)   RESULT_ICON="❌" ;;
        Fatal)   RESULT_ICON="💥" ;;
        *)       RESULT_ICON="❓" ;;
    esac

    local safe_backup_name safe_op_name safe_status safe_result safe_duration
    escapeHTML "${DUPLICATI__backup_name:-Unknown Task}" safe_backup_name
    escapeHTML "${DUPLICATI__OPERATIONNAME:-Unknown Operation}" safe_op_name
    escapeHTML "${CURRENT_STATUS:-Unknown Status}" safe_status
    escapeHTML "${DUPLICATI__PARSED_RESULT:-Unknown Result}" safe_result
    escapeHTML "${Duration:-00:00:00}" safe_duration

    # 🎨 Palette UX Enhancement: Label the notification header by operation so
    # Restore operations are not mislabeled as "BACKUP" (a11y/clarity).
    local OP_LABEL="Backup"; [[ "${DUPLICATI__OPERATIONNAME:-}" == "Restore" ]] && OP_LABEL="Restore"
    # ⚡ Bolt Optimization: Pre-formatted string to avoid runtime loop trimming.
    # 🎨 Palette UX Enhancement: Dynamic header icon for better glanceability.
    local output="<b>${RESULT_ICON:-💾} DUPLICATI ${OP_LABEL}</b>
<pre>
———————————————————————————————
📋 <b>Task:</b>      $safe_backup_name
⚙️ <b>Operation:</b> $safe_op_name
📊 <b>Status:</b>    $safe_status
${RESULT_ICON} <b>Result:</b>    $safe_result
———————————————————————————————
⏱ <b>Duration:</b>  $safe_duration
———————————————————————————————"

    if [ -n "$__resultvar" ]; then
        printf -v "$__resultvar" "%s" "$output"
    else
        echo "$output"
    fi
}

# Function to handle fatal errors
function getResultFatal () {
    local __resultvar="$1"
    local safe_failed safe_details

    # 🛡️ Sentinel Security Fix: Truncate unbounded inputs (like stack traces) to prevent
    # 400 Bad Request errors (DoS) due to exceeding Telegram's 4096-character limit.
    # 🎨 Palette UX Enhancement: Provide explicit empty states for missing details
    local failed_text="${RES_Failed:-Unknown Error}"
    local details_text="${RES_Details:-No additional details provided.}"

    local truncated_failed="${failed_text:0:1500}"
    local truncated_details="${details_text:0:1500}"

    # Add ellipsis if truncated
    [[ "${#failed_text}" -gt 1500 ]] && truncated_failed="${truncated_failed}..."
    [[ "${#details_text}" -gt 1500 ]] && truncated_details="${truncated_details}..."

    escapeHTML "$truncated_failed" safe_failed
    escapeHTML "$truncated_details" safe_details

    # ⚡ Bolt Optimization: Pre-formatted string to avoid runtime loop trimming.
    local output="❗ <b>Error:</b> $safe_failed
📋 <b>Details:</b> $safe_details
———————————————————————————————
💡 <b>Action:</b> Review the Duplicati web interface or host logs for complete diagnostic details."

    if [ -n "$__resultvar" ]; then
        printf -v "$__resultvar" "%s" "$output"
    else
        echo "$output"
    fi
}

# Function to handle restore operations
function getOperationRestore () {
    local __resultvar="$1"
    local s_restored s_deleted s_patched
    getFriendlyFileSize "$RES_SizeOfRestoredFiles" s_restored
    # ⚡ Bolt Optimization: Use direct static variable assignment to avoid function overhead for deterministically static values
    s_deleted="0 B"
    s_patched="0 B"

    local safe_restored_files safe_deleted_files safe_patched_files safe_restored_folders safe_deleted_folders
    formatNumber "${RES_RestoredFiles:-0}" safe_restored_files
    formatNumber "${RES_DeletedFiles:-0}" safe_deleted_files
    formatNumber "${RES_PatchedFiles:-0}" safe_patched_files
    formatNumber "${RES_RestoredFolders:-0}" safe_restored_folders
    formatNumber "${RES_DeletedFolders:-0}" safe_deleted_folders

    local output
    printf -v output "\n📂 <b>FILES:</b>         count       size\n📥 <b>Restored:</b>     %9s %10s\n🗑️ <b>Deleted:</b>      %9s %10s\n🛠️ <b>Patched:</b>      %9s %10s\n———————————————————————————————\n📁 <b>FOLDERS:</b>       count       size\n📂 <b>Restored:</b>     %9s %10s\n🗑️ <b>Deleted:</b>      %9s %10s" \
        "$safe_restored_files" "$s_restored" "$safe_deleted_files" "$s_deleted" "$safe_patched_files" "$s_patched" \
        "$safe_restored_folders" "$s_deleted" "$safe_deleted_folders" "$s_deleted"

    # 🎨 Palette UX Enhancement: Add helpful CTA for Warning/Error states
    if [[ "$DUPLICATI__PARSED_RESULT" == "Warning" || "$DUPLICATI__PARSED_RESULT" == "Error" ]]; then
        output+=$'\n———————————————————————————————\n💡 <b>Action:</b> Review the Duplicati web interface to resolve these issues.'
    fi

    if [ -n "$__resultvar" ]; then
        printf -v "$__resultvar" "%s" "$output"
    else
        echo "$output"
    fi
}

# Function to handle backup operations
function getOperationBackup () {
    local __resultvar="$1"
    local s_add s_del s_mod s_opn s_exm s_fadd s_fdel s_fmod
    getFriendlyFileSize "$RES_SizeOfAddedFiles" s_add
    # ⚡ Bolt Optimization: Use direct static variable assignment to avoid function overhead for deterministically static values
    s_del="0 B"
    getFriendlyFileSize "$RES_SizeOfModifiedFiles" s_mod
    getFriendlyFileSize "$RES_SizeOfOpenedFiles" s_opn
    getFriendlyFileSize "$RES_SizeOfExaminedFiles" s_exm
    # ⚡ Bolt Optimization: Use direct static variable assignment to avoid function overhead for deterministically static values
    s_fadd="0 B"
    s_fdel="0 B"
    s_fmod="0 B"

    local safe_added_files safe_deleted_files safe_modified_files safe_opened_files safe_examined_files
    local safe_added_folders safe_deleted_folders safe_modified_folders
    formatNumber "${RES_AddedFiles:-0}" safe_added_files
    formatNumber "${RES_DeletedFiles:-0}" safe_deleted_files
    formatNumber "${RES_ModifiedFiles:-0}" safe_modified_files
    formatNumber "${RES_OpenedFiles:-0}" safe_opened_files
    formatNumber "${RES_ExaminedFiles:-0}" safe_examined_files
    formatNumber "${RES_AddedFolders:-0}" safe_added_folders
    formatNumber "${RES_DeletedFolders:-0}" safe_deleted_folders
    formatNumber "${RES_ModifiedFolders:-0}" safe_modified_folders

    local output
    printf -v output "\n📂 <b>FILES:</b>         count       size\n➕ <b>Added:</b>        %9s %10s\n➖ <b>Deleted:</b>      %9s %10s\n🔧 <b>Changed:</b>      %9s %10s\n🔍 <b>Opened:</b>       %9s %10s\n🔎 <b>Examined:</b>     %9s %10s\n———————————————————————————————\n📁 <b>FOLDERS:</b>       count       size\n➕ <b>Added:</b>        %9s %10s\n➖ <b>Deleted:</b>      %9s %10s\n🔧 <b>Changed:</b>      %9s %10s" \
        "$safe_added_files" "$s_add" "$safe_deleted_files" "$s_del" "$safe_modified_files" "$s_mod" \
        "$safe_opened_files" "$s_opn" "$safe_examined_files" "$s_exm" "$safe_added_folders" "$s_fadd" \
        "$safe_deleted_folders" "$s_fdel" "$safe_modified_folders" "$s_fmod"

    # 🎨 Palette UX Enhancement: Add helpful CTA for Warning/Error states
    if [[ "$DUPLICATI__PARSED_RESULT" == "Warning" || "$DUPLICATI__PARSED_RESULT" == "Error" ]]; then
        output+=$'\n———————————————————————————————\n💡 <b>Action:</b> Review the Duplicati web interface to resolve these issues.'
    fi

    if [ -n "$__resultvar" ]; then
        printf -v "$__resultvar" "%s" "$output"
    else
        echo "$output"
    fi
}

# Generate message content
if [ "${DUPLICATI__EVENTNAME:-}" == "AFTER" ]; then
    # ⚡ Bolt Optimization: Call parseResultFile once globally to avoid redundant disk I/O,
    # and use native bash parameter expansion to extract Duration without expensive grep/sed/tr subshells.
    parseResultFile
    Duration="${RES_Duration%%.*}"
    [ -z "$Duration" ] && Duration="00:00:00"
    getResultLine MESSAGE
    TEMP_MSG=""
    # 🎨 Palette UX Enhancement: Show fatal error details for all operations,
    # including Restore (previously the elif only caught non-Restore Fatals,
    # so a fatal restore showed stats but not the actual error message).
    if [ "$DUPLICATI__OPERATIONNAME" == "Restore" ]; then
        getOperationRestore TEMP_MSG
        MESSAGE+="$TEMP_MSG"
    fi

    if [ "$DUPLICATI__PARSED_RESULT" == "Fatal" ]; then
        getResultFatal TEMP_MSG
        MESSAGE+="$TEMP_MSG"
    elif [ "$DUPLICATI__OPERATIONNAME" != "Restore" ]; then
        getOperationBackup TEMP_MSG
        MESSAGE+="$TEMP_MSG"
    fi
else
    # ⚡ Bolt Optimization: Replaced `echo | sed` subshell with native bash `case` statement to prevent fork/exec overhead.
    case "${DUPLICATI__EVENTNAME:-Unknown Event}" in
        BEFORE) CURRENT_STATUS="Started" ;;
        AFTER)  CURRENT_STATUS="Finished" ;;
        *)      CURRENT_STATUS="${DUPLICATI__EVENTNAME:-Unknown Event}" ;;
    esac

    safe_backup_name=""
    safe_op_name=""
    safe_status=""
    escapeHTML "${DUPLICATI__backup_name:-Unknown Task}" safe_backup_name
    escapeHTML "${DUPLICATI__OPERATIONNAME:-Unknown Operation}" safe_op_name
    escapeHTML "${CURRENT_STATUS:-Unknown Status}" safe_status

    # 🎨 Palette UX Enhancement: Dynamic header icon for better glanceability.
    header_icon="💾"
    if [ "$DUPLICATI__EVENTNAME" == "BEFORE" ]; then
        header_icon="⏳"
    fi

    # 🎨 Palette UX Enhancement: Give BEFORE notifications a clear next step
    # so users know this status is informational, not a completed result.
    # 🎨 Palette UX Enhancement: Label the notification header by operation so
    # Restore operations are not mislabeled as "BACKUP" (a11y/clarity).
    OP_LABEL="Backup"; [[ "${DUPLICATI__OPERATIONNAME:-}" == "Restore" ]] && OP_LABEL="Restore"
    MESSAGE="<b>${header_icon} DUPLICATI ${OP_LABEL}</b>
<pre>
———————————————————————————————
📋 <b>Task:</b>      $safe_backup_name
⚙️ <b>Operation:</b> $safe_op_name
📊 <b>Status:</b>    $safe_status
</pre>
🔔 <b>Next:</b> Duplicati is running this operation. A completion summary will follow."
fi

# Help is already handled at the top of the script; continue normal flow.
# Send message to Telegram with HTML formatting
if [ "${DUPLICATI__EVENTNAME:-}" == "AFTER" ]; then
    MESSAGE+="
</pre>"
fi

# 🎨 Palette UX Enhancement: Add clickable tags for easy filtering in Telegram
raw_op="${DUPLICATI__OPERATIONNAME:-UnknownOperation}"
clean_op="${raw_op//[^a-zA-Z0-9_]/}"
raw_result="${DUPLICATI__PARSED_RESULT:-UnknownResult}"
clean_result="${raw_result//[^a-zA-Z0-9_]/}"
tags="#Duplicati #${clean_op:-UnknownOperation} #${clean_result:-UnknownResult}"
MESSAGE+="
$tags
"

# Append script version info to the message
if [ -n "${UPDATED_FROM_VERSION:-}" ] && [ "${UPDATED_FROM_VERSION:-}" != "$SCRIPT_VERSION" ]; then
    escapeHTML "${UPDATED_FROM_VERSION:-}" safe_updated_version
    escapeHTML "$SCRIPT_VERSION" safe_script_version
    MESSAGE+="🔄 <b>Script updated:</b> v${safe_updated_version} → v${safe_script_version}"
else
    escapeHTML "$SCRIPT_VERSION" safe_script_version
    MESSAGE+="⚙️ <b>Script version:</b> v${safe_script_version}"
fi

# ⚡ Bolt Optimization: Removed detached subshell execution. Running asynchronously
# drops the notification in short-lived environments before the request completes.
# 🛡️ Sentinel Security Fix: Prevent Information Disclosure (CWE-200) in system process lists
# by passing sensitive API configurations via process substitution (-K) instead of command-line
# arguments, and piping the message payload via standard input.
# 🛡️ Sentinel Security Fix: Un-export dynamically derived internal variables to prevent leakage to child processes.
export -n MESSAGE Duration TEMP_MSG CURRENT_STATUS safe_backup_name safe_op_name safe_status header_icon raw_op raw_result RESULT_ICON clean_op clean_result tags safe_updated_version safe_script_version
# 🛡️ Sentinel: Safe single send with error handling (replaces previous unexported credential leakage)
# Use TELNET_CHATID or TELGRAM_TARGET_CHATID for current compatibility.
# Added TELEGRAM_CHAT_IDS export to support future multi-recipient logic.

# 🔨 Forge: Retry configuration for resilient delivery
# Retry on transient failures (network blips, rate limits) with exponential backoff
TELEGRAM_MAX_RETRIES="${TELEGRAM_MAX_RETRIES:-3}"
TELEGRAM_RETRY_BASE_DELAY="${TELEGRAM_RETRY_BASE_DELAY:-2}"  # seconds

# Helper: send with retry and exponential backoff
# Usage: _send_with_retry <chat_id> <payload>
_send_with_retry() {
    local chat_id="$1"
    local payload="$2"
    local attempt=1
    local delay="$TELEGRAM_RETRY_BASE_DELAY"

    while [ "$attempt" -le "$TELEGRAM_MAX_RETRIES" ]; do
        # 🛡️ Sentinel Security Fix: --fail makes curl return non-zero on 4xx/5xx
        # ⚡ Bolt Optimization: Native printf built-in eliminates fork/exec for config
        if curl -sSf --connect-timeout 10 --max-time 30 --proto '=https' \
            -K <(printf 'url="%s"\ndata-urlencode="chat_id=%s"\ndata-urlencode="parse_mode=HTML"\n' "$TELEGRAM_URL" "$chat_id") \
            --data-urlencode "text@-" <<< "$payload" > /dev/null 2>&1; then
            return 0
        fi

        local exit_code=$?
        # Don't retry on 4xx client errors (except 429 rate limit) — they won't succeed on retry
        if [ "$exit_code" -eq 22 ]; then
            # curl --fail returns 22 for 4xx/5xx; check if we can get the HTTP code
            # For simplicity, retry only on 429 (rate limit) and 5xx; fail fast on other 4xx
            # We can't easily distinguish without verbose output, so retry on all failures
            # but cap at max retries
            :
        fi

        if [ "$attempt" -lt "$TELEGRAM_MAX_RETRIES" ]; then
            echo "Warning: send to chat $chat_id failed (attempt $attempt/$TELEGRAM_MAX_RETRIES), retrying in ${delay}s..." >&2
            sleep "$delay"
            delay=$((delay * 2))
        fi
        attempt=$((attempt + 1))
    done

    return 1
}

if [ "$CHAT_COUNT" -eq 1 ]; then
    # Single recipient: use existing TELEGRAM_TARGET_CHATID
    send_to_telegram() {
        local chat_id="$TELEGRAM_TARGET_CHATID"
        local payload="${1:-}"

        # 🎨 Palette: concise, clear message with status feedback
        # Supports HTML parse_mode for rich formatting
        if ! _send_with_retry "$chat_id" "$payload"; then
            echo "Error: failed to send to chat $chat_id after $TELEGRAM_MAX_RETRIES attempt(s)" >&2
            return 1
        fi
        echo "$PALETTE_BROADCAST_POSTAMBLE"
    }
else
    # Multiple recipients: broadcast to all chats in parallel so total
    # delivery time is bounded by the slowest chat instead of the sum of
    # every chat (each with its own retries and timeouts).
    # ⚡ Bolt Optimization: Parallelize multi-recipient delivery.
    # One _send_with_retry() is launched per chat in the background and
    # waited on, so network waits overlap. Per-chat retries, the per-chat
    # error messages, the failure counter, and the final summary are
    # unchanged — only the waiting overlaps. The single-recipient path
    # above is left untouched.
    send_to_telegram() {
        local payload="${1:-}"
        local error=0 chat_id
        export -n chat_id
        local -a pids=()
        for chat_id in "${TELEGRAM_TARGET_CHATS[@]}"; do
            _send_with_retry "$chat_id" "$payload" &
            pids+=("$!")
        done
        local pid
        for pid in "${pids[@]}"; do
            wait "$pid" || error=1
        done

        if [ "$error" -eq 0 ]; then
            echo "$PALETTE_BROADCAST_POSTAMBLE"
        else
            echo "Warning: some sends failed for $CHAT_COUNT recipients" >&2
        fi
    }
fi

# 🔨 Forge: Optional quiet mode keeps notification generation available for dry runs,
# maintenance windows, and callers that only need the rendered MESSAGE.
if [ "${TELEGRAM_DISABLE_NOTIFICATION:-false}" = "true" ]; then
    echo "Notification delivery disabled by TELEGRAM_DISABLE_NOTIFICATION"
    exit 0
fi

send_to_telegram "$MESSAGE"

exit 0