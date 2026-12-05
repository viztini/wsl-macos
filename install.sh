#!/usr/bin/env bash

set -euo pipefail

readonly VERSION="1.4.0"
readonly REPO="viztini/wsl-macos"
readonly OMZ_INSTALL_URL="https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh"
readonly CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/wsl-macos"
readonly ZSHRC="$HOME/.zshrc"
readonly BLOCK_BEGIN="# >>> wsl-macos >>>"
readonly BLOCK_END="# <<< wsl-macos <<<"
readonly MAC_LINK="/Users"
readonly MAC_VERSION="${WSL_MACOS_VERSION:-27.0}"
readonly MAC_BUILD="${WSL_MACOS_BUILD:-26A300}"
readonly MAC_CODENAME="${WSL_MACOS_CODENAME-Golden Gate}"
readonly OS_NAME="${WSL_MACOS_OS_NAME:-macOS $MAC_VERSION${MAC_CODENAME:+ $MAC_CODENAME}}"
readonly MAC_HOST="${WSL_MACOS_HOSTNAME:-Mac}"
# Empty (the default) means: detect desktop vs laptop and pick the model name.
readonly MAC_MODEL="${WSL_MACOS_MODEL:-}"
readonly MAC_KERNEL="${WSL_MACOS_KERNEL:-Darwin 26.0.0}"
readonly FETCH_MARK="managed by wsl-macos"
readonly HOME_LINK_DIRS=(Desktop Documents Downloads Pictures Music Videos)
readonly BIN_DIR="$CONFIG_DIR/bin"
readonly HOSTINFO="$CONFIG_DIR/hostinfo.sh"

DRY_RUN=0
DO_SYMLINK=1
DO_ZSH=1
DO_OMZ=1
DO_CHSH=1
DO_ALIASES=1
DO_HOME_LINKS=0
DO_FETCH=1
DO_EXTRAS=1

WIN_USER=""
USERS_DIR=""

# ---------------------------------------------------------------- output ----

if [[ -t 1 ]]; then
  C_BOLD=$'\e[1m'; C_GREEN=$'\e[32m'; C_YELLOW=$'\e[33m'; C_RED=$'\e[31m'; C_OFF=$'\e[0m'
else
  C_BOLD=""; C_GREEN=""; C_YELLOW=""; C_RED=""; C_OFF=""
fi

log()  { printf '%s==>%s %s\n' "$C_BOLD" "$C_OFF" "$*"; }
ok()   { printf '%s  ok%s   %s\n' "$C_GREEN" "$C_OFF" "$*"; }
warn() { printf '%s warn%s  %s\n' "$C_YELLOW" "$C_OFF" "$*" >&2; }
die()  { printf '%s error%s %s\n' "$C_RED" "$C_OFF" "$*" >&2; exit 1; }

# Run a command, or just print it in --dry-run mode.
run() {
  if ((DRY_RUN)); then
    printf '  dry-run: %s\n' "$*"
  else
    "$@"
  fi
}

usage() {
  cat <<'EOF'
Usage: install.sh [options]

  --dry-run        Print what would change; modify nothing
  --no-symlink     Skip the /Users -> /mnt/c/Users symlink
  --no-zsh         Skip installing zsh, git and curl via apt
  --no-omz         Skip oh-my-zsh
  --no-chsh        Do not change the default login shell
  --no-aliases     Skip the managed block in ~/.zshrc
  --no-fetch       Skip neofetch/fastfetch install and their macOS configs
  --no-extras      Skip the prompt, sw_vers, say, system_profiler, sysctl,
                   scutil and /Volumes extras
  --home-links     Also link ~/Desktop, ~/Documents, ~/Downloads, ... to the
                   Windows profile folders (only where nothing exists yet)
  -v, --version    Print version
  -h, --help       Show this help

Environment:
  WSL_MACOS_WIN_USER          Override Windows username detection
  WSL_MACOS_USERS_DIR         Override the symlink target (default: C:\Users)
  WSL_MACOS_VERSION           macOS version for sw_vers and neofetch/fastfetch
                              (default: 27.0)
  WSL_MACOS_CODENAME          Release name after the version (default: Golden
                              Gate; set it empty for none)
  WSL_MACOS_BUILD             Build printed by sw_vers (default: 26A300)
  WSL_MACOS_OS_NAME           OS line text (default: "macOS <version> <codename>")
  WSL_MACOS_HOSTNAME          Host shown in the prompt and fetch title (default: Mac)
  WSL_MACOS_MODEL             Force the Host line (default: detected, "Mac Studio"
                              on a desktop, "MacBook Pro" on a laptop)
  WSL_MACOS_RAM_GB            Force the installed RAM in GB (default: detected)
  WSL_MACOS_KERNEL            Kernel line in neofetch/fastfetch (default: Darwin 26.0.0)
  WSL_MACOS_SKIP_WSL_CHECK=1  Run outside WSL (CI/testing)
EOF
}

parse_args() {
  while (($#)); do
    case "$1" in
      --dry-run)     DRY_RUN=1 ;;
      --no-symlink)  DO_SYMLINK=0 ;;
      --no-zsh)      DO_ZSH=0 ;;
      --no-omz)      DO_OMZ=0 ;;
      --no-chsh)     DO_CHSH=0 ;;
      --no-aliases)  DO_ALIASES=0 ;;
      --no-fetch)    DO_FETCH=0 ;;
      --no-extras)   DO_EXTRAS=0 ;;
      --home-links)  DO_HOME_LINKS=1 ;;
      -v|--version)  echo "wsl-macos $VERSION"; exit 0 ;;
      -h|--help)     usage; exit 0 ;;
      *)             usage >&2; die "Unknown option: $1" ;;
    esac
    shift
  done
}

