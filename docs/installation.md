# Installation

```bash
git clone https://github.com/maciejkaniewski/dotfiles.git ~/dotfiles
cd ~/dotfiles
./install.sh           # the install menu, pick what this machine gets
./install.sh -s        # the same install without the menu
```

## The install menu

Plain `./install.sh` in a terminal opens a menu with one step for each group of parts (base, command-line tools, build toolchain, Python and editor tooling, applications, serial ports, power and memory, logs and firewall, boot and login screen, desktop), then a review. Arrow keys move, Space ticks, the left and right arrows change step, and `q` quits without installing anything.

- **Installed versions** show beside each part, read when the menu opens. A part whose package is installed but whose files are gone (KiCad can end up like this) shows `files missing`, and starts ticked so the run repairs it.
- **Required parts** are marked `[■] required` and always installed. These are the parts the dotfiles can't work without, such as Oh My Zsh, `delta` (the git pager) and `fzf`.
- **A part's needs** are ticked for you. Ticking Neovim ticks the tree-sitter CLI, which ticks Rust on a system whose glibc is too old for its prebuilt binary. A part pulled in that way shows `needed by Neovim` and stays ticked until nothing needs it.
- **Defaults.** Everything is ticked, except the optional steps (applications and the desktop). An optional part that is installed already starts ticked, so an update run keeps it current. Unticking a part never uninstalls it.
- **Versions.** A part with a version key in [`versions`](../versions) (LLVM, the clang compiler, the Arm toolchain, CMake, ninja, Ruff, KiCad and niri) shows its pin. `v` switches between the pin and `latest`, and `e` takes a version you type (`19` or `19.1.7` for LLVM, a series such as `9.0` for KiCad). A pick other than the pin is kept for this machine only, in `~/.config/dotfiles/versions` (LLVM's in `~/.config/llvm/version`, as `--llvm` writes it). Picking the pin again removes the override.
- **The choice is saved** in `~/.config/dotfiles/components`, and `--setup` uses it from then on, so a later update run keeps the same parts. Delete the file to go back to the defaults.

With no terminal (a script, a pipe), plain `./install.sh` only creates the symlinks, as before. `./install.sh --dry-run` shows what would run, in order, and installs nothing.

## Script flags

| Flag | Description |
|---|---|
| _(none)_ | The [install menu](#the-install-menu) in a terminal. Without one, create dotfile symlinks |
| `--link` | Create dotfile symlinks |
| `-s`, `--setup` | The install without the menu (packages, tools, shell, fonts, symlinks). It uses this machine's saved choice, or the defaults when there is none |
| `--with a,b`, `--without a,b`, `--only a,b` | Add parts to the choice, take parts out, or set it exactly. Parts are named by the ids `--components` lists. `--pin key=version` sets a version for this machine (`--pin llvm=19`, `--pin kicad=9.0`). The run prints the command that repeats it |
| `--dry-run` | Show the parts and their order, and install nothing |
| `--components` | List every part with its id |
| `-c`, `--clean` | Remove all dotfile symlinks |
| `-v`, `--verify` | Check the installed toolchain actually works |
| `--theme` | Pick or re-apply the color theme and nothing else — the same step `--setup` ends with |
| `--identity` | Set your git name and email, and pick the personal or work profile (`~/.zshrc.local`, `~/.ssh/config.local`), and nothing else |
| `--niri` | Add the [niri](niri.md) tiling session to the login screen, beside GNOME: builds niri, xwayland-satellite and Waybar, installs the session's tools from apt, links its configs. The same as ticking niri in the menu, for a machine that's already set up. Once installed, `--setup` keeps it at the pinned versions without asking |
| `--llvm [version]` | Show or change which LLVM/Clang version the toolchain runs on this machine — see [Choosing an LLVM version](toolchain.md#choosing-an-llvm-version) |
| `--mcuviewer` | Install the MCUViewer `.deb` you downloaded into `~/Downloads`, and nothing else |
| `--kicad` | Install or update KiCad at the series `kicad` pins in `versions`, and nothing else |
| `--ser2net` | Build the newest ser2net and gensio from source for `ports share`, and nothing else |
| `--login-bg` | Put the current wallpaper behind the login screen after you change it, and nothing else |
| `-h`, `--help` | Show usage |

`--setup` adds the git-core PPA, runs `apt update && upgrade`, installs the tools listed below that you picked in the menu (all of them by default, apart from the optional applications and desktop), sets Zsh as the default shell and Kitty as the default terminal, and sets up [serial port access](serial-ports.md). Safe to re-run — every step is skipped if already satisfied. Works from bash on a fresh machine. Log out and back in afterwards so the session starts with Zsh, then open Kitty. Tested from a fresh Ubuntu 26.04 install. Used daily on 24.04.

`--setup` ends with the same checks `--verify` runs on its own. They exercise the tools rather than just looking for them on `PATH` — compile and run C and C++ with both gcc and clang, cross-compile a bare-metal Arm program and link it against newlib, drive `clangd`, build a throwaway CMake project with Ninja, confirm every tool is at its [pinned version](toolchain.md#pinned-tool-versions), scan for dangling symlinks, check every config link (and the niri session's, where it is installed) still points at its repo file, and check the theme's links point at the current theme. A failed check is an `✗` line and a non-zero exit, so a run can't report success over a broken toolchain. Needs no sudo.

At the end of `--setup` you are asked for your git name and email, which go into `~/.gitconfig.local`, and for a profile (personal or work), which copies the matching `~/.zshrc.local` and `~/.ssh/config.local` templates. The work profile adds an SSH block for machines on the local network. A `~/.zshrc.local` or `~/.ssh/config.local` you have edited is replaced only if you answer yes. None of these files is tracked in dotfiles — they stay machine-local.

**Using these dotfiles yourself** — nothing in the repo is tied to one person. Clone it, run `./install.sh -s`, and enter your own name and email at the Identity step (`./install.sh --identity` changes them later). HTTPS git credentials come from your own Bitwarden vault — see [Bitwarden for git credentials](git.md#bitwarden-for-git-credentials).

## What `--setup` installs

**System packages (apt)**

| Package | Description |
|---|---|
| `build-essential` | Base compilation tools (make, libc-dev) |
| `curl` | Command-line HTTP client |
| `fonts-symbola` | Unicode symbol font (required for Claude Code icons) |
| `g++` | GNU C++ compiler |
| `gcc` | GNU C compiler |
| `git` | Version control system, from the [git-core PPA](https://launchpad.net/~git-core/+archive/ubuntu/ppa), which follows upstream releases. Ubuntu's own stays at the version the release shipped with (2.43 on 24.04) |
| `git-lfs` | Git Large File Storage, for repos that keep binaries in LFS. Its filter is in the tracked `.gitconfig`, so `git lfs install` has nothing left to change |
| `libxkbcommon-x11-0` | X11 keyboard library the prebuilt Kitty needs to open a window (missing on a fresh 26.04) |
| `nvme-cli` | NVMe drive tools: `sudo nvme device-self-test /dev/nvme0 -s 1` runs the drive's own short self-test, `sudo nvme self-test-log /dev/nvme0` shows the result (Ubuntu 22.04's `smartctl` is too old to start one on NVMe) |
| `python3-dev` | Python headers and `libpython`, which building and testing Python extensions written in Rust or C links against |
| `smartmontools` | Drive health: `sudo smartctl -a /dev/nvme0` shows wear, spare blocks, errors and temperature. Its `smartd` service watches every drive in the background and logs to the system journal when one's health changes |
| `tree` | Display directory structure as a tree |
| `unzip` | Extract ZIP archives, used to install fonts and StyLua |
| `valgrind` | Memory error detector and profiler |
| `wget` | Command-line file downloader |
| `zsh` | Z shell |

**Command-line tools**

| Tool | Version | Description |
|---|---|---|
| [delta](https://github.com/dandavison/delta) | latest | Git diff viewer |
| [fastfetch](https://github.com/fastfetch-cli/fastfetch) | latest | System summary without a logo, replacing neofetch (archived upstream, and gone from Ubuntu's archive after 24.04). `.config/fastfetch/config.jsonc` frames it in system, desktop and hardware sections, with icons, bars for memory, disk and battery, and a colour row. It uses the terminal's palette, so the theme picker's kitty theme colours it and it needs no file per theme. `neofetch` and `ff` are aliases for it (GitHub `.deb`) |
| [difftastic](https://github.com/Wilfred/difftastic) | latest | Diffs by syntax rather than by line: `git dft`, and a second diff view in lazygit, where `\|` switches (GitHub release) |
| [lazygit](https://github.com/jesseduffield/lazygit) | latest | Terminal UI for git |
| [glab](https://gitlab.com/gitlab-org/cli) | latest | GitLab CLI — merge requests, pipelines and issues from the terminal (gitlab.com `.deb`, replacing Ubuntu's much older apt package). Log in once per host with `glab auth login --hostname <your GitLab host>`. The token stays in `~/.config/glab-cli/`, which is not tracked |
| [gh](https://cli.github.com/) | latest | GitHub CLI — pull requests, actions and issues from the terminal (release `.deb`, checked against its sha256, replacing Ubuntu's older apt package). Installed next to glab, so either forge works. Log in with `gh auth login` |
| [bat](https://github.com/sharkdp/bat) | latest | Syntax-highlighted file viewer |
| [fzf](https://github.com/junegunn/fzf) | latest | General-purpose fuzzy finder (GitHub release) |
| [eza](https://github.com/eza-community/eza) | latest | Modern `ls` replacement with icons and git status (GitHub release — not in Ubuntu's apt repos until 23.10+) |
| [ripgrep](https://github.com/BurntSushi/ripgrep) | latest | Fast recursive search used by Telescope's live grep (GitHub release) |
| [fd](https://github.com/sharkdp/fd) | latest | Fast, `.gitignore`-aware file finder used by Telescope and fzf (GitHub release, whose binary is named `fd` directly, no `fdfind` symlink needed) |
| [zoxide](https://github.com/ajeetdsouza/zoxide) | latest | Smarter `cd` that learns your most-used directories (GitHub release) |
| [direnv](https://direnv.net/) | latest | Loads and unloads a directory's `.envrc` as you `cd` in and out. Powerlevel10k already has a segment for it (GitHub release) |
| [dust](https://github.com/bootandy/dust) | latest | `du` with a tree and bars, biggest first (GitHub release) |
| [duf](https://github.com/muesli/duf) | latest | `df` as a readable table of disks (GitHub `.deb`) |
| [yazi](https://github.com/sxyazi/yazi) | latest | Terminal file manager with image, PDF and video previews drawn through Kitty's graphics protocol. Start it with `y`, which leaves the shell in the directory you quit in. `Enter` goes into a directory rather than opening it in nvim (the official smart-enter plugin, vendored in `.config/yazi/plugins`) (GitHub release, with its `ya` plugin manager). Colours follow the theme picker: yazi's official flavors, and gruvbox-dark.yazi for Gruvbox |
| [btop](https://github.com/aristocratos/btop) | latest | Interactive process and resource monitor (GitHub release, theme following the active theme picker, background left transparent) |
| [jq](https://github.com/jqlang/jq) | latest | Command-line JSON processor, required by Claude Code status line (GitHub release) |
| [Bitwarden CLI](https://bitwarden.com/help/cli/) | latest | `bw`, backs the git credential helper for HTTPS remotes — see [Bitwarden for git credentials](git.md#bitwarden-for-git-credentials) (GitHub release `cli-v*`, native zip — no Node needed) |

All of these but gh and the Bitwarden CLI can be pinned in `versions` under their name in lowercase (`ripgrep=15.1.0`), and so can Ninja and StyLua below, as [Pinned tool versions](toolchain.md#pinned-tool-versions) describes.

**Build toolchain**

| Tool | Version | Description |
|---|---|---|
| [CMake](https://cmake.org/) | 4.4.2 | Cross-platform build system generator (GitHub release) |
| [ninja](https://github.com/ninja-build/ninja) | 1.13.2 | Fast build system, used with cmake (GitHub release) |
| [Meson](https://mesonbuild.com/) | latest | Build system for C projects that use it (`uv tool`, since apt's is too old for C23 projects, which need ≥ 1.4) |
| [Arm GNU Toolchain](https://gitlab.arm.com/tooling/gnu-toolchains-for-arm) | 15.3.rel1 | Bare-metal `arm-none-eabi-gcc`/`g++`/`gdb`/`objcopy`/etc. cross-toolchain (GitLab generic package — not packaged for apt at all) |
| [LLVM/Clang tools](https://github.com/llvm/llvm-project) | 18.1.8 | `clangd`, `clang-format`, `clang-tidy`, `clang`, `lld` (GitHub release, ~1-2GB download, 7-12GB extracted — only the entry points are symlinked out of the full LLVM tree, on `PATH` for Neovim and the CLI). Change it with `--llvm` — see [Choosing an LLVM version](toolchain.md#choosing-an-llvm-version) |
| [Rust](https://www.rust-lang.org/) | stable | `rustc`, `cargo`, `rustfmt`, `clippy`, `rust-analyzer` (official rustup installer). Also builds the tree-sitter CLI on glibc < 2.39 |

**Python**

| Tool | Version | Description |
|---|---|---|
| [uv](https://docs.astral.sh/uv/) | latest | Python versions, projects and virtualenvs — replaces pyenv + Poetry (standalone installer, updates itself with `uv self update` and never edits shell rc files). Not pinned: a newer uv reads older projects fine |

**Editor tooling**

| Tool | Version | Description |
|---|---|---|
| [tree-sitter CLI](https://github.com/tree-sitter/tree-sitter) | latest | Compiles Neovim treesitter parsers. Required by nvim-treesitter `main` (needs ≥ 0.26.1, but apt ships 0.20.8, so this is a GitHub release) |
| [Ruff](https://github.com/astral-sh/ruff) | 0.16.1 | Python linter/formatter (`uv tool`, on `PATH` for Neovim and the CLI) |
| [basedpyright](https://github.com/DetachHead/basedpyright) | latest | Python type checker (`uv tool`, on `PATH` for Neovim and the CLI) |
| [StyLua](https://github.com/JohnnyMorganz/StyLua) | latest | Lua formatter (GitHub release, on `PATH` for Neovim and the CLI) |
| [lua-language-server](https://github.com/LuaLS/lua-language-server) | latest | Lua language server for Neovim's `lua_ls` (GitHub release, unpacked into `~/.local/share` and linked into `~/.local/bin`, no sudo) |
| [shellcheck](https://www.shellcheck.net/) | latest | Lints shell scripts. `--verify` runs it on `install.sh` and the shell scripts in `.local/bin`, and fails on any warning (`uv tool`, from the `shellcheck-py` package) |

**Shell and fonts**

| Tool | Version | Description |
|---|---|---|
| [Oh My Zsh](https://ohmyz.sh/) | latest | Zsh framework |
| [Powerlevel10k](https://github.com/romkatv/powerlevel10k) | pinned commit | Zsh prompt theme |
| FiraCode Nerd Font | latest | Programming ligature font with Nerd Font icons |
| [Maple Mono NL](https://github.com/subframe7536/maple-font) | latest | Cursive italics for kitty, which Fira Code lacks. The build without ligatures, checked against the sha256 its release publishes |

**Applications**

| Tool | Version | Description |
|---|---|---|
| [Kitty](https://sw.kovidgoyal.net/kitty/) | latest | GPU-accelerated terminal |
| [Neovim](https://neovim.io/) | pinned `v0.12.6` | Code editor (release tarball). Pinned, not latest — see [Why Neovim is pinned](neovim.md#why-neovim-is-pinned) |
| [Visual Studio Code](https://code.visualstudio.com/) | latest | Code editor (Microsoft apt repo) |
| [Claude Code](https://claude.ai/code) | latest | Anthropic AI CLI (native installer in `~/.local/bin`, with auto-updates and no sudo) |
| [KiCad](https://www.kicad.org/) | 10.0 | Electronics design suite, from [KiCad's own PPA](https://launchpad.net/~kicad) for the series `kicad` pins in `versions` (`latest` takes the newest series the PPA has for this Ubuntu). Moving to another series swaps the PPA, and the normal `apt upgrade` in `--setup` then keeps it current. apt can't move KiCad down a series, so remove it first for that. If the package is installed but its files are gone, they are put back. Also `./install.sh --kicad` alone |
| [MCUViewer](https://mcuviewer.com/) | whatever you download | Real-time variable and SWO viewer for microcontrollers over SWD, a debug probe's interface. It went closed source, its GitHub releases carry no files and its downloads sit on mcuviewer.com under an EULA with no direct link. So the part installs the newest `MCUViewer-*.deb` in `~/Downloads` (`apt install` brings its dependencies, and it needs gdb 12.1 or newer), never replaces an installed copy with an older one, and says where to download when there is none. Also `./install.sh --mcuviewer` alone |

**Serial ports** — see [Serial ports](serial-ports.md)

| What | Description |
|---|---|
| `dialout` group | Adds you to it, so USB-serial adapters open without sudo or `chmod` |
| `98-ftdi-latency.rules` | Copied into `/etc/udev/rules.d`. Sets every FTDI port's latency timer to 1 ms on plug-in |
| `ports` | Lists USB serial ports, watches them being plugged in and out, and shares one on the network (linked into `~/.local/bin`) |
| ser2net | Newest ser2net and gensio built from source into `/usr/local`, with a disabled systemd unit, for `ports share`. Also `./install.sh --ser2net` alone |

**Power and memory**

| What | Description |
|---|---|
| CPU power rule | AMD laptops only, and only while power-profiles-daemon is too old to drive `amd-pstate` (0.10 on Ubuntu 22.04). That daemon's profiles never touch the CPU's energy/performance preference (EPP), which the kernel leaves at `performance`, on battery too. `/usr/local/sbin/set-epp` sets EPP from the power profile: Performance → `performance` and Power saver → `power`, on the charger or not. In Balanced the charger decides, `balance_performance` on it and `balance_power` on battery. It runs when the charger is plugged in or out (`99-amd-epp.rules`), when the profile changes from the panel, Waybar or `powerprofilesctl` (`epp-follow-profile.service`, which watches the daemon over D-Bus), and after resume (a `system-sleep` hook). Where the daemon handles `amd-pstate` (0.20+, Ubuntu 24.04 on) it is skipped, and removed if an older setup left it behind |
| zram swap | `zram-tools` with compressed swap in RAM: half its size, zstd, priority 100. `99-zram.conf` sets `vm.swappiness=150` and `vm.page-cluster=0`, tuned for swap that lives in RAM. Skipped where zram is already set up another way (`systemd-zram-generator`) |

**Logs and firewall**

| What | Description |
|---|---|
| journal cap | `50-max-size.conf` in `/etc/systemd/journald.conf.d` keeps the system logs to 500M. journald's default allows 10% of the disk, up to 4G |
| ufw | Ubuntu ships the firewall off. When it is off, `--setup` turns it on with incoming connections blocked and outgoing allowed, keeps SSH reachable where an SSH server is installed, and names any listener the firewall now hides. A firewall already on is left as it is. `ports share` opens its TCP ports itself — see [Serial ports](serial-ports.md) |

**Boot menu, splash and login screen**

| What | Description |
|---|---|
| GRUB theme | The boot menu in the theme's colours: the menu straight on the niri wallpaper's glows, with no panel, the selected entry in the accent colour beside an accent rail and the rest dimmed, a countdown bar and the keys to press. Copied into `/boot/grub/themes/dotfiles`, which `GRUB_THEME` points at, so `--theme` switches it without `update-grub` (it asks for sudo only when the theme actually changes). The text is Terminus (`fonts-terminus-otb`, installed if missing), converted with `grub-mkfont`: GRUB draws fonts as 1-bit bitmaps, which leaves an outline font like FiraCode ragged, while a bitmap font stays sharp. Only where GRUB is the bootloader. `/etc/default/grub` is backed up to `grub.dotfiles-bak` first |
| Menu icons | Earlier versions of `--setup` added `--class` to `/etc/grub.d/10_linux` and `30_uefi-firmware` for two menu icons. Both are `grub-common` conffiles, and an edited conffile stops `apt` at a prompt nothing answers. `--setup` now puts each back to the stock file, but only where removing that word gives exactly the file the package shipped
| `GRUB_GFXMODE` | Every screen this machine boots on, so the menu comes up at that screen's own resolution: the built-in panel's native mode, then each monitor GNOME has seen (`~/.config/monitors.xml`), then 1920x1080 and `auto`. Modes taller than 1600 are left out — GRUB can't scale, so the menu would be tiny on a 4K screen |
| Boot splash | Plymouth's splash while Ubuntu starts, shuts down or restarts, instead of Ubuntu's (the firmware's logo again, a spinner and the Ubuntu logo). It carries on from the boot menu: the same background and bar in the theme's colours, with "Starting Ubuntu", "Shutting down" or "Restarting" under it in Terminus. A short piece of the bar slides to and fro, like a spinner: Plymouth's estimate of how far a boot has got is too rough for a filling bar. A disk password (LUKS) or an fsck message shows there too. Copied into `/usr/share/plymouth/themes/dotfiles` and made Plymouth's theme with `update-alternatives`. `--theme` switches it. Plymouth starts from the root file system here, a few seconds into the boot, so a theme change needs nothing rebuilt. Where the initramfs carries Plymouth (`FRAMEBUFFER=y`, e.g. for a disk password), that is rebuilt too, about 15 seconds a kernel. Putting it there on purpose was tried and dropped: it hid fsck's "clean, … blocks" line before the splash, but made the kernel stage 1.5 s slower. Ubuntu's splash back: `sudo update-alternatives --auto default.plymouth` (the dotfiles' is registered below Ubuntu's own, and chosen by hand), plus `sudo update-initramfs -u -k all` where the initramfs carries Plymouth. The next `--setup` makes it the dotfiles' again |
| Login background | Ubuntu's login screen (GDM) as it is, with the desktop's wallpaper behind it (`~/.config/niri/wallpaper`, or the theme's glow where there is none). GDM takes its look from one file, chosen by the `gdm-theme.gresource` alternative: `--setup` rebuilds Yaru's with the picture added and one rule at the end of its stylesheets, into `/usr/share/gnome-shell/theme/dotfiles`. `--theme` updates it. The wallpaper keys can't (it needs sudo), so after changing the wallpaper run `./install.sh --login-bg`. It shows from the next time the login screen starts. A Yaru update is picked up by the next `--setup` or `--login-bg`. Ubuntu's back: `sudo update-alternatives --auto gdm-theme.gresource` |

The themes in `grub/themes` are written by `grub/generate.py` (Python with Pillow) from the repo's kitty, GTK and wallpaper files — re-run it after changing a palette, and check the result in real GRUB with `grub/preview.sh STUB [WxH ...]`, which boots it in QEMU (needs `qemu-system-x86 ovmf xorriso mtools`). Neither runs during `--setup`. Likewise `plymouth/generate.py` writes the splashes in `plymouth/themes`, borrowing `grub/generate.py`'s colours and background.

## Machine-local files

These files are **not** tracked in dotfiles — they are machine-specific and generated during setup:

| File | Purpose |
|---|---|
| `~/.gitconfig.local` | Git name and email for this machine (`--identity` writes them, and other keys you add, such as a signing key, are kept) |
| `~/.zshrc.local` | Shell overrides for this machine (copied from a profile template) |
| `~/.ssh/config.local` | SSH hosts for this machine (copied from a profile template), read before the shared `~/.ssh/config` — see [SSH](ssh.md) |
| `~/.zprofile` | Gets one marked line from `install.sh` that puts `~/.local/bin` and kitty on the PATH of the desktop session, which starts through a zsh login shell and never reads `~/.zshrc`. The rest of the file is yours |
| `~/.config/dotfiles/components` | The parts the [install menu](#the-install-menu) picked, one `+id` or `-id` per line. `--setup` keeps exactly these up to date. Delete it to go back to the defaults |
| `~/.config/dotfiles/versions` | Version overrides for this machine, in the format of the repo's `versions` file. The menu's version picks and `--pin` write it |
| `~/.config/niri/local.kdl` | niri settings for this machine: the keyboard layout (`--niri` copies GNOME's) and monitor positions — see [niri](niri.md#this-machines-settings) |
| `~/.config/gtk-3.0/session.css`, `~/.config/gtk-4.0/session.css` | Links the repo's two `gtk.css` import. `--niri` makes each point at `/dev/null` when there is none yet. At each login niri points them at `frosted.css` and GNOME back at `/dev/null`, so `install.sh` never replaces one that exists |
| `~/.claude/settings.json` | Claude Code settings: your model, effort, theme, permissions. A plain file, **not** a symlink: `install.sh` overlays the repo's stable `.claude/settings.base.json` (env, hooks, status line, plugins) onto it, so changing the model or theme never dirties the repo. Repo keys win. To change a hook, edit the base file and re-run `./install.sh`. The merge never removes anything. A key or permission rule deleted from `settings.base.json` stays in each machine's `settings.json` until you remove it there by hand |

Never put `BW_SESSION` (the unlocked Bitwarden vault key) in either file — see [Bitwarden for git credentials](git.md#bitwarden-for-git-credentials).

Templates for `~/.zshrc.local` live in the repo as `.zshrc.local.personal` and `.zshrc.local.work`, and for `~/.ssh/config.local` as `.ssh/config.local.personal` and `.ssh/config.local.work`. Add shared personal/work shell config there. Add truly machine-specific things (API keys, VPN aliases) directly to `~/.zshrc.local`.
