#!/usr/bin/env bash

set -euo pipefail

readonly CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/wsl-macos"
readonly ZSHRC="$HOME/.zshrc"
readonly BLOCK_BEGIN="# >>> wsl-macos >>>"
readonly BLOCK_END="# <<< wsl-macos <<<"
readonly MAC_LINK="/Users"
readonly HOME_LINK_DIRS=(Desktop Documents Downloads Pictures Music Videos)

PURGE=0
readonly FETCH_MARK="managed by wsl-macos"

log()  { printf '==> %s\n' "$*"; }
ok()   { printf '  ok   %s\n' "$*"; }
die()  { printf ' error %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: uninstall.sh [options]

  --purge      Also delete ~/.oh-my-zsh and switch the login shell back to bash
  -h, --help   Show this help
EOF
}

strip_block() {
  awk -v b="$BLOCK_BEGIN" -v e="$BLOCK_END" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip   { lines[++n] = $0 }
    END     { while (n > 0 && lines[n] == "") n--; for (i = 1; i <= n; i++) print lines[i] }'
}

main() {
  while (($#)); do
    case "$1" in
      --purge)   PURGE=1 ;;
      -h|--help) usage; exit 0 ;;
      *)         usage >&2; die "Unknown option: $1" ;;
    esac
    shift
  done
  [[ $EUID -ne 0 ]] || die "Run as your normal user, not root."

  log "Removing managed block from $ZSHRC"
  if [[ -f $ZSHRC ]] && grep -qxF "$BLOCK_BEGIN" "$ZSHRC"; then
    if ! grep -qxF "$BLOCK_END" "$ZSHRC"; then
      die "Start marker without end marker in $ZSHRC. Remove it by hand."
    fi
    local tmp
    tmp="$(mktemp)"
    strip_block < "$ZSHRC" > "$tmp"
    cat "$tmp" > "$ZSHRC"
    rm -f "$tmp"
    ok "block removed"
  else
    ok "no block found"
  fi

  log "Removing $CONFIG_DIR"
  rm -rf "$CONFIG_DIR"

  log "Removing neofetch/fastfetch configs"
  local cfg="${XDG_CONFIG_HOME:-$HOME/.config}" f
  for f in "$cfg/fastfetch/config.jsonc" "$cfg/neofetch/config.conf"; do
    if [[ -f $f ]] && grep -q "$FETCH_MARK" "$f"; then
      rm -f "$f"
      if [[ -e $f.wsl-macos.bak ]]; then mv "$f.wsl-macos.bak" "$f"; ok "restored $f from backup"; else ok "removed $f"; fi
    fi
  done

  log "Removing home links"
  local d target
  for d in "${HOME_LINK_DIRS[@]}"; do
    if [[ -L $HOME/$d ]]; then
      target="$(readlink "$HOME/$d")"
      if [[ $target == "$MAC_LINK"/* ]]; then rm -f "$HOME/$d"; ok "removed ~/$d"; fi
    fi
  done

  log "Removing $MAC_LINK symlink"
  if [[ -L $MAC_LINK ]]; then
    sudo rm -f "$MAC_LINK"
    ok "removed"
  elif [[ -e $MAC_LINK ]]; then
    ok "$MAC_LINK is not a symlink; left alone"
  else
    ok "not present"
  fi

  log "Removing /Volumes symlink"
  if [[ -L /Volumes && "$(readlink /Volumes)" == /mnt ]]; then
    sudo rm -f /Volumes
    ok "removed"
  else
    ok "not ours or not present; left alone"
  fi

  if ((PURGE)); then
    log "Purging oh-my-zsh and restoring bash as the login shell"
    rm -rf "$HOME/.oh-my-zsh"
    sudo chsh -s "$(command -v bash)" "$(id -un)"
  fi

  echo
  log "Done. zsh itself was not uninstalled (sudo apt remove zsh if you want it gone)."
}

main "$@"