# ------------------------------------------------- embedded runtime files ----

# POSIX sh helper installed to ~/.config/wsl-macos/. Prints the Windows
# username (the profile directory name, which is what appears under C:\Users).
# Uses %USERPROFILE% rather than %USERNAME% because the two can differ
# (Microsoft accounts often get a truncated profile folder).
helper_script() {
  cat <<'EOF'
#!/bin/sh
# Installed by wsl-macos. Safe to delete; it is recreated on re-install.
if [ -n "${WSL_MACOS_WIN_USER:-}" ]; then
  printf '%s\n' "$WSL_MACOS_WIN_USER"
  exit 0
fi
cmd=$(command -v cmd.exe 2>/dev/null || true)
if [ -z "$cmd" ] && [ -x /mnt/c/Windows/System32/cmd.exe ]; then
  cmd=/mnt/c/Windows/System32/cmd.exe
fi
[ -n "$cmd" ] || exit 1
profile=$(cd /mnt/c 2>/dev/null || cd /; "$cmd" /c 'echo %USERPROFILE%' 2>/dev/null </dev/null | tr -d '\r')
case $profile in
  ''|*%*) exit 1 ;;
esac
printf '%s\n' "${profile##*\\}"
EOF
}

# POSIX sh helper installed to ~/.config/wsl-macos/. Reports facts about the
# Windows PC (not the WSL VM) the way a Mac would. One PowerShell call answers
# everything: installed RAM, RAM in use, and the chassis type for desktop vs
# laptop. The model and installed RAM are cached; "memory" is always live.
hostinfo_script() {
  cat <<'EOF'
#!/bin/sh
# Installed by wsl-macos. Safe to delete; it is recreated on re-install.
#
#   hostinfo.sh model    "Mac Studio" on a desktop, "MacBook Pro" on a laptop
#   hostinfo.sh kind     desktop | laptop | unknown
#   hostinfo.sh ramgb    installed RAM in whole GB, e.g. 16
#   hostinfo.sh memsize  installed RAM in bytes (what `sysctl hw.memsize` prints)
#   hostinfo.sh memory   "7.6 GB / 16 GB" (used / installed, read live)
#   hostinfo.sh refresh  re-detect, rewrite the cache, print "<kind> <ramgb>"
#
# Overrides: WSL_MACOS_MODEL, WSL_MACOS_RAM_GB.
LC_ALL=C
export LC_ALL

dir="${XDG_CONFIG_HOME:-$HOME/.config}/wsl-macos"
cache="$dir/hardware"

live=0 kind= ramgb= used_kb=
c_kind= c_ramgb=

powershell_path() {
  command -v powershell.exe 2>/dev/null && return 0
  [ -x /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe ] &&
    echo /mnt/c/Windows/System32/WindowsPowerShell/v1.0/powershell.exe
}

# Installed RAM is reported slightly low (the GPU and firmware reserve some),
# so round up to a whole GB: 15.87 GiB -> 16.
gib_ceil() {
  awk -v b="$1" 'BEGIN { t = b / 1073741824; g = int(t); if (t - g > 0.01) g++; print g }'
}

# classify <chassis types, comma separated> <PCSystemType> <battery count>
# Chassis type is authoritative when it names a laptop or a desktop form factor
# (so a desktop with a UPS "battery" stays a desktop). Otherwise fall back to
# the PC type, then to whether a battery exists.
classify() {
  for t in $(printf '%s' "$1" | tr ',' ' '); do
    case $t in 8|9|10|11|14|30|31|32) echo laptop; return ;; esac
  done
  for t in $(printf '%s' "$1" | tr ',' ' '); do
    case $t in 3|4|5|6|7|13|15|16|23|24|34|35|36) echo desktop; return ;; esac
  done
  case ${2:-} in 2|8) echo laptop; return ;; esac
  if [ "${3:-0}" -gt 0 ] 2>/dev/null; then echo laptop; return; fi
  case ${2:-} in 1|3|4|5|7) echo desktop; return ;; esac
  if [ -n "$1" ]; then echo desktop; return; fi
  echo unknown
}

# Ask Windows. Sets live=1, kind, ramgb, used_kb on success.
query_host() {
  live=0 kind= ramgb= used_kb=
  ps=$(powershell_path)
  [ -n "$ps" ] || return 1
  out=$( (cd /mnt/c 2>/dev/null || cd /
    "$ps" -NoProfile -NonInteractive -Command '$c=Get-CimInstance Win32_ComputerSystem;$o=Get-CimInstance Win32_OperatingSystem;$t=(@(Get-CimInstance Win32_SystemEnclosure)|ForEach-Object{$_.ChassisTypes}) -join [char]44;$b=@(Get-CimInstance Win32_Battery).Count;@([int64]$c.TotalPhysicalMemory,[int64]$o.TotalVisibleMemorySize,[int64]$o.FreePhysicalMemory,[int]$c.PCSystemType,[int]$b,$t) -join [char]32' 2>/dev/null </dev/null) | tr -d '\r')
  # shellcheck disable=SC2086
  set -- $out
  [ $# -ge 5 ] || return 1
  case "$1$2$3$4$5" in *[!0-9]*) return 1 ;; esac
  [ "$1" -gt 0 ] || return 1
  ramgb=$(gib_ceil "$1")
  used_kb=$(($2 - $3))
  kind=$(classify "${6:-}" "$4" "$5")
  live=1
}

