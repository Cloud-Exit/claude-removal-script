#!/bin/bash
# Claude local cleanup for macOS (Bash 3.2+) and Linux. Run as your own user.
# No network requests, package changes, Claude execution, sudo or process kills.
# bash claude-cleanup.sh [--check]      -> read-only inventory and purge preview
# bash claude-cleanup.sh --uninstall    -> confirm permanent local purge (--purge is equivalent)
# Add --project DIR to either command to include that project's .claude and .mcp.json.
# bash claude-cleanup.sh --quarantine   -> approve EACH reversible move at a terminal
# Close apps, editors, and background sessions before uninstalling or moving data.
# Restore with apps closed: move an item from the private holding folder back
# to the same path under your home. Never merge with newly created state.
# The holding folder can contain tokens and chats. Keep it private, and remove
# it manually after reviewing your backups and revoking unused credentials.
set -u
usage() {
  printf 'Usage: %s [--check | --uninstall | --purge] [--project DIR]\n' "${0##*/}"
  printf '       %s --quarantine\n' "${0##*/}"
  echo 'Default: preview only. --uninstall and --purge permanently remove local Claude data.'
  echo 'Optional --project DIR includes its .claude directory and potentially shared .mcp.json.'
}
case "${1-}" in
  ''|--check) mode=check ;;
  --uninstall|--purge) mode=purge ;;
  --quarantine) mode=move ;;
  --help|-h) usage; exit 0 ;;
  *) usage >&2; exit 2 ;;
esac
if [ "$#" -gt 0 ]; then shift; fi
project=''
if [ "$#" -ne 0 ]; then
  if [ "$mode" = move ] || [ "$#" -ne 2 ] || [ "$1" != --project ] || [ -z "$2" ]; then
    usage >&2; exit 2
  fi
  project=$2
fi
if [ "$EUID" -eq 0 ] || [ -n "${SUDO_USER-}" ]; then
  echo 'Run without sudo, from your own account.' >&2; exit 2
fi
if [ -z "${HOME-}" ] || [ "${HOME#/}" = "$HOME" ] || [ ! -d "$HOME" ]; then
  echo 'Cannot identify a home directory.' >&2; exit 2
fi
if [ "$mode" != check ] && { [ ! -t 0 ] || [ ! -t 1 ]; }; then
  echo 'Uninstall and quarantine require an interactive terminal.' >&2; exit 2
fi
# Look up the executable by name only, without invoking it.
cli=$(type -P claude 2>/dev/null || :)
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
unset CDPATH GLOBIGNORE
umask 077
shopt -s nullglob
os=$(uname -s)
case "$os" in Darwin|Linux) ;; *) echo 'Only macOS and Linux are supported.'; exit 2 ;; esac
if [ -n "$project" ]; then
  project=$(cd -P -- "$project" && pwd -P) || exit 2
fi
cd -P -- "$HOME" || exit 2
base=$PWD
[ "$base" != / ] || exit 2
if [ -n "$project" ] && [[ "$project" != "$base/"* ]]; then
  echo 'Choose a project directory inside your home.' >&2; exit 2
