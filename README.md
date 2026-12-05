# wsl-macos

[![ci](https://github.com/viztini/wsl-macos/actions/workflows/ci.yml/badge.svg)](https://github.com/viztini/wsl-macos/actions/workflows/ci.yml)

Make Ubuntu on WSL2 behave like a macOS terminal: `/Users/<you>` paths, zsh with oh-my-zsh, `open` / `pbcopy` / `pbpaste` that talk to Windows, and neofetch/fastfetch that report **macOS 27.0 Golden Gate** on a **Mac Studio** (desktop PC) or **MacBook Pro** (laptop) with your PC's real RAM.

## Install

Run inside your Ubuntu WSL2 shell, as your normal user (not root):

```bash
curl -fsSL https://raw.githubusercontent.com/viztini/wsl-macos/main/install.sh | bash
```

Pass flags through `bash -s --`:

```bash
curl -fsSL https://raw.githubusercontent.com/viztini/wsl-macos/main/install.sh | bash -s -- --home-links
```

Piping a script into a shell is a trust decision. Read it first, or clone and run it locally:

```bash
git clone https://github.com/viztini/wsl-macos.git && cd wsl-macos
./install.sh --dry-run   # show what would change
./install.sh
```

Then open a new terminal tab (or run `exec zsh`).

## What it does

| Step | Result |
| --- | --- |
| Symlink | `/Users` -> `/mnt/c/Users`, so Windows folders are reachable at `/Users/<windows-username>/...` |
| Packages | `zsh`, `git`, `curl`, `ca-certificates` via apt (only what is missing) |
| oh-my-zsh | Installed unattended; an existing `~/.zshrc` is never overwritten |
| Default shell | `chsh` to zsh (no password prompt; uses sudo) |
| `open` | A real command, not an alias: `open file`, `open .`, `open https://...`, `open -a Finder .`, `open -R file`, `open -t file`. Translates Linux paths for Windows and exits 0 on success |
| Aliases | `pbcopy` -> `clip.exe`, `pbpaste` -> `powershell.exe -NoProfile -Command Get-Clipboard` |
| Start directory | New interactive shells that open in `$HOME` `cd` to `/Users/<windows-username>` |
| neofetch / fastfetch | Both installed (fastfetch from apt, or the upstream `.deb` on Ubuntu 24.04). Configs show the macOS logo and present as `macOS 27.0 Golden Gate` with no WSL/Windows strings. Host is `Mac Studio` on a desktop and `MacBook Pro` on a laptop; Memory is the PC's real RAM (see below) |
| `/Volumes` | Symlink to `/mnt`, so Windows drives appear as `/Volumes/c`, `/Volumes/d`, ... |
| macOS prompt | `user@Mac dir %`, like the stock macOS zsh prompt (opt out: `WSL_MACOS_PROMPT=0`) |
| `sw_vers` | Prints `ProductName`, `ProductVersion`, `BuildVersion` like macOS; supports `-productName`, `-productVersion`, `-buildVersion` |
| `say` | Text-to-speech through Windows (`say "hello"` or `echo hi \| say`) |
| `system_profiler` | `SPHardwareDataType` (model name, memory) and `SPSoftwareDataType` (system version, kernel, computer name) |
| `sysctl` | `sysctl [-n] hw.memsize` and `hw.ncpu` answer like macOS; every other key goes to the real Linux `sysctl` |
| `scutil` | `scutil --get ComputerName` (also `HostName`, `LocalHostName`) |
| Extras | `$WIN_USER`, `$WIN_HOME`, and `cd ~win` as a shortcut to your Windows home |

Everything written to `~/.zshrc` lives between `# >>> wsl-macos >>>` and `# <<< wsl-macos <<<`. Put your own config outside those markers.

## Options

```
--dry-run        Print what would change; modify nothing
--no-symlink     Skip the /Users symlink
--no-zsh         Skip apt packages
--no-omz         Skip oh-my-zsh
--no-chsh        Do not change the default shell
--no-aliases     Skip the ~/.zshrc block
--no-fetch       Skip neofetch/fastfetch and their configs
--no-extras      Skip the prompt, sw_vers, say, system_profiler, sysctl,
                 scutil and /Volumes
--home-links     Link ~/Desktop, ~/Documents, ~/Downloads, ~/Pictures, ~/Music,
                 ~/Videos into the Windows profile (only where nothing exists)
```

| Variable | Purpose |
| --- | --- |
| `WSL_MACOS_WIN_USER` | Force the Windows username instead of auto-detecting |
| `WSL_MACOS_USERS_DIR` | Symlink target (default: `C:\Users` as seen by `wslpath`) |
| `WSL_MACOS_VERSION` | macOS version for `sw_vers` and the fetch tools (default `27.0`) |
| `WSL_MACOS_CODENAME` | Release name after the version (default `Golden Gate`; set it empty for none) |
| `WSL_MACOS_BUILD` | Build string for `sw_vers` (default `26A300`, a placeholder) |
| `WSL_MACOS_OS_NAME` | OS line text (default `macOS <version> <codename>`) |
| `WSL_MACOS_HOSTNAME` | Host in the prompt and fetch title (default `Mac`) |
| `WSL_MACOS_MODEL` | Force the Host line (default: detected, `Mac Studio` on a desktop, `MacBook Pro` on a laptop) |
| `WSL_MACOS_RAM_GB` | Force the installed RAM in GB (default: detected from Windows) |
| `WSL_MACOS_KERNEL` | Kernel line in the fetch tools (default `Darwin 26.0.0`) |
| `WSL_MACOS_SKIP_WSL_CHECK=1` | Allow running outside WSL (used by CI) |
| `WSL_MACOS_NO_CD=1` | Runtime: keep new shells in `$HOME` instead of the Windows home |

## Idempotency

Every step checks current state first, so re-running is safe and a second run changes nothing:

- `/Users` is left alone if it already points at the right target, re-pointed if it points elsewhere, and never touched if it is a real directory.
- apt only installs packages that are missing.
- oh-my-zsh is skipped if `~/.oh-my-zsh` exists.
- The `~/.zshrc` block is stripped and re-rendered, and the file is only rewritten if the result differs. The first change creates `~/.zshrc.wsl-macos.bak`.
- `chsh` only runs if zsh is not already the login shell.
- neofetch/fastfetch are skipped if installed; their configs and the scripts in `~/.config/wsl-macos` are rewritten only if the content differs.

CI runs the installer twice and fails if the `~/.zshrc` checksum changes.

## neofetch and fastfetch

Configs are written to `~/.config/fastfetch/config.jsonc` and `~/.config/neofetch/config.conf`, each starting with a `managed by wsl-macos` comment line.

- An existing config without that marker is backed up once to `<file>.wsl-macos.bak`, then replaced.
- Delete the marker line to take ownership; later runs leave the file alone.
- `uninstall.sh` removes managed configs and restores the backup if there is one.

WSL normally leaks into these tools: a `microsoft-standard-WSL2` kernel string, "Windows Subsystem for Linux" as the host, "Windows Terminal", a `DESKTOP-xxxx` hostname and `/mnt/c` drives in the disk list. To keep all of that out, the OS, Kernel and Terminal lines and the title hostname are static strings instead of detected values, and the disk list is limited to `/`. Uptime, packages, shell and CPU are still real. Override the strings with the `WSL_MACOS_*` variables above.

The Host and Memory lines are the exception: they come from Windows, so they describe the PC rather than the WSL VM. See the next section.

## Host model and real RAM

Inside WSL, `/proc/meminfo` and the stock `memory` module only see the WSL VM, which by default gets about half of the PC's RAM. `~/.config/wsl-macos/hostinfo.sh` asks Windows instead, with one `powershell.exe` call (`Get-CimInstance`):

| Line | How it is decided |
| --- | --- |
| Memory | Installed RAM is rounded up to a whole GB (Windows reports a little less than is installed because the GPU and firmware reserve some, so 15.9 GiB reads as `16 GB`). In use is Windows' own total minus free. Shown as `7.6 GB / 16 GB`, read live each time |
| Host | The chassis type from Windows picks the model. Laptop, notebook, sub-notebook, tablet, convertible and detachable chassis give `MacBook Pro`; desktop, tower, mini PC, all-in-one and similar give `Mac Studio`. If the chassis is generic ("Other", "Main System Chassis"), the PC type decides, then whether a battery exists. A desktop with a UPS still counts as a desktop because the chassis type wins |

The model and installed RAM are cached in `~/.config/wsl-macos/hardware` at install time, so `Host` is instant and still correct if interop is later switched off. Run `~/.config/wsl-macos/hostinfo.sh refresh` after changing hardware, or re-run the installer. If Windows cannot be asked and nothing is cached, Host falls back to `MacBook Pro` and Memory shows the WSL VM's numbers. Use `WSL_MACOS_MODEL` / `WSL_MACOS_RAM_GB` to force either value.

The macOS 27 build string and Darwin version are placeholders, not values taken from a real release.

## How username detection works

The Windows username is the profile folder name from `%USERPROFILE%` (via `cmd.exe`), not `%USERNAME%`; the two differ for many Microsoft-account profiles. The result is cached in `~/.config/wsl-macos/windows-user`, so shell startup does not spawn `cmd.exe`. If the cache is missing or `/Users/<name>` no longer exists, it is re-detected once and refreshed.

## Notes and caveats

- `sw_vers`, `system_profiler`, `scutil` and the neofetch/fastfetch identity lines are cosmetic. `uname` still says Linux on purpose: faking `Darwin` or `$OSTYPE` breaks scripts that branch on it.
- `say` shells out to `powershell.exe` and Windows speech synthesis, which needs interop enabled and a Windows voice installed.

- `pbpaste` strips the carriage returns that PowerShell emits, so output pipes cleanly into Unix tools.
- `open` hands files, folders and URLs to `explorer.exe` (and `cmd.exe` for `-a`), translating Linux paths with `wslpath`, so `open .` works from `/Users/...` and from the Linux filesystem. It hides explorer's habit of exiting 1 on success, so `open . && next-command` chains. With `-a`, common macOS app names are mapped (Finder, TextEdit, Calculator, Google Chrome, Visual Studio Code, ...); any other name is passed to Windows' `start`.
- `open` lives in `~/.config/wsl-macos/bin`, which the managed `~/.zshrc` block puts first on `PATH`. Earlier versions made `open` an alias; re-running the installer replaces it.
- `system_profiler` supports only `SPHardwareDataType` and `SPSoftwareDataType`.
- The `/Users` path only resolves for the system drive profile root. If your profile lives on a different drive, set `WSL_MACOS_USERS_DIR`.
- File I/O under `/Users` (the Windows filesystem) is much slower than under `~`. Keep repos and `node_modules` in the Linux filesystem.
- If `cmd.exe` cannot be found, interop is probably disabled or `appendWindowsPath=false` in `/etc/wsl.conf`. The detector also tries `/mnt/c/Windows/System32/cmd.exe`; failing that, set `WSL_MACOS_WIN_USER`.
- On Ubuntu 24.04 fastfetch is not in apt, so the installer downloads the latest `.deb` from the fastfetch GitHub releases (amd64 and arm64 only).
- Optional, not done by this installer: adding `options = "metadata"` under `[automount]` in `/etc/wsl.conf` gives `/mnt/c` proper Unix permissions.
- "Open terminal here" from Explorer, and editor-integrated terminals, keep their working directory; only shells that open in `$HOME` are redirected.

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/viztini/wsl-macos/main/uninstall.sh | bash
```

Removes the `~/.zshrc` block, `~/.config/wsl-macos` (including the macOS command shims and the hardware cache), the `/Users` symlink and any `--home-links` links. zsh and oh-my-zsh stay. Add `-s -- --purge` to also delete `~/.oh-my-zsh` and switch the login shell back to bash.

## Repository layout

```
.
├── install.sh                  # idempotent installer (self-contained, curl | bash safe)
├── uninstall.sh                # reverts the installer
├── README.md
├── LICENSE
├── .editorconfig
├── .gitignore
└── .github/workflows/ci.yml    # shellcheck + run-twice idempotency test + uninstall test
```

`install.sh` embeds everything it writes (the zsh block, the username and hardware helpers, and the `open` / `system_profiler` / `sysctl` / `scutil` shims) so the one-liner works without a checkout. At runtime those land in `~/.config/wsl-macos/` (`hostinfo.sh`, `detect-windows-user.sh`, `bin/`).

## Development

```bash
shellcheck install.sh uninstall.sh
```

To test outside WSL, fake the Windows side:

```bash
mkdir -p /tmp/winc/Users/testuser
WSL_MACOS_SKIP_WSL_CHECK=1 WSL_MACOS_FORCE=1 \
WSL_MACOS_WIN_USER=testuser WSL_MACOS_USERS_DIR=/tmp/winc/Users \
  ./install.sh
```

To test hardware detection, put a fake `powershell.exe` first on `PATH`. It must print `<RAM bytes> <visible KB> <free KB> <PCSystemType> <battery count> <chassis types>`:

```bash
mkdir -p /tmp/fakebin
printf '#!/bin/sh\necho "17044762624 16644700 8644700 2 1 10"\n' > /tmp/fakebin/powershell.exe
chmod +x /tmp/fakebin/powershell.exe
PATH=/tmp/fakebin:$PATH ~/.config/wsl-macos/hostinfo.sh refresh   # laptop 16
```

## License

MIT. See [LICENSE](LICENSE).