read_cache() {
  c_kind= c_ramgb=
  [ -r "$cache" ] || return 0
  c_kind=$(sed -n 's/^kind=//p' "$cache" | head -n 1)
  c_ramgb=$(sed -n 's/^ramgb=//p' "$cache" | head -n 1)
}

save_cache() {
  mkdir -p "$dir" 2>/dev/null || return 0
  {
    printf 'kind=%s\n' "$kind"
    [ -n "$ramgb" ] && printf 'ramgb=%s\n' "$ramgb"
  } > "$cache.$$" 2>/dev/null && mv -f "$cache.$$" "$cache" 2>/dev/null
  rm -f "$cache.$$" 2>/dev/null
  return 0
}

# No Windows to ask (bare Linux, CI): use the DMI chassis type or a battery.
kind_fallback() {
  chassis=$(cat /sys/class/dmi/id/chassis_type 2>/dev/null)
  bat=0
  for b in /sys/class/power_supply/BAT*; do [ -e "$b" ] && bat=1; done
  classify "$chassis" "" "$bat"
}

# The WSL VM's own numbers. Only used when Windows cannot be asked and nothing
# is cached; inside WSL these are capped below the PC's real RAM.
proc_memory() {
  tot=$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo 2>/dev/null)
  avail=$(awk '/^MemAvailable:/ { print $2 }' /proc/meminfo 2>/dev/null)
  [ -n "$tot" ] || return 1
  ramgb=$(gib_ceil $((tot * 1024)))
  used_kb=$((tot - ${avail:-0}))
}

# Resolve kind (from cache, Windows, or fallback).
resolve_kind() {
  read_cache
  kind=$c_kind
  case $kind in desktop|laptop) return 0 ;; esac
  if query_host; then save_cache; else kind=$(kind_fallback); fi
}

# Resolve installed RAM in GB (override, cache, Windows, or the VM as a last resort).
resolve_ramgb() {
  case ${WSL_MACOS_RAM_GB:-} in
    ''|*[!0-9]*) ;;
    *) ramgb=$WSL_MACOS_RAM_GB; return 0 ;;
  esac
  read_cache
  ramgb=$c_ramgb
  [ -z "$ramgb" ] || return 0
  if query_host; then save_cache; return 0; fi
  proc_memory
}

case ${1:-} in
  model)
    if [ -n "${WSL_MACOS_MODEL:-}" ]; then printf '%s\n' "$WSL_MACOS_MODEL"; exit 0; fi
    resolve_kind
    case $kind in desktop) echo "Mac Studio" ;; *) echo "MacBook Pro" ;; esac
    ;;
  kind)
    resolve_kind
    printf '%s\n' "${kind:-unknown}"
    ;;
  ramgb)
    resolve_ramgb
    printf '%s\n' "${ramgb:-0}"
    ;;
  memsize)
    resolve_ramgb
    echo $((${ramgb:-0} * 1073741824))
    ;;
  memory)
    if query_host; then
      save_cache
    else
      read_cache
      if [ -n "$c_ramgb" ]; then
        printf '%s GB\n' "$c_ramgb"
        exit 0
      fi
      proc_memory || { echo "unknown"; exit 0; }
    fi
    case ${WSL_MACOS_RAM_GB:-} in ''|*[!0-9]*) ;; *) ramgb=$WSL_MACOS_RAM_GB ;; esac
    awk -v u="$used_kb" -v t="$ramgb" 'BEGIN { printf "%.1f GB / %s GB\n", u / 1048576, t }'
    ;;
  refresh)
    if query_host; then
      save_cache
    else
      kind=$(kind_fallback)
      ramgb=
      read_cache
      ramgb=$c_ramgb
    fi
    printf '%s %s\n' "$kind" "${ramgb:-?}"
    ;;
  *)
    echo "usage: hostinfo.sh model|kind|ramgb|memsize|memory|refresh" >&2
    exit 1
    ;;
esac
EOF
}

# open(1) for WSL. A real command (not an alias) so it also works in scripts
# and other shells, translates Linux paths, and exits 0 on success.
open_script() {
  cat <<'EOF'
#!/bin/sh
# Installed by wsl-macos. Safe to delete; it is recreated on re-install.
#
#   open [-a Application] [-e|-t] [-R] [file | folder | url ...]
#
# Hands files, folders and URLs to Windows. Linux paths are translated with
# wslpath, so `open .` works from ~ as well as from /Users/<you>. Exits 0 on
# success (a bare explorer.exe always exits 1), so `open . && next` chains.

usage() {
  echo "Usage: open [-a application] [-e] [-t] [-R] [file ...]" >&2
  exit 1
}

find_win() { # find_win <exe> <fallback path>
  command -v "$1" 2>/dev/null && return 0
  [ -x "$2" ] && echo "$2"
}

# Windows path for an existing Linux path.
winpath() {
  case $1 in -*) set -- "./$1" ;; esac
  p=$(realpath "$1" 2>/dev/null) || p=$1
  wslpath -w "$p" 2>/dev/null || printf '%s\n' "$p"
}

# macOS application names -> something Windows can start.
app_command() {
  case $1 in
    Finder|Finder.app)                    echo explorer.exe ;;
    TextEdit|TextEdit.app)                echo notepad.exe ;;
    Calculator|Calculator.app)            echo calc.exe ;;
    "Activity Monitor"*)                  echo taskmgr.exe ;;
    "Google Chrome"*|Chrome)              echo chrome ;;
    "Visual Studio Code"*|Code)           echo code ;;
    Terminal|Terminal.app|iTerm|iTerm2)   echo wt ;;
    "System Settings"*|"System Preferences"*) echo ms-settings: ;;
    *)                                    printf '%s\n' "${1%.app}" ;;
  esac
}