fi
if [ "$os" = Darwin ]; then desktop='Library/Application Support/Claude'; else desktop='.config/Claude'; fi
hold=''
moved=0
exists() { [ -e "$1" ] || [ -L "$1" ]; }
show() { printf '  Review  %q\n' "$1"; }
# Use executable names only. Older node-based CLI sessions may not match.
check_processes() {
  local procs pids
  procs=$(ps -ax -o uid= -o pid= -o comm=) || { echo 'Process check failed.' >&2; exit 2; }
  pids=$(printf '%s\n' "$procs" | awk -v uid="$EUID" -v self="$$" '
    $1 == uid && $2 != self { pid=$2; sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "");
      sub(/^.*\//, ""); if (tolower($0) ~ /^claude([ ._-]|$)/) print pid }') || exit 2
  if [ -n "$pids" ]; then
    printf '  Possible Claude processes (PID): %s\n' "$pids"
    if [ "$mode" = purge ]; then
      echo '  Save your work and close Claude before uninstalling. Nothing removed.' >&2
      exit 1
    fi
    echo '  Close them and save any active work first. Switching to check only.'
    mode=check
  elif [ "${1-}" != quiet ]; then
    echo '  No matching process names. Check IDEs and node-based sessions separately.'
  fi
}
native_launcher() {
  local target
  [ -L .local/bin/claude ] || return 1
  target=$(readlink .local/bin/claude) || return 1
  case "${target%/*}" in
    "$HOME"/.local/share/claude/versions|"$base"/.local/share/claude/versions|../share/claude/versions) ;;
    *) return 1 ;;
  esac
  [[ ${target##*/} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
}
# Accept the version directory even if the launcher has already been removed.
native_versions() (
  local path
  shopt -s dotglob
  for path in .local/share/claude/*; do
    [ "$path" = .local/share/claude/versions ] && [ -d "$path" ] && [ ! -L "$path" ] || return 1
  done
  for path in .local/share/claude/versions/*; do
    [ -f "$path" ] && [ ! -L "$path" ] && [[ ${path##*/} =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  done
)
# Never edit a shared ignore file or delete other rules.
only_claude_rule() {
  printf '%s\n' '**/.claude/settings.local.json' | cmp -s - "$1"
}
safe_target() {
  local path=$1 kind=$2 parent marker
  parent=${path%/*}
  [ -w "$parent" ] && [ -x "$parent" ] || return 1
  while [ -n "$parent" ] && [ "$parent" != "$base" ]; do
    [ ! -L "$parent" ] || return 1
    parent=${parent%/*}
  done
  if [ "$kind" = launcher ]; then native_launcher; return $?; fi
  [ -O "$path" ] && [ ! -L "$path" ] || return 1
  case "$kind" in
    file) [ -f "$path" ]; return $? ;;
    ignore) [ -f "$path" ] && only_claude_rule "$path"; return $? ;;
    versions) native_versions || return 1 ;;
    dir) ;;
    *) return 1 ;;
  esac
  [ -d "$path" ] && [ -r "$path" ] && [ -x "$path" ] && [ -w "$path" ] || return 1
  # Reject repositories and directories we cannot empty before removing the launcher.
  marker=$(find "$path" -xdev \( -name .git -o -name .hg -o -name .svn -o -name worktrees \
    -o \( -type d \( ! -user "$EUID" -o ! -perm -0700 \) \) \) \
    -print -prune 2>/dev/null) || return 1
  [ -z "$marker" ]
}
identity() {
  if [ "$os" = Linux ]; then stat -c '%d:%i' "$1"; else stat -f '%d:%i' "$1"; fi
}
add_target() {
  local path=$1 kind=$2 id
  exists "$path" || return 0
  if ! safe_target "$path" "$kind" || ! id=$(identity "$path"); then
    printf '  Blocked  %q (check ownership, permissions, links, contents or worktrees)\n' "$path" >&2
    blocked=1
    return
  fi
  printf '  Delete   %q\n' "$path"
  paths[count]=$path
  kinds[count]=$kind
  ids[count]=$id
  count=$((count+1))
}
plan_purge() {
  local path account_home
  count=0
  blocked=0
  echo 'Local purge preview. Includes the native CLI, chat history, settings, credentials, skills, backups and Desktop data.'
  # https://code.claude.com/docs/en/setup#uninstall-claude-code
  add_target "$base/.local/bin/claude" launcher
  add_target "$base/.local/share/claude" versions
  add_target "$base/.claude" dir
  add_target "$base/.claude.json" file
  for path in .claude.json.backup .claude.json.backup.*; do
    [[ "$path" =~ ^\.claude\.json\.backup(\.[0-9]+)?$ ]] && add_target "$base/$path" file
  done
  add_target "$base/.cache/claude" dir
  add_target "$base/.local/state/claude" dir
  add_target "$base/$desktop" dir
  if [ "$os" = Linux ]; then
    add_target "$base/.local/share/applications/claude-code-url-handler.desktop" file
    add_target "$base/.config/autostart/claude-desktop.desktop" file
    add_target "$base/.cache/Claude" dir
    # A test or alternate HOME must never touch the account's real temporary files.
    account_home=$(awk -F: -v uid="$EUID" '$3==uid {print $6; exit}' /etc/passwd)
    if [ "$account_home" = "$base" ]; then add_target "/tmp/claude-$EUID" dir; fi
  else
    add_target "$base/Library/Caches/Claude" dir
    add_target "$base/Library/Caches/com.anthropic.claudefordesktop" dir
    add_target "$base/Library/Logs/Claude" dir
    add_target "$base/Library/Preferences/com.anthropic.claudefordesktop.plist" file
  fi
  if [ -f .config/git/ignore ] && [ ! -L .config/git/ignore ] && only_claude_rule .config/git/ignore; then
    echo '  Git ignore file contains only the Claude settings rule.'
    add_target "$base/.config/git/ignore" ignore
  fi
  if [ -n "$project" ]; then
    echo '  Project selected. Its .mcp.json may be shared with other tools.'
    add_target "$project/.claude" dir
    add_target "$project/.mcp.json" file
  else
    echo '  Project files are excluded. Add --project DIR to include one project.'
  fi
  echo '  No changes to cloud data, server tokens, OS keyrings, browser data or system packages.'
  if [ -n "${CLAUDE_CONFIG_DIR-}" ]; then echo '  Custom CLAUDE_CONFIG_DIR detected. Only default paths are included.'; fi
  if [ "$blocked" -ne 0 ]; then
    echo 'Resolve blocked paths before purging. Nothing removed.' >&2
    return 1
  fi
  if [ "$count" -eq 0 ]; then echo 'No local Claude files found at these paths.'; fi
}
run_purge() {
  local reply i path
  plan_purge || return 1
  [ "$count" -gt 0 ] || return 0
  printf 'Permanently delete the %d listed paths and all their contents? Type PURGE [default no] ' "$count"
  if ! IFS= read -r reply || [ "$reply" != PURGE ]; then
    echo 'Cancelled. Nothing removed.'
    return 0
  fi
  check_processes quiet
  # Revalidate the whole preview before making the first change.
  for ((i=0; i<count; i++)); do
    path=${paths[i]}
    if ! safe_target "$path" "${kinds[i]}" || [ "$(identity "$path")" != "${ids[i]}" ]; then
      printf 'Path changed or unsafe: %q. Nothing removed.\n' "$path" >&2
      return 1
    fi
  done
  for ((i=0; i<count; i++)); do
    path=${paths[i]}
    case "${kinds[i]}" in
      dir|versions)
        if [ "$os" = Linux ]; then rm -rf --one-file-system -- "$path"; else rm -rf -- "$path"; fi ;;
      *) rm -f -- "$path" ;;
    esac
    if [ "$?" -ne 0 ] || exists "$path"; then
      printf 'Purge incomplete at %q. Run --check to review what remains.\n' "$path" >&2
      return 1
    fi
  done
  printf 'Deleted all %d listed local Claude paths.\n' "$count"
}
echo "Claude cleanup ($os)"
if [ -n "$cli" ]; then printf '  CLI on PATH: %q\n' "$cli"; else echo '  No claude executable on PATH.'; fi
check_processes
for p in /Applications/Claude.app Applications/Claude.app /opt/Claude /opt/claude-desktop \
         /usr/bin/claude /usr/bin/claude-desktop /usr/local/bin/claude /opt/homebrew/bin/claude \
         /opt/homebrew/Caskroom/claude-code* /usr/local/Caskroom/claude-code* \
         /etc/apt/sources.list.d/claude* /etc/yum.repos.d/claude*; do
  if exists "$p"; then printf '  Separate installation or repository to review: %q\n' "$p"; fi
done
if [ "$os" = Linux ] && command -v dpkg-query >/dev/null; then
  for package in claude-code claude-desktop; do
    if [ "$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null)" = 'install ok installed' ]; then
      printf '  System package installed. Remove separately with sudo apt remove %s\n' "$package"
    fi
  done
fi
echo
if [ "$mode" = purge ]; then
  run_purge
  exit $?
fi
echo 'Other items to review separately'
for p in .vscode*/extensions/anthropic.claude-code* .cursor/extensions/anthropic.claude-code* \
         .vscode-server/extensions/anthropic.claude-code* \
         Library/LaunchAgents/*[Cc]laude* Library/LaunchAgents/*anthropic* \
         /Library/Launch{Agents,Daemons}/*{anthropic,[Cc]laude}* \
         .config/autostart/*{[Cc]laude,anthropic}* .config/systemd/user/*{[Cc]laude,anthropic}* \
         /etc/systemd/system/*{[Cc]laude,anthropic}* \
         .config/{*,*/*}/NativeMessagingHosts/*{claude,anthropic}*.json \
         Library/Application\ Support/{*,*/*}/NativeMessagingHosts/*{claude,anthropic}*.json \
         .claude-hold.* .cache/claude-* .local/state/claude-*; do
  if exists "$p"; then show "$p"; fi
done
for p in .bashrc .bash_profile .profile .zshrc .zprofile .config/fish/config.fish; do
  if [ -f "$p" ] && [ ! -L "$p" ] && grep -Eiq 'anthropic|claude' "$p"; then
    printf '  Possible shell reference in %s (inspect locally)\n' "$p"
  fi
done
for name in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CONFIG_DIR XDG_CONFIG_HOME XDG_DATA_HOME; do
  if [ -n "${!name-}" ]; then printf '  Variable set: %s (value hidden)\n' "$name"; fi
done
echo '  Inspect custom paths, browser extensions, site data and IDE plugins separately.'
if [ "$os" = Darwin ]; then echo '  Also review Login Items and Keychain Access for Claude.'; fi
echo
if [ "$mode" = check ]; then
  plan_purge || exit 1
  echo 'Read only. Use --uninstall for a permanent purge or --quarantine for reversible moves.'
  exit 0
fi
echo 'Each yes moves one item to a new private folder inside your home.'
echo 'Only continue after saving work and uninstalling any apps or extensions.'
# Only fixed relative paths below are candidates. Skip symlinked parents,
# Git worktrees and repositories, unexpected file types and unreadable trees.
offer() {
  local rel=$1 kind=$2 note=$3 parent marker reply
  exists "$rel" || return 0
  printf '\n  ~/%s\n  %s\n' "$rel" "$note"
  parent=$rel
  while [[ "$parent" = */* ]]; do
    parent=${parent%/*}
    if [ -L "$parent" ]; then echo '  Skipped: symlinked parent.'; return 0; fi
  done
  if [ "$kind" = launcher ]; then
    if [ ! -L "$rel" ]; then echo '  Review manually: standalone binary or package manager.'; return 0; fi
    native_launcher || { echo '  Review manually: link may belong to a package manager.'; return 0; }
  elif [ -L "$rel" ]; then echo '  Skipped: symlink.'; return 0
  elif [ "$kind" = file ]; then
    if [ ! -f "$rel" ]; then echo '  Skipped: unexpected type.'; return 0; fi
  elif [ ! -d "$rel" ]; then echo '  Skipped: unexpected type.'; return 0
  fi
  [ "$mode" = move ] || return 0
  if [ "$kind" = dir ]; then
    marker=$(find "$rel" \( -name .git -o -name .hg -o -name .svn -o -name worktrees \) -print -prune 2>/dev/null) || {
      echo '  Skipped: unable to inspect directory.'; return 0; }
    if [ -n "$marker" ]; then echo '  Skipped: possible repository or worktrees. Review manually.'; return 0; fi
  fi
  printf '  Move this item? Type yes to confirm [default no] '
  IFS= read -r reply || return 0
  [ "$reply" = yes ] || return 0
  if [ -z "$hold" ]; then
    hold=$(mktemp -d "$base/.claude-hold.XXXXXXXX") || exit 1
    printf '  Private folder: %q\n' "$hold"
  fi
  if [[ "$rel" = */* ]]; then mkdir -p "$hold/${rel%/*}" || exit 1; fi
  if exists "$hold/$rel"; then echo 'Destination exists. Stopped.'; exit 1; fi
  mv "$base/$rel" "$hold/$rel" || exit 1
  moved=$((moved+1))
  echo '  Moved.'
}
offer .local/bin/claude launcher 'Native CLI launcher symlink only.'
if [ -d .local/share/claude/versions ]; then
  offer .local/share/claude dir 'Native Claude Code version files. Skip for package-managed installs.'
