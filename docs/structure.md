# Structure

```
dotfiles/
├── .claude/
│   ├── CLAUDE.md                      # global instructions, linked to ~/.claude/CLAUDE.md
│   ├── settings.base.json             # stable part of ~/.claude/settings.json, merged in by install.sh
│   ├── handover-notice.sh             # SessionStart hook — says a HANDOVER.md is waiting
│   ├── nvim-checktime.sh              # PostToolUse hook — tells running nvim to reload files Claude wrote
│   ├── statusline-git.sh
│   └── skills/
│       └── handover/                  # the handover skill, linked into ~/.claude/skills
├── .config/
│   ├── autostart/                     # niri: GNOME autostarts it has no use for skipped (nm-applet, Snap's helper, calendar alarms, …); GNOME keeps its own
│   │   └── dotfiles-gtk-solid.desktop # in GNOME, points session.css back at nothing, so GTK windows stay solid
│   ├── bat/
│   │   ├── config.{variant}           # bat's theme per variant, linked from ~/.config/bat/config
│   │   └── themes/                    # the Catppuccin .tmTheme files bat loads
│   ├── btop/
│   │   └── themes/
│   │       └── {variant}.theme        # Catppuccin/Gruvbox/Dracula theme per variant
│   ├── delta/
│   │   ├── catppuccin.gitconfig
│   │   ├── gruvbox.gitconfig
│   │   └── dracula.gitconfig
│   ├── eza/
│   │   └── {variant}.yml              # Catppuccin/Gruvbox/Dracula theme per variant
│   ├── fastfetch/
│   │   └── config.jsonc               # the system summary (replaces neofetch), drawn in the terminal's own colours
│   ├── kitty/
│   │   ├── kitty.conf
│   │   ├── ssh.conf                   # kitten ssh: no shared connections to local-network machines
│   │   ├── tab_bar.py
│   │   └── {variant}.conf             # colours per theme, linked from ~/.config/kitty/current-theme.conf
│   ├── fzf/
│   │   └── {variant}.sh               # fzf's colours per theme, linked from ~/.config/fzf/active.sh
│   ├── fuzzel/
│   │   └── {variant}.ini              # niri's launcher, one whole config per theme (fuzzel has no include)
│   ├── gtk-3.0/
│   │   ├── gtk.css                    # GTK 3 apps: imports colors.css and session.css, then fixes to adw-gtk3 (Files 42's path bar)
│   │   ├── frosted.css                # see-through libhandy windows, linked from session.css in niri
│   │   └── {variant}.css              # GTK apps' colours (libadwaita and adw-gtk3); ~/.config/gtk-3.0/colors.css links to one
│   ├── gtk-4.0/
│   │   ├── gtk.css                    # libadwaita apps' colours from colors.css, then session.css (a machine-local link)
│   │   └── frosted.css                # see-through libadwaita windows, which niri blurs behind, linked from session.css in niri
│   ├── lazygit/
│   │   ├── config.yml
│   │   └── {variant}.yml              # Catppuccin/Gruvbox/Dracula theme per variant, merged via LG_CONFIG_FILE
│   ├── mako/
│   │   └── {variant}.conf             # niri's notification daemon, one whole config per theme
│   ├── niri/
│   │   ├── config.kdl                 # the niri session: layout, startup programs, key bindings
│   │   ├── wallpapers/                # {variant}.svg glow per theme; sources: community ones --niri fetches and blurs
│   │   └── {variant}.kdl              # focus ring, overview and Alt+Tab colours; ~/.config/niri/theme.kdl links to one
│   ├── p10k/
│   │   └── {variant}.zsh              # Catppuccin/Gruvbox/Dracula Powerlevel10k colors per variant
│   ├── swaylock/
│   │   └── {variant}.conf             # niri's lock screen colours
│   ├── waybar/
│   │   ├── config.jsonc               # the niri session's bar: workspaces, window, system readouts
│   │   ├── modules.jsonc              # the module definitions and layout both bars include
│   │   ├── style.css
│   │   ├── {variant}.css              # colour definitions; ~/.config/waybar/theme.css links to one
│   │   └── {variant}.jsonc            # icon colours per theme (Slack's mention dot), linked from ~/.config/waybar/theme.jsonc
│   ├── yazi/
│   │   ├── keymap.toml                # Enter goes into a directory (smart-enter)
│   │   ├── {variant}.toml             # the flavor each theme uses; ~/.config/yazi/theme.toml links to one
│   │   ├── flavors/                   # vendored yazi flavors, one per theme, with their licences
│   │   └── plugins/
│   │       └── smart-enter.yazi/      # official plugin, vendored
│   ├── zsh-syntax-highlighting/
│   │   └── {variant}.zsh              # Catppuccin/Gruvbox/Dracula theme per variant
│   └── nvim/
│       ├── init.lua
│       ├── stylua.toml                # 4-space indents for <leader>cf (StyLua defaults to tabs)
│       ├── after/
│       │   └── queries/
│       │       ├── c/
│       │       │   └── textobjects.scm    # custom @shift capture for bitshifts
│       │       └── cpp/
│       │           └── textobjects.scm
│       └── lua/
│           ├── vim-options.lua
│           ├── external-edits.lua     # reload-on-external-change + auto-save clobber guard
│           └── plugins/
│               ├── alpha.lua
│               ├── autosave.lua
│               ├── autopairs.lua
│               ├── blink.lua
│               ├── conform.lua
│               ├── dropbar.lua
│               ├── gitsigns.lua
│               ├── hardtime.lua
│               ├── hlchunk.lua
│               ├── lazygit.lua
│               ├── lsp-config.lua
│               ├── lualine.lua
│               ├── neo-tree.lua
│               ├── noice.lua
│               ├── persistence.lua
│               ├── rainbow-delimiters.lua
│               ├── surround.lua
│               ├── telescope.lua
│               ├── theme.lua
│               ├── todo-comments.lua
│               ├── treesitter-context.lua
│               ├── treesitter.lua
│               ├── which-key.lua
│               └── zen-mode.lua
├── .gitconfig
├── .local/
│   ├── bin/
│   │   ├── git-credential-bw          # git credential helper — HTTPS logins from the Bitwarden vault
│   │   ├── ports                      # list / watch USB serial ports, share one on the network
│   │   ├── bluetooth-menu             # niri: paired Bluetooth devices in fuzzel, from Waybar's Bluetooth icon
│   │   ├── column-width               # niri: Super+= / Super+- widen or narrow the column by 10%, capped at full width
│   │   ├── battery-notify             # niri: low-battery warnings, power-saver at 20%
│   │   ├── launcher-icons             # niri: PNG copies of launcher icons fuzzel can't draw (XPM, ICO)
│   │   ├── lock-screen                # niri: swaylock-effects, clock and second time zone over the wallpaper (PNG-cached)
│   │   ├── night-light                # niri: warmer screen colours on a schedule or by hand, through wl-gammarelay-rs
│   │   ├── osd                        # niri: volume / brightness keys, with a level pop-up
│   │   ├── power-menu                 # niri: lock / suspend / log out / reboot / shut down, in fuzzel
│   │   ├── sound-output               # niri: pick where sound plays, in fuzzel, from Waybar's volume
│   │   ├── waybar-calendar            # niri: Waybar's date and time, with a Monday-first calendar tooltip
│   │   ├── wallpaper                  # niri: cycle the theme's wallpapers (Super+Alt+W); --fetch blurs the community ones
│   │   ├── waybar-cast                # niri: Waybar's red pill while the screen is shared or recorded
│   │   ├── waybar-io                  # niri: Waybar's disk readout, network speed in its tooltip
│   │   ├── waybar-launch              # niri: Waybar with the full bar on one screen, slim ones elsewhere
│   │   ├── waybar-thermal             # niri: Waybar's CPU temperature and fan speed
│   │   ├── wifi-menu                  # niri: nearby Wi-Fi networks in fuzzel, from Waybar's Wi-Fi icon
│   │   └── xclip                      # niri: answers xclip from the Wayland clipboard
│   └── share/
│       └── gtksourceview-4/
│           └── styles/
│               └── {variant}.xml      # Text Editor's colours (gedit, GNOME Text Editor); linked into gtksourceview-4 and -5
├── .p10k.zsh
├── .ssh/
│   ├── config                         # shared client settings, includes ~/.ssh/config.local first
│   ├── config.local.personal          # ~/.ssh/config.local template, personal profile
│   └── config.local.work              # ~/.ssh/config.local template, work profile (local-network block)
├── .zshrc
├── .zshrc.local.personal
├── .zshrc.local.work
├── docs/                              # the pages README.md links to, one per topic
├── etc/
│   ├── sysctl.d/
│   │   └── 99-zram.conf               # copied to /etc by --setup: swappiness for zram swap
│   ├── systemd/
│   │   ├── journald.conf.d/
│   │   │   └── 50-max-size.conf       # copied to /etc by --setup: system logs kept to 500M
│   │   └── system/
│   │       ├── epp-follow-profile.service  # copied to /etc by --setup with 99-amd-epp.rules: re-applies EPP on a profile change
│   │       └── ser2net.service        # copied to /etc by --setup / --ser2net: the source-built ser2net, for ports share
│   └── udev/
│       └── rules.d/
│           ├── 98-ftdi-latency.rules  # copied to /etc by --setup: 1 ms latency on every FTDI port
│           └── 99-amd-epp.rules       # copied to /etc by --setup on AMD laptops with an old power-profiles-daemon: runs set-epp on plug/unplug
├── LICENSE                            # MIT
├── README.md                          # overview and quick start
├── grub/
│   ├── generate.py                    # writes themes/: the boot menu per theme, from kitty, GTK and the niri wallpaper
│   ├── preview.sh                     # boots a theme in real GRUB (QEMU) and screenshots it
│   ├── icons/                         # catppuccin/grub's OS icons (MIT), recoloured per theme by generate.py
│   └── themes/
│       └── {variant}/                 # one GRUB theme per theme; --setup / --theme copy it to /boot/grub/themes/dotfiles
├── install.sh
├── plymouth/
│   ├── generate.py                    # writes themes/: the boot splash per theme, from grub/generate.py's colours
│   └── themes/
│       └── {variant}/                 # one Plymouth theme per theme; --setup / --theme copy it, with GRUB's background, to /usr/share/plymouth/themes/dotfiles
├── patches/
│   ├── swaylock-effects/             # applied by --niri before building: second-time-zone adds the lock screen's extra clock
│   └── waybar/                       # applied by --niri before building, so a stopped player hides the media module (22.04/ only on Ubuntu 22.04)
├── usr/                               # copied to / by --setup alongside 99-amd-epp.rules
│   ├── lib/systemd/system-sleep/
│   │   └── set-epp                    # re-applies EPP after resume
│   └── local/sbin/
│       ├── epp-follow-profile         # run by epp-follow-profile.service: set-epp on every power-profile change
│       └── set-epp                    # EPP from the power profile, and in Balanced from the charger
└── versions                           # exact tool versions --setup and --niri install
```