missing() {
  case $1 in /*) abs=$1 ;; *) abs=$PWD/$1 ;; esac
  echo "The file $abs does not exist." >&2
}

explorer=$(find_win explorer.exe /mnt/c/Windows/explorer.exe)
if [ -z "$explorer" ]; then
  echo "open: cannot find explorer.exe (is WSL interop enabled?)" >&2
  exit 1
fi

app= reveal=0 edit=0
while [ $# -gt 0 ]; do
  case $1 in
    -a) [ $# -ge 2 ] || usage; app=$2; shift ;;
    -R) reveal=1 ;;
    -e|-t) edit=1 ;;
    -n|-g|-j|-F|-W) ;;   # accepted and ignored
    --) shift; break ;;
    -?*) usage ;;
    *) break ;;
  esac
  shift
done
if [ $# -eq 0 ] && [ -z "$app" ]; then set -- .; fi

status=0

if [ -n "$app" ]; then
  cmd=$(find_win cmd.exe /mnt/c/Windows/System32/cmd.exe)
  if [ -z "$cmd" ]; then echo "open: cannot find cmd.exe (is WSL interop enabled?)" >&2; exit 1; fi
  appcmd=$(app_command "$app")
  n=$#
  while [ "$n" -gt 0 ]; do
    t=$1; shift; n=$((n - 1))
    case $t in
      *://*|mailto:*) set -- "$@" "$t" ;;
      *)
        if [ -e "$t" ]; then set -- "$@" "$(winpath "$t")"; else missing "$t"; status=1; fi ;;
    esac
  done
  (cd /mnt/c 2>/dev/null; "$cmd" /c start "" "$appcmd" "$@")
  exit $status
fi

for t in "$@"; do
  case $t in
    *://*|mailto:*) "$explorer" "$t" ;;
    *)
      if [ ! -e "$t" ]; then missing "$t"; status=1; continue; fi
      w=$(winpath "$t")
      if [ "$edit" = 1 ]; then
        notepad=$(find_win notepad.exe /mnt/c/Windows/notepad.exe)
        "${notepad:-$explorer}" "$w"
      elif [ "$reveal" = 1 ]; then
        "$explorer" "/select,$w"
      else
        "$explorer" "$w"
      fi ;;
  esac
done
exit $status
EOF
}

# system_profiler: the two data types people actually query.
system_profiler_script() {
  sed -e "s|@VERSION@|$MAC_VERSION|g" -e "s|@BUILD@|$MAC_BUILD|g" \
      -e "s|@KERNEL@|$MAC_KERNEL|g" -e "s|@HOST@|$MAC_HOST|g" <<'EOF'
#!/bin/sh
# Installed by wsl-macos. Safe to delete; it is recreated on re-install.
# system_profiler [SPHardwareDataType | SPSoftwareDataType]
ver="${WSL_MACOS_VERSION:-@VERSION@}"
build="${WSL_MACOS_BUILD:-@BUILD@}"
kernel="${WSL_MACOS_KERNEL:-@KERNEL@}"
host="${WSL_MACOS_HOSTNAME:-@HOST@}"
hostinfo="${XDG_CONFIG_HOME:-$HOME/.config}/wsl-macos/hostinfo.sh"

hardware() {
  printf 'Hardware:\n\n    Hardware Overview:\n\n'
  printf '      Model Name: %s\n' "$("$hostinfo" model)"
  printf '      Memory: %s GB\n\n' "$("$hostinfo" ramgb)"
}

software() {
  user=$(id -un)
  printf 'Software:\n\n    System Software Overview:\n\n'
  printf '      System Version: macOS %s (%s)\n' "$ver" "$build"
  printf '      Kernel Version: %s\n' "$kernel"
  printf '      Computer Name: %s\n' "$host"
  printf '      User Name: %s (%s)\n\n' "$user" "$user"
}

if [ $# -eq 0 ]; then
  hardware
  software
  exit 0
fi
rc=0
for t in "$@"; do
  case $t in
    SPHardwareDataType) hardware ;;
    SPSoftwareDataType) software ;;
    *) echo "system_profiler: only SPHardwareDataType and SPSoftwareDataType are supported" >&2; rc=1 ;;
  esac
done
exit $rc
EOF
}

# sysctl: answers the two keys Mac scripts reach for; everything else goes to
# the real Linux sysctl.
sysctl_script() {
  cat <<'EOF'
#!/bin/sh
# Installed by wsl-macos. Safe to delete; it is recreated on re-install.
# sysctl [-n] hw.memsize|hw.ncpu  (anything else is passed to the real sysctl)
hostinfo="${XDG_CONFIG_HOME:-$HOME/.config}/wsl-macos/hostinfo.sh"

real() {
  for d in /usr/sbin /sbin /usr/bin /bin; do
    [ -x "$d/sysctl" ] && exec "$d/sysctl" "$@"
  done
  echo "sysctl: command not found" >&2
  exit 127
}

key= quiet=0
case $# in
  1) key=$1 ;;
  2) if [ "$1" = -n ]; then quiet=1; key=$2; fi ;;
esac

case $key in
  hw.memsize)                       val=$("$hostinfo" memsize) ;;
  hw.ncpu|hw.logicalcpu|hw.activecpu) val=$(nproc 2>/dev/null || getconf _NPROCESSORS_ONLN) ;;
  *) real "$@" ;;
esac

if [ "$quiet" = 1 ]; then printf '%s\n' "$val"; else printf '%s: %s\n' "$key" "$val"; fi
EOF
}

# scutil --get ComputerName|HostName|LocalHostName
scutil_script() {
  sed -e "s|@HOST@|$MAC_HOST|g" <<'EOF'
#!/bin/sh
# Installed by wsl-macos. Safe to delete; it is recreated on re-install.
host="${WSL_MACOS_HOSTNAME:-@HOST@}"
if [ "${1:-}" = --get ]; then
  case ${2:-} in
    ComputerName|HostName|LocalHostName) printf '%s\n' "$host"; exit 0 ;;
  esac
fi
echo "scutil: only --get ComputerName|HostName|LocalHostName is supported" >&2
exit 1
EOF
}

# The block appended to ~/.zshrc. Everything between the markers is owned by
# this installer and replaced wholesale on every run.
render_block() {
  printf '%s\n' "$BLOCK_BEGIN"
  printf '# Managed by wsl-macos %s (https://github.com/%s).\n' "$VERSION" "$REPO"
  printf '# Edits inside this block are overwritten on re-install. Remove with uninstall.sh.\n'
  cat <<'EOF'
if [[ -n ${WSL_DISTRO_NAME:-} || -n ${WSL_MACOS_FORCE:-} ]]; then

  # macOS compatibility aliases (open is a real command, see bin/ below)
  alias pbcopy='clip.exe'
  alias pbpaste="powershell.exe -NoProfile -Command Get-Clipboard | tr -d '\r'"

  _wm_dir="${XDG_CONFIG_HOME:-$HOME/.config}/wsl-macos"
  # open, system_profiler, sysctl and scutil live in $_wm_dir/bin.
  [[ ":$PATH:" == *":$_wm_dir/bin:"* ]] || export PATH="$_wm_dir/bin:$PATH"

  # Resolve the Windows username. Read from a cache so shell startup does not
  # fork cmd.exe (slow); re-detect only if the cache is missing or stale.
  _wm_user="${WSL_MACOS_WIN_USER:-}"
  if [[ -z $_wm_user && -r $_wm_dir/windows-user ]]; then
    _wm_user="$(<"$_wm_dir/windows-user")"
  fi
  if [[ -z $_wm_user || ! -d /Users/$_wm_user ]]; then
    if [[ -x $_wm_dir/detect-windows-user.sh ]]; then
      _wm_user="$("$_wm_dir/detect-windows-user.sh" 2>/dev/null)" \
        && print -r -- "$_wm_user" >| "$_wm_dir/windows-user"
    fi
  fi

  if [[ -n $_wm_user && -d /Users/$_wm_user ]]; then
    export WIN_USER="$_wm_user" WIN_HOME="/Users/$_wm_user"
    hash -d win="$WIN_HOME"   # enables: cd ~win
    # Only override the start directory when the shell opened in $HOME, so
    # "open terminal here" from Explorer and editor terminals keep their cwd.
    # Opt out with: export WSL_MACOS_NO_CD=1
    if [[ -o interactive && -z ${WSL_MACOS_NO_CD:-} && $PWD == "$HOME" ]]; then
      cd "$WIN_HOME"
    fi
  fi
  unset _wm_dir _wm_user
EOF
  if ((DO_EXTRAS)); then render_extras; fi
  printf 'fi\n'
  printf '%s\n' "$BLOCK_END"
}

# fastfetch config: builtin macOS logo. Every identity line is a static
# "custom" module so nothing from the real environment (WSL host, Windows
# Terminal, microsoft kernel string, DESKTOP-xxxx hostname, /mnt/c drives)
# can leak into the output. Host and Memory call hostinfo.sh, which asks
# Windows for the PC's chassis type and real RAM.
render_fastfetch_config() {
  local host_module
  if [[ -n $MAC_MODEL ]]; then
    host_module="{ \"type\": \"custom\", \"key\": \"Host\", \"format\": \"$MAC_MODEL\" },"
  else
    host_module="{ \"type\": \"command\", \"key\": \"Host\", \"text\": \"'$HOSTINFO' model\" },"
  fi
  cat <<EOF
// $FETCH_MARK $VERSION. Remove this line to take ownership of the file.
{
  "\$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
  "logo": { "source": "macos" },
  "modules": [
    { "type": "title", "format": "{user-name}@$MAC_HOST" },
    "separator",
    { "type": "custom", "key": "OS", "format": "$OS_NAME" },
    $host_module
    { "type": "custom", "key": "Kernel", "format": "$MAC_KERNEL" },
    "uptime",
    "packages",
    "shell",
    { "type": "custom", "key": "Terminal", "format": "Terminal" },
    "cpu",
    { "type": "command", "key": "Memory", "text": "'$HOSTINFO' memory" },
    { "type": "disk", "key": "Disk", "folders": "/" }
  ]
}
EOF
}

# neofetch config: macOS ascii art, same static identity lines. HOSTNAME is
# overridden so the title does not show the real (often DESKTOP-xxxx) name.
render_neofetch_config() {
  local host_line
  if [[ -n $MAC_MODEL ]]; then
    host_line="prin \"Host\" \"$MAC_MODEL\""
  else
    host_line="prin \"Host\" \"\$('$HOSTINFO' model)\""
  fi
  cat <<EOF
# $FETCH_MARK $VERSION. Remove this line to take ownership of the file.
ascii_distro="mac"
disk_show=('/')
HOSTNAME="$MAC_HOST"

print_info() {
    info title
    info underline
    prin "OS" "$OS_NAME"
    $host_line
    prin "Kernel" "$MAC_KERNEL"
    info "Uptime" uptime
    info "Packages" packages
    info "Shell" shell
    prin "Terminal" "Terminal"
    info "CPU" cpu
    prin "Memory" "\$('$HOSTINFO' memory)"
    info "Disk" disk
    info cols
}
EOF
}

# Optional extras, emitted inside the WSL guard of the managed block.
render_extras() {
  sed -e "s|@VERSION@|$MAC_VERSION|g" -e "s|@BUILD@|$MAC_BUILD|g" -e "s|@HOST@|$MAC_HOST|g" <<'EOF'

  # macOS-style prompt: user@Mac dir %    Opt out: export WSL_MACOS_PROMPT=0
  if [[ ${WSL_MACOS_PROMPT:-1} != 0 ]]; then
    PROMPT='%n@'"${WSL_MACOS_HOSTNAME:-@HOST@}"' %1~ %# '
    RPROMPT=''
  fi

  # sw_vers: reports a macOS version. Override with WSL_MACOS_VERSION / _BUILD.
  sw_vers() {
    local name=macOS ver="${WSL_MACOS_VERSION:-@VERSION@}" build="${WSL_MACOS_BUILD:-@BUILD@}"
    case ${1:-} in
      -productName)    print -r -- "$name" ;;
      -productVersion) print -r -- "$ver" ;;
      -buildVersion)   print -r -- "$build" ;;
      *) printf 'ProductName:\t\t%s\nProductVersion:\t\t%s\nBuildVersion:\t\t%s\n' "$name" "$ver" "$build" ;;
    esac
  }

  # say: text-to-speech through Windows (System.Speech). Reads stdin if no args.
  say() {
    local text
    if (( $# )); then text="$*"; else text="$(cat)"; fi
    [[ -n $text ]] || return 0
    WM_SAY="$text" WSLENV="${WSLENV:+$WSLENV:}WM_SAY" powershell.exe -NoProfile -Command \
      'Add-Type -AssemblyName System.Speech; (New-Object System.Speech.Synthesis.SpeechSynthesizer).Speak($env:WM_SAY)'
  }
EOF
}

# Print stdin with the managed block removed and trailing blank lines trimmed,
# which keeps repeated runs byte-for-byte stable.
strip_block() {
  awk -v b="$BLOCK_BEGIN" -v e="$BLOCK_END" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip   { lines[++n] = $0 }
    END     { while (n > 0 && lines[n] == "") n--; for (i = 1; i <= n; i++) print lines[i] }'
}

# ------------------------------------------------------------------ steps ----

preflight() {
  if [[ $EUID -eq 0 ]]; then
    die "Run as your normal user, not root. sudo is invoked where needed."
  fi
  if [[ -z ${WSL_MACOS_SKIP_WSL_CHECK:-} ]]; then
    if [[ -z ${WSL_DISTRO_NAME:-} ]] && ! grep -qi microsoft /proc/version 2>/dev/null; then
      die "This does not look like WSL. Set WSL_MACOS_SKIP_WSL_CHECK=1 to override."
    fi
  fi
  command -v apt-get >/dev/null 2>&1 || die "apt-get not found. Ubuntu/Debian only."
  command -v sudo >/dev/null 2>&1 || die "sudo is required."
  if ((! DRY_RUN)); then
    log "Requesting sudo (needed for apt, /Users and chsh)"
    sudo -v
  fi
}

detect_windows() {
  log "Detecting Windows user"
  WIN_USER="$(helper_script | sh || true)"
  USERS_DIR="${WSL_MACOS_USERS_DIR:-$(wslpath -u 'C:\Users' 2>/dev/null || echo /mnt/c/Users)}"
  if [[ -n $WIN_USER ]]; then
    ok "Windows user: $WIN_USER (profile under $USERS_DIR)"
  else
    warn "Could not detect the Windows username (is WSL interop disabled?)."
    warn "Set WSL_MACOS_WIN_USER=<name> and re-run to fix."
  fi
}

# ensure_symlink <target> <link>: create or re-point a symlink, never touch a
# real file or directory.
ensure_symlink() {
  local target="$1" link="$2"
  if [[ ! -d $target ]]; then
    warn "$target does not exist; skipping $link."
    return 0
  fi
  if [[ -L $link ]]; then
    if [[ "$(readlink "$link")" == "$target" ]]; then
      ok "$link already points to $target"
    else
      log "Re-pointing existing $link symlink"
      run sudo ln -sfn "$target" "$link"
    fi
  elif [[ -e $link ]]; then
    warn "$link exists and is not a symlink; leaving it untouched."
  else
    run sudo ln -s "$target" "$link"
  fi
}

link_users() {
  log "Linking $MAC_LINK -> $USERS_DIR"
  ensure_symlink "$USERS_DIR" "$MAC_LINK"
}

# /Volumes -> /mnt: Windows drives show up as /Volumes/c, /Volumes/d, ...
link_volumes() {
  log "Linking /Volumes -> /mnt"
  ensure_symlink /mnt /Volumes
}

install_packages() {
  log "Installing packages (zsh, git, curl, ca-certificates)"
  local missing=() pkg
  for pkg in zsh git curl ca-certificates; do
    dpkg -s "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
  done
  if ((${#missing[@]} == 0)); then
    ok "all packages already installed"
    return 0
  fi
  run sudo apt-get update -qq
  run sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}"
}

install_omz() {
  log "Installing oh-my-zsh"
  if [[ -d $HOME/.oh-my-zsh ]]; then
    ok "oh-my-zsh already installed"
    return 0
  fi
  if ((DRY_RUN)); then
    printf '  dry-run: install oh-my-zsh unattended from %s\n' "$OMZ_INSTALL_URL"
    return 0
  fi
  command -v zsh >/dev/null 2>&1 || die "zsh is not installed (drop --no-zsh)."
  command -v curl >/dev/null 2>&1 || die "curl is not installed (drop --no-zsh)."
  # RUNZSH=no   don't drop into zsh when done
  # CHSH=no     we handle the login shell ourselves
  # KEEP_ZSHRC  never clobber an existing ~/.zshrc
  RUNZSH=no CHSH=no KEEP_ZSHRC=yes \
    sh -c "$(curl -fsSL "$OMZ_INSTALL_URL")" "" --unattended
}

# write_script <path> <render-function>: write an executable, only if changed.
write_script() {
  local path="$1" renderer="$2" rendered
  rendered="$(mktemp)"
  "$renderer" > "$rendered"
  if [[ ! -f $path ]] || ! cmp -s "$rendered" "$path"; then
    cat "$rendered" > "$path"
  fi
  chmod +x "$path"
  rm -f "$rendered"
}

install_config() {
  log "Installing helpers and cache in $CONFIG_DIR"
  if ((DRY_RUN)); then
    printf '  dry-run: write %s/{detect-windows-user.sh,hostinfo.sh,windows-user,hardware}\n' "$CONFIG_DIR"
    return 0
  fi
  mkdir -p "$CONFIG_DIR"
  helper_script > "$CONFIG_DIR/detect-windows-user.sh"
  chmod +x "$CONFIG_DIR/detect-windows-user.sh"
  if [[ -n $WIN_USER ]]; then
    printf '%s\n' "$WIN_USER" > "$CONFIG_DIR/windows-user"
  fi
  write_script "$HOSTINFO" hostinfo_script
  detect_hardware
}

# Detect desktop/laptop and installed RAM once, so the fetch tools start fast.
detect_hardware() {
  local info kind ram model
  info="$("$HOSTINFO" refresh 2>/dev/null || true)"
  kind="${info%% *}"
  ram="${info#* }"
  model="$("$HOSTINFO" model 2>/dev/null || true)"
  case $kind in
    desktop|laptop) ok "This PC is a $kind: Host will read \"$model\"" ;;
    *) warn "Could not tell desktop from laptop; Host will read \"$model\"." ;;
  esac
  if [[ $ram =~ ^[0-9]+$ ]]; then
    ok "Installed RAM: $ram GB"
  else
    warn "Could not read the PC's RAM from Windows; Memory falls back to the WSL VM's."
  fi
}

# The macOS command shims. They are real executables on PATH (the zsh block
# prepends this directory), so they also work from scripts and other shells.
install_bin() {
  log "Installing macOS commands in $BIN_DIR"
  if ((DRY_RUN)); then
    printf '  dry-run: write %s/{open' "$BIN_DIR"
    if ((DO_EXTRAS)); then printf ',system_profiler,sysctl,scutil'; fi
    printf '}\n'
    return 0
  fi
  mkdir -p "$BIN_DIR"
  write_script "$BIN_DIR/open" open_script
  if ((DO_EXTRAS)); then
    write_script "$BIN_DIR/system_profiler" system_profiler_script
    write_script "$BIN_DIR/sysctl" sysctl_script
    write_script "$BIN_DIR/scutil" scutil_script
  else
    rm -f "$BIN_DIR/system_profiler" "$BIN_DIR/sysctl" "$BIN_DIR/scutil"
  fi
}

update_zshrc() {
  log "Updating $ZSHRC"
  if ((DRY_RUN)); then
    printf '  dry-run: write managed block (aliases + start directory) to %s\n' "$ZSHRC"
    return 0
  fi

  if [[ ! -f $ZSHRC ]]; then
    if [[ -f $HOME/.oh-my-zsh/templates/zshrc.zsh-template ]]; then
      cp "$HOME/.oh-my-zsh/templates/zshrc.zsh-template" "$ZSHRC"
    else
      : > "$ZSHRC"
    fi
  fi

  if grep -qxF "$BLOCK_BEGIN" "$ZSHRC" && ! grep -qxF "$BLOCK_END" "$ZSHRC"; then
    die "$ZSHRC has a '$BLOCK_BEGIN' marker without a matching end marker. Fix it by hand."
  fi

  local stripped rendered
  stripped="$(mktemp)"
  rendered="$(mktemp)"
  strip_block < "$ZSHRC" > "$stripped"
  {
    if [[ -s $stripped ]]; then cat "$stripped"; printf '\n'; fi
    render_block
  } > "$rendered"

  if cmp -s "$rendered" "$ZSHRC"; then
    ok "$ZSHRC already up to date"
  else
    if [[ ! -e $ZSHRC.wsl-macos.bak ]]; then
      cp -p "$ZSHRC" "$ZSHRC.wsl-macos.bak"
      ok "backup written to $ZSHRC.wsl-macos.bak"
    fi
    cat "$rendered" > "$ZSHRC"   # redirect, not mv: preserves symlinks and mode
    ok "managed block written"
  fi
  rm -f "$stripped" "$rendered"
}

install_fetch_tools() {
  log "Installing neofetch and fastfetch"
  local arch url tmp
  if ! command -v neofetch >/dev/null 2>&1 || ! command -v fastfetch >/dev/null 2>&1; then
    run sudo apt-get update -qq
  fi

  if command -v neofetch >/dev/null 2>&1; then
    ok "neofetch already installed"
  elif ! run sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq neofetch; then
    warn "could not install neofetch via apt"
  fi

  if command -v fastfetch >/dev/null 2>&1; then
    ok "fastfetch already installed"
    return 0
  fi
  # Newer Ubuntu ships fastfetch in apt; 24.04 does not, so fall back to the
  # upstream .deb.
  if apt-cache show fastfetch >/dev/null 2>&1; then
    if run sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq fastfetch; then
      return 0
    fi
    warn "apt install of fastfetch failed; trying the GitHub release"
  fi
  arch="$(dpkg --print-architecture)"
  case "$arch" in
    amd64|arm64) ;;
    *) warn "no upstream fastfetch .deb for $arch; install it manually"; return 0 ;;
  esac
  url="https://github.com/fastfetch-cli/fastfetch/releases/latest/download/fastfetch-linux-${arch}.deb"
  if ((DRY_RUN)); then
    printf '  dry-run: install fastfetch from %s\n' "$url"
    return 0
  fi
  command -v curl >/dev/null 2>&1 || { warn "curl missing; cannot fetch fastfetch"; return 0; }
  tmp="$(mktemp --suffix=.deb)"
  chmod 644 "$tmp"
  if curl -fsSL "$url" -o "$tmp" \
     && sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "$tmp"; then
    ok "fastfetch installed"
  else
    warn "fastfetch install failed"
  fi
  rm -f "$tmp"
}

# write_managed_file <path> <render-function>
#   managed (has marker)             -> rewritten only if content differs
#   unmanaged, first time            -> backed up to <path>.wsl-macos.bak, then replaced
#   unmanaged, backup already exists -> treated as user-owned and left alone
write_managed_file() {
  local path="$1" renderer="$2" rendered
  mkdir -p "$(dirname "$path")"
  rendered="$(mktemp)"
  "$renderer" > "$rendered"
  if [[ -f $path ]] && cmp -s "$rendered" "$path"; then
    ok "$path already up to date"
  elif [[ -f $path ]] && ! grep -q "$FETCH_MARK" "$path" && [[ -e $path.wsl-macos.bak ]]; then
    warn "$path is user-owned (marker removed); leaving it alone"
  else
    if [[ -f $path ]] && ! grep -q "$FETCH_MARK" "$path"; then
      cp -p "$path" "$path.wsl-macos.bak"
      ok "backup written to $path.wsl-macos.bak"
    fi
    cat "$rendered" > "$path"
    ok "wrote $path"
  fi
  rm -f "$rendered"
}

write_fetch_configs() {
  log "Writing neofetch/fastfetch configs (OS line: $OS_NAME)"
  if ((DRY_RUN)); then
    printf '  dry-run: write ~/.config/fastfetch/config.jsonc and ~/.config/neofetch/config.conf\n'
    return 0
  fi
  local cfg="${XDG_CONFIG_HOME:-$HOME/.config}"
  write_managed_file "$cfg/fastfetch/config.jsonc" render_fastfetch_config
  write_managed_file "$cfg/neofetch/config.conf" render_neofetch_config
}

link_home_dirs() {
  log "Linking home folders into the Windows profile"
  if [[ -z $WIN_USER ]]; then
    warn "No Windows user detected; skipping home links."
    return 0
  fi
  local d src
  for d in "${HOME_LINK_DIRS[@]}"; do
    src="$MAC_LINK/$WIN_USER/$d"
    if [[ -L $HOME/$d ]]; then
      ok "$HOME/$d already a symlink"
    elif [[ -e $HOME/$d ]]; then
      warn "$HOME/$d exists; skipping"
    elif [[ -d $src ]]; then
      run ln -s "$src" "$HOME/$d"
    fi
  done
}

set_default_shell() {
  log "Setting zsh as the default shell"
  local me zsh_path current
  me="$(id -un)"
  if ! command -v zsh >/dev/null 2>&1; then
    if ((DRY_RUN)); then zsh_path=/usr/bin/zsh; else die "zsh is not installed (drop --no-zsh)."; fi
  else
    zsh_path="$(command -v zsh)"
  fi
  current="$(getent passwd "$me" | cut -d: -f7)"
  if [[ "$(readlink -f "$current")" == "$(readlink -f "$zsh_path")" ]]; then
    ok "default shell is already $zsh_path"
    return 0
  fi
  if ! grep -qxF "$zsh_path" /etc/shells 2>/dev/null; then
    run sudo sh -c "echo '$zsh_path' >> /etc/shells"
  fi
  run sudo chsh -s "$zsh_path" "$me"
}

summary() {
  echo
  if ((DRY_RUN)); then
    log "Dry run complete. Nothing was changed."
    return 0
  fi
  log "Done."
  [[ -n $WIN_USER ]] && echo "    Windows user : $WIN_USER"
  echo "    Start dir    : $MAC_LINK/${WIN_USER:-<windows-username>}"
  echo
  echo "Open a new terminal tab, or run: exec zsh"
}

main() {
  parse_args "$@"
  log "wsl-macos $VERSION"
  preflight
  detect_windows
  if ((DO_SYMLINK));    then link_users; fi
  if ((DO_EXTRAS));     then link_volumes; fi
  if ((DO_ZSH));        then install_packages; fi
  if ((DO_OMZ));        then install_omz; fi
  if ((DO_ALIASES || DO_FETCH)); then install_config; fi
  if ((DO_ALIASES));    then install_bin; update_zshrc; fi
  if ((DO_FETCH));      then install_fetch_tools; write_fetch_configs; fi
  if ((DO_HOME_LINKS)); then link_home_dirs; fi
  if ((DO_CHSH));       then set_default_shell; fi
  summary
}

main "$@"
