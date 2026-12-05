# 💾 Duplicati Telegram Notifications

[![Bash](https://img.shields.io/badge/Language-Bash-4EAA25.svg)](https://www.gnu.org/software/bash/)
[![Duplicati](https://img.shields.io/badge/Backup-Duplicati-blue.svg)](https://www.duplicati.com/)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

An optimized shell script designed to integrate rich, beautiful, and aesthetic Telegram notifications into your **Duplicati** backup pipelines. It sends structured reports on backup status, files added/modified/deleted, size metrics, and detailed diagnostic logs in case of fatal errors.

---

## 🚀 Key Features

*   **Secure External Configuration**: Keeps sensitive data like your Bot Token and Chat ID safely isolated in an external file (`telegram_config.env`).
*   **Docker Ready**: Native fallback to global environment variables, allowing seamless integration inside Docker containers.
*   **Windows CRLF Safe**: Robust handling of carriage return line endings to prevent syntax errors when running cross-platform.
*   **Rich HTML Formatting**: Clean, styled notifications utilizing Telegram HTML format with status-specific icons (✅, ⚠️, ❌, 💥) for instant overview.
*   **Duration Tracking**: Displays the backup duration (⏱) directly in the notification.
*   **Auto-Update**: Automatically checks GitHub for newer versions on each run and updates itself (can be disabled via `AUTO_UPDATE="false"`).
*   **Version Awareness**: Every notification reports the running script version and, when the script has just auto-updated, shows the exact version transition (e.g. `v1.0.1 → v1.0.2`).
*   **Resilient Delivery**: Automatic retry with exponential backoff for transient network failures and Telegram rate limits (configurable via `TELEGRAM_MAX_RETRIES` and `TELEGRAM_RETRY_BASE_DELAY`).

---

## 🛠️ Setup & Configuration

### Installation Options

#### Option 1: Quick One-Liner (Recommended)
Download and install the script in a desired location:
```bash
# Choose your installation path (e.g., /usr/local/bin, /opt, or your project directory)
INSTALL_PATH="/usr/local/bin/notify_to_telegram.sh"

# Download the script to your chosen path
curl -sSL https://raw.githubusercontent.com/spupuz/duplicati-telegram-notifications/main/notify_to_telegram.sh -o "$INSTALL_PATH"

# Make it executable
chmod +x "$INSTALL_PATH"
```

The script will auto-update itself on each run by downloading from the GitHub release/tag specified in the script. The auto-update mechanism uses the `GITHUB_RELEASE_LATEST` and `GITHUB_RAW_BASE` URLs embedded in the script.

#### Option 2: Manual Download
1. Download the script directly:
   ```bash
   curl -sSL https://raw.githubusercontent.com/spupuz/duplicati-telegram-notifications/main/notify_to_telegram.sh -o notify_to_telegram.sh
   ```
2. Make it executable:
   ```bash
   chmod +x notify_to_telegram.sh
   ```
3. Move it to your preferred location (optional):
   ```bash
   mv notify_to_telegram.sh /usr/local/bin/notify_to_telegram.sh
   ```

### Auto-Update Mechanism
The script automatically checks GitHub for newer versions on each run:
- **Preferred**: Queries the official GitHub "latest release" via the API (`releases/latest`) and downloads the script from that release tag
- **Fallback**: If the API is unavailable (rate limit, network error, or no release published yet), it falls back to reading `version.txt` on the `main` branch
- **Cached**: The result is cached for 24 hours to avoid a blocking network request on every run

To disable auto-update, set `AUTO_UPDATE="false"` in your `telegram_config.env` file, or use the legacy `SKIP_UPDATE=1` environment variable.

### 2. Configure Credentials
1. Copy the example configuration template:
   ```bash
   cp telegram_config.env.example telegram_config.env
   ```
2. Open `telegram_config.env` and enter your specific Telegram Token and Chat ID:
   ```env
   TELEGRAM_TOKEN="YOUR_TELEGRAM_BOT_TOKEN"
   TELEGRAM_CHATID="YOUR_TELEGRAM_CHAT_ID"
   ```

*Note: `telegram_config.env` is pre-configured in `.gitignore` to prevent any accidental leaks to your remote git repositories.*

---

## ⚙️ Integrating with Duplicati

Configure the script to run before or after your backup operations directly via the Duplicati UI (Advanced Options) or using CLI arguments:

*   **After backups**:
    `--run-script-after = /path/to/notify_to_telegram.sh`
*   **Before backups**:
    `--run-script-before = /path/to/notify_to_telegram.sh`

---

## 🔄 Auto-Update

The script automatically checks GitHub for the latest **release** (tagged `vX.Y.Z`) at each run. If a newer version is found, it downloads and replaces itself transparently before executing. When the script updates itself, the notification reports the version transition (e.g. `🔄 Script updated: v1.0.1 → v1.0.2`); otherwise it shows the current version (e.g. `⚙️ Script version: v1.0.2`).

The version check is a **hybrid strategy**:
1. It first queries the official GitHub **latest release** via the API (`releases/latest`) and downloads the script from that release tag.
2. If the API is unavailable (rate limit, network error, or no release published yet), it falls back to reading `version.txt` on the `main` branch.

The check result is cached for 24 hours to avoid a blocking network request on every run.

### Enable / disable auto-update

Auto-update is **enabled by default**. To disable it, set `AUTO_UPDATE="false"` in your `telegram_config.env`:

```env
AUTO_UPDATE="false"
```

The legacy `SKIP_UPDATE` environment variable is still supported and also disables the check:

```bash
SKIP_UPDATE=1 ./notify_to_telegram.sh
```

Or export it in your environment / `telegram_config.env`:

```env
SKIP_UPDATE=1
```

### Validate without sending

Set `TELEGRAM_DISABLE_NOTIFICATION="true"` to build and validate the notification without making a Telegram API request. This is useful for deployment checks and test environments.

```env
TELEGRAM_DISABLE_NOTIFICATION="true"
```

---

## 📦 Changelog

### v1.17.3
- 🛡️ **Sentinel**: [CRITICAL] Fix early variable leakage — inherited `DUPLICATI__*` and iterator variables are un-exported before child processes spawn, preventing secret exposure via `/proc/<pid>/environ`.

### v1.17.2
- ⚡ **Bolt**: Optimize format validation with native bash globbing (`[[ ]]` / `extglob`) instead of regex subshells.
- 🛡️ **Sentinel**: Fix late un-export of variables to keep credentials confined to the script's shell environment.
- Merge PRs #163, #164

### v1.17.1
- ⚡ **Bolt**: Optimize `getFriendlyFileSize` performance — native bash arithmetic replaces `awk` subshells.
- Merge PRs #156–#159

### v1.17.0
- 🛡️ **Sentinel**: [HIGH] Fix early exposure of inherited variables — `TELEGRAM_TOKEN`/`TELEGRAM_CHATID` un-exported before any child process runs.
- ⚡ **Bolt**: Optimize `getFriendlyFileSize` with native bash constructs.
- Merge PRs #157–#161

### v1.15.5
- **Ignore local agent skills**: add `.agents/` to `.gitignore` (same as `.opencode/` and `.kilo/`). Local `SKILL.md` files stay untracked; no code or version-logic changes.

### v1.2.0
- **Auto-update now checks GitHub releases**: the script prefers the official latest GitHub release (tagged `vX.Y.Z`) via the API, falling back to `version.txt` on the `main` branch if the API is unavailable. The script is downloaded from the corresponding release tag.
- Fixed a version-sync bug where `SCRIPT_VERSION` in the script was left stale, silently breaking self-update (the downloaded file was identical so it was never replaced).

---

## ☕ Support

If this project has been useful to you, consider buying me a coffee to support its development:

[![Buy me a coffee](https://img.shields.io/badge/Buy%20me%20a%20coffee-FFDD00?style=for-the-badge&logo=buymeacoffee&logoColor=black)](https://www.buymeacoffee.com/spupuz)

---

## 📄 License

This project is open source and available under the **MIT License**. See the [LICENSE](LICENSE) file for the full text.

---

## ⚖️ Disclaimer (AS IS)

> [!WARNING]
> **RELEASED "AS IS"**
> 
> This software is provided **"as is"**, without warranty of any kind, express or implied, including but not limited to the warranties of merchantability, fitness for a particular purpose, and non-infringement.
> 
> In no event shall the authors or copyright holders be liable for any claim, damages, or other liability, whether in an action of contract, tort, or otherwise, arising from, out of, or in connection with the software or the use or other dealings in the software.
