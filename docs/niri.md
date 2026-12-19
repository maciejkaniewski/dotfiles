# niri

[niri](https://github.com/niri-wm/niri) is a scrollable-tiling Wayland compositor. Every window opens as a full-height column on a strip that scrolls sideways, so opening a window never shrinks the others. Each monitor has its own strip, and workspaces stack vertically on it, with an empty one always at the end.

It is opt-in and sits beside GNOME rather than replacing it: the install menu (`./install.sh`) offers it in its Desktop step, off by default, and `./install.sh --niri` adds it later. Either way you get a **niri** entry in the gear menu on the login screen, and GNOME stays one logout away.

## Install

Tick it in the menu's Desktop step, or, on a machine that's already set up:

```bash
./install.sh --niri
```

- **Built from source, at the versions in [`versions`](../versions):** niri, xwayland-satellite (runs X11 apps), Waybar, swaylock-effects (the lock screen, patched for a second clock) and fuzzel (the launcher and menus, with pixman 0.46 and fcft built in), into `/usr/local/bin`. Ubuntu 24.04 packages none of the first two, its Waybar 0.9.24 predates the niri modules, and its fuzzel 1.9.2 can't hide the search line or match against a column the menu doesn't show (`--hide-prompt`, `--match-nth`), which the power menu needs. 26.04 has Waybar 0.15 but still no niri, and the same apt packages under the same names. bluetui (pairing Bluetooth devices) and wl-gammarelay-rs (night light's colours) are built from crates.io at their latest releases, into `~/.local/bin`. The builds need Rust and take about 15 minutes the first time. niri's binary is installed stripped (about 26 MB rather than 133). Once niri is installed, `--setup` rebuilds only when a pin moves.
- **Downloaded, at the version in `versions`:** adw-gtk3, the GTK 3 theme that takes the theme's colours, into `~/.local/share/themes`. Ubuntu doesn't package it.
- **From apt:** mako (notifications), swayidle (locking when idle), swaylock (only for its PAM file, which swaylock-effects uses), swaybg (wallpaper), the GNOME polkit agent (password prompts, run through X11 since on Wayland it crashes as soon as it's asked), playerctl (media keys), wdisplays (arranging screens), and the build dependencies.
- **snapd-desktop-integration's theme installs off:** it would otherwise try to install a theme snap matching the Papirus icons at every login, asking for a password. `--niri` disconnects its `snap-themes-control` plug. Everything else it does stays.
- **Launcher icons fuzzel can't show:** fuzzel draws PNG and plain SVG only. A launcher whose icon is an XPM or ICO file (STM32CubeIDE's, STM32CubeProgrammer's) gets a PNG copy in `~/.local/share/icons/dotfiles`. An icon Papirus doesn't have is taken from the app's own files, system, `/usr/local` or flatpak. If its SVG wraps a bitmap, which fuzzel draws blank (DSView's, PrusaSlicer's G-code viewer's), or it's only under `/usr/local/share`, where fuzzel doesn't find it by name, the launcher gets the largest PNG there, or a PNG made from the SVG. ARandR, whose `display` icon Papirus lacks, and wdisplays, whose SVG fuzzel draws blank, get Papirus's display-settings one. Each is a copy of the launcher in `~/.local/share/applications`, removed again once the original is uninstalled and made again once an update changes it. `.local/bin/launcher-icons` does this, and niri runs it at every login, so an app installed since is fixed by the next one.
- **Configs:** `.config/niri/config.kdl` and Waybar's config and stylesheet are symlinked, and `~/.config/niri/local.kdl` is written with this machine's keyboard layout and each screen's scale, all copied from GNOME.
- **Wallpapers:** the community wallpapers listed in `.config/niri/wallpapers/sources` (by repo, pinned commit and path) are downloaded once each and recoloured with Pillow into every variant of their family, in `~/.local/share/wallpapers/{variant}/`. Only the list is in this repo, since the images are other people's work under their collections' terms. `wallpaper --fetch` does it again, skipping ones already made. A folder made with older settings is made again.

Then log out, pick niri from the gear on the login screen, and press `Super+Shift+/` for the list of key bindings.

### Ubuntu 22.04

`--niri` works on 22.04 too, with more of it built from source, at the pins under "Ubuntu 22.04 only" in [`versions`](../versions). It takes about 10 minutes more than on 24.04.

- **niri needs libinput 1.21**, and 22.04 has 1.20, which GNOME uses. A newer libinput goes to `/opt/niri-deps`, which isn't on the system's library path: niri finds it there by rpath, and GNOME keeps the system's. The same goes for libdisplay-info, which 22.04 doesn't package. `./install.sh --verify` checks niri loads that libinput.
- **No screen sharing**: 22.04's PipeWire (0.3.48) is too old for niri's bindings, so niri is built without it.
- **X11 apps** need Xwayland 23.1 (22.04 has 22.1), built into `/opt/niri-deps/xwayland` with the libwayland it needs, and linked as `/usr/local/bin/Xwayland`. GNOME starts `/usr/bin/Xwayland` by its full path, so it keeps its own.
- **Waybar** builds with a newer wayland-protocols (in `/opt/niri-deps`), its own fmt and spdlog, and `patches/waybar/22.04/` for 22.04's gcc 11.
- **Built into `/usr/local/bin`**, as 22.04 lacks them or has them too old: swayidle (22.04's speaks only KDE's idle protocol), and cliphist (its released binary).
- **mako's AppArmor profile** (22.04's mako 1.6) lets it read only `~/.config/mako/config` itself, not the theme file in this repo that it links to, and doesn't let it claim the notification service on D-Bus, so mako quit at login and no notification or volume pop-up showed. `--niri` allows those two in the profile's local override, `/etc/apparmor.d/local/fr.emersion.Mako`.

Each of these leaves a stamp in `/usr/local/share/dotfiles/`, so `--setup` rebuilds one only when its pin moves. Deleting a stamp rebuilds it on the next run.

## What runs in the session

| Part | Tool |
|---|---|
| Bar | Waybar, as rounded islands. The **main screen** gets the full bar: workspaces (with an icon per window), what's playing, the clock, system readouts (CPU, memory, disk, temperature and fan speed, a crossed-out fan when it's stopped, serial adapters), apps' tray icons (Slack and the like), then the controls in an island for each kind: connections (Wi-Fi and Bluetooth), the screen (keep-awake, night light), sound (volume, mic) and power (power mode, battery, power menu). The **other screens** get a slim bar with their workspaces as dots and the clock. `Super+Shift+B` makes the focused screen the main one, remembered by make, model and serial in the machine-local `~/.config/waybar/main-output`. When that screen isn't connected, the laptop's takes over. `.local/bin/waybar-launch` runs Waybar this way and restarts it when screens come or go. Hovering over the clock shows the month (weeks from Monday, weekends in red) |
| Launcher | fuzzel (`Super+D`) |
| Notifications | mako |
| Network | Waybar's Wi-Fi icon shows the signal, or a cable while on one. Hover for the network and address. Click for nearby networks in fuzzel (`.local/bin/wifi-menu`): signal, a lock on secured ones, the current one ticked. Pick one to connect, with the password asked in fuzzel for a new secured network. Wi-Fi off or on and all settings (GNOME Settings' Wi-Fi page) come last. nm-applet isn't started (`.config/autostart/nm-applet.desktop`), so the tray holds only apps' icons. Nor is Snap's autostart helper (`.config/autostart/snap-userd-autostart.desktop`), which in niri only failed at login, nor four more of GNOME's autostarts that niri has no use for: Evolution's calendar alarms (which bring up its calendar, contacts and online-accounts services, about 200 MB), Déjà Dup's backup monitor, Geoclue's demo agent and the print-queue tray icon. GNOME still runs those it ran before |
| Power mode | Waybar's power-mode icon (GNOME's power-saver, balanced and performance, from power-profiles-daemon): click for the next mode, right-click for the previous one |
| Sound | Waybar's volume. Clicking opens pulsemixer in a floating kitty (per-app volume, devices). Right-click picks where sound plays, in fuzzel (`.local/bin/sound-output`): the outputs that can play now, a monitor's speakers by the monitor's name, the current one ticked, and mute last. What's playing moves to the pick. Beside it, the mic turns red and crossed out while muted. Click it to mute or unmute, as the mic-mute key does |
| Bluetooth | Waybar's Bluetooth icon, crossed out while the adapter is switched off (Waybar is built with rfkill for that). Hover for the connected devices. Click for the paired ones in fuzzel (`.local/bin/bluetooth-menu`), connected ones first with a tick and their battery when they report it: pick one to connect it, or to disconnect it if it's connected. Bluetooth off or on and pairing a new device come last. Pairing opens [bluetui](https://github.com/pythops/bluetui) in a floating kitty |
| Lock and idle | `.local/bin/lock-screen`: swaylock-effects (built from source, patched by `patches/swaylock-effects/second-time-zone.patch`) over the theme's wallpaper, with the time and date in the ring and, under them, the first zone of `~/.config/waybar/timezones` ("10:45 EST", the time only). Only the main screen, the one with the full bar, gets the ring. The other screens show the wallpaper alone (`patches/swaylock-effects/main-output-only.patch`, told the screen by `waybar-launch --main`). Plain swaylock over the wallpaper if swaylock-effects is missing. A blurred community wallpaper is a JPEG and loads at once. For a glow SVG, which swaylock takes about a second to draw, it uses a PNG of it kept in `~/.cache/lock-screen`. Either way it appears at once, within a tenth of a second, with no fade. |
| Media | Waybar shows what's playing (Spotify, a browser tab: anything that speaks MPRIS) and hides when nothing is. Click to play or pause, right-click or scroll down for the next track, middle-click or scroll up for the previous. Waybar is built with libplayerctl for this, and patched (`patches/waybar/mpris-hide-stopped.patch`) so a stopped player hides it too: upstream leaves the last title on the bar, as if still playing, when a browser tab's video ends |
| Disk and network | Waybar shows how full `/` is. Hover for free space and the current download and upload speed of whichever interface has the default route (`.local/bin/waybar-io`) |
| Power menu | `.local/bin/power-menu`: lock, suspend, log out, reboot or shut down, picked in fuzzel with the arrows and Enter or the mouse. It has no search line, and typing leaves the list as it is: fuzzel matches what's typed against a hidden column that every input fits |
| Clipboard history | cliphist stores what you copy, text and images |
| Volume and brightness | The keys go through `.local/bin/osd`, which changes the level and shows it as a pop-up with a progress bar that replaces itself rather than stacking |
| Battery | `.local/bin/battery-notify` warns at 15% and urgently at 5% while discharging, and switches to power-saver at 20% (back to the previous mode on the charger), as GNOME does. Waybar shows the time left in brackets beside the charge on battery, and the time to full while charging. Hovering gives the power draw in watts |
| Serial ports | `ports --notify` sends a notification whenever a USB serial adapter is plugged in or out, and Waybar shows how many are plugged in (`ports --waybar`, updated on each plug rather than polled): hover lists them, click opens `ports -w` |
| Notifications | mako, with app icons, one stacked notification per app (with a count), and urgent ones kept until dismissed. `Super+N` brings back the last one, `Super+Shift+N` dismisses all |
| Clipboard for X11 tools | `.local/bin/xclip` answers xclip from the Wayland clipboard in a Wayland session. xwayland-satellite's X11 copy can lag, and tools that try xclip first (Claude Code's image paste) pasted a stale screenshot |
| Night light | `.local/bin/night-light`: warmer colours on a schedule, 20:00 to 06:00 unless you change it, fading in over the first hour and out over the last. It sets them through [wl-gammarelay-rs](https://github.com/MaxVerevkin/wl-gammarelay-rs), built from crates.io, which changes the warmth without flashing back to normal colours first. Waybar's moon button (yellow while warm, grey while not) switches it on or off now, with a fade, overriding the schedule until you go back to it or log in again. Right-click opens a small window in the top-right corner. Its slider sets only the warmth, in seven levels from 5500 K to 2500 K. Under it are the schedule's start and end times, in half-hour steps with − and + or by scrolling over them. Both are kept across logins. The screen shows the level while the window is open. Afterwards it goes back to what the schedule or your click says, so by day a new level waits for the evening. Click elsewhere or press Enter to keep your changes, or press Esc to undo them. After a click has overridden the schedule, the slider also has a Schedule button to go back to it. Scrolling on the button steps the warmth too |
| Wallpaper | swaybg. By default the theme's own glow, `.config/niri/wallpapers/{variant}.svg` (its dark tones with soft glows of its accents). `Super+Alt+W` cycles on through its family's community wallpapers ([Catppuccin](https://github.com/zhichaoh/catppuccin-wallpapers), [CozyPixels](https://github.com/SleepyCatHey/CozyPixels), [Dracula](https://github.com/dracula/wallpaper), [Gruvbox](https://github.com/AngelJumbo/gruvbox-wallpapers)), recoloured into the glow's own colours and blurred into soft fields, so each variant has its own set (`.local/bin/wallpaper`). Switching between variants of a family keeps the same picture in the new colours. Switching family goes back to the glow |
| Files | Thunar, set as the app for folders (`xdg-open .`, `o`), instead of GNOME Files, which waits on GNOME's Tracker indexer and stays tied to the terminal. yazi (`Super+E`, `y`) for the terminal |
| Settings | GNOME's Settings app (`Super+,`) for Wi-Fi, Bluetooth and sound. Monitors: wdisplays to try an arrangement out (niri doesn't save what it sets), `local.kdl` to keep one |
| X11 apps | xwayland-satellite, which niri starts by itself when the first X11 app connects |
| Screen sharing | xdg-desktop-portal-gnome, so call apps can share one window or a whole screen. A shared window gets a red border. For a shared screen, and while anything records it, Waybar shows a red "sharing" pill by the clock on every screen (`.local/bin/waybar-cast`, from niri's list of screencasts). Likewise, a red microphone appears there while any app records from a mic. Hover names the app |

**VS Code** picks its password store by recognising the desktop, and doesn't know niri. `--niri` therefore sets `"password-store": "gnome-libsecret"` in `~/.vscode/argv.json`, the same keyring VS Code uses under GNOME.

**No duplicated status bar.** Waybar shows the readouts kitty's tab bar shows under GNOME, in the same colours. Under niri, kitty's bar drops them and keeps only the host and IP of the active window, which follow it into ssh sessions. kitty checks for niri through `NIRI_SOCKET`, so the same `tab_bar.py` serves both sessions.

## Key bindings

`Super` is the modifier for everything, so nothing clashes with kitty's `Alt` bindings for moving between its splits.

| Key | Action |
|---|---|
| `Super+T` or `Super+Enter` | kitty |
| `Super+D` | Launcher |
| `Super+E` | yazi in kitty |
| `Super+Q` | Close the window |
| `Super+Shift+Q` | Close every window on this workspace (apps can still ask to save). The empty workspace then goes |
| `Super+←/→` or `Super+H/L` | Focus the column to the left or right |
| `Super+↑/↓` or `Super+K/J` | Focus the window above or below in the column |
| `Super+Ctrl+` direction | Move the column or window |
| `Super+Shift+` direction | Focus the monitor that way |
| `Super+Shift+Ctrl+` direction | Move the column to the monitor that way |
| `Super+Alt+` arrow | Move the whole workspace to the monitor that way |
| `Super+1`…`9`, `Super+U/I` | Go to a workspace, or the one below or above |
| `Super+Ctrl+1`…`9` | Move the column to a workspace |
| `Super+Home` / `Super+End` | Focus the first / last column. With `Ctrl`, move the column there |
| `Super+R` / `Super+Shift+R` | Cycle the column width forwards / back through a quarter, a third, a half, two thirds, three quarters and full |
| `Super+F` / `Super+Shift+F` | Maximise the column / fullscreen the window, which covers the bar too |
| `Super+Ctrl+F` | Widen the column into the free space beside it |
| `Super+B` | Hide or show the bar. Windows take the space |
| `Super+Shift+B` | Make the focused screen the main one, with the full bar |
| `Super+C` | Centre the column |
| `Super+-` / `Super+=` | Narrow or widen the column by 10%, never past full width (`.local/bin/column-width`) |
| `Super+[` / `Super+]` | Pull a window into the neighbouring column, or push it out into its own |
| `Super+W` | Show the column as tabs |
| `Super+V` / `Super+Shift+V` | Float the window, or tile it again / move the focus between floating and tiled windows |
| `Super+O` | Overview of every workspace |
| `Print` or `Super+Shift+S`, `Ctrl+Print` or `Super+Shift+A`, `Alt+Print` or `Super+Shift+W` | Screenshot a region, the screen, the window (saved to `~/Pictures/Screenshots` and copied) |
| `Super+Alt+L` | Lock the screen |
| `Super+Shift+P` | Switch the monitors off. A key or the mouse switches them on again |
| `Super+Alt+W` | Next wallpaper |
| `Ctrl+Alt+Delete` | Power menu |
| `Super+Shift+C` | Clipboard history: pick an entry to copy it back, then paste with `Ctrl+V` |
| `Super+,` | GNOME Settings |
| `Alt+Tab`, ``Alt+` `` | Switch to a recent window, or between windows of the same app, with previews (also `Super+Tab`). Keep holding `Alt` and press `Tab` again to go further back. In the switcher, `W`, `O` and `A` narrow it to this workspace, this screen or everything |
| `Super+Escape` | Let a VM or remote desktop have the keyboard shortcuts |
| `Super+Shift+E` | Log out |
| `Super+N` / `Super+Shift+N` | Bring back the last notification / dismiss all |
| `Super+Shift+/` | Show every binding |

The volume, brightness and media keys work as usual, also on the lock screen.

## Look

- The focused window has a gradient focus ring (the theme's accent into its second colour) and a soft glow in the accent colour. Windows you're not in fade slightly (92% opacity).
- Floating windows cast a deeper drop shadow and blur what's behind them, so they read as lifted above the tiles. They blur the windows under them too (`xray false`). niri's default blur shows only the wallpaper and skips them. That kind of blur is experimental in niri: it's redone whenever the window moves, and it's missing during the window's open and close animations.
- A window shared in a call has a red border for as long as it's shared.
- Closing the laptop's lid with a monitor attached turns its screen off, so its windows and the bar move to the monitors. niri does that itself. Undocked, the lid suspends as usual (logind).
- The wallpaper sits in the overview's backdrop, so in `Super+O` the workspaces float over it. Workspaces themselves are transparent, so it shows behind windows as usual.
- GTK apps take the theme's colours. libadwaita apps (Files, Settings, Calculator, file pickers) ignore the GTK theme and draw with libadwaita's named colours, which `.config/gtk-3.0/{variant}.css` redefines. GTK 3 apps draw with the same ones under adw-gtk3, which `--niri` downloads into `~/.local/share/themes` (without it, they get the Yaru accent closest to the theme: purple, or olive for Gruvbox).
- Files 42 (22.04's, a GTK 3 app) draws its path bar as one pill with flat folder buttons, as Files 43 and later do. Under adw-gtk3 every folder had its own raised pill, which looked like nested tabs. The rules are in `.config/gtk-3.0/gtk.css`, which GTK 4 apps don't import, so 24.04's Files is unaffected.
- Text Editor's text area is drawn by a GtkSourceView colour scheme, which the GTK theme doesn't reach, so the repo has one per theme (`.local/share/gtksourceview-4/styles/{variant}.xml`, linked for gedit on 22.04 and GNOME Text Editor on 24.04), and `--theme` selects it. Unlike the rest of GTK, an open window switches straight away. This works in GNOME too.
- libadwaita and libhandy windows are frosted like kitty, in niri only. `.config/gtk-4.0/gtk.css` imports those colours and `session.css`, a machine-local link that niri points at `frosted.css` at login and GNOME at `/dev/null` (`.config/autostart/dotfiles-gtk-solid.desktop`), since GNOME has no blur behind them. `frosted.css` makes the window's own background 70% opaque and sidebars half that over it, and Files' content pane clear. niri blurs behind every see-through window. Menus and dialogs stay solid. When a narrow window's sidebar slides over its content, the content behind it is dimmed almost away, so it doesn't show through. Some GTK 3 apps are built on libhandy, among them 22.04's Files, Calculator, Calendar, Disks, System Monitor and Document Viewer. `.config/gtk-3.0/frosted.css` frosts their windows the same way, and a document's page or a picture stays solid. 22.04's Settings window stays solid, as do GTK 3 apps without libhandy, STM32CubeIDE among them, which runs through X11.
- Icons are Papirus, its folders in the theme's accent instead of blue. `--theme` writes `~/.local/share/icons/Papirus-Dark-dotfiles`, an icon theme in front of Papirus-Dark with recoloured copies of its blue folder icons (the accent, and the same darker shades of it for the back and the emblem), and selects it. The GTK theme and the icons are GNOME-wide settings that `--theme` sets, so GNOME follows too. `--theme` also copies them into `~/.config/gtk-3.0/settings.ini`, for GTK 3 apps that run under X11, such as STM32CubeIDE: GNOME hands those apps its settings, but under niri nothing does, so without the file they open in light Yaru. The niri session also sets `WEBKIT_DISABLE_COMPOSITING_MODE=1`, which STM32CubeIDE's DevStyle otherwise asks for in a dialog at every start.
- Waybar's workspace buttons show an icon per window on them (kitty, VS Code, Slack, browsers and Thunar, with a plain window icon for others). Slack's icon gets a dot while anything is unread, and one in the theme's red for a mention. The side screens' bars show a dot per workspace instead, filled for the one on screen.
- Waybar sits on the bottom layer, so in the overview (`Super+O`) it zooms out with each workspace instead of staying full size on top. Tiled windows still leave its space free.
- Animations run a little faster than niri's defaults, and window moves end with a slight spring (`animations` in `config.kdl`).

## Window rules

- Browsers open at two thirds of the screen width. btop from Waybar's CPU and memory readouts does too, and floats at three quarters of the height. It needs 80 columns, more than half of a scaled laptop screen holds.
- Slack, Thunderbird and Teams open on workspace 1. A rule can only target a named workspace, so workspace 1 is one, named "1": niri puts named workspaces first and keeps them even when empty, so the numbering stays 1, 2, 3 and `Super+1` reaches it.
- Calculator, Settings, Calendar, the network connection editor and wdisplays float. Calendar always opens at 800×600, and not maximized, whatever size it was left at. Clicked from the clock, it starts weeks on Monday (it has no setting for that, so the click runs it with `LC_ALL=en_GB.UTF-8`).
- A workspace's only window sits in the middle of the screen.
- Dialogs float on their own. Angry IP Scanner's (Java, through X11) float at a minimum of 460×340, since they otherwise open far too small for their contents.
- Clicking a tray icon or notification of Slack, Discord or Telegram brings its window forward (`honor-xdg-activation-with-invalid-serial`), and only the focused window counts as active, so Electron apps (Slack, Teams, VS Code) don't hold back notifications (`deactivate-unfocused-windows`). Both are niri debug options, which may change between releases.

## Themes

The theme picker covers niri too. `./install.sh --theme` links one `{variant}` file for each tool:

| Link | Points at |
|---|---|
| `~/.config/niri/theme.kdl` | `.config/niri/{variant}.kdl`: focus ring, shadow, overview backdrop, the Alt+Tab highlight, the shared window's border |
| `~/.config/waybar/theme.css` | `.config/waybar/{variant}.css`: the colours `style.css` uses |
| `~/.config/waybar/theme.jsonc` | `.config/waybar/{variant}.jsonc`: the theme's red for Slack's mention dot, which the main bar includes |
| `~/.config/fuzzel/fuzzel.ini` | `.config/fuzzel/{variant}.ini` |
| `~/.config/mako/config` | `.config/mako/{variant}.conf` |
| `~/.config/swaylock/config` | `.config/swaylock/{variant}.conf` |
| `~/.config/gtk-3.0/colors.css` | `.config/gtk-3.0/{variant}.css`: libadwaita's named colours, for libadwaita apps and adw-gtk3 |
| `~/.config/gtk-3.0/gtk.css` | `.config/gtk-3.0/gtk.css`, the same for every theme: imports those colours, then fixes for GTK 3 apps |

fuzzel, mako and swaylock have no include, so each of their theme files is a whole config. A theme switch reaches a running session straight away: niri reloads its includes, and the picker signals Waybar and mako to reload. GTK apps take the new colours when they next start. These links are made only on machines where `--niri` installed niri.

## This machine's settings

`config.kdl` ends by including `~/.config/niri/local.kdl` when it exists. That file is untracked, so it holds what differs per machine:

- **Keyboard layout:** `--niri` copies GNOME's first input source when it creates the file, and never overwrites it afterwards.
- **Screen scales:** `--niri` adds an `output` block for each screen GNOME has a layout for (`~/.config/monitors.xml`), with the scale GNOME uses for it: the laptop's by its connector (`eDP-1`), a monitor by niri's make, model and serial name, so it applies in any dock port. A screen the file already has a block for is left alone, so a scale set by hand stays. One GNOME never saw keeps niri's own pick. Left to itself, niri picks a scale by pixel density: 125% on a 14" 1920×1200 panel that GNOME shows at 100%, so everything looked a quarter bigger. Change `scale` there to taste. niri applies it on save, but swaybg on 22.04 doesn't redraw for it (the next wallpaper, Super+Alt+W, or the next login does).
- **Monitors:** `niri msg outputs` lists the connected ones. Add an `output` block for each, with its scale and position. Docked monitors are best matched by make, model and serial (`output "Dell Inc. DELL U2723QE ABC1234" { … }`), since connector names like `DP-6` can change between dock ports. niri applies a block whenever that monitor is plugged in, so docking and undocking need no extra tool. Closing the lid switches the laptop's own screen off (`switch-events` in `config.kdl`), so its windows and the bar move to the monitors. Opening it switches the screen back on.
- **Main bar's screen:** `~/.config/waybar/main-output`, which `Super+Shift+B` writes.
- **Extra clocks:** one IANA time zone per line (`America/New_York`, as `timedatectl list-timezones` lists them) in `~/.config/waybar/timezones` adds that zone to Waybar's clock. With extra zones set, the clock shows every zone with its own date, ordered west to east, and the tooltip lists them under the calendar. Click the clock to open Calendar as a floating window.
## Checking a change

The config reloads as soon as it's saved, and a broken one is kept out: niri shows an error and keeps running on the last good config. `niri validate` checks it from a terminal, and `./install.sh --verify` includes the same check.