elif exists .local/share/claude; then show .local/share/claude; fi
offer .claude dir 'ALL user CLI state, sessions, skills, credentials, hooks and settings. Skip if shared with other tools.'
if [ "$mode" = move ] && [ -d .claude ] && [ ! -L .claude ]; then
  echo '  If keeping ~/.claude, you can separately move these individual files.'
  offer .claude/.credentials.json file 'Claude Code local credentials. No server tokens are revoked.'
  offer .claude/history.jsonl file 'Local input history only. Session transcripts may also exist in ~/.claude/projects.'
fi
offer .claude.json file 'User configuration, including possible MCP settings and secrets.'
if [ -n "${CLAUDE_CONFIG_DIR-}" ]; then
  echo '  Custom CLAUDE_CONFIG_DIR detected. Only default locations were checked.'
fi
if exists "$desktop"; then
  echo '  Desktop data present. Only cache folders are offered. Check remaining files manually.'
  for entry in Cache 'Code Cache' GPUCache; do
    offer "$desktop/$entry" dir 'Desktop cache. A cache alone does not indicate a running process.'
  done
fi
echo
if [ "$moved" -gt 0 ]; then
  printf 'Moved %d item(s) to %q\n' "$moved" "$hold"
  echo 'Keep private. To restore, move each item back to the same relative path under your home.'
  echo 'Review before deletion. The folder still contains your data until you delete it.'
else
  echo 'No files moved.'
fi
echo 'This does not revoke tokens, remove server data or prove that tracking occurred.'
