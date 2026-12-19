#!/usr/bin/env bash

# ── Catppuccin Frappé palette ──────────────────────────────────────────────────
MAUVE='\033[38;2;202;158;230m'
GREEN='\033[38;2;166;209;137m'
RED='\033[38;2;231;130;132m'
YELLOW='\033[38;2;229;200;144m'
BLUE='\033[38;2;140;170;238m'
TEAL='\033[38;2;129;200;190m'
TEXT='\033[38;2;198;208;245m'
SUBTEXT='\033[38;2;165;173;206m'
BOLD='\033[1m'
RESET='\033[0m'

DOTFILES="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# uv, the uv tools and Claude Code install into ~/.local/bin, and later
# steps of the same run call them. A fresh account's login shell puts that
# directory on PATH only if it existed at login, which on a first run it didn't.
[[ ":$PATH:" == *":$HOME/.local/bin:"* ]] || export PATH="$HOME/.local/bin:$PATH"

NEED_RESTART=false
FAIL_COUNT=0
SUDO_KEEPALIVE_PID=""
SPIN_FRAMES=('⠋' '⠙' '⠹' '⠸' '⠼' '⠴' '⠦' '⠧' '⠇' '⠏')
# Sat by run_spin/run_spin_capture when the command they ran fails; log_error
# prints it as trailing detail right after its own line, then clears it. Every
# other log_* clears it unconsumed — a spin failure's detail is only ever
# relevant to the very next status line, never to some later, unrelated one.
SPIN_ERR_DETAIL=""

# One temp directory for the whole run, removed by the trap below. run_spin and
# run_spin_capture used to mktemp straight into /tmp and unlink at the end of
# their own call, so a Ctrl-C mid-spinner orphaned the scratch file — a handful
# of stray /tmp/tmp.* files accumulated over a few interrupted runs. Anchoring
# every scratch file under one directory makes cleanup a single rm -rf that a
# trap can do from anywhere.
#
# Deliberately does NOT kill background children: run_spin backgrounds things
# like `apt-get install`, and interrupting dpkg mid-transaction leaves the
# package database in a far worse state than a leaked temp file.
SCRIPT_TMPDIR=$(mktemp -d)
cleanup_tmp() {
  # Ctrl-C in the install menu must give the terminal back as it was.
  declare -F menu_leave >/dev/null && menu_leave
  [[ -n "$SCRIPT_TMPDIR" && -d "$SCRIPT_TMPDIR" ]] && rm -rf "$SCRIPT_TMPDIR"
  return 0   # never let cleanup influence the script's exit status
}
trap cleanup_tmp EXIT
trap 'cleanup_tmp; exit 130' INT
trap 'cleanup_tmp; exit 143' TERM

# ── Helpers ────────────────────────────────────────────────────────────────────
# Every line below starts with \r\033[K (return to column 0, clear to end of
# line) before its content. Without it, a plain `echo`'s trailing newline can
# leave the cursor wherever the previous line's text happened to end instead
# of column 0 — some terminal states don't auto-CR on LF — and every line
# after that silently drifts further right, staircasing down the screen. Only
# run_spin's own spinner redraws did this before; these did not, which is why
# corruption only showed up starting from the first log line not preceded by
# a spinner.

section()      { SPIN_ERR_DETAIL=""; echo -e "\r\033[K"; echo -e "\r\033[K  ${BLUE}${BOLD}$1${RESET}"; }
log_ok()       { SPIN_ERR_DETAIL=""; echo -e "\r\033[K  ${GREEN}✓${RESET}  ${TEXT}$1${RESET}"; }
log_skip()     { SPIN_ERR_DETAIL=""; echo -e "\r\033[K  ${TEAL}~${RESET}  ${SUBTEXT}$1${RESET}"; }
log_linked()   { SPIN_ERR_DETAIL=""; echo -e "\r\033[K  ${GREEN}✓${RESET}  ${TEXT}$1${RESET}"; }
log_unlinked() { SPIN_ERR_DETAIL=""; echo -e "\r\033[K  ${RED}−${RESET}  ${SUBTEXT}$1${RESET}"; }
log_skip_link(){ SPIN_ERR_DETAIL=""; echo -e "\r\033[K  ${TEAL}~${RESET}  ${SUBTEXT}$1${RESET}"; }
log_exists()   { SPIN_ERR_DETAIL=""; echo -e "\r\033[K  ${YELLOW}!${RESET}  ${SUBTEXT}$1 — remove manually to relink${RESET}"; }
log_detail()   { echo -e "\r\033[K     ${SUBTEXT}↳ $1${RESET}"; }
log_warn()     { SPIN_ERR_DETAIL=""; echo -e "\r\033[K  ${YELLOW}!${RESET}  ${TEXT}$1${RESET}"; }
# Counts toward the end-of-run failure summary and the script's exit code.
# Prints any pending run_spin failure detail as trailing lines, so it reads as
# belonging to THIS failure instead of whatever line happened to precede it.
log_error() {
  echo -e "\r\033[K  ${RED}✗${RESET}  ${TEXT}$1 — ${RED}$2${RESET}"
  (( FAIL_COUNT++ )) || true
  if [[ -n "$SPIN_ERR_DETAIL" ]]; then
    while IFS= read -r line; do log_detail "$line"; done <<< "$SPIN_ERR_DETAIL"
    SPIN_ERR_DETAIL=""
  fi
}

command_exists() { command -v "$1" &>/dev/null; }

# Whether a deb package is installed. Not `dpkg -s`: that also succeeds for a
# package that was removed but kept its config files ("rc", the state
# `apt remove` leaves), so a removed package looked installed: it was never
# reinstalled, and ser2net's --verify check could not pass after its removal.
pkg_installed() { [[ $(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null) == installed ]]; }

# Whether apt has a version of package $1 to install. Not `apt-cache show`:
# that also succeeds, printing nothing, for a name other packages merely refer
# to (22.04 has clang-19 only as one), so apt.llvm.org was never added there.
apt_has_candidate() {
  local c; c=$(apt-cache policy "$1" 2>/dev/null | awk '$1 == "Candidate:" { print $2 }')
  [[ -n "$c" && "$c" != "(none)" ]]
}

# The header every command opens with. Ends with the version of the repo the
# run used: the tag on HEAD (v1.0.0), or past one the commits since and the
# hash (v1.0.0-3-gabc1234), or just the hash before any tag. Left off when
# there is no git history to ask (a downloaded archive).
banner() {
  local version
  version=$(git -C "$DOTFILES" describe --tags --always 2>/dev/null)
  echo -e "\r\033[K  ${MAUVE}${BOLD}dotfiles${RESET} ${SUBTEXT}· Maciej Kaniewski${version:+ · ${version}}${RESET}"
}

# Forces the terminal back to a known-good input mode right before a `read`
# that needs one. Something intermittent earlier in --setup (apt/dpkg
# maintainer scripts, most likely — never pinned down to one exact line, and
# not reliably reproducible standalone) can occasionally leave the pty
# without icrnl, so Enter's raw \r never satisfies read's newline terminator
# and the prompt hangs forever with no visible sign anything is wrong. Rather
# than depending on nothing upstream having broken it, just fix it again here.
reset_tty_for_read() { [[ -t 0 ]] && stty sane 2>/dev/null; }

# Runs a command with a spinner, prints ok/error when done. On failure, the
# last few lines of stderr are stashed in SPIN_ERR_DETAIL for log_error to
# print right after its own line, rather than printed here — printing them
# immediately would land them BEFORE the caller's log_ok/log_error line (which
# only runs once run_spin returns), visually attaching the error to whatever
# status line came before this one instead of the failure it actually belongs to.
# Usage: run_spin "label" cmd [args...]
run_spin() {
  local label="$1"; shift
  local i=0 errfile; errfile=$(mktemp -p "$SCRIPT_TMPDIR")
  SPIN_ERR_DETAIL=""

  "$@" >/dev/null 2>"$errfile" &
  local pid=$!

  while kill -0 "$pid" 2>/dev/null; do
    printf "\r  ${MAUVE}%s${RESET}  ${SUBTEXT}%s${RESET}" "${SPIN_FRAMES[$i]}" "$label"
    i=$(( (i + 1) % ${#SPIN_FRAMES[@]} ))
    sleep 0.1
  done

  wait "$pid"
  local rc=$?
  printf "\r\033[K"
  if (( rc != 0 )) && [[ -s "$errfile" ]]; then
    SPIN_ERR_DETAIL="$(tail -5 "$errfile")"
  fi
  rm -f "$errfile"
  return $rc
}

github_latest() {
  curl -fsIL "https://github.com/$1/releases/latest" 2>/dev/null \
    | grep -i "^location:" \
    | grep -oP '\d+\.\d+\.\d+'
}

# Like github_latest, but the Arm GNU Toolchain isn't on GitHub — its releases
# are GitLab branches named "releases/X.Y.relN" in this project.
arm_gcc_latest() {
  curl -fsSL "https://gitlab.arm.com/api/v4/projects/tooling%2Fgnu-toolchains-for-arm/repository/branches?search=releases/&per_page=100" 2>/dev/null \
    | grep -oP '"name":"releases/\K[^"]+' \
    | sort -V | tail -1
}

# glab isn't on GitHub either — gitlab.com serves its latest release as JSON.
glab_latest() {
  curl -fsSL "https://gitlab.com/api/v4/projects/gitlab-org%2Fcli/releases/permalink/latest" 2>/dev/null \
    | grep -oP '"tag_name":"v\K\d+\.\d+\.\d+'
}

# Like run_spin but captures stdout into a variable
# Usage: run_spin_capture "label" varname cmd [args...]
run_spin_capture() {
  local label="$1" outvar="$2"; shift 2
  local i=0 tmpfile errfile; tmpfile=$(mktemp -p "$SCRIPT_TMPDIR"); errfile=$(mktemp -p "$SCRIPT_TMPDIR")
  SPIN_ERR_DETAIL=""

  "$@" > "$tmpfile" 2>"$errfile" &
  local pid=$!

  while kill -0 "$pid" 2>/dev/null; do
    printf "\r  ${MAUVE}%s${RESET}  ${SUBTEXT}%s${RESET}" "${SPIN_FRAMES[$i]}" "$label"
    i=$(( (i + 1) % ${#SPIN_FRAMES[@]} ))
    sleep 0.1
  done

  wait "$pid"; local rc=$?
  printf "\r\033[K"
  if (( rc != 0 )) && [[ -s "$errfile" ]]; then
    SPIN_ERR_DETAIL="$(tail -5 "$errfile")"
  fi
  printf -v "$outvar" '%s' "$(cat "$tmpfile")"
  rm -f "$tmpfile" "$errfile"
  return $rc
}

# Formats a byte count as a human-readable size, 1024-based so the numbers
# agree with what `ls -lh`/`du -h` report for the same file once it lands.
# Pure shell arithmetic on purpose: this is called several times per spinner
# frame, and forking awk/numfmt for each one made the redraw visibly stutter.
human_bytes() {
  local b=${1:-0} u=0 frac=0
  local -a units=(B KiB MiB GiB TiB)
  while (( b >= 1024 && u < 4 )); do
    frac=$(( (b % 1024) * 10 / 1024 ))
    b=$(( b / 1024 ))
    (( u++ ))
  done
  if (( u == 0 )); then printf '%d %s' "$b" "${units[u]}"
  else printf '%d.%d %s' "$b" "$frac" "${units[u]}"; fi
}

# Resolves a download's real size from its Content-Length. -L matters: GitHub
# release URLs redirect to a CDN host, and only the final header block carries
# the true length (the 302's own is 0), hence resetting at each status line so
# what's left at EOF is the final response's.
#
# The 2xx guard is not paranoia: a 404 from GitHub still carries a
# Content-Length (9, for its "Not Found" body), which would otherwise be
# reported as the download size and make the progress bar meaningless. Prints
# nothing on any non-success, which callers must read as "size unknown" rather
# than as zero.
remote_size() {
  curl -fsIL --max-time 20 "$1" 2>/dev/null \
    | tr -d '\r' \
    | awk '
        /^[Hh][Tt][Tt][Pp]\// { status = $2; n = ""; next }
        tolower($1) == "content-length:" { n = $2 }
        END { if (status ~ /^2/ && n != "") print n }
      '
}

# Current terminal width, falling back to a conservative 80 when there's no
# tty (piped output, CI) or terminfo won't say. Callers budget against
# cols-1 rather than cols: writing the final column leaves some terminals in
# a pending-wrap state that wraps on the very next character written.
term_cols() {
  local c; c=$(tput cols 2>/dev/null)
  if [[ "$c" =~ ^[0-9]+$ ]] && (( c > 0 )); then printf '%s' "$c"; else printf '80'; fi
}

# Truncates a label to at most $2 columns, marking the cut with an ellipsis so
# a shortened label reads as shortened rather than as a typo.
fit_label() {
  local s="$1" max="$2"
  if (( max < 1 )); then return; fi
  if (( ${#s} > max )); then printf '%s…' "${s:0:$(( max - 1 ))}"; else printf '%s' "$s"; fi
}

# Like run_spin, but for a single large download: draws a real progress bar fed
# by the growing output file instead of a bare spinner. Past a few hundred MB a
# spinner is indistinguishable from a hang for minutes at a time, which is
# exactly when you most want to know whether to wait or kill it.
#
# The total comes from remote_size; when that's unavailable it degrades to
# spinner + bytes-so-far rather than inventing a denominator, because a bar
# that can't reach 100% is worse than no bar. The rate is a running average
# over the whole transfer, not instantaneous — steadier to read, and the ETA
# it implies is the one that matters for a file this size.
# Usage: run_spin_download "label" url outfile
run_spin_download() {
  local label="$1" url="$2" out="$3"
  local i=0 errfile; errfile=$(mktemp -p "$SCRIPT_TMPDIR")
  SPIN_ERR_DETAIL=""

  # Something on screen before the blocking HEAD below, which can take a
  # second or two on a cold connection. Width-guarded like every other line
  # here — 5 fixed columns of indent + spinner + gap, so the label gets cols-6.
  local cols; cols=$(term_cols)
  local lbl; lbl=$(fit_label "$label" $(( cols - 6 )))
  printf "\r\033[K  ${MAUVE}%s${RESET}  ${SUBTEXT}%s${RESET}" "${SPIN_FRAMES[0]}" "$lbl"
  local total; total=$(remote_size "$url")
  local totalh; totalh=$(human_bytes "${total:-0}")

  # A stale file here would otherwise be measured as instant progress for the
  # moment before curl truncates it — e.g. a previous run's cancelled partial
  # reading as 100% on the first frame.
  rm -f "$out"
  curl -fsSL "$url" -o "$out" 2>"$errfile" &
  local pid=$!

  local start=$SECONDS

  # The whole line MUST fit the terminal. If it doesn't, the terminal wraps it
  # and the \r above only returns to the start of the LAST visual row — so
  # every redraw lands on a fresh row and the in-place spinner becomes a
  # staircase of every frame it ever drew. Re-read per frame rather than once,
  # so resizing the window mid-download stays correct.
  #
  local bar_max=24
  while kill -0 "$pid" 2>/dev/null; do
    cols=$(term_cols)
    lbl=$(fit_label "$label" $(( cols - 6 )))

    # Guard the empty case: curl hasn't necessarily created the file by the
    # first frame, and an empty string here would break the arithmetic below.
    local cur=0
    if [[ -f "$out" ]]; then cur=$(stat -c %s "$out" 2>/dev/null); fi
    [[ -n "$cur" ]] || cur=0
    local elapsed=$(( SECONDS - start )); (( elapsed < 1 )) && elapsed=1
    local frame="${SPIN_FRAMES[$i]}"
    local curh rateh
    curh=$(human_bytes "$cur")
    rateh=$(human_bytes $(( cur / elapsed )))

    if [[ -n "$total" ]] && (( total > 0 )); then
      local pct=$(( cur * 100 / total )); (( pct > 100 )) && pct=100
      local pctstr; printf -v pctstr '%3d%%' "$pct"

      # Widest layout that fits, shedding detail in order of expendability:
      # rate first, then the bar, then the counters, then the label. Percent
      # is the last thing standing — it's the reason the line exists. Fixed
      # cost is 9 columns: 2 indent + 1 spinner + 2 gap + 2 before the bar
      # + 2 after it.
      local counters="${curh} / ${totalh}  ${rateh}/s"
      local barw=$(( cols - 1 - 9 - ${#lbl} - ${#pctstr} - 2 - ${#counters} ))
      if (( barw < 8 )); then
        counters="${curh} / ${totalh}"
        barw=$(( cols - 1 - 9 - ${#lbl} - ${#pctstr} - 2 - ${#counters} ))
      fi
      (( barw > bar_max )) && barw=$bar_max

      if (( barw >= 8 )); then
        local filled=$(( pct * barw / 100 )) bar rest
        printf -v bar  '%*s' "$filled"            ''; bar="${bar// /█}"
        printf -v rest '%*s' $(( barw - filled )) ''; rest="${rest// /░}"
        printf "\r\033[K  ${MAUVE}%s${RESET}  ${SUBTEXT}%s${RESET}  ${MAUVE}%s${SUBTEXT}%s${RESET}  ${TEXT}%s${RESET}  ${SUBTEXT}%s${RESET}" \
          "$frame" "$lbl" "$bar" "$rest" "$pctstr" "$counters"
      elif (( 5 + ${#lbl} + 2 + ${#pctstr} + 2 + ${#counters} <= cols - 1 )); then
        printf "\r\033[K  ${MAUVE}%s${RESET}  ${SUBTEXT}%s${RESET}  ${TEXT}%s${RESET}  ${SUBTEXT}%s${RESET}" \
          "$frame" "$lbl" "$pctstr" "$counters"
      elif (( 5 + ${#lbl} + 2 + ${#pctstr} <= cols - 1 )); then
        printf "\r\033[K  ${MAUVE}%s${RESET}  ${SUBTEXT}%s${RESET}  ${TEXT}%s${RESET}" \
          "$frame" "$lbl" "$pctstr"
      else
        printf "\r\033[K  ${MAUVE}%s${RESET}  ${TEXT}%s${RESET}" "$frame" "$pctstr"
      fi
    else
      # Size unknown: bytes-so-far only, no invented denominator. Same
      # shed-to-fit discipline as the sized layouts above.
      local info="${curh} at ${rateh}/s"
      if (( 5 + ${#lbl} + 2 + ${#info} <= cols - 1 )); then
        printf "\r\033[K  ${MAUVE}%s${RESET}  ${SUBTEXT}%s  %s${RESET}" "$frame" "$lbl" "$info"
      elif (( 5 + ${#lbl} + 2 + ${#curh} <= cols - 1 )); then
        printf "\r\033[K  ${MAUVE}%s${RESET}  ${SUBTEXT}%s  %s${RESET}" "$frame" "$lbl" "$curh"
      else
        printf "\r\033[K  ${MAUVE}%s${RESET}  ${SUBTEXT}%s${RESET}" "$frame" "$curh"
      fi
    fi
    i=$(( (i + 1) % ${#SPIN_FRAMES[@]} ))
    sleep 0.2
  done

  wait "$pid"
  local rc=$?
  printf "\r\033[K"
  if (( rc != 0 )) && [[ -s "$errfile" ]]; then
    SPIN_ERR_DETAIL="$(tail -5 "$errfile")"
  fi
  rm -f "$errfile"
  return $rc
}

# Returns 0 (true) if $1 < $2 using version sort
version_lt() {
  [[ "$(printf '%s\n' "$1" "$2" | sort -V | head -1)" == "$1" && "$1" != "$2" ]]
}

# Version uv has installed for a `uv tool` package, empty when uv doesn't manage
# it. `uv tool list` prints "name vX.Y.Z" then one "- executable" line per entry
# point; only the first kind has the package name in column 1.
uv_tool_version() {
  uv tool list 2>/dev/null | awk -v p="$1" '$1 == p { sub(/^v/, "", $2); print $2 }'
}

# ── Tool versions ──────────────────────────────────────────────────────────────
# The repo's versions file names the exact version --setup installs for each
# tool it lists, so every machine builds and formats alike. A key in
# ~/.config/dotfiles/versions overrides it on one machine, and "latest" in
# either file tracks upstream instead.
VERSIONS_FILE="$DOTFILES/versions"
VERSIONS_LOCAL="$HOME/.config/dotfiles/versions"

# Prints the pinned version for key $1, or nothing when it tracks latest.
tool_pin() {
  local f v=""
  for f in "$VERSIONS_LOCAL" "$VERSIONS_FILE"; do
    [[ -f "$f" ]] || continue
    v=$(awk -F= -v k="$1" '{ sub(/#.*/, ""); gsub(/[[:space:]]/, "") } $1 == k { print $2; exit }' "$f")
    [[ -n "$v" ]] && break
  done
  [[ "$v" == latest ]] || printf '%s' "$v"
}

# The installed version of a pinnable tool, in the spelling the versions file
# uses, or nothing when it isn't installed. The Arm toolchain is read from its
# own path first: /opt/arm-gcc/bin reaches PATH only through the
# /usr/local/bin links this script makes.
tool_installed_version() {
  local armgcc=/opt/arm-gcc/bin/arm-none-eabi-gcc v=""
  case "$1" in
    arm-gcc)
      [[ -x "$armgcc" ]] || armgcc=$(command -v arm-none-eabi-gcc)
      [[ -n "$armgcc" ]] && v=$("$armgcc" --version 2>/dev/null | head -1 | grep -ioP '\d+\.\d+\.rel\d+') ;;
    cmake) command_exists cmake && v=$(cmake --version 2>/dev/null | head -1 | grep -oP '\d+\.\d+\.\d+') ;;
    ninja) command_exists ninja && v=$(ninja --version 2>/dev/null | head -1 | grep -oP '\d+\.\d+\.\d+') ;;
    uv)    command_exists uv && v=$(uv --version 2>/dev/null | awk '{print $2}') ;;
    ruff)  command_exists ruff && v=$(ruff --version 2>/dev/null | awk '{print $2}') ;;
    clang) command_exists clang && v=$(clang -dumpversion 2>/dev/null | cut -d. -f1) ;;
  esac
  printf '%s' "${v,,}"
}

# Whether a tool needs installing: $1 label, $2 installed version (empty when
# none), $3 target version, $4 non-empty when the target is a pin. A pin is met
# only by that exact version, so it can move down as well as up; otherwise only
# a newer release counts. Logs the skip or the move; returns 1 for a skip.
needs_install() {
  local label="$1" have="$2" want="$3" pinned="$4"
  [[ -n "$have" ]] || return 0
  if [[ -n "$pinned" ]]; then
    [[ "$have" == "$want" ]] && { log_skip "$label $have (pinned)"; return 1; }
    log_warn "$label $have → switching to pinned $want"
    return 0
  fi
  version_lt "$have" "$want" || { log_skip "$label $have"; return 1; }
  log_warn "$label $have → upgrading to $want"
}

# Mason is no longer part of the Neovim config: lua-language-server, the one
# tool it still installed, now comes from install_lua_language_server. Its
# packages under ~/.local/share/nvim/mason are dead weight, and a ~/.local/bin
# shim into them would shadow the copy install.sh puts on PATH.
remove_mason() {
  local mason="${XDG_DATA_HOME:-$HOME/.local/share}/nvim/mason" shim
  for shim in "$HOME"/.local/bin/*; do
    if [[ -L "$shim" && "$(readlink "$shim")" == *"/nvim/mason/"* ]]; then
      rm -f "$shim" && log_ok "removed stale Mason shim ~/.local/bin/${shim##*/}"
    fi
  done
  [[ -d "$mason" ]] || return 0
  rm -rf "${mason:?}" && log_ok "removed Mason's packages (the Neovim config no longer uses Mason)"
}

# Wraps `sudo apt-get`, forcing the noninteractive frontend and telling
# needrestart to restart services automatically instead of asking. `sudo`
# resets the environment by default, so these have to be passed through `env`
# rather than just exported — without them, a debconf prompt (needrestart's
# "which services should be restarted?" dialog is the usual offender on
# Ubuntu) can open its own whiptail/ncurses UI on /dev/tty. Since run_spin
# redirects the command's stdout/stderr but leaves stdin on the real
# terminal, that dialog fights the spinner for the tty and can leave it in a
# corrupted, jumbled-output state.
# confold keeps a conffile edited here (zramswap) instead of stopping at dpkg's
# prompt, which nothing can answer under run_spin.
apt_get() {
  sudo env "DEBIAN_FRONTEND=noninteractive" "NEEDRESTART_MODE=a" apt-get \
    -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold "$@"
}

# ── Release architecture ─────────────────────────────────────────────────────────
# Each upstream names the same CPU arch differently in its release assets; resolve
# every variant once so the download URLs below work on both amd64 and arm64.
# ARCH_GENERIC covers the common "x86_64"/"aarch64" Rust-target-style naming shared
# by StyLua, ripgrep, fd, zoxide, cmake and btop's release assets.
# shellcheck disable=SC2034  # some are read only in RELEASES' URLs, through eval
case "$(dpkg --print-architecture 2>/dev/null || uname -m)" in
  arm64 | aarch64)
    ARCH_DEB=arm64;  ARCH_FZF=arm64;  ARCH_LG=arm64;  ARCH_GENERIC=aarch64;  ARCH_NVIM=arm64;  ARCH_TS=arm64
    ARCH_FF=aarch64;  ARCH_EZA=aarch64-unknown-linux-gnu;  ARCH_NINJA="-aarch64";  ARCH_LLVM=ARM64;  ARCH_LUALS=arm64;  ARCH_DIFFT=aarch64-unknown-linux-gnu ;;
  *)  # amd64/x86_64 (and anything unrecognized) falls back to the common desktop arch
    ARCH_DEB=amd64;  ARCH_FZF=amd64;  ARCH_LG=x86_64;  ARCH_GENERIC=x86_64;   ARCH_NVIM=x86_64;  ARCH_TS=x64
    ARCH_FF=amd64;    ARCH_EZA=x86_64-unknown-linux-gnu;   ARCH_NINJA="";  ARCH_LLVM=X64;  ARCH_LUALS=x64;  ARCH_DIFFT=x86_64-unknown-linux-musl ;;
esac

# ── Symlink table ──────────────────────────────────────────────────────────────
# Each entry is "Section|src:dst". Section groups the entry under a header
# when cmd_link prints its per-tool sections; cmd_setup and cmd_clean just
# iterate the whole table under one header. One table, so adding or removing a
# symlink can't leave --link and --setup out of sync with each other.

LINKS=(
  "Shell|$DOTFILES/.zshrc:$HOME/.zshrc"
  "Shell|$DOTFILES/.p10k.zsh:$HOME/.p10k.zsh"
  "Git|$DOTFILES/.gitconfig:$HOME/.gitconfig"
  "Git|$DOTFILES/.local/bin/git-credential-bw:$HOME/.local/bin/git-credential-bw"
  "Utilities|$DOTFILES/.local/bin/ports:$HOME/.local/bin/ports"
  "SSH|$DOTFILES/.ssh/config:$HOME/.ssh/config"
  "Kitty|$DOTFILES/.config/kitty/kitty.conf:$HOME/.config/kitty/kitty.conf"
  "Kitty|$DOTFILES/.config/kitty/tab_bar.py:$HOME/.config/kitty/tab_bar.py"
  "Kitty|$DOTFILES/.config/kitty/ssh.conf:$HOME/.config/kitty/ssh.conf"
  "Neovim|$DOTFILES/.config/nvim/init.lua:$HOME/.config/nvim/init.lua"
  "Neovim|$DOTFILES/.config/nvim/lazy-lock.json:$HOME/.config/nvim/lazy-lock.json"
  "Neovim|$DOTFILES/.config/nvim/stylua.toml:$HOME/.config/nvim/stylua.toml"
  "Neovim|$DOTFILES/.config/nvim/lua:$HOME/.config/nvim/lua"
  "Neovim|$DOTFILES/.config/nvim/after:$HOME/.config/nvim/after"
  "Claude|$DOTFILES/.claude/statusline-git.sh:$HOME/.claude/statusline-git.sh"
  "Claude|$DOTFILES/.claude/nvim-checktime.sh:$HOME/.claude/nvim-checktime.sh"
  "Claude|$DOTFILES/.claude/CLAUDE.md:$HOME/.claude/CLAUDE.md"
  "Claude|$DOTFILES/.claude/handover-notice.sh:$HOME/.claude/handover-notice.sh"
  "Claude|$DOTFILES/.claude/skills/handover:$HOME/.claude/skills/handover"
  "Utilities|$DOTFILES/.config/bat/themes:$HOME/.config/bat/themes"
  "Utilities|$DOTFILES/.config/delta/catppuccin.gitconfig:$HOME/.config/delta/catppuccin.gitconfig"
  "Utilities|$DOTFILES/.config/delta/gruvbox.gitconfig:$HOME/.config/delta/gruvbox.gitconfig"
  "Utilities|$DOTFILES/.config/delta/dracula.gitconfig:$HOME/.config/delta/dracula.gitconfig"
  "Utilities|$DOTFILES/.config/lazygit/config.yml:$HOME/.config/lazygit/config.yml"
  "Utilities|$DOTFILES/.config/fastfetch/config.jsonc:$HOME/.config/fastfetch/config.jsonc"
  "Utilities|$DOTFILES/.config/yazi/keymap.toml:$HOME/.config/yazi/keymap.toml"
  "Utilities|$DOTFILES/.config/yazi/plugins/smart-enter.yazi:$HOME/.config/yazi/plugins/smart-enter.yazi"
  "Utilities|$DOTFILES/.config/yazi/flavors:$HOME/.config/yazi/flavors"
  # Text Editor's colour schemes, one per theme: gedit on 22.04 reads
  # GtkSourceView 4's folder, GNOME Text Editor on 24.04 GtkSourceView 5's.
  "Text Editor|$DOTFILES/.local/share/gtksourceview-4/styles:$HOME/.local/share/gtksourceview-4/styles"
  "Text Editor|$DOTFILES/.local/share/gtksourceview-4/styles:$HOME/.local/share/gtksourceview-5/styles"
)

# Splits a "Section|src:dst" entry into its three parts.
# Usage: link_parts "$entry" section_var src_var dst_var
link_parts() {
  local entry="$1" rest="${1#*|}"
  printf -v "$2" '%s' "${entry%%|*}"
  printf -v "$3" '%s' "${rest%%:*}"
  printf -v "$4" '%s' "${rest##*:}"
}

# Claude Code writes /model, /config and theme changes into
# ~/.claude/settings.json, so symlinking that file into the repo kept dirtying
# the repo with per-machine choices. The repo now holds only the stable part
# (.claude/settings.base.json with env, permissions, hooks, status line and
# plugins) and this overlays it onto the live file as a plain local file. Keys
# the repo doesn't set (model, effort, theme, ...) stay exactly as that machine
# has them, and keys it does set win, so changing a hook means editing the repo
# file and re-running install. The permission lists are the exception. They are
# unioned, so a rule added on one machine, or by another layer merged into the
# same file, is kept. A legacy symlink is replaced by its contents, or by just
# the base when it dangles (the repo file it pointed at no longer exists).
merge_claude_settings() {
  local base="$DOTFILES/.claude/settings.base.json" dst="$HOME/.claude/settings.json"
  local name="${dst#"$HOME/"}" live merged tmp
  local union='.[0] as $live | .[1] as $repo | ($live * $repo)
    | reduce ("allow", "deny", "ask") as $k (.;
        if ($repo.permissions[$k] | type) == "array"
        then .permissions[$k] = ($live.permissions[$k] // [])
                                + ($repo.permissions[$k] - ($live.permissions[$k] // []))
        else . end)'
  [[ -f "$base" ]] || return
  command_exists jq || { log_error "$name" "jq is required to merge the Claude settings (run --setup)"; return; }
  mkdir -p "$(dirname "$dst")"

  live='{}'
  [[ -f "$dst" ]] && live=$(cat "$dst")
  [[ -n "${live//[[:space:]]/}" ]] || live='{}'
  jq -e 'type == "object"' <<<"$live" &>/dev/null \
    || { log_error "$name" "is not a JSON object — fix or remove it, then re-run"; return; }

  merged=$(jq -s "$union" <(printf '%s' "$live") "$base") \
    || { log_error "$name" "merge failed"; return; }

  if [[ -f "$dst" && ! -L "$dst" ]] && [[ "$(jq -S . "$dst")" == "$(jq -S . <<<"$merged")" ]]; then
    log_skip_link "$name (already merged)"; return
  fi
  tmp=$(mktemp "$dst.XXXXXX") \
    && printf '%s\n' "$merged" > "$tmp" \
    && mv -f "$tmp" "$dst" \
    && log_linked "$name (repo base merged, local keys kept)" \
    || { rm -f "$tmp"; log_error "$name" "could not write"; }
}

# ssh refuses a config file that group or others can write ("Bad owner or
# permissions") and checks the file a symlink points to. git records only the
# executable bit, so under Ubuntu's umask 002 the repo's .ssh/config checks out
# group-writable. ~/.ssh itself must not be group-writable either (sshd then
# ignores authorized_keys), and make_link's mkdir -p would create it that way.
fix_ssh_modes() {
  [[ -d "$HOME/.ssh" ]] && chmod 700 "$HOME/.ssh"
  chmod go-w "$DOTFILES/.ssh/config"
}

# The desktop session, GNOME or niri, starts through a zsh login shell, which
# reads ~/.zprofile but never ~/.zshrc. So what the session launches directly
# (niri's Super+T kitty, kitty -e yazi) finds only what ~/.zprofile puts on
# PATH; ~/.zshrc's entries reach interactive shells alone. ~/.zprofile stays
# machine-local (other installers append to it too), so this adds one marked
# line rather than linking the file.
ensure_login_path() {
  local zprofile="$HOME/.zprofile" marker="# dotfiles: login-session PATH"
  if grep -qF "$marker" "$zprofile" 2>/dev/null; then
    log_skip_link ".zprofile (login-session PATH already set)"; return
  fi
  printf '\n%s (see ensure_login_path in install.sh)\nexport PATH="$HOME/.local/kitty.app/bin:$HOME/.local/bin:$PATH"\n' "$marker" >> "$zprofile" \
    && log_linked ".zprofile (kitty and ~/.local/bin on the login-session PATH)" \
    || log_error ".zprofile" "could not append the PATH line"
}

make_link() {
  local src="$1" dst="$2"
  local name="${dst#"$HOME/"}"
  if [[ -L "$dst" && "$(readlink "$dst")" == "$src" ]]; then
    log_skip_link "$name (already linked)"; return
  fi
  if [[ -e "$dst" || -L "$dst" ]]; then
    printf "\r\033[K  ${YELLOW}!${RESET}  ${TEXT}%s already exists — replace with symlink? [y/N] ${RESET}" "$name"
    local reply
    reset_tty_for_read
    read -r reply
    if [[ "$reply" =~ ^[Yy]$ ]]; then
      local real_dst real_src
      real_dst="$(realpath "$dst" 2>/dev/null)"
      real_src="$(realpath "$src" 2>/dev/null)"
      if [[ -n "$real_dst" && "$real_dst" == "$real_src" ]]; then
        log_error "$name" "dst resolves to src — refusing to delete repo file"; return
      fi
      rm -rf "$dst"
    else
      log_skip "$name (kept existing)"; return
    fi
  fi
  mkdir -p "$(dirname "$dst")"
  ln -s "$src" "$dst" && log_linked "$name" || log_error "$name" "failed to create symlink"
}

remove_link() {
  local src="$1" dst="$2"
  local name="${dst#"$HOME/"}"
  if [[ -L "$dst" && "$(readlink "$dst")" == "$src" ]]; then
    rm "$dst" && log_unlinked "$name"
  fi
}

# ── Installers ─────────────────────────────────────────────────────────────────

# git from the git-core PPA, which follows upstream releases: Ubuntu's own git
# stays at the version the release shipped with (2.43 on 24.04, 2.53 on 26.04).
# The PPA builds for every supported Ubuntu release. -n skips the PPA's own
# apt update, since install_apt_packages runs one right after; its upgrade step
# then moves an installed git to the PPA's version.
add_git_ppa() {
  if compgen -G "/etc/apt/sources.list.d/git-core-ubuntu-ppa-*" >/dev/null; then
    log_skip "git-core PPA"; return
  fi
  if ! command_exists add-apt-repository; then
    run_spin "installing software-properties-common..." apt_get install -y software-properties-common \
      || { log_error "git-core PPA" "add-apt-repository is missing and could not be installed"; return; }
  fi
  run_spin "adding the git-core PPA..." sudo env DEBIAN_FRONTEND=noninteractive add-apt-repository -y -n ppa:git-core/ppa \
    && log_ok "git-core PPA (git follows upstream releases)" \
    || log_error "git-core PPA" "could not add ppa:git-core/ppa"
}

install_apt_packages() {
  section "System update"

  # run_spin hides sudo's password prompt behind the spinner (stderr → /dev/null),
  # so prime the credential visibly here, then keep it warm for the whole run —
  # long apt/dpkg steps can otherwise outlast sudo's timestamp and re-prompt blind.
  # sudo -n first: with a NOPASSWD rule, sudo -v can still insist on a password.
  if ! { sudo -n true 2>/dev/null || sudo -v; }; then
    log_error "sudo" "authentication failed — cannot continue"; return 1
  fi
  ( while kill -0 "$$" 2>/dev/null; do sudo -n true; sleep 50; done ) &>/dev/null &
  SUDO_KEEPALIVE_PID=$!

  add_git_ppa

  run_spin "fetching package lists..." apt_get update -qq \
    && log_ok "package lists up to date" || log_error "apt" "update failed — network down? re-run ./install.sh --setup once it is back"
  run_spin "upgrading installed packages..." apt_get upgrade -y -qq \
    && log_ok "all packages upgraded to latest" || log_error "apt" "upgrade failed — network down? re-run ./install.sh --setup once it is back"

  section "System packages"

  local pkgs=(
    "build-essential:Base compilation tools (make, libc-dev)"
    "curl:Command-line HTTP client"
    "fonts-symbola:Unicode symbols font, required for correct symbols in Claude CLI"
    "g++:GNU C++ compiler"
    "gcc:GNU C compiler"
    "git:Version control system"
    "git-lfs:Git Large File Storage, for repos that keep binaries in LFS"
    "libxkbcommon-x11-0:X11 keyboard library the prebuilt Kitty loads to open a window"
    "nvme-cli:NVMe drive tools, e.g. the drive's own self-test (nvme device-self-test)"
    "python3-dev:Python headers and libpython, for building Rust/C Python extensions"
    "smartmontools:Drive health (smartctl -a), and smartd, which logs when a drive's health changes"
    "tree:Display directory structure as a tree"
    "unzip:Extract ZIP archives, used to install fonts and StyLua"
    "valgrind:Memory error detector and profiler"
    "wget:Command-line file downloader"
    "zsh:Z shell"
  )

  local max=0
  for entry in "${pkgs[@]}"; do
    local pkg="${entry%%:*}"
    (( ${#pkg} > max )) && max=${#pkg}
  done

  for entry in "${pkgs[@]}"; do
    local pkg="${entry%%:*}"
    local desc="${entry##*:}"
    local label; label=$(printf "%-${max}s" "$pkg")
    if pkg_installed "$pkg"; then
      log_skip "$label — $desc"
    else
      run_spin "installing $pkg..." apt_get install -y "$pkg" \
        && log_ok "$label — $desc" \
        || log_error "$pkg" "apt install failed"
    fi
  done
  return 0   # only the sudo failure above stops --setup, not one failed package
}

# Command-line tools from their GitHub (glab: GitLab) releases, as apt's copies
# run one to several major versions behind upstream and 22.04 has no eza at
# all. Binaries go to /usr/local/bin, ahead of /usr/bin on PATH, and a .deb
# upgrades the apt package of the same name in place.
#
# Each row is label|version command|latest-version command|asset URL|the
# binaries inside the archive, or the name a bare binary is installed as. $v is
# the version being installed. The label in lowercase is the tool's key
# in the versions file, so a line there pins it. fzf is checked at
# /usr/local/bin, so an fzf elsewhere on PATH doesn't count as installed.
RELEASES=(
  'fastfetch|fastfetch --version|github_latest fastfetch-cli/fastfetch|https://github.com/fastfetch-cli/fastfetch/releases/download/$v/fastfetch-linux-$ARCH_FF.deb|'
  'bat|bat --version|github_latest sharkdp/bat|https://github.com/sharkdp/bat/releases/download/v$v/bat_${v}_$ARCH_DEB.deb|'
  'delta|delta --version|github_latest dandavison/delta|https://github.com/dandavison/delta/releases/download/$v/git-delta_${v}_$ARCH_DEB.deb|'
  'difftastic|difft --version|github_latest Wilfred/difftastic|https://github.com/Wilfred/difftastic/releases/download/$v/difft-$v-$ARCH_DIFFT.tar.gz|difft'
  'fzf|/usr/local/bin/fzf --version|github_latest junegunn/fzf|https://github.com/junegunn/fzf/releases/download/v$v/fzf-$v-linux_$ARCH_FZF.tar.gz|fzf'
  'eza|eza --version|github_latest eza-community/eza|https://github.com/eza-community/eza/releases/download/v$v/eza_$ARCH_EZA.tar.gz|eza'
  'ripgrep|rg --version|github_latest BurntSushi/ripgrep|https://github.com/BurntSushi/ripgrep/releases/download/$v/ripgrep-$v-$ARCH_GENERIC-unknown-linux-musl.tar.gz|ripgrep-$v-$ARCH_GENERIC-unknown-linux-musl/rg'
  'fd|fd --version|github_latest sharkdp/fd|https://github.com/sharkdp/fd/releases/download/v$v/fd-v$v-$ARCH_GENERIC-unknown-linux-gnu.tar.gz|fd-v$v-$ARCH_GENERIC-unknown-linux-gnu/fd'
  'zoxide|zoxide --version|github_latest ajeetdsouza/zoxide|https://github.com/ajeetdsouza/zoxide/releases/download/v$v/zoxide-$v-$ARCH_GENERIC-unknown-linux-musl.tar.gz|zoxide'
  'direnv|direnv version|github_latest direnv/direnv|https://github.com/direnv/direnv/releases/download/v$v/direnv.linux-$ARCH_DEB|direnv'
  'dust|dust --version|github_latest bootandy/dust|https://github.com/bootandy/dust/releases/download/v$v/dust-v$v-$ARCH_GENERIC-unknown-linux-musl.tar.gz|dust-v$v-$ARCH_GENERIC-unknown-linux-musl/dust'
  'duf|duf --version|github_latest muesli/duf|https://github.com/muesli/duf/releases/download/v$v/duf_${v}_linux_$ARCH_DEB.deb|'
  'yazi|yazi --version|github_latest sxyazi/yazi|https://github.com/sxyazi/yazi/releases/download/v$v/yazi-$ARCH_GENERIC-unknown-linux-musl.zip|yazi-$ARCH_GENERIC-unknown-linux-musl/yazi yazi-$ARCH_GENERIC-unknown-linux-musl/ya'
  'btop|btop --version|github_latest aristocratos/btop|https://github.com/aristocratos/btop/releases/download/v$v/btop-$ARCH_GENERIC-unknown-linux-musl.tar.gz|btop/bin/btop'
  'jq|jq --version|github_latest jqlang/jq|https://github.com/jqlang/jq/releases/download/jq-$v/jq-linux-$ARCH_DEB|jq'
  'lazygit|lazygit --version|github_latest jesseduffield/lazygit|https://github.com/jesseduffield/lazygit/releases/download/v$v/lazygit_${v}_Linux_$ARCH_LG.tar.gz|lazygit'
  'glab|glab --version|glab_latest|https://gitlab.com/gitlab-org/cli/-/releases/v$v/downloads/glab_${v}_linux_$ARCH_DEB.deb|'
  'ninja|ninja --version|github_latest ninja-build/ninja|https://github.com/ninja-build/ninja/releases/download/v$v/ninja-linux$ARCH_NINJA.zip|ninja'
  'StyLua|stylua --version|github_latest JohnnyMorganz/StyLua|https://github.com/JohnnyMorganz/StyLua/releases/download/v$v/stylua-linux-$ARCH_GENERIC.zip|stylua'
)

# Puts release file $1 in place. A .deb goes through dpkg, an archive is
# unpacked into $2 and its binaries ($3...) installed, and any other file is
# the binary itself, installed as $3. The installed copy is replaced only once
# the archive has unpacked.
release_install() {
  local file="$1" dir="$2"; shift 2
  case "$file" in
    *.deb)    sudo dpkg -i "$file" ;;
    *.tar.gz) mkdir -p "$dir" && tar -xf "$file" -C "$dir" && (cd "$dir" && sudo install -m 755 "$@" /usr/local/bin/) ;;
    *.zip)    mkdir -p "$dir" && unzip -qo "$file" -d "$dir" && (cd "$dir" && sudo install -m 755 "$@" /usr/local/bin/) ;;
    *)        sudo install -m 755 "$file" "/usr/local/bin/$1" ;;
  esac
}

# Installs RELEASES tool $1, or moves it to its pin or the latest release.
install_release() {
  local row label vcmd lcmd url bins pin v have file
  for row in "${RELEASES[@]}"; do [[ "${row%%|*}" == "$1" ]] && break; done
  [[ "${row%%|*}" == "$1" ]] || { log_error "$1" "not in RELEASES"; return; }
  IFS='|' read -r label vcmd lcmd url bins <<<"$row"
  local -a vc lc; read -ra vc <<<"$vcmd"; read -ra lc <<<"$lcmd"
  have=$("${vc[@]}" 2>/dev/null | grep -oP '\d+\.\d+\.\d+' | head -1)
  pin=$(tool_pin "${label,,}") v=$pin
  [[ -n "$pin" ]] || run_spin_capture "checking latest version..." v "${lc[@]}"
  if [[ -z "$v" ]]; then
    [[ -n "$have" ]] && { log_skip "$label $have (could not check latest)"; return; }
    log_error "$label" "could not resolve latest version — network down? re-run once it is back"; return
  fi
  needs_install "$label" "$have" "$v" "$pin" || return
  eval "url=\"$url\" bins=\"$bins\""
  file="$SCRIPT_TMPDIR/${url##*/}"
  run_spin "downloading $label $v..." curl -fsSL "$url" -o "$file" \
    && log_ok "downloaded $label $v" || { log_error "$label" "download failed"; return; }
  # shellcheck disable=SC2086  # bins is a list of paths
  run_spin "installing $label $v..." release_install "$file" "$SCRIPT_TMPDIR/$label" $bins \
    && log_ok "$label $v installed" \
    || log_error "$label" "install failed"
}

# Unpacks release tarball $1 (one top-level directory) into /opt/$2 by way of
# /opt/$2.new, so the tree in use is replaced only once the new one is whole.
opt_unpack() {
  local tarball="$1" dest="/opt/$2"
  sudo rm -rf "$dest.new" && sudo mkdir -p "$dest.new" \
    && sudo tar -C "$dest.new" --strip-components=1 -xf "$tarball" \
    && sudo rm -rf "$dest" && sudo mv "$dest.new" "$dest" \
    || { sudo rm -rf "$dest.new"; return 1; }
}

# CMake ships a full tree (bin/ + share/cmake-X.Y/ modules the binary loads
# at runtime), not a standalone binary — installed under /opt and symlinked,
# same pattern as Neovim's release tarball below.
install_cmake() {
  local pin latest have
  pin=$(tool_pin cmake) latest=$pin have=$(tool_installed_version cmake)
  [[ -n "$pin" ]] || run_spin_capture "checking latest version..." latest github_latest "Kitware/CMake"
  if [[ -z "$latest" ]]; then
    [[ -n "$have" ]] && { log_skip "CMake $have (could not check latest)"; return; }
    log_error "CMake" "could not resolve latest version — network down? re-run once it is back"; return
  fi
  needs_install "CMake" "$have" "$latest" "$pin" || return
  local dir="cmake-${latest}-linux-${ARCH_GENERIC}"
  local tgz="$SCRIPT_TMPDIR/${dir}.tar.gz"
  local url="https://github.com/Kitware/CMake/releases/download/v${latest}/${dir}.tar.gz"
  run_spin_download "downloading CMake $latest" "$url" "$tgz" \
    && log_ok "downloaded CMake $latest ($(human_bytes "$(stat -c %s "$tgz" 2>/dev/null || echo 0)"))" \
    || { log_error "CMake" "download failed"; return; }
  # /opt/cmake is a stable, version-agnostic alias for the versioned tree, and
  # the /usr/local/bin entry points go through it rather than at the versioned
  # path directly. That way an upgrade only has to repoint this one symlink —
  # the entry points never need touching and can never be left dangling at a
  # tree that a later run deleted.
  run_spin "installing CMake $latest..." opt_unpack "$tgz" "$dir" \
    && sudo ln -sfn "/opt/$dir" /opt/cmake \
    && sudo ln -sf /opt/cmake/bin/cmake /opt/cmake/bin/ctest /opt/cmake/bin/cpack /usr/local/bin/ \
    && log_ok "CMake $latest installed" \
    || { log_error "CMake" "install failed"; return; }
  # Older versions go once nothing points at them, or they'd pile up under /opt.
  local d
  for d in /opt/cmake-*-linux-*; do [[ "$d" == "/opt/$dir" ]] || sudo rm -rf "$d"; done
}

# Points /usr/local/bin/arm-none-eabi-* at whatever /opt/arm-gcc currently is.
# Runs on the skip paths too, not just after an install: a toolchain extracted
# before the entry points existed (back when .zshrc prepended /opt/arm-gcc/bin)
# is "up to date" forever and would otherwise never get linked, leaving the
# cross-compiler installed but off PATH. The dangling sweep covers a release
# that drops a tool the previous one shipped. ln -sf makes this idempotent.
arm_gcc_link_tools() {
  sudo bash -c '
    for l in /usr/local/bin/arm-none-eabi-*; do
      [[ -L "$l" && ! -e "$l" ]] && rm -f "$l"
    done
    for b in /opt/arm-gcc/bin/arm-none-eabi-*; do
      [[ -e "$b" ]] && ln -sf "/opt/arm-gcc/bin/$(basename "$b")" "/usr/local/bin/$(basename "$b")"
    done
    :'
}

# Arm's official cross-toolchain for bare-metal Arm targets
# (arm-none-eabi-gcc/g++/gdb/objcopy/...). Not packaged for apt at all —
# Ubuntu's gcc-arm-none-eabi is years stale and frequently missing entirely.
# Installed like CMake (versioned dir under /opt) but symlinked to the fixed
# path /opt/arm-gcc, since that's what Neovim's clangd --query-driver flag
# already hardcodes (lsp-config.lua).
install_arm_gcc() {
  local pin latest have
  pin=$(tool_pin arm-gcc) latest=$pin have=$(tool_installed_version arm-gcc)
  [[ -n "$pin" ]] || run_spin_capture "checking latest version..." latest arm_gcc_latest
  latest=${latest,,}
  # The skip paths relink too: see arm_gcc_link_tools.
  if [[ -z "$latest" ]]; then
    if [[ -n "$have" ]]; then
      [[ -x /opt/arm-gcc/bin/arm-none-eabi-gcc ]] && arm_gcc_link_tools
      log_skip "ARM GNU Toolchain $have (could not check latest)"; return
    fi
    log_error "ARM GNU Toolchain" "could not resolve latest version — network down? re-run once it is back"; return
  fi
  if ! needs_install "ARM GNU Toolchain" "$have" "$latest" "$pin"; then
    [[ -x /opt/arm-gcc/bin/arm-none-eabi-gcc ]] && arm_gcc_link_tools
    return
  fi
  local name="arm-gnu-toolchain-${latest}-${ARCH_GENERIC}-arm-none-eabi"
  local txz="$SCRIPT_TMPDIR/${name}.tar.xz"
  # Size comes from the response rather than a hardcoded "~150MB" that was
  # already stale — the 15.3 tarball is roughly twice that.
  local url="https://gitlab.arm.com/api/v4/projects/tooling%2Fgnu-toolchains-for-arm/packages/generic/gnu-toolchain/${latest}/${name}.tar.xz"
  run_spin_download "downloading ARM GNU Toolchain $latest" "$url" "$txz" \
    && log_ok "downloaded ARM GNU Toolchain $latest ($(human_bytes "$(stat -c %s "$txz" 2>/dev/null || echo 0)"))" \
    || { log_error "ARM GNU Toolchain" "download failed"; return; }
  # Every arm-none-eabi-* entry point is symlinked into /usr/local/bin rather
  # than relying on a PATH prepend in .zshrc. .zshrc only runs for interactive
  # shells, so a PATH entry is invisible to cron, systemd, CI, `bash -c`, and
  # to GUI-launched editors (VS Code started from the desktop launcher) —
  # all of which then can't find the cross-compiler that is plainly installed.
  # It also made this very function re-download the toolchain every run once
  # apt's copy was gone. All 35 binaries are arm-none-eabi-prefixed, so there
  # is nothing in /usr/local/bin they can collide with. Symlinks go through
  # the stable /opt/arm-gcc alias, so upgrades don't need to touch them.
  run_spin "installing ARM GNU Toolchain $latest..." opt_unpack "$txz" "$name" \
    && sudo ln -sfn "/opt/$name" /opt/arm-gcc \
    && arm_gcc_link_tools \
    && log_ok "ARM GNU Toolchain $latest installed ($(ls /opt/arm-gcc/bin/arm-none-eabi-* 2>/dev/null | wc -l) tools linked)" \
    || { log_error "ARM GNU Toolchain" "install failed"; return; }
  # Older versions go once nothing points at them, as CMake's do.
  local d
  for d in /opt/arm-gnu-toolchain-*-arm-none-eabi*; do [[ "$d" == "/opt/$name" ]] || sudo rm -rf "$d"; done
}

# ── LLVM version pinning ───────────────────────────────────────────────────────
# By default the LLVM step tracks the newest upstream release. Work sometimes
# requires an exact older version instead (e.g. a project that only builds with
# 18.1.8), so the choice is recorded in a per-machine file and honoured by every
# later run. Untracked and outside the repo on purpose — same reasoning as the
# theme state file: one shared dotfiles checkout, different pins per machine, so
# a work pin never follows the repo to a personal box.
LLVM_PIN_FILE="$HOME/.config/llvm/version"

# Empty output means "track latest", which is the default for an unpinned box.
# The per-machine file wins over the versions file; "latest" in it overrides a
# pin there.
llvm_pin() {
  local v
  if [[ -f "$LLVM_PIN_FILE" ]]; then
    read -r v < "$LLVM_PIN_FILE" 2>/dev/null
  else
    v=$(tool_pin llvm)
  fi
  [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && printf '%s' "$v"
}

# Where the active pin comes from, for the status lines.
llvm_pin_source() {
  # shellcheck disable=SC2088  # a label for the log, not a path to expand
  [[ -f "$LLVM_PIN_FILE" ]] && { printf '%s' "~/${LLVM_PIN_FILE#"$HOME"/}"; return; }
  printf 'dotfiles versions file'
}

# LLVM's 18.x and older Linux builds were made on Ubuntu 18.04 and link
# libtinfo.so.5, which Ubuntu stopped shipping in 24.04. Without it clang,
# clangd and libclang all fail to load. Ubuntu 22.04's libtinfo5 depends only
# on libc6, so that one .deb brings it back; the newest one in the pool is
# picked, since older builds drop out of it.
llvm_ensure_tinfo5() {
  ldd /opt/llvm/bin/clang 2>/dev/null | grep -q 'libtinfo.so.5 => not found' || return 0
  local pool=https://archive.ubuntu.com/ubuntu/pool/universe/n/ncurses
  [[ "$ARCH_DEB" == arm64 ]] && pool=https://ports.ubuntu.com/ubuntu-ports/pool/universe/n/ncurses
  local deb_name deb="$SCRIPT_TMPDIR/libtinfo5.deb"
  deb_name=$(curl -fsSL "$pool/" 2>/dev/null | grep -oP "libtinfo5_6\.3-[^\"]+_${ARCH_DEB}\.deb" | sort -uV | tail -1)
  [[ -n "$deb_name" ]] || { log_error "libtinfo5" "not found in $pool — clang from /opt/llvm will not start"; return; }
  run_spin "installing $deb_name (LLVM 18 and older need it)..." \
    bash -c "curl -fsSL '$pool/$deb_name' -o '$deb' && sudo dpkg -i '$deb' && rm -f '$deb'" \
    && log_ok "libtinfo5 installed for LLVM" \
    || log_error "libtinfo5" "install failed — clang from /opt/llvm will not start"
}

# The clang/clang++ compiler can come from apt instead of /opt/llvm: C23 code
# (constexpr objects) needs clang 19 or newer, while the pinned clang-format
# and clangd stay at exactly 18.1.8. With clang=<major> in the
# versions file, apt's clang-<major> is installed with its libclang (for
# bindgen, which then matches the compiler) and /usr/local/bin/clang and
# clang++ point at it. lld and the other tools still come from /opt/llvm.
#
# Ubuntu's own archive has clang-19 on 24.04 and 26.04 but stops at clang-15 on
# 22.04, so when the release doesn't package that major, LLVM's apt.llvm.org
# repository for the release is added first. Its packages have the same names.
install_clang_compiler() {
  local major; major=$(tool_pin clang)
  if [[ -z "$major" ]]; then
    # Without a pin /opt/llvm's clang applies, so drop links an earlier pin made.
    [[ "$(readlink /usr/local/bin/clang)" == /usr/bin/clang-* ]] || return 0
    sudo rm -f /usr/local/bin/clang /usr/local/bin/clang++ && llvm_link_tools \
      && log_ok "clang and clang++ → /opt/llvm (no clang= pin)" \
      || log_error "clang" "could not relink clang and clang++ to /opt/llvm"
    return
  fi
  apt_has_candidate "clang-$major" || add_llvm_apt_repo "$major" || return
  local pkg
  for pkg in "clang-$major" "libclang-$major-dev"; do
    if pkg_installed "$pkg"; then
      log_skip "$pkg"
    else
      run_spin "installing $pkg..." apt_get install -y "$pkg" \
        && log_ok "$pkg installed" \
        || { log_error "$pkg" "apt install failed — is clang $major packaged for this Ubuntu?"; return; }
    fi
  done
  if [[ "$(readlink /usr/local/bin/clang)" == "/usr/bin/clang-$major" \
     && "$(readlink /usr/local/bin/clang++)" == "/usr/bin/clang++-$major" ]]; then
    log_skip "clang → clang-$major"; return
  fi
  sudo ln -sf "/usr/bin/clang-$major" /usr/local/bin/clang \
    && sudo ln -sf "/usr/bin/clang++-$major" /usr/local/bin/clang++ \
    && log_ok "clang and clang++ → clang-$major (clang-format and clangd stay on /opt/llvm)" \
    || log_error "clang" "could not link clang-$major into /usr/local/bin"
}

add_llvm_apt_repo() {
  local major=$1 codename; codename=$(. /etc/os-release && echo "$VERSION_CODENAME")
  local key=/etc/apt/keyrings/apt.llvm.org.gpg
  local list=/etc/apt/sources.list.d/llvm-toolchain-$codename-$major.list
  run_spin "adding apt.llvm.org for clang $major on $codename..." bash -c "
    sudo install -d -m 755 /etc/apt/keyrings &&
    curl -fsSL https://apt.llvm.org/llvm-snapshot.gpg.key | gpg --dearmor | sudo tee '$key' >/dev/null &&
    echo 'deb [arch=${ARCH_DEB} signed-by=$key] https://apt.llvm.org/$codename/ llvm-toolchain-$codename-$major main' | sudo tee '$list' >/dev/null &&
    sudo env DEBIAN_FRONTEND=noninteractive apt-get update -qq" \
    && apt_has_candidate "clang-$major" \
    && log_ok "apt.llvm.org added (Ubuntu $codename doesn't package clang-$major)" \
    || { log_error "clang-$major" "not in Ubuntu $codename's archive, and adding apt.llvm.org failed"; return 1; }
}

# clang (and clangd) take C++ headers from the newest GCC under /usr/lib/gcc,
# whether or not that GCC's libstdc++ headers are installed. Installing gcc-14
# alone, as apt install gcc-14 does, made every C++ file fail with "'vector'
# file not found". So install libstdc++-<N>-dev for each GCC a clang selects.
ensure_clang_libstdcxx() {
  local cc gcc_major majors=()
  for cc in /usr/local/bin/clang /opt/llvm/bin/clang; do
    [[ -x "$cc" ]] || continue
    gcc_major=$("$cc" -v -x c++ -fsyntax-only /dev/null 2>&1 \
      | sed -n 's|^Selected GCC installation: .*/\([0-9][0-9]*\)$|\1|p')
    [[ -n "$gcc_major" && " ${majors[*]} " != *" $gcc_major "* ]] && majors+=("$gcc_major")
  done
  for gcc_major in "${majors[@]}"; do
    if pkg_installed "libstdc++-$gcc_major-dev"; then
      log_skip "libstdc++-$gcc_major-dev (C++ headers clang uses)"
    else
      run_spin "installing libstdc++-$gcc_major-dev..." apt_get install -y "libstdc++-$gcc_major-dev" \
        && log_ok "libstdc++-$gcc_major-dev installed (clang uses GCC $gcc_major's C++ headers)" \
        || log_error "libstdc++-$gcc_major-dev" "apt install failed — clang++ cannot find <vector>"
    fi
  done
}

# Turns what the user typed into an exact x.y.z. "latest" asks GitHub; a bare
# major ("18") or major.minor ("18.1") resolves to the newest patch in that
# series, so you don't have to know that 18.1.8 was the last 18.x release.
#
# git ls-remote rather than the GitHub API: the refspec filter keeps it to a
# handful of tags (~0.5s), it needs no jq, and unlike the API it has no
# unauthenticated rate limit to trip over. -rc/-init tags are excluded by the
# x.y.z anchor — a release candidate is never what a pin means.
llvm_resolve_version() {
  local spec="$1"
  case "$spec" in
    latest) github_latest "llvm/llvm-project" ;;
    *.*.*)  printf '%s' "$spec" ;;
    *)      git ls-remote --tags --refs https://github.com/llvm/llvm-project "llvmorg-${spec}*" 2>/dev/null \
              | grep -oP 'llvmorg-\K\d+\.\d+\.\d+$' | sort -V | tail -1 ;;
  esac
}

# Upstream renamed its Linux release assets partway through LLVM's history, and
# the old and new names coexist across the range a pin can reach:
#
#   >= 20.1.0   LLVM-<v>-Linux-X64.tar.xz          LLVM-<v>-Linux-ARM64.tar.xz
#      19.1.x   LLVM-<v>-Linux-X64.tar.xz          (no ARM64 build published)
#   <= 18.x     clang+llvm-<v>-x86_64-linux-gnu-ubuntu-NN.NN.tar.xz
#                                                  clang+llvm-<v>-aarch64-linux-gnu.tar.xz
#
# So the LLVM-<v>-Linux-<ARCH> URL this script used to build unconditionally
# 404s for anything at or below 18.x. The distro suffix on the old x86_64 name
# also moves between releases (ubuntu-18.04, ubuntu-22.04, …), which is why it
# isn't hardcoded: probe the known-good names with a HEAD request first (cheap,
# unmetered), and only if all of them miss fall back to a single API call that
# lists the release's assets and picks the Linux one by pattern.
#
# Echoes the asset filename. The tarball's top-level directory is always that
# name minus .tar.xz, which is what /opt/llvm ends up pointing at.
llvm_asset() {
  local v="$1" a code
  local -a candidates
  if [[ "$ARCH_LLVM" == ARM64 ]]; then
    candidates=("LLVM-${v}-Linux-ARM64.tar.xz" "clang+llvm-${v}-aarch64-linux-gnu.tar.xz")
  else
    candidates=("LLVM-${v}-Linux-X64.tar.xz" "clang+llvm-${v}-x86_64-linux-gnu-ubuntu-18.04.tar.xz")
  fi
  for a in "${candidates[@]}"; do
    code=$(curl -o /dev/null -sIL --max-time 20 -w '%{http_code}' \
      "https://github.com/llvm/llvm-project/releases/download/llvmorg-${v}/${a}" 2>/dev/null)
    [[ "$code" == 200 ]] && { printf '%s' "$a"; return 0; }
  done
  local pat
  if [[ "$ARCH_LLVM" == ARM64 ]]; then
    pat="(LLVM-${v}-Linux-ARM64|clang\+llvm-${v}-aarch64-linux-gnu[^\"]*)\.tar\.xz"
  else
    pat="(LLVM-${v}-Linux-X64|clang\+llvm-${v}-x86_64-linux-gnu[^\"]*)\.tar\.xz"
  fi
  curl -fsSL --max-time 20 "https://api.github.com/repos/llvm/llvm-project/releases/tags/llvmorg-${v}" 2>/dev/null \
    | grep -oP "\"name\": \"\K${pat}(?=\")" | head -1
}

# The active version, read off the /opt/llvm alias rather than by running a
# binary — it costs nothing and works even for a tree whose clangd can't start.
# The x.y.z anchor is what keeps the old naming scheme parsing correctly:
# clang+llvm-18.1.8-...-ubuntu-18.04 yields 18.1.8, because 18.04 isn't x.y.z.
llvm_installed_version() {
  local d; d=$(readlink /opt/llvm 2>/dev/null)
  local v; v=$(printf '%s' "$d" | grep -oP '\d+\.\d+\.\d+' | head -1)
  if [[ -z "$v" && -x /opt/llvm/bin/clangd ]]; then
    v=$(/opt/llvm/bin/clangd --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+' | head -1)
  fi
  printf '%s' "$v"
}

# Every extracted LLVM tree under /opt, newest-extracted first, covering both
# naming schemes. Directories only, so the /opt/llvm alias itself can never turn
# up as a deletion candidate.
llvm_trees() {
  local d
  for d in /opt/LLVM-*-Linux-* /opt/clang+llvm-*-linux-*; do
    [[ -d "$d" && ! -L "$d" ]] && printf '%s\n' "$d"
  done | xargs -r -d '\n' stat -c '%Y %n' 2>/dev/null | sort -rn | cut -d' ' -f2-
}

# Points the /usr/local/bin entry points at whatever /opt/llvm currently is.
# Shared by the install and the switch paths so a version change can't relink
# one way and not the other.
#
# The dangling sweep has to come first: releases don't ship identical llvm-*
# tool sets, so switching from a newer tree to an older one leaves entry points
# for tools the older tree simply doesn't have. Those are exactly the dangling
# links verify_symlinks reports, and nothing else in the script removes them.
#
# llvm-config is EXCLUDED, and must stay excluded. It is the tool build systems
# shell out to in order to locate LLVM, so putting it on PATH silently redirects
# that discovery at this tree. Rust's clang-sys (the loader behind bindgen) asks
# `llvm-config --libdir` and then loads the libclang it finds there — and this
# tarball's libclang cannot resolve its own resource dir when loaded that way,
# so every bindgen build in the system died with "'limits.h' file not found"
# until the symlink was removed. Anything that genuinely wants this tree's LLVM
# can call /opt/llvm/bin/llvm-config by full path.
#
# lldb is deliberately NOT exposed either, for both naming schemes: upstream's
# binaries link a libpython the distro doesn't ship (libpython3.11 for the
# current releases, libpython3.8 for the ubuntu-18.04-era ones, against Ubuntu
# 24.04's 3.12 — an ABI break in both directions), so the bundled lldb cannot
# start. lldb comes from apt instead.
# clang and clang++ are left alone while the versions file pins a separate
# compiler (see install_clang_compiler).
llvm_link_tools() {
  local tools="clangd clang-format clang-tidy lld ld.lld"
  [[ -n "$(tool_pin clang)" ]] || tools+=" clang clang++"
  sudo bash -c '
    for l in /usr/local/bin/*; do
      [[ -L "$l" ]] || continue
      t=$(readlink "$l")
      [[ "$t" == /opt/llvm/* && ! -e "$l" ]] && rm -f "$l"
    done
    for t in '"$tools"'; do
      [[ -e "/opt/llvm/bin/$t" ]] && ln -sf "/opt/llvm/bin/$t" "/usr/local/bin/$t"
    done
    for b in /opt/llvm/bin/llvm-*; do
      n=$(basename "$b")
      [[ "$n" == llvm-config ]] && continue
      ln -sf "/opt/llvm/bin/$n" "/usr/local/bin/$n"
    done
    :'
}

# Keeps the active tree plus the most recently extracted other one, and removes
# the rest. Two trees is what makes switching between the version work needs and
# the newest one a symlink repoint instead of a fresh ~1 GiB download, and the
# cap is what stops every past upgrade accumulating as an orphaned ~12 GB tree
# under /opt forever. MRU by directory mtime rather than a state file: mtime is
# set at extract time, and alternating between two versions never re-extracts,
# so the pair you actually switch between is the pair that survives.
# One "active|ondisk <version> <state> <size> <path>" row per tree under /opt,
# for --llvm's status listing. Separate from llvm_trees because measuring is the
# slow part and only the status report wants it.
llvm_status_rows() {
  local active="$1" d v
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    v=$(printf '%s' "$d" | grep -oP '\d+\.\d+\.\d+' | head -1)
    if [[ "$v" == "$active" ]]; then
      printf 'active %-9s active   %-5s %s\n' "$v" "$(du -sh "$d" 2>/dev/null | cut -f1)" "$d"
    else
      printf 'ondisk %-9s on disk  %-5s %s\n' "$v" "$(du -sh "$d" 2>/dev/null | cut -f1)" "$d"
    fi
  done < <(llvm_trees)
}

# Pass 1 to drop every inactive tree instead (what --llvm clean does).
# Echoes the bytes reclaimed.
llvm_prune() {
  local purge_all="${1:-0}" active kept=0 freed=0 d sz
  active=$(readlink -f /opt/llvm 2>/dev/null)
  # Refuse to delete anything if the alias doesn't resolve to a versioned tree.
  # Without this an unset or hand-broken /opt/llvm would make every tree look
  # inactive, and --llvm clean would take the whole toolchain with it.
  [[ -d "$active" && "$active" != /opt/llvm ]] || { printf '0'; return 1; }
  while IFS= read -r d; do
    [[ -n "$d" ]] || continue
    [[ "$d" == "$active" ]] && continue
    if (( purge_all == 0 && kept == 0 )); then kept=1; continue; fi
    sz=$(du -sb "$d" 2>/dev/null | cut -f1)
    sudo rm -rf "$d" && freed=$(( freed + ${sz:-0} ))
  done < <(llvm_trees)
  printf '%s' "$freed"
}

# Ubuntu's clang-format/clang-tidy/clangd are 1-2 major LLVM versions behind
# and don't necessarily track the same version as each other. The official
# release is a single ~1-1.8 GiB combined LLVM/Clang tree (clang, lld, every
# LLVM library, docs, static archives — 7-12GB uncompressed); only the tools
# actually used here are symlinked out, the rest stays private under /opt
# rather than polluting the global PATH with the whole LLVM toolset.
install_llvm_clang_tools() {

  # A pin is an exact request, so it needs no network to decide anything —
  # skipping the latest lookup entirely also means a pinned box can't be told
  # it's out of date by a version it has deliberately declined.
  local pin want
  pin=$(llvm_pin)
  if [[ -n "$pin" ]]; then
    want="$pin"
  else
    run_spin_capture "checking latest version..." want github_latest "llvm/llvm-project"
  fi

  # Resolve the installed tree by its own known path first, same reasoning as
  # install_arm_gcc: relying on PATH means anything that hides or removes the
  # symlink turns the version check into "nothing installed", and this step
  # then re-downloads ~1 GiB. /usr/local/bin is on PATH in practice, so this
  # is defence in depth rather than a live bug — but it guards the single
  # largest download in the script.
  local installed; installed=$(llvm_installed_version)

  if [[ -z "$want" ]]; then
    if [[ -n "$installed" ]]; then
      log_skip "LLVM/Clang tools $installed (could not check latest)"; return
    else
      log_error "LLVM/Clang tools" "could not resolve latest version — network down? re-run once it is back"; return
    fi
  fi

  # Exact equality, not version_lt: a pin has to be able to move backwards, and
  # "installed is newer than what was asked for" is a reason to switch rather
  # than a reason to skip. version_lt is still what phrases the unpinned case,
  # where the only legitimate move is forwards.
  if [[ "$installed" == "$want" ]]; then
    log_skip "LLVM/Clang tools $installed${pin:+ (pinned)}"
    llvm_ensure_tinfo5
    return
  fi
  if [[ -n "$installed" ]]; then
    if [[ -n "$pin" ]]; then
      log_warn "LLVM/Clang tools $installed → switching to pinned $want"
    elif version_lt "$installed" "$want"; then
      log_warn "LLVM/Clang tools $installed → upgrading to $want"
    else
      log_warn "LLVM/Clang tools $installed → moving to $want"
    fi
  fi

  llvm_activate "$want"
}

# Makes $1 the active version, downloading it only if it isn't already extracted
# under /opt. Split out of install_llvm_clang_tools so --llvm shares the exact
# same path — a switch performed by hand and a switch performed by --setup must
# not be able to leave the system in two different states.
llvm_activate() {
  local want="$1" was; was=$(llvm_installed_version)

  # The whole point of keeping a second tree around: once both versions are on
  # disk, moving between them is one symlink repoint and a relink rather than a
  # ~1 GiB download and a multi-minute extract.
  local name dir
  while IFS= read -r dir; do
    [[ -n "$dir" ]] || continue
    if [[ "$dir" == *"-${want}-"* && -x "$dir/bin/clangd" ]]; then name=$(basename "$dir"); break; fi
  done < <(llvm_trees)
  if [[ -n "$name" ]]; then
    run_spin "switching to LLVM/Clang tools $want..." \
      bash -c "sudo ln -sfn '/opt/${name}' /opt/llvm" \
      || { log_error "LLVM/Clang tools" "could not switch to $want"; return; }
    llvm_link_tools || { log_error "LLVM/Clang tools" "switched to $want but relinking /usr/local/bin failed"; return; }
    log_ok "LLVM/Clang tools $want active (already on disk, no download)"
    llvm_ensure_tinfo5
    llvm_report_prune
    return
  fi

  local asset
  run_spin_capture "resolving LLVM/Clang tools $want release asset..." asset llvm_asset "$want"
  if [[ -z "$asset" ]]; then
    log_error "LLVM/Clang tools" "no Linux $ARCH_LLVM release asset for $want — check the version exists at github.com/llvm/llvm-project/releases"
    return
  fi
  name="${asset%.tar.xz}"
  local txz="$SCRIPT_TMPDIR/${asset}"
  local url="https://github.com/llvm/llvm-project/releases/download/llvmorg-${want}/${asset}"

  # Cheap pre-flight, because the failure it prevents is expensive: running out
  # of room part-way through leaves a half-extracted tree that looks installed.
  local avail; avail=$(df --output=avail -k /opt 2>/dev/null | tail -1 | tr -d ' ')
  if [[ "$avail" =~ ^[0-9]+$ ]] && (( avail < 15 * 1024 * 1024 )); then
    log_error "LLVM/Clang tools" "only $(human_bytes $(( avail * 1024 ))) free on /opt — an LLVM tree needs 7-12GB plus the tarball"
    return
  fi

  # Progress bar rather than a plain spinner: this is by far the largest thing
  # the script fetches, and the size is reported from the response/file itself
  # rather than hardcoded, so it can't drift as upstream releases grow.
  run_spin_download "downloading LLVM/Clang tools $want" "$url" "$txz" \
    && log_ok "downloaded LLVM/Clang tools $want ($(human_bytes "$(stat -c %s "$txz" 2>/dev/null || echo 0)"))" \
    || { log_error "LLVM/Clang tools" "download failed"; return; }

  # Extract BEFORE removing anything. The old order (rm -rf the previous tree,
  # then untar) destroyed the working toolchain before the replacement landed,
  # so a failed or interrupted extract left the machine with no clang at all.
  # Pruning now happens after /opt/llvm has been repointed at a tree that has
  # been checked, which also means the previous version stays switchable.
  run_spin "installing LLVM/Clang tools $want (extracting, this takes a while)..." \
    bash -c "sudo rm -rf '/opt/${name}' && sudo tar -C /opt -xJf '$txz' && rm -f '$txz'" \
    || { log_error "LLVM/Clang tools" "extract failed"; rm -f "$txz"; return; }

  # An unexpected tarball layout has to fail here, while the previous version is
  # still the active one, rather than after /opt/llvm has been pointed at a tree
  # that can't serve the tools everything else in this script assumes.
  local t missing=""
  for t in clangd clang-format clang-tidy clang clang++; do
    [[ -x "/opt/${name}/bin/$t" ]] || missing+="$t "
  done
  if [[ -n "$missing" ]]; then
    log_error "LLVM/Clang tools" "$want extracted without ${missing% } — /opt/llvm left at ${was:-unset}"
    return
  fi

  # Same stable-alias scheme as CMake: /opt/llvm tracks the versioned tree and
  # every entry point goes through it, so a version change repoints one symlink
  # instead of N — and none of them can survive as dangling links into a tree
  # a later run has already deleted.
  run_spin "activating LLVM/Clang tools $want..." \
    bash -c "sudo ln -sfn '/opt/${name}' /opt/llvm" \
    || { log_error "LLVM/Clang tools" "could not repoint /opt/llvm at $want"; return; }
  llvm_link_tools || { log_error "LLVM/Clang tools" "$want extracted but relinking /usr/local/bin failed"; return; }
  log_ok "LLVM/Clang tools $want installed"
  llvm_ensure_tinfo5
  llvm_report_prune
}

# Prunes behind a spinner and only says anything when it actually removed a tree.
# Behind a spinner because du over a 12GB tree takes a few seconds, and silent
# because "nothing to reclaim" is the normal case and doesn't need a line.
llvm_report_prune() {
  local freed
  run_spin_capture "pruning older LLVM trees..." freed llvm_prune "${1:-0}"
  [[ "$freed" =~ ^[0-9]+$ ]] && (( freed > 0 )) \
    && log_ok "reclaimed $(human_bytes "$freed") from inactive LLVM trees"
}

# The Bitwarden CLI, for .local/bin/git-credential-bw. It lives in the
# monorepo bitwarden/clients next to the web and desktop apps, so GitHub's
# "latest release" is whichever of them shipped last — the CLI is found by its
# cli-vX.Y.Z tags instead (git ls-remote, like llvm_resolve_version). The
# native zip rather than the npm package: no Node needed, no global npm tree.
bw_latest() {
  git ls-remote --tags --refs https://github.com/bitwarden/clients 'cli-v*' 2>/dev/null \
    | grep -oP 'cli-v\K\d+\.\d+\.\d+$' | sort -V | tail -1
}

install_bw() {
  local latest
  run_spin_capture "checking latest version..." latest bw_latest
  if [[ -z "$latest" ]]; then
    if command_exists bw; then
      log_skip "bw $(bw --version 2>/dev/null) (could not check latest)"; return
    else
      log_error "bw" "could not resolve latest version — network down? re-run once it is back"; return
    fi
  fi
  if command_exists bw; then
    local v; v=$(bw --version 2>/dev/null)
    if version_lt "$v" "$latest"; then
      log_warn "bw $v → upgrading to $latest"
    else
      log_skip "bw $v"; return
    fi
  fi
  # The commercial-license zips are bw-bit-linux-* from 2026.11.0 and were
  # bw-linux-* before; the new name is tried first, the old one as a fallback.
  local arch_part=""
  [[ "$ARCH_DEB" == arm64 ]] && arch_part="-arm64"
  local base="https://github.com/bitwarden/clients/releases/download/cli-v${latest}"
  local zip="$SCRIPT_TMPDIR/bw-linux${arch_part}-${latest}.zip"
  run_spin "downloading bw $latest..." \
    bash -c "curl -fsSL '$base/bw-bit-linux${arch_part}-${latest}.zip' -o '$zip' \
      || curl -fsSL '$base/bw-linux${arch_part}-${latest}.zip' -o '$zip'" \
    && log_ok "downloaded bw $latest" || { log_error "bw" "download failed"; return; }
  run_spin "installing bw $latest..." \
    bash -c "unzip -o '$zip' -d '$SCRIPT_TMPDIR' bw && sudo install -m755 '$SCRIPT_TMPDIR/bw' /usr/local/bin/bw" \
    && log_ok "bw $latest installed" \
    || log_error "bw" "install failed"
}

install_fonts() {
  local font_dir="$HOME/.local/share/fonts"
  mkdir -p "$font_dir"
  local installed=0

  if fc-list | grep -q "FiraCode Nerd Font"; then
    log_skip "FiraCode Nerd Font (already available)"
  else
    local fira_zip="$SCRIPT_TMPDIR/FiraCode.zip"
    run_spin "downloading FiraCode Nerd Font..." \
      curl -fsSL "https://github.com/ryanoasis/nerd-fonts/releases/latest/download/FiraCode.zip" -o "$fira_zip" \
      && log_ok "downloaded FiraCode Nerd Font" || { log_error "FiraCode Nerd Font" "download failed"; return; }
    local fira_tmp; fira_tmp=$(mktemp -d -p "$SCRIPT_TMPDIR")
    unzip -o "$fira_zip" -d "$fira_tmp" &>/dev/null \
      && find "$fira_tmp" -name "*.ttf" -exec mv {} "$font_dir/" \; \
      && rm -rf "$fira_tmp" "$fira_zip" \
      && (( ++installed )) \
      && log_ok "FiraCode Nerd Font" \
      || { rm -rf "$fira_tmp" "$fira_zip"; log_error "FiraCode Nerd Font" "install failed"; }
  fi

  # Maple Mono NL, for italics only: Fira Code has no italic face, so kitty takes
  # italic and bold italic from this family. NL has no ligatures, so a comment
  # never draws == or <= differently from the Fira Code beside it. The release
  # publishes a sha256 for the archive, checked before anything is unpacked.
  if fc-list | grep -q "Maple Mono NL"; then
    log_skip "Maple Mono NL italics (already available)"
  else
    local maple="https://github.com/subframe7536/maple-font/releases/latest/download"
    local maple_zip="$SCRIPT_TMPDIR/MapleMonoNL-TTF.zip" maple_sum
    if run_spin "downloading Maple Mono NL..." curl -fsSL "$maple/MapleMonoNL-TTF.zip" -o "$maple_zip" \
        && maple_sum=$(curl -fsSL "$maple/MapleMonoNL-TTF.sha256" | grep -oE '^[0-9a-f]{64}') \
        && echo "$maple_sum  $maple_zip" | sha256sum -c --quiet - &>/dev/null \
        && unzip -o -j -q "$maple_zip" MapleMonoNL-Italic.ttf MapleMonoNL-BoldItalic.ttf -d "$font_dir"; then
      (( ++installed ))
      log_ok "Maple Mono NL italics"
    else
      log_error "Maple Mono NL" "download, checksum or unzip failed"
    fi
  fi

  (( installed > 0 )) && fc-cache -f "$font_dir" &>/dev/null
}

# Kitty and Oh My Zsh below install via each project's official
# `curl | sh` script — no checksum/signature check, just the upstream-
# recommended method. Accepted tradeoff: trusting the origin host, same as
# running any other vendor-provided installer.
# These installers, and rustup's, uv's and Claude Code's, are saved to a file
# before sh runs them. Piped, a failed download ran an empty script and passed.
install_kitty() {
  install_kitty_app
  [[ -x "$HOME/.local/kitty.app/bin/kitty" ]] && kitty_desktop_files
}

# The launcher entries kitty's install docs describe, so Kitty shows up in the
# app grid. Rewritten on every run: the paths in them are this account's, and
# an upgrade replaces the copies inside kitty.app.
kitty_desktop_files() {
  local app="$HOME/.local/kitty.app" dir="$HOME/.local/share/applications" f
  mkdir -p "$dir"
  for f in kitty.desktop kitty-open.desktop; do
    [[ -f "$app/share/applications/$f" ]] || continue
    sed -e "s|Icon=kitty|Icon=$app/share/icons/hicolor/256x256/apps/kitty.png|g" \
        -e "s|Exec=kitty|Exec=$app/bin/kitty|g" \
        "$app/share/applications/$f" > "$dir/$f"
  done
  log_ok "Kitty launcher in the app grid"
}

install_kitty_app() {
  local latest
  run_spin_capture "checking latest version..." latest github_latest "kovidgoyal/kitty"
  if [[ -z "$latest" ]]; then
    if command_exists kitty; then
      log_skip "Kitty $(kitty --version | awk '{print $2}') (could not check latest)"; return
    else
      log_error "Kitty" "could not resolve latest version — network down? re-run once it is back"; return
    fi
  fi
  if command_exists kitty; then
    local v; v=$(kitty --version | awk '{print $2}')
    if version_lt "$v" "$latest"; then
      log_warn "Kitty $v → upgrading to $latest"
    else
      log_skip "Kitty $v"; return
    fi
  fi
  local script="$SCRIPT_TMPDIR/kitty-install.sh"
  run_spin "installing Kitty $latest..." \
    bash -c "curl -fsSL https://sw.kovidgoyal.net/kitty/installer.sh -o '$script' && sh '$script' launch=n" \
    && log_ok "Kitty $latest installed" \
    || log_error "Kitty" "install failed"

  local kitty_bin="$HOME/.local/kitty.app/bin"
  [[ ":$PATH:" != *":$kitty_bin:"* ]] && export PATH="$kitty_bin:$PATH"
}

# GitHub CLI, installed alongside glab so either forge works out of the box;
# each stays inactive until `gh auth login` or `glab auth login`. The release
# .deb has the same package name as Ubuntu's older apt gh, so dpkg upgrades it
# in place. The release publishes sha256 sums, checked before installing.
install_gh() {
  local latest
  run_spin_capture "checking latest version..." latest github_latest "cli/cli"
  if [[ -z "$latest" ]]; then
    if command_exists gh; then
      log_skip "gh $(gh --version 2>/dev/null | head -1 | grep -oP '\d+\.\d+\.\d+') (could not check latest)"; return
    else
      log_error "gh" "could not resolve latest version — network down? re-run once it is back"; return
    fi
  fi
  if command_exists gh; then
    local v; v=$(gh --version 2>/dev/null | head -1 | grep -oP '\d+\.\d+\.\d+')
    if version_lt "$v" "$latest"; then
      log_warn "gh $v → upgrading to $latest"
    else
      log_skip "gh $v"; return
    fi
  fi
  local name="gh_${latest}_linux_${ARCH_DEB}.deb" base="https://github.com/cli/cli/releases/download/v${latest}"
  run_spin "downloading gh $latest..." \
    curl -fsSL "$base/$name" -o "$SCRIPT_TMPDIR/$name" \
    && log_ok "downloaded gh $latest" || { log_error "gh" "download failed"; return; }
  local sums
  sums=$(curl -fsSL "$base/gh_${latest}_checksums.txt") \
    && (cd "$SCRIPT_TMPDIR" && grep " $name\$" <<<"$sums" | sha256sum -c --quiet - &>/dev/null) \
    || { log_error "gh" "the download does not match the release's sha256"; return; }
  run_spin "installing gh $latest..." \
    sudo dpkg -i "$SCRIPT_TMPDIR/$name" \
    && log_ok "gh $latest installed" \
    || log_error "gh" "install failed"
}

# Rust via the official rustup installer (stable toolchain: rustc, cargo,
# rustfmt, clippy). Needed in its own right for the Rust work nvim is set up
# for, and by install_tree_sitter_cli on hosts where the prebuilt CLI can't
# run. -y only answers the installer's prompt; the PATH setup is rustup's
# default, which sources ~/.cargo/env from ~/.profile, ~/.bashrc and
# ~/.zshenv — none of them symlinked from this repo, so it never dirties
# .zshrc, and ~/.profile puts cargo on PATH for GUI-launched editors too.
# Everything below calls rustup/rustc by full path, because the shell running
# this script started before ~/.cargo/bin existed.
install_rust() {
  local rustup="$HOME/.cargo/bin/rustup" rustc="$HOME/.cargo/bin/rustc"
  if [[ -x "$rustup" ]]; then
    local v out; v=$("$rustc" --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+')
    # `rustup check` exits non-zero when an update is available, so its exit
    # status can't tell "no network" from "update pending" — read the text.
    run_spin_capture "checking latest version..." out bash -c "'$rustup' check 2>&1; true"
    if grep -q "^stable.*Update available" <<<"$out"; then
      log_warn "Rust $v → updating stable"
      run_spin "updating Rust stable..." "$rustup" update stable \
        && log_ok "Rust $("$rustc" --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+') installed" \
        || log_error "Rust" "update failed"
    else
      log_skip "Rust $v"
    fi
  else
    local script="$SCRIPT_TMPDIR/rustup-install.sh"
    run_spin "installing Rust (rustup, stable)..." \
      bash -c "curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs -o '$script' && sh '$script' -y" \
      && log_ok "Rust $("$rustc" --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+') installed" \
      || { log_error "Rust" "install failed"; return; }
  fi
  # rustup's rust-analyzer always matches the installed toolchain.
  if "$rustup" component list --installed 2>/dev/null | grep -q '^rust-analyzer'; then
    log_skip "rust-analyzer"
  else
    run_spin "adding rust-analyzer..." "$rustup" component add rust-analyzer \
      && log_ok "rust-analyzer (rustup component)" \
      || log_error "rust-analyzer" "rustup component add failed"
  fi
}

# nvim-treesitter's `main` branch compiles parsers locally and needs the
# tree-sitter CLI to do it — 0.26.1 or newer. Deliberately NOT from apt: Ubuntu
# 24.04 ships 0.20.8, six minor versions too old, and installing it would look
# like success while every :TSUpdate failed. Upstream also asks specifically for
# the released binary rather than the npm package.
#
# Every upstream Linux binary from 0.26.1 on links against glibc 2.39, so on
# anything older (Ubuntu 22.04 ships 2.35) the download installs "fine" and
# then can't start — every parser compile fails with "GLIBC_2.39 not found".
# There is no prebuilt that is both new enough and old-glibc compatible, so
# those hosts build the same release from crates.io with the rustup toolchain.
install_tree_sitter_cli() {
  local latest
  run_spin_capture "checking latest version..." latest github_latest "tree-sitter/tree-sitter"
  if [[ -z "$latest" ]]; then
    if command_exists tree-sitter; then
      log_skip "tree-sitter $(tree-sitter --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+') (could not check latest)"; return
    else
      log_error "tree-sitter" "could not resolve latest version — network down? re-run once it is back"; return
    fi
  fi
  if command_exists tree-sitter; then
    local v; v=$(tree-sitter --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+')
    if [[ -z "$v" ]]; then
      log_warn "tree-sitter on PATH won't run → reinstalling $latest"
    elif version_lt "$v" "$latest"; then
      log_warn "tree-sitter $v → upgrading to $latest"
    else
      log_skip "tree-sitter $v"; return
    fi
  fi
  local glibc; glibc=$(getconf GNU_LIBC_VERSION 2>/dev/null | grep -oP '\d+\.\d+')
  if [[ -n "$glibc" ]] && version_lt "$glibc" 2.39; then
    local cargo="$HOME/.cargo/bin/cargo"
    [[ -x "$cargo" ]] || { log_error "tree-sitter" "glibc $glibc can't run the prebuilt binary and cargo is missing (see the Rust step)"; return; }
    run_spin "building tree-sitter $latest from source (glibc $glibc < 2.39, no usable prebuilt)..." \
      bash -c "'$cargo' install tree-sitter-cli --locked --version '$latest' --root '$SCRIPT_TMPDIR/tree-sitter' \
        && sudo install -m755 '$SCRIPT_TMPDIR/tree-sitter/bin/tree-sitter' /usr/local/bin/tree-sitter" \
      && log_ok "tree-sitter $latest built and installed" \
      || log_error "tree-sitter" "build failed"
    return
  fi
  local zip="$SCRIPT_TMPDIR/tree-sitter-${latest}.zip"
  run_spin "downloading tree-sitter $latest..." \
    curl -fsSL "https://github.com/tree-sitter/tree-sitter/releases/download/v${latest}/tree-sitter-cli-linux-${ARCH_TS}.zip" -o "$zip" \
    && log_ok "downloaded tree-sitter $latest" || { log_error "tree-sitter" "download failed"; return; }
  run_spin "installing tree-sitter $latest..." \
    bash -c "unzip -o '$zip' -d '$SCRIPT_TMPDIR' tree-sitter && sudo install -m755 '$SCRIPT_TMPDIR/tree-sitter' /usr/local/bin/tree-sitter" \
    && log_ok "tree-sitter $latest installed" \
    || log_error "tree-sitter" "install failed"
}

# Neovim is pinned to an exact release rather than tracking latest, so that a
# nightly never lands on this machine by surprise: lua/plugins/treesitter.lua
# tracks nvim-treesitter, whose support policy is the *latest stable* and the
# *latest nightly* only.
#
# 0.12 is the floor, not a preference. nvim-treesitter's `main` branch requires
# Neovim 0.12+; its old `master` branch is frozen and caps at 0.11 (its last
# commit, 2026-03-23, is "list support upper bounds"). This config used to sit
# on master/0.11 for exactly that reason — see "Why Neovim is pinned" in the
# README for the migration and what broke.
NVIM_VERSION="0.12.6"

install_neovim() {
  local want="v$NVIM_VERSION"
  if command_exists nvim; then
    local v; v=$(nvim --version | head -1 | sed 's/NVIM //')
    if [[ "$v" == "$want" ]]; then
      log_skip "Neovim $v"; return
    fi
    log_warn "Neovim $v found, pin is $want — replacing"
  fi

  # Earlier revisions of this script installed Neovim from ppa:neovim-ppa/unstable
  # on Ubuntu, which tracks nightly — exactly what the pin above exists to avoid.
  # Remove that package if it is still around: it owns /usr/bin/nvim, and leaving
  # it installed means two Neovims on the box differing only by PATH order.
  if pkg_installed neovim; then
    run_spin "removing nightly Neovim from apt..." apt_get remove -y neovim \
      && log_ok "removed apt Neovim (nightly PPA)" \
      || log_error "Neovim" "could not remove the apt package"
  fi

  local tgz="$SCRIPT_TMPDIR/nvim-linux-${ARCH_NVIM}.tar.gz"
  run_spin "downloading Neovim $want..." \
    curl -fsSL "https://github.com/neovim/neovim/releases/download/${want}/nvim-linux-${ARCH_NVIM}.tar.gz" -o "$tgz" \
    && log_ok "downloaded Neovim $want" || { log_error "Neovim" "download failed"; return; }
  run_spin "installing Neovim..." opt_unpack "$tgz" "nvim-linux-${ARCH_NVIM}" \
    && sudo ln -sf "/opt/nvim-linux-${ARCH_NVIM}/bin/nvim" /usr/local/bin/nvim \
    && log_ok "Neovim $want" || log_error "Neovim" "install failed"
}

install_omz() {
  if [[ -d "$HOME/.oh-my-zsh" ]]; then
    log_skip "Oh My Zsh"; return
  fi
  local script="$SCRIPT_TMPDIR/omz-install.sh"
  run_spin "installing Oh My Zsh..." \
    bash -c "curl -fsSL https://raw.githubusercontent.com/ohmyzsh/ohmyzsh/master/tools/install.sh -o '$script' && RUNZSH=no CHSH=no sh '$script'" \
    && log_ok "Oh My Zsh" \
    || { log_error "Oh My Zsh" "install failed"; return; }
  # OMZ generates a default ~/.zshrc — remove it so our symlink can be created
  [[ -f "$HOME/.zshrc" && ! -L "$HOME/.zshrc" ]] && rm "$HOME/.zshrc" \
    && log_ok "removed OMZ default .zshrc (will be replaced by dotfiles symlink)"
}

# Oh My Zsh's custom theme and plugins: directory under $ZSH_CUSTOM → git URL.
# The versions file pins each by commit, under its directory's name.
declare -A OMZ_REPOS=(
  ["themes/powerlevel10k"]="https://github.com/romkatv/powerlevel10k.git"
  ["plugins/zsh-autosuggestions"]="https://github.com/zsh-users/zsh-autosuggestions.git"
  ["plugins/fzf-tab"]="https://github.com/Aloxaf/fzf-tab.git"
  ["plugins/fzf-git"]="https://github.com/junegunn/fzf-git.sh.git"
  ["plugins/zsh-bat"]="https://github.com/fdellwing/zsh-bat.git"
  ["plugins/zsh-syntax-highlighting"]="https://github.com/zsh-users/zsh-syntax-highlighting.git"
)

# Each clone is checked out, detached, at the commit the versions file pins it
# to, so every machine runs the same plugin code; "latest" (or no line) moves
# it to upstream's newest commit instead. Before the pins a clone stayed at
# whatever commit it had on the day it was made, and machines drifted apart.
install_omz_plugins() {
  local custom="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}"
  # A clone would create ~/.oh-my-zsh, which install_omz then takes as installed.
  [[ -f "$HOME/.oh-my-zsh/oh-my-zsh.sh" ]] || { log_skip "Zsh plugins (Oh My Zsh isn't installed)"; return; }

  local builtins=(fzf git)
  for p in "${builtins[@]}"; do
    log_skip "$p (built-in)"
  done

  local rel name dir pin have want
  for rel in "${!OMZ_REPOS[@]}"; do
    name=$(basename "$rel"); dir="$custom/$rel"
    if [[ ! -d "$dir/.git" ]]; then
      run_spin "cloning $name..." git clone -q --depth=1 "${OMZ_REPOS[$rel]}" "$dir" \
        || { log_error "$name" "clone failed"; continue; }
    fi
    pin=$(tool_pin "$name")
    have=$(git -C "$dir" rev-parse HEAD 2>/dev/null)
    if [[ -n "$pin" && "$have" == "$pin" ]]; then
      log_skip "$name ${pin:0:7} (pinned)"; continue
    fi
    # Only the wanted commit is fetched: the pin, or upstream's HEAD when it
    # tracks latest. A shallow clone stays shallow.
    local depth=()
    [[ $(git -C "$dir" rev-parse --is-shallow-repository 2>/dev/null) == true ]] && depth=(--depth=1)
    run_spin "fetching $name..." git -C "$dir" fetch -q "${depth[@]}" origin "${pin:-HEAD}" \
      || { log_error "$name" "fetch failed — network down? re-run once it is back"; continue; }
    want=$(git -C "$dir" rev-parse FETCH_HEAD)
    if [[ "$have" == "$want" ]]; then
      log_skip "$name ${have:0:7}"; continue
    fi
    git -C "$dir" -c advice.detachedHead=false checkout -q "$want" \
      && log_ok "$name ${have:+${have:0:7} → }${want:0:7}${pin:+ (pinned)}" \
      || log_error "$name" "checkout of ${want:0:7} failed (local changes in $dir?)"
  done
}

# uv replaces pyenv (interpreters) and Poetry (projects, venvs, lockfiles): it
# downloads whatever Python a project asks for. The standalone installer is used
# so `uv self update` works later; UV_NO_MODIFY_PATH keeps it out of the shell rc
# files (~/.zshrc is a symlink into this repo, and ~/.local/bin is already on
# PATH there).
install_uv() {
  local pin latest have
  pin=$(tool_pin uv) latest=$pin have=$(tool_installed_version uv)
  [[ -n "$pin" ]] || run_spin_capture "checking latest version..." latest github_latest "astral-sh/uv"
  if [[ -z "$latest" ]]; then
    [[ -n "$have" ]] && { log_skip "uv $have (could not check latest)"; return; }
    log_error "uv" "could not resolve latest version — network down? re-run once it is back"; return
  fi
  needs_install "uv" "$have" "$latest" "$pin" || return
  if [[ -n "$have" ]]; then
    # self update takes a target version, and moves down to it as well as up
    run_spin "moving uv to $latest..." uv self update "$latest" \
      && log_ok "uv $latest installed" \
      || log_error "uv" "update failed (installed some way other than the standalone installer?)"
    return
  fi
  local script="$SCRIPT_TMPDIR/uv-install.sh"
  run_spin "installing uv $latest..." \
    bash -c "curl -LsSf https://astral.sh/uv/$latest/install.sh -o '$script' && UV_NO_MODIFY_PATH=1 sh '$script'" \
    && log_ok "uv $latest installed" \
    || log_error "uv" "install failed"
}

# Editor tooling on the global PATH, shared by Neovim and the CLI, so both run
# the same version of each tool.
#
# Python tools come from `uv tool`, so uv is the only Python installer here.
# A tool in the versions file is installed at exactly that version. Otherwise
# `uv tool install --upgrade` moves it to the newest release; unlike `uv tool
# upgrade`, it also drops a ==pin the tool was installed with before. --force
# lets uv take over a shim left by an earlier pipx install, which uv otherwise
# refuses to overwrite.
install_uv_tool() {
  local pkg="$1" label="$2" before after
  command_exists uv || { log_error "$label" "uv is required (installed in the Python step)"; return; }
  before=$(uv_tool_version "$pkg")
  local pin; pin=$(tool_pin "$pkg")
  if [[ -n "$pin" ]]; then
    [[ "$before" == "$pin" ]] && { log_skip "$label $pin (pinned)"; return; }
    run_spin "installing $label $pin..." uv tool install --force "$pkg==$pin" \
      && log_ok "$label ${before:+$before → }$pin (pinned)" \
      || log_error "$label" "install of $pin failed"
    return
  fi
  if [[ -z "$before" ]]; then
    run_spin "installing $label..." uv tool install --force "$pkg" \
      && log_ok "$label $(uv_tool_version "$pkg") installed" \
      || log_error "$label" "install failed"
    return
  fi
  run_spin "checking $label for updates..." uv tool install --force --upgrade "$pkg" \
    || { log_error "$label" "upgrade failed"; return; }
  after=$(uv_tool_version "$pkg")
  if [[ "$before" != "$after" ]]; then
    log_ok "$label $before → $after"
  else
    log_skip "$label $after"
  fi
}

# The Lua language server behind Neovim's lua_ls, which Mason used to install.
# The release is a whole tree: the binary finds main.lua and its meta files
# beside itself and writes its logs there, so it lives in ~/.local/share,
# replaced whole on upgrade, and ~/.local/bin/lua-language-server links to the
# binary. No sudo needed.
install_lua_language_server() {
  local root="$HOME/.local/share/lua-language-server" link="$HOME/.local/bin/lua-language-server"
  local latest v
  run_spin_capture "checking latest version..." latest github_latest "LuaLS/lua-language-server"
  [[ -x "$link" ]] && v=$("$link" --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+')
  if [[ -z "$latest" ]]; then
    if [[ -n "$v" ]]; then
      log_skip "lua-language-server $v (could not check latest)"
    else
      log_error "lua-language-server" "could not resolve latest version — network down? re-run once it is back"
    fi
    return
  fi
  if [[ -n "$v" ]]; then
    version_lt "$v" "$latest" || { log_skip "lua-language-server $v"; return; }
    log_warn "lua-language-server $v → upgrading to $latest"
  fi
  local tgz="$SCRIPT_TMPDIR/lua-language-server.tar.gz" new="$SCRIPT_TMPDIR/lua-language-server"
  run_spin "downloading lua-language-server $latest..." \
    curl -fsSL "https://github.com/LuaLS/lua-language-server/releases/download/${latest}/lua-language-server-${latest}-linux-${ARCH_LUALS}.tar.gz" -o "$tgz" \
    && log_ok "downloaded lua-language-server $latest" || { log_error "lua-language-server" "download failed"; return; }
  mkdir -p "$new" "$HOME/.local/share" "$HOME/.local/bin"
  if tar -xf "$tgz" -C "$new" && rm -rf "$root" && mv "$new" "$root" \
      && ln -sfn "$root/bin/lua-language-server" "$link"; then
    log_ok "lua-language-server $latest installed"
  else
    log_error "lua-language-server" "install failed"
  fi
}

# Removes the npm-global Claude Code install older versions of this script
# made. It sits in /usr/local/bin, ahead of ~/.local/bin on PATH, so it shadows
# the native one — and `claude update` can't touch it without sudo.
remove_npm_claude() {
  command_exists npm || return 0
  npm ls -g --depth=0 @anthropic-ai/claude-code &>/dev/null || return 0
  run_spin "removing npm-global Claude Code..." sudo env "PATH=$PATH" npm uninstall -g @anthropic-ai/claude-code \
    && log_ok "removed npm-global Claude Code (native install replaces it)" \
    || log_error "Claude Code" "npm uninstall failed — remove /usr/local/bin/claude by hand"
}

# Native installer (Anthropic's recommended method): a self-contained binary in
# ~/.local/share/claude, symlinked as ~/.local/bin/claude. No Node, no sudo, and
# it auto-updates in the background; the `claude update` here just catches up
# machines that haven't run it lately.
install_claude() {

  remove_npm_claude

  local bin="$HOME/.local/bin/claude" script="$SCRIPT_TMPDIR/claude-install.sh"
  if [[ ! -x "$bin" ]]; then
    run_spin "installing Claude Code..." bash -c "curl -fsSL https://claude.ai/install.sh -o '$script' && bash '$script'" \
      && log_ok "Claude Code $("$bin" --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+' | head -1)" \
      || log_error "Claude Code" "install failed"
    return
  fi

  local v new
  v=$("$bin" --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+' | head -1)
  run_spin "checking for Claude Code updates..." "$bin" update \
    || { log_error "Claude Code" "update failed"; return; }
  new=$("$bin" --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+' | head -1)
  if [[ "$new" != "$v" ]]; then
    log_ok "Claude Code $v → $new"
  else
    log_skip "Claude Code $v"
  fi
}

install_vscode() {
  if command_exists code; then
    local v; v=$(code --version | head -1)
    log_skip "Visual Studio Code $v"; return
  fi
  wget -qO- https://packages.microsoft.com/keys/microsoft.asc \
    | gpg --dearmor > "$SCRIPT_TMPDIR/microsoft.gpg"
  sudo install -D -o root -g root -m 644 "$SCRIPT_TMPDIR/microsoft.gpg" \
    /etc/apt/keyrings/packages.microsoft.gpg
  echo "deb [arch=${ARCH_DEB} signed-by=/etc/apt/keyrings/packages.microsoft.gpg] https://packages.microsoft.com/repos/code stable main" \
    | sudo tee /etc/apt/sources.list.d/vscode.list &>/dev/null
  apt_get update -qq
  run_spin "installing Visual Studio Code..." apt_get install -y code \
    && log_ok "Visual Studio Code" \
    || log_error "Visual Studio Code" "install failed"
}


# ── Serial ports ─────────────────────────────────────────────────────────────────
# USB-serial adapters (ttyUSB*, ttyACM*) belong to the dialout group, so
# membership is what lets you open one without sudo or chmod. The udev rule
# drops every FTDI port's latency timer from 16 ms to 1 ms when it is plugged
# in. It is copied, not symlinked: udev reads rules.d before home directories
# are guaranteed to be mounted.
UDEV_RULES=(98-ftdi-latency.rules)

install_serial_access() {
  local groups; groups=$(id -nG "$USER")
  if [[ " $groups " == *" dialout "* ]]; then
    log_skip "$USER in dialout (serial ports open without sudo)"
  elif sudo usermod -aG dialout "$USER"; then
    log_ok "$USER added to dialout (serial ports open without sudo)"
    NEED_RESTART=true
  else
    log_error "dialout" "could not add $USER — run manually: sudo usermod -aG dialout $USER"
  fi

  local rule src dst changed=false
  for rule in "${UDEV_RULES[@]}"; do
    src="$DOTFILES/etc/udev/rules.d/$rule" dst="/etc/udev/rules.d/$rule"
    if cmp -s "$src" "$dst"; then
      log_skip "$dst"
    elif sudo install -m 644 -o root -g root "$src" "$dst"; then
      log_ok "$dst"; changed=true
    else
      log_error "$rule" "could not install into /etc/udev/rules.d"
    fi
  done
  if [[ "$changed" == true ]]; then
    sudo udevadm control --reload \
      && log_ok "udev rules reloaded (applies from the next plug-in)" \
      || log_error "udev" "reload failed — run manually: sudo udevadm control --reload"
  fi
}

# ── ser2net, for `ports share` ───────────────────────────────────────────────────
# ser2net and gensio, the library that speaks RFC 2217 for it, built from their
# newest tags into /usr/local instead of taken from apt. Ubuntu 24.04 ships
# ser2net 4.6.0 with gensio 2.8.2, which never answer an RFC 2217 PURGE-DATA:
# clients such as pyserial wait for that answer and cannot open the port.
# The unit is copied like the udev rule and left disabled.
SER2NET_UNIT=ser2net.service
SER2NET_BIN=/usr/local/sbin/ser2net
SER2NET_BUILD_DEPS=(autoconf automake libtool pkg-config libyaml-dev)
# What gensio is built without: none of it is on ser2net's serial-to-TCP path,
# and each would add a build dependency.
GENSIO_CONFIGURE=(--without-python --without-swig --without-go --without-tcl --without-glib
  --without-openipmi --without-sctp --without-pam --without-mdns --without-alsa
  --without-portaudio --without-winsound --without-udev --without-cm108gpio)

# Newest vX.Y.Z tag of GitHub repo $1. Neither project publishes GitHub
# releases, so github_latest finds nothing; tags are what they ship.
github_tag_latest() {
  git ls-remote --tags --refs "https://github.com/$1.git" 'v*' 2>/dev/null \
    | grep -oP 'refs/tags/v\K\d+\.\d+\.\d+$' | sort -V | tail -1
}

gensio_installed_version() {
  PKG_CONFIG_PATH=/usr/local/lib/pkgconfig pkg-config --modversion libgensio 2>/dev/null
}

ser2net_installed_version() {
  [[ -x "$SER2NET_BIN" ]] && "$SER2NET_BIN" -v 2>/dev/null | grep -oP '\d+\.\d+\.\d+'
}

# Builds tag v$2 of cminyard/$1 into /usr/local, configured with the rest of the
# arguments. The log is kept outside SCRIPT_TMPDIR, which is gone by the time
# anyone reads a failure.
build_from_tag() {
  local repo="$1" version="$2"; shift 2
  local src="$SCRIPT_TMPDIR/$repo" log="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/$repo-build.log"
  mkdir -p "${log%/*}"
  {
    git clone -q --depth 1 --branch "v$version" "https://github.com/cminyard/$repo.git" "$src" \
      && cd "$src" && ./reconf \
      && ./configure -q --prefix=/usr/local "$@" \
      && make -s -j"$(nproc)" \
      && sudo make -s install \
      && sudo ldconfig
  } >"$log" 2>&1 || { tail -5 "$log" >&2; echo "full log: $log" >&2; return 1; }
}

install_ser2net() {
  local missing=() dep was_active=false gensio ser2net rebuilt=false
  for dep in "${SER2NET_BUILD_DEPS[@]}"; do
    pkg_installed "$dep" || missing+=("$dep")
  done
  if (( ${#missing[@]} )); then
    run_spin "installing ${missing[*]}..." apt_get install -y "${missing[@]}" \
      && log_ok "build dependencies: ${missing[*]}" \
      || { log_error "ser2net" "apt install ${missing[*]} failed"; return; }
  fi

  systemctl is-active --quiet ser2net && was_active=true
  # Two ser2nets would fight over the unit name. apt remove, not purge, keeps
  # /etc/ser2net.yaml, which is the config `ports share` writes.
  if pkg_installed ser2net; then
    local apt_version; apt_version=$(dpkg-query -W -f='${Version}' ser2net 2>/dev/null)
    run_spin "removing apt's ser2net..." apt_get remove -y ser2net \
      && log_ok "removed apt's ser2net $apt_version (/etc/ser2net.yaml kept)" \
      || { log_error "ser2net" "apt remove ser2net failed"; return; }
  fi

  run_spin_capture "checking latest gensio..." gensio github_tag_latest cminyard/gensio
  run_spin_capture "checking latest ser2net..." ser2net github_tag_latest cminyard/ser2net
  if [[ -z "$gensio" || -z "$ser2net" ]]; then
    [[ -n "$(ser2net_installed_version)" ]] \
      && { log_skip "ser2net $(ser2net_installed_version) (could not check latest)"; return; }
    log_error "ser2net" "could not resolve latest version — network down? re-run once it is back"; return
  fi

  if needs_install "gensio" "$(gensio_installed_version)" "$gensio" ""; then
    run_spin "building gensio $gensio..." build_from_tag gensio "$gensio" "${GENSIO_CONFIGURE[@]}" \
      && { log_ok "gensio $gensio installed"; rebuilt=true; } \
      || { log_error "gensio" "build failed"; return; }
  fi
  # A new gensio is a new ABI: ser2net is rebuilt against it even when its own
  # version has not moved.
  if [[ "$rebuilt" == true ]] || needs_install "ser2net" "$(ser2net_installed_version)" "$ser2net" ""; then
    run_spin "building ser2net $ser2net..." build_from_tag ser2net "$ser2net" --sysconfdir=/etc \
      && log_ok "ser2net $ser2net installed in /usr/local/sbin" \
      || { log_error "ser2net" "build failed"; return; }
  fi

  local src="$DOTFILES/etc/systemd/system/$SER2NET_UNIT" dst="/etc/systemd/system/$SER2NET_UNIT"
  if cmp -s "$src" "$dst"; then
    log_skip "$dst"
  elif sudo install -m 644 -o root -g root "$src" "$dst" && sudo systemctl daemon-reload; then
    log_ok "$dst (disabled — ports share enables it)"
  else
    log_error "$SER2NET_UNIT" "could not install into /etc/systemd/system"; return
  fi
  # Removing apt's package stopped a share that was running; put it back.
  if [[ "$was_active" == true ]] && ! systemctl is-active --quiet ser2net; then
    sudo systemctl enable --quiet ser2net && sudo systemctl restart ser2net \
      && log_ok "ser2net restarted — still sharing, now on $(ser2net_installed_version)" \
      || log_error "ser2net" "restart failed — see: journalctl -u ser2net -n 20"
  fi
}

cmd_ser2net() {
  banner
  comp_remember ser2net
  section "ser2net (for ports share)"
  # sudo -n first: with a NOPASSWD rule, sudo -v can still insist on a password.
  sudo -n true 2>/dev/null || sudo -v || { log_error "sudo" "authentication failed — cannot continue"; return 1; }
  install_ser2net
}

# ── Power and memory ─────────────────────────────────────────────────────────────
# Copies repo file $1 (a path relative to $DOTFILES that mirrors where it goes
# under /) into place with mode $2. Returns 0 when it changed something, 1 when
# it was already up to date, 2 on failure — so a caller reloads only on 0.
install_root_file() {
  local rel="$1" mode="$2" src="$DOTFILES/$1" dst="/$1"
  if cmp -s "$src" "$dst"; then
    log_skip "$dst"; return 1
  elif sudo install -D -m "$mode" -o root -g root "$src" "$dst"; then
    log_ok "$dst"; return 0
  fi
  log_error "${rel##*/}" "could not install into ${dst%/*}"; return 2
}

EPP_FILES=(etc/udev/rules.d/99-amd-epp.rules usr/local/sbin/set-epp usr/lib/systemd/system-sleep/set-epp
  usr/local/sbin/epp-follow-profile etc/systemd/system/epp-follow-profile.service)
EPP_UNIT=epp-follow-profile.service

# The EPP rule is only for AMD laptops whose power-profiles-daemon can't drive
# amd-pstate itself. Those daemons (0.10, Ubuntu 22.04) only know intel_pstate:
# their profiles switch the ACPI platform profile and leave the CPU's own
# energy/performance preference at the kernel's "performance", on battery too.
# 0.20+ (Ubuntu 24.04 on) handles amd-pstate, and a rule there would overwrite
# the profile picked in the panel on every plug-in, so it is probed for — the
# daemon's binary names its amd_pstate driver — rather than guessed by version.
epp_rule_wanted() {
  [[ "$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_driver 2>/dev/null)" == amd-pstate-epp ]] || return 1
  grep -qx Mains /sys/class/power_supply/*/type 2>/dev/null || return 1
  pkg_installed power-profiles-daemon || return 0
  local bin; bin=$(dpkg -L power-profiles-daemon 2>/dev/null | grep -m1 '/power-profiles-daemon$')
  ! grep -qa amd_pstate "$bin" 2>/dev/null
}

install_amd_epp() {
  local f changed=false
  if ! epp_rule_wanted; then
    # Left over from before an upgrade that brought a daemon able to do it.
    if [[ -e /etc/udev/rules.d/99-amd-epp.rules || -e /etc/systemd/system/$EPP_UNIT ]]; then
      sudo systemctl disable --quiet --now "$EPP_UNIT" 2>/dev/null
      for f in "${EPP_FILES[@]}"; do sudo rm -f "/$f"; done
      sudo systemctl daemon-reload; sudo udevadm control --reload
      log_ok "CPU power rule removed (power-profiles-daemon now sets EPP itself)"
    else
      log_skip "CPU power rule (not needed: no amd-pstate-epp laptop, or power-profiles-daemon handles it)"
    fi
    return
  fi
  local unit_changed=false
  install_root_file usr/local/sbin/set-epp 755;                  [[ $? == 0 ]] && changed=true
  install_root_file usr/local/sbin/epp-follow-profile 755;       [[ $? == 0 ]] && unit_changed=true
  install_root_file "etc/systemd/system/$EPP_UNIT" 644;          [[ $? == 0 ]] && unit_changed=true
  install_root_file usr/lib/systemd/system-sleep/set-epp 755;    [[ $? == 0 ]] && changed=true
  install_root_file etc/udev/rules.d/99-amd-epp.rules 644;       [[ $? == 0 ]] && changed=true

  # The profile watcher rides along with power-profiles-daemon (WantedBy and
  # PartOf it), so it only runs where there is a daemon to watch.
  if pkg_installed power-profiles-daemon; then
    if [[ "$unit_changed" == true ]] || ! systemctl is-enabled --quiet "$EPP_UNIT" || ! systemctl is-active --quiet "$EPP_UNIT"; then
      sudo systemctl daemon-reload && sudo systemctl enable --quiet "$EPP_UNIT" && sudo systemctl restart "$EPP_UNIT" \
        && { log_ok "$EPP_UNIT running (EPP follows the power profile)"; changed=true; } \
        || log_error "$EPP_UNIT" "could not start — see: journalctl -u $EPP_UNIT -n 20"
    else
      log_skip "$EPP_UNIT (running)"
    fi
  fi
  [[ "$changed" == true ]] || return 0
  sudo udevadm control --reload \
    && sudo /usr/local/sbin/set-epp \
    && log_ok "CPU power rule active: EPP $(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference) now, follows the power profile and the charger from here" \
    || log_error "udev" "reload failed — run manually: sudo udevadm control --reload"
}

# Compressed swap in RAM (zram-tools), half of RAM, zstd. With no swap at all a
# memory spike gets something OOM-killed instead of slowing down, and
# systemd-oomd has no swap pressure to act on. Left alone where zram is already
# set up another way (systemd-zram-generator, or a device someone made by hand).
ZRAM_CONF=/etc/default/zramswap
ZRAM_SETTINGS=(ALGO=zstd PERCENT=50 PRIORITY=100)

install_zram() {
  if pkg_installed systemd-zram-generator \
    || { ! pkg_installed zram-tools && grep -q '^/dev/zram' /proc/swaps; }; then
    log_skip "zram swap (already set up outside zram-tools)"; return
  fi
  if ! pkg_installed zram-tools; then
    run_spin "installing zram-tools..." apt_get install -y zram-tools \
      || { log_error "zram-tools" "apt install failed"; return; }
  fi
  # zramswap is the package's conffile: set the three keys in place rather than
  # replacing it, so its comments and any other key survive package upgrades.
  local kv changed=false
  for kv in "${ZRAM_SETTINGS[@]}"; do
    grep -qx "$kv" "$ZRAM_CONF" 2>/dev/null && continue
    if grep -qE "^#?[[:space:]]*${kv%%=*}=" "$ZRAM_CONF"; then
      sudo sed -i -E "s|^#?[[:space:]]*${kv%%=*}=.*|$kv|" "$ZRAM_CONF"
    else
      echo "$kv" | sudo tee -a "$ZRAM_CONF" >/dev/null
    fi
    changed=true
  done
  # SIZE, when set, wins over PERCENT.
  grep -qE '^SIZE=' "$ZRAM_CONF" && { sudo sed -i -E 's/^SIZE=/#SIZE=/' "$ZRAM_CONF"; changed=true; }
  if [[ "$changed" == true ]] || ! grep -q '^/dev/zram' /proc/swaps; then
    sudo systemctl enable --quiet zramswap && sudo systemctl restart zramswap \
      && log_ok "zram swap: $(awk '$1 ~ /zram/ { printf "%.1fG", $3/1048576 }' /proc/swaps) zstd in RAM" \
      || log_error "zramswap" "could not start — see: journalctl -u zramswap -n 20"
  else
    log_skip "zram swap ($(awk '$1 ~ /zram/ { printf "%.1fG", $3/1048576 }' /proc/swaps) zstd)"
  fi
  # swappiness 150 suits swap in RAM only. On a disk swapfile it would thrash.
  grep -q '^/dev/zram' /proc/swaps || return 0
  install_root_file etc/sysctl.d/99-zram.conf 644
  [[ $? == 0 ]] && { sudo sysctl -q -p /etc/sysctl.d/99-zram.conf \
    || log_error "sysctl" "could not apply 99-zram.conf"; }
}

# ── Logs and firewall ────────────────────────────────────────────────────────────
JOURNAL_CAP=etc/systemd/journald.conf.d/50-max-size.conf

install_journal_cap() {
  install_root_file "$JOURNAL_CAP" 644
  [[ $? == 0 ]] || return 0
  sudo systemctl restart systemd-journald \
    && log_ok "journal capped at 500M ($(journalctl --disk-usage 2>/dev/null | grep -oE '[0-9.]+[KMG]' | head -1) now)" \
    || log_error "journald" "restart failed — the cap applies from the next boot"
}

# ufw on, incoming blocked, outgoing allowed — Ubuntu ships it off. Only when
# it is off: a firewall someone has already set up is left exactly as it is.
# SSH stays reachable where an SSH server is installed, and `ports firewall`
# opens whatever ports share already serves (share/unshare keep it in step).
install_firewall() {
  if ! pkg_installed ufw; then
    run_spin "installing ufw..." apt_get install -y ufw || { log_error "ufw" "apt install failed"; return; }
  fi
  if grep -qx 'ENABLED=yes' /etc/ufw/ufw.conf 2>/dev/null; then
    log_skip "firewall (ufw on; its rules are left as they are)"
  else
    local ssh="" p
    local -a open=()
    # 22 for a server systemd starts on the first connection, and the ports a
    # running sshd listens on, which needn't be 22.
    pkg_installed openssh-server && sudo ufw allow OpenSSH >/dev/null && open+=(22)
    while read -r p; do
      [[ " ${open[*]} " == *" $p "* ]] || { sudo ufw allow "$p/tcp" >/dev/null && open+=("$p"); }
    done < <(sudo ss -tlnpH 2>/dev/null | awk '/"sshd"/ { sub(/.*:/, "", $4); print $4 }' | sort -u)
    (( ${#open[@]} )) && ssh=", SSH allowed on port $(IFS=,; echo "${open[*]}")"
    sudo ufw default deny incoming >/dev/null && sudo ufw default allow outgoing >/dev/null \
      && sudo ufw --force enable >/dev/null \
      && log_ok "firewall on: incoming blocked, outgoing allowed${ssh}" \
      || { log_error "ufw" "could not enable — run manually: sudo ufw enable"; return; }
    # Listeners the firewall now hides from the network, so a missing one is
    # no surprise. ser2net is left out: its ports are opened just below.
    # Matched by port, not name, so an sshd whose port stayed closed still shows.
    local blocked
    blocked=$(sudo ss -tlnpH 2>/dev/null \
      | awk -v open=" ${open[*]} " '$4 !~ /^(127\.|\[::1\])/ { p = $4; sub(/.*:/, "", p); if (!index(open, " " p " ")) print }' \
      | grep -oP 'users:\(\("\K[^"]+' | grep -vx ser2net | sort -u | paste -sd, -)
    [[ -n "$blocked" ]] && log_warn "now unreachable from the network: $blocked (sudo ufw allow PORT to open one)"
  fi
  "$DOTFILES/.local/bin/ports" firewall
}

# ── GRUB boot menu ───────────────────────────────────────────────────────────────
# The boot menu in the theme's colours: the menu straight on the niri
# wallpaper's glows, an accent rail by the selected entry, a countdown bar,
# and the keys to press.
# grub/themes holds one GRUB theme per stub, written by grub/generate.py from
# the repo's own theme files (and checked in real GRUB with grub/preview.sh).
# GRUB_THEME points at one fixed folder under /boot — which GRUB can read even
# when the root file system is encrypted — and switching themes replaces what
# is in it, so it needs no update-grub. Fonts aren't kept in the repo: the menu
# is in Terminus, converted from fonts-terminus-otb — a bitmap font, so it stays
# sharp where GRUB's 1-bit rendering left FiraCode ragged — and the console
# keeps the Unifont GRUB ships.
GRUB_THEME_DIR=/boot/grub/themes/dotfiles
GRUB_THEME_LINE="GRUB_THEME=\"$GRUB_THEME_DIR/theme.txt\""
GRUB_FONT=/usr/share/fonts/opentype/terminus/terminus-bold.otb

grub_in_use() { [[ -f /etc/default/grub && -d /boot/grub ]] && command_exists update-grub; }
grub_theme_managed() { grep -qxF "$GRUB_THEME_LINE" /etc/default/grub 2>/dev/null; }
# grub.cfg can be root-only (mode 600), so it's read through sudo where that
# needs no password. Prints nothing when it can't be read.
grub_cfg() { cat /boot/grub/grub.cfg 2>/dev/null || sudo -n cat /boot/grub/grub.cfg 2>/dev/null; }

# The stub of the theme in ~/.config/theme/current, named as apply_theme names it.
theme_stub() {
  local family variant
  [[ -f "$HOME/.config/theme/current" ]] && read -r family variant < "$HOME/.config/theme/current"
  case "$family" in
    catppuccin) echo "$variant" ;;
    gruvbox)    echo "gruvbox-$variant" ;;
    dracula)    echo dracula ;;
  esac
}

# Puts theme $1 in GRUB's folder: copied beside it, then renamed into place, so
# a boot never finds half a theme. Returns 0 when it changed, 1 when that theme
# is there already (checked without sudo: the files are world-readable), 2 on
# failure.
grub_theme_activate() {
  local src="$DOTFILES/grub/themes/$1" new="$GRUB_THEME_DIR.new" old="$GRUB_THEME_DIR.old" sz
  [[ -f "$src/theme.txt" ]] || return 2
  diff -rq -x '*.pf2' "$src" "$GRUB_THEME_DIR" &>/dev/null \
    && { [[ ! -f "$GRUB_FONT" || -f "$GRUB_THEME_DIR/terminus-20.pf2" ]]; } && return 1
  sudo mkdir -p "${GRUB_THEME_DIR%/*}" && sudo rm -rf "$new" "$old" && sudo cp -r "$src" "$new" || return 2
  [[ -f /usr/share/grub/unicode.pf2 ]] && sudo cp /usr/share/grub/unicode.pf2 "$new/font.pf2"
  # The menu's Terminus at its two sizes, ASCII, Latin-1/Extended-A and arrows.
  # update-grub loads every .pf2 here; without them GRUB falls back to Unifont.
  if [[ -f "$GRUB_FONT" ]] && command_exists grub-mkfont; then
    for sz in 16 20; do
      sudo grub-mkfont -s "$sz" -r 0x20-0x7E -r 0xA0-0x17F -r 0x2190-0x2193 \
        -o "$new/terminus-$sz.pf2" "$GRUB_FONT" || return 2
    done
  fi
  { [[ ! -e "$GRUB_THEME_DIR" ]] || sudo mv "$GRUB_THEME_DIR" "$old"; } \
    && sudo mv "$new" "$GRUB_THEME_DIR" && sudo rm -rf "$old" || return 2
}

# GRUB_GFXMODE for every screen this machine boots on, so the menu comes up at
# that screen's own resolution rather than a blurry fallback: the built-in
# panel's native mode first (where the menu shows with the lid open), then each
# monitor GNOME has seen (~/.config/monitors.xml), then whatever was set, then
# 1080p and auto. GRUB takes the first one the firmware offers. Modes taller
# than 1600 are left out: GRUB can't scale, so on a 4K screen the menu would be
# a sixth of the width — 1080p shows it at a readable size there.
grub_gfx_modes() {
  local f cur
  cur=$(sed -n -E 's/^GRUB_GFXMODE="?([^"]*)"?$/\1/p' /etc/default/grub 2>/dev/null)
  {
    for f in /sys/class/drm/card*-eDP-*/modes /sys/class/drm/card*-LVDS-*/modes; do
      [[ -s "$f" ]] && head -1 "$f"
    done
    [[ -f "$HOME/.config/monitors.xml" ]] && grep -oE '<(width|height)>[0-9]+' "$HOME/.config/monitors.xml" \
      | cut -d'>' -f2 | paste -d x - -
    tr ',' '\n' <<<"$cur"
    echo 1920x1080
  } 2>/dev/null | grep -xE '[0-9]+x[0-9]+' | awk -Fx '$2 <= 1600 && !seen[$0]++' | paste -sd, - | sed 's/$/,auto/'
}

# Earlier runs added --class to these two grub-common conffiles for menu icons,
# and an edited conffile stalls apt when an update changes it. The edit is
# undone only where that gives back the stock file by dpkg's checksum, and the
# result is renamed into place, so the script is never missing or half written.
# Prints the files it restored, "!path" for one it left alone.
grub_conffiles_restore() {
  sudo python3 - <<'EOF'
import hashlib, os, subprocess, tempfile
edits = [
    ("/etc/grub.d/10_linux",
     b"| grub_quote)' --class submenu \\$menuentry_id_option 'gnulinux-advanced-",
     b"| grub_quote)' \\$menuentry_id_option 'gnulinux-advanced-"),
    ("/etc/grub.d/30_uefi-firmware",
     b"menuentry '$LABEL' --class efi \\$menuentry_id_option 'uefi-firmware'",
     b"menuentry '$LABEL' \\$menuentry_id_option 'uefi-firmware'"),
]
conffiles = subprocess.run(["dpkg-query", "-W", "-f=${Conffiles}\n", "grub-common"],
                           capture_output=True, text=True).stdout
stock = dict(line.split()[:2] for line in conffiles.splitlines() if line.strip())
out = []
for path, edited, original in edits:
    try:
        s = open(path, "rb").read()
    except FileNotFoundError:
        continue
    if s.count(edited) != 1:
        continue
    r = s.replace(edited, original)
    if hashlib.md5(r).hexdigest() != stock.get(path):
        out.append("!" + path)
        continue
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".dotfiles-")
    with os.fdopen(fd, "wb") as f:
        f.write(r)
    os.chmod(tmp, os.stat(path).st_mode & 0o7777)
    os.replace(tmp, path)
    out.append(path)
print(" ".join(out))
EOF
}

install_grub_theme() {
  grub_in_use || { log_skip "GRUB theme (GRUB isn't the bootloader here)"; return; }
  if ! pkg_installed fonts-terminus-otb; then
    run_spin "installing fonts-terminus-otb (the boot menu's font)..." apt_get install -y fonts-terminus-otb \
      && log_ok "fonts-terminus-otb — Terminus, the boot menu's bitmap font" \
      || log_warn "fonts-terminus-otb didn't install — the boot menu falls back to GRUB's Unifont"
  fi
  # Before a theme is picked, Mocha (configure_theme's fallback); picking one
  # later switches it.
  local stub; stub=$(theme_stub); stub=${stub:-mocha}
  grub_theme_activate "$stub"
  case $? in
    0) log_ok "GRUB theme → $stub" ;;
    1) log_skip "GRUB theme ($stub)" ;;
    *) log_error "GRUB theme" "could not copy grub/themes/$stub into $GRUB_THEME_DIR"; return ;;
  esac

  local modes changed=false
  modes=$(grub_gfx_modes)
  # grub.cfg names each font file it loads, so new fonts need it regenerated.
  if [[ -f "$GRUB_THEME_DIR/terminus-20.pf2" ]] \
    && ! grub_cfg | grep -q "loadfont .*themes/dotfiles/terminus-20.pf2"; then
    changed=true
  fi
  [[ -e /etc/default/grub.dotfiles-bak ]] || sudo cp /etc/default/grub /etc/default/grub.dotfiles-bak
  if grub_theme_managed; then
    log_skip "GRUB_THEME → $GRUB_THEME_DIR"
  else
    if grep -qE '^#?[[:space:]]*GRUB_THEME=' /etc/default/grub; then
      sudo sed -i -E "0,/^#?[[:space:]]*GRUB_THEME=.*/s||$GRUB_THEME_LINE|" /etc/default/grub
    else
      echo "$GRUB_THEME_LINE" | sudo tee -a /etc/default/grub >/dev/null
    fi
    log_ok "GRUB_THEME → $GRUB_THEME_DIR"; changed=true
  fi
  if grep -qxF "GRUB_GFXMODE=\"$modes\"" /etc/default/grub; then
    log_skip "GRUB_GFXMODE ($modes)"
  else
    if grep -qE '^#?[[:space:]]*GRUB_GFXMODE=' /etc/default/grub; then
      sudo sed -i -E "0,/^#?[[:space:]]*GRUB_GFXMODE=.*/s||GRUB_GFXMODE=\"$modes\"|" /etc/default/grub
    else
      echo "GRUB_GFXMODE=\"$modes\"" | sudo tee -a /etc/default/grub >/dev/null
    fi
    log_ok "GRUB_GFXMODE → $modes"; changed=true
  fi
  local f restored
  restored=$(grub_conffiles_restore)
  for f in $restored; do
    if [[ "$f" == !* ]]; then
      log_warn "${f#!} still has the old --class edit and other changes, so it was left alone"
    else
      log_ok "${f##*/} back to stock (the old --class edit is gone)"; changed=true
    fi
  done
  [[ "$changed" == true ]] || return 0
  run_spin "updating GRUB's config..." sudo update-grub \
    && log_ok "GRUB config regenerated (the previous /etc/default/grub is in grub.dotfiles-bak)" \
    || log_error "update-grub" "failed — the old theme stays until it runs: sudo update-grub"
}

# ── Boot splash ─────────────────────────────────────────────────────────────────
# Plymouth's splash while Ubuntu starts, shuts down or restarts, in place of
# Ubuntu's (the firmware's logo again, a spinner and the Ubuntu logo). It
# carries on from the GRUB menu: the same background and bar in the theme's
# colours, "Starting Ubuntu" under it (plymouth/themes, written by
# plymouth/generate.py). A LUKS password prompt shows there too. Where
# Plymouth starts from the root file system (Ubuntu's default without
# FRAMEBUFFER=y), a new theme shows from the next boot with nothing rebuilt;
# where the initramfs carries Plymouth too (FRAMEBUFFER=y, e.g. for a disk
# password), that is rebuilt as well, about 15 seconds a kernel. Putting it
# there on purpose was tried: it hid fsck's "clean" line before the splash but
# made the kernel stage 1.5 s slower. Ubuntu's splash back:
#   sudo update-alternatives --auto default.plymouth
# (and sudo update-initramfs -u -k all where the initramfs carries Plymouth;
# the next --setup makes it the dotfiles' again).
SPLASH_DIR=/usr/share/plymouth/themes/dotfiles
SPLASH_FILE=$SPLASH_DIR/dotfiles.plymouth

splash_possible() {
  compgen -G "/usr/lib/*/plymouth/script.so" >/dev/null && command_exists update-initramfs
}
splash_managed() {
  [[ "$(update-alternatives --query default.plymouth 2>/dev/null | sed -n 's/^Value: //p')" == "$SPLASH_FILE" ]]
}
# Whether the initramfs the next boot uses carries Plymouth, and whether it
# holds theme $1: generate.py puts an empty stub-<theme> file in each, and
# lsinitramfs lists names.
splash_initramfs_has_plymouth() {
  lsinitramfs /boot/initrd.img 2>/dev/null | grep -qx "usr/sbin/plymouthd"
}
splash_in_initramfs() {
  lsinitramfs /boot/initrd.img 2>/dev/null | grep -qx "usr/share/plymouth/themes/dotfiles/stub-$1"
}

# Puts theme $1, with GRUB's background for it, in Plymouth's folder: copied
# beside it, then renamed into place. Returns 0 when it changed, 1 when that
# theme is there already (checked without sudo), 2 on failure.
splash_activate() {
  local src="$DOTFILES/plymouth/themes/$1" bg="$DOTFILES/grub/themes/$1/background.png"
  local new="$SPLASH_DIR.new" old="$SPLASH_DIR.old"
  [[ -f "$src/dotfiles.script" && -f "$bg" ]] || return 2
  diff -rq -x background.png "$src" "$SPLASH_DIR" &>/dev/null && cmp -s "$bg" "$SPLASH_DIR/background.png" && return 1
  sudo rm -rf "$new" "$old" && sudo cp -r "$src" "$new" && sudo cp "$bg" "$new/background.png" || return 2
  { [[ ! -e "$SPLASH_DIR" ]] || sudo mv "$SPLASH_DIR" "$old"; } \
    && sudo mv "$new" "$SPLASH_DIR" && sudo rm -rf "$old" || return 2
}

splash_rebuild() {
  run_spin "rebuilding the initramfs, which carries the boot splash..." sudo update-initramfs -u -k all \
    && log_ok "initramfs rebuilt with the new splash" \
    || log_error "update-initramfs" "failed — the old splash stays until it runs: sudo update-initramfs -u -k all"
}

install_boot_splash() {
  splash_possible || { log_skip "boot splash (no Plymouth with its script plugin here)"; return; }
  local stub rc changed=false
  stub=$(theme_stub); stub=${stub:-mocha}
  splash_activate "$stub"; rc=$?
  case $rc in
    0) log_ok "boot splash → $stub"; changed=true ;;
    1) log_skip "boot splash ($stub)" ;;
    *) log_error "boot splash" "could not copy plymouth/themes/$stub into $SPLASH_DIR"; return ;;
  esac
  if splash_managed; then
    log_skip "Plymouth theme → dotfiles"
  else
    # Priority 100, under Ubuntu's own (bgrt is 110), and chosen by hand:
    # --auto then gives Ubuntu's back.
    sudo update-alternatives --install /usr/share/plymouth/themes/default.plymouth default.plymouth "$SPLASH_FILE" 100 >/dev/null \
      && sudo update-alternatives --set default.plymouth "$SPLASH_FILE" >/dev/null \
      && log_ok "Plymouth theme → dotfiles (Ubuntu's back: see docs/installation.md)" \
      || { log_error "update-alternatives" "could not make the dotfiles splash Plymouth's theme"; return; }
    changed=true
  fi
  grep -qw splash /proc/cmdline \
    || log_warn "the kernel line has no 'splash' (GRUB_CMDLINE_LINUX_DEFAULT), so the splash shows only on shutdown"
  # Also when an earlier rebuild failed or was skipped.
  if splash_initramfs_has_plymouth; then
    splash_in_initramfs "$stub" || changed=true
    [[ "$changed" == true ]] && splash_rebuild
  fi
  return 0
}

# ── Login screen background ───────────────────────────────────────────────────────
# The login screen (GDM) keeps Ubuntu's look, with the desktop's wallpaper
# behind it: ~/.config/niri/wallpaper, or the theme's glow (GRUB's background)
# where there is none or it is an SVG. GDM takes its look from one gresource
# file, picked by the gdm-theme.gresource alternative; this one is Yaru's own,
# rebuilt with the picture added and one rule at the end of its stylesheets.
# Registered below Yaru and chosen by hand, so Ubuntu's comes back with:
#   sudo update-alternatives --auto gdm-theme.gresource
# It shows from the next time the login screen starts. --setup, --theme and
# --login-bg make it; the wallpaper keys don't (it needs sudo), so after
# changing the wallpaper, ./install.sh --login-bg brings the login screen along.
LOGIN_DIR=/usr/share/gnome-shell/theme/dotfiles
LOGIN_RES=$LOGIN_DIR/gnome-shell-theme.gresource
YARU_RES=/usr/share/gnome-shell/theme/Yaru/gnome-shell-theme.gresource
LOGIN_CSS='
/* dotfiles: the desktop wallpaper behind the login screen */
#lockDialogGroup {
  background: #1d1d1d url("resource:///org/gnome/shell/theme/dotfiles-login.@EXT@");
  background-repeat: no-repeat;
  background-size: cover;
  background-position: center; }
'

login_bg_possible() {
  [[ -f "$YARU_RES" ]] && command_exists gdm3 && command_exists gresource
}
login_bg_managed() {
  [[ "$(update-alternatives --query gdm-theme.gresource 2>/dev/null | sed -n 's/^Value: //p')" == "$LOGIN_RES" ]]
}
# The picture to use: the wallpaper, unless it's missing or an SVG (GDM's
# toolkit can't be relied on for those), then GRUB's background for the theme.
login_bg_image() {
  local wp stub
  wp=$(readlink -f "$HOME/.config/niri/wallpaper" 2>/dev/null)
  if [[ -f "$wp" && "$wp" =~ \.(jpg|jpeg|png)$ ]]; then echo "$wp"; return; fi
  stub=$(theme_stub); stub=${stub:-mocha}
  echo "$DOTFILES/grub/themes/$stub/background.png"
}
# What the resource was made from: the picture, Yaru's resource and the rule.
# Kept beside it, so an unchanged login screen needs no sudo.
login_bg_stamp() {
  { sha256sum "$1" "$YARU_RES" | cut -d' ' -f1; printf '%s' "$LOGIN_CSS" | sha256sum | cut -d' ' -f1; } | paste -sd' ' -
}

# Builds and installs the resource. Returns 0 when it changed, 1 when it was
# already up to date, 2 on failure.
login_bg_activate() {
  local img ext stamp work f
  img=$(login_bg_image); [[ -f "$img" ]] || return 2
  ext=${img##*.}; ext=${ext,,}; [[ "$ext" == jpeg ]] && ext=jpg
  stamp=$(login_bg_stamp "$img")
  [[ -f "$LOGIN_RES" && "$(cat "$LOGIN_DIR/source" 2>/dev/null)" == "$stamp" ]] && return 1
  if ! command_exists glib-compile-resources; then
    apt_get install -y libglib2.0-dev-bin >/dev/null 2>&1 || return 2
  fi
  work=$(mktemp -d -p "$SCRIPT_TMPDIR") || return 2
  # Yaru's files, as they are; then the picture and the rule.
  while read -r f; do
    mkdir -p "$work/res${f%/*}" && gresource extract "$YARU_RES" "$f" > "$work/res$f" || return 2
  done < <(gresource list "$YARU_RES")
  cp "$img" "$work/res/org/gnome/shell/theme/dotfiles-login.$ext" || return 2
  for f in "$work/res/org/gnome/shell/theme/gdm.css" "$work/res/org/gnome/shell/theme/Yaru/gnome-shell.css"; do
    [[ -f "$f" ]] && printf '%s' "${LOGIN_CSS//@EXT@/$ext}" >> "$f"
  done
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<gresources><gresource prefix="/">'
    (cd "$work/res" && find . -type f | sed 's|^\./||' | sort | sed 's|.*|  <file>&</file>|')
    echo '</gresource></gresources>'
  } > "$work/res.xml"
  glib-compile-resources --sourcedir="$work/res" --target="$work/out.gresource" "$work/res.xml" || return 2
  printf '%s\n' "$stamp" > "$work/source"
  sudo install -D -m 644 "$work/out.gresource" "$LOGIN_RES" \
    && sudo install -m 644 "$work/source" "$LOGIN_DIR/source" || return 2
  rm -rf "$work"
}

install_login_background() {
  login_bg_possible || { log_skip "login screen background (no GDM with Yaru here)"; return; }
  login_bg_activate
  case $? in
    0) log_ok "login screen background → $(basename "$(login_bg_image)")" ;;
    1) log_skip "login screen background ($(basename "$(login_bg_image)"))" ;;
    *) log_error "login screen background" "could not build $LOGIN_RES"; return ;;
  esac
  if login_bg_managed; then
    log_skip "GDM theme → dotfiles"
  else
    # Priority 5, under Yaru's 15, and chosen by hand: --auto gives Yaru's back.
    sudo update-alternatives --install /usr/share/gnome-shell/gdm-theme.gresource gdm-theme.gresource "$LOGIN_RES" 5 >/dev/null \
      && sudo update-alternatives --set gdm-theme.gresource "$LOGIN_RES" >/dev/null \
      && log_ok "GDM theme → dotfiles: Ubuntu's login screen with the wallpaper (shows from the next login screen)" \
      || log_error "update-alternatives" "could not make the dotfiles resource GDM's theme"
  fi
}

verify_login_background() {
  local img; img=$(login_bg_image)
  [[ "$(cat "$LOGIN_DIR/source" 2>/dev/null)" == "$(login_bg_stamp "$img")" ]] \
    || { echo "the login screen isn't on $(basename "$img") (run --login-bg)"; return 1; }
  echo "login screen on $(basename "$img")"
}

# ── niri desktop ───────────────────────────────────────────────────────────────
# niri (a scrollable-tiling Wayland compositor) as a second session on the login
# screen, beside GNOME. Opt-in: --setup asks, or --niri adds it on its own;
# once it is installed, --setup keeps it at the versions file's pins without
# asking. niri and xwayland-satellite aren't packaged
# for Ubuntu 24.04, and its Waybar (0.9.24) predates the niri modules, so all
# three are built from source; so is fuzzel, as 24.04's (1.9.2) lacks
# --hide-prompt and --match-nth, which the power menu uses. The rest comes
# from apt.
NIRI_BIN=/usr/local/bin/niri
NIRI_BUILD_DEPS=(gcc clang libudev-dev libgbm-dev libxkbcommon-dev libegl1-mesa-dev libwayland-dev
  libinput-dev libdbus-1-dev libsystemd-dev libseat-dev libpipewire-0.3-dev libpango1.0-dev
  libdisplay-info-dev libxcb1-dev libxcb-cursor-dev)
FUZZEL_BUILD_DEPS=(scdoc libtllist-dev libpng-dev)
WAYBAR_BUILD_DEPS=(libgtkmm-3.0-dev libjsoncpp-dev libfmt-dev libspdlog-dev libgtk-layer-shell-dev
  wayland-protocols libdbusmenu-gtk3-dev libupower-glib-dev libpulse-dev libnl-3-dev libnl-genl-3-dev
  libxkbregistry-dev libevdev-dev libpam0g-dev libplayerctl-dev)
# What the session runs: X11 support, launcher, notifications, lock and idle,
# wallpaper, the polkit password prompt, the media keys,
# clipboard history, the sound mixer Waybar opens, Thunar, and
# Pillow, which recolours the community wallpapers.
# pactl and gdbus are for .local/bin/osd; amixer reads the monitors' names for
# .local/bin/sound-output; wdisplays arranges screens; Python's GTK 4 and
# libadwaita draw night light's warmth slider (the night light itself is from
# crates.io).
NIRI_SESSION_PKGS=(xwayland mako-notifier swaylock swayidle swaybg policykit-1-gnome
  playerctl cliphist wl-clipboard pulsemixer papirus-icon-theme thunar python3-pil
  pulseaudio-utils alsa-utils libglib2.0-bin wdisplays python3-gi gir1.2-gtk-4.0 gir1.2-adw-1)

# Ubuntu 22.04 (anything before 24.04) gets the same desktop with more of it
# built from source, at the pins under "Ubuntu 22.04 only" in the versions file.
# niri needs libinput 1.21 and 22.04 has 1.20, which GNOME uses, so a newer one
# goes to /opt/niri-deps: not on the loader's path, so niri alone finds it, by
# rpath. Waybar's niri modules, fuzzel and xwayland-satellite (Xwayland 23.1)
# likewise need newer libraries than 22.04's, and it packages neither fuzzel
# nor cliphist. niri is built without screen sharing there, as its
# PipeWire (0.3.48) is too old for niri's bindings. Each build sees only the
# pkg-config directories it needs, so nothing links a library from
# /opt/niri-deps that it couldn't find again at run time.
NIRI_DEPS=/opt/niri-deps
NIRI_OLD_NOT_IN_APT=(libinput-dev libdisplay-info-dev cliphist)
NIRI_OLD_BUILD_DEPS=(libmtdev-dev libffi-dev libexpat1-dev libxml2-dev
  libdrm-dev libxcvt-dev libepoxy-dev libxfont-dev libxkbfile-dev xtrans-dev libxshmfence-dev
  libtirpc-dev x11proto-dev libbsd-dev mesa-common-dev)
niri_old_ubuntu() { version_lt "$(. /etc/os-release && echo "$VERSION_ID")" 24.04; }
NIRI_LINKS=(
  "niri|$DOTFILES/.config/niri/config.kdl:$HOME/.config/niri/config.kdl"
  "niri|$DOTFILES/.config/waybar/config.jsonc:$HOME/.config/waybar/config.jsonc"
  "niri|$DOTFILES/.config/waybar/modules.jsonc:$HOME/.config/waybar/modules.jsonc"
  "niri|$DOTFILES/.config/waybar/style.css:$HOME/.config/waybar/style.css"
  "niri|$DOTFILES/.local/bin/power-menu:$HOME/.local/bin/power-menu"
  "niri|$DOTFILES/.local/bin/waybar-calendar:$HOME/.local/bin/waybar-calendar"
  "niri|$DOTFILES/.local/bin/xclip:$HOME/.local/bin/xclip"
  "niri|$DOTFILES/.local/bin/osd:$HOME/.local/bin/osd"
  "niri|$DOTFILES/.local/bin/column-width:$HOME/.local/bin/column-width"
  "niri|$DOTFILES/.local/bin/lock-screen:$HOME/.local/bin/lock-screen"
  "niri|$DOTFILES/.local/bin/waybar-launch:$HOME/.local/bin/waybar-launch"
  "niri|$DOTFILES/.local/bin/battery-notify:$HOME/.local/bin/battery-notify"
  "niri|$DOTFILES/.local/bin/power-mode:$HOME/.local/bin/power-mode"
  "niri|$DOTFILES/.local/bin/wallpaper:$HOME/.local/bin/wallpaper"
  "niri|$DOTFILES/.local/bin/waybar-io:$HOME/.local/bin/waybar-io"
  "niri|$DOTFILES/.local/bin/waybar-thermal:$HOME/.local/bin/waybar-thermal"
  "niri|$DOTFILES/.local/bin/waybar-cast:$HOME/.local/bin/waybar-cast"
  "niri|$DOTFILES/.local/bin/launcher-icons:$HOME/.local/bin/launcher-icons"
  "niri|$DOTFILES/.local/bin/night-light:$HOME/.local/bin/night-light"
  "niri|$DOTFILES/.local/bin/sound-output:$HOME/.local/bin/sound-output"
  "niri|$DOTFILES/.local/bin/wifi-menu:$HOME/.local/bin/wifi-menu"
  "niri|$DOTFILES/.local/bin/bluetooth-menu:$HOME/.local/bin/bluetooth-menu"
  "niri|$DOTFILES/.config/autostart/nm-applet.desktop:$HOME/.config/autostart/nm-applet.desktop"
  "niri|$DOTFILES/.config/autostart/snap-userd-autostart.desktop:$HOME/.config/autostart/snap-userd-autostart.desktop"
  "niri|$DOTFILES/.config/autostart/org.gnome.Evolution-alarm-notify.desktop:$HOME/.config/autostart/org.gnome.Evolution-alarm-notify.desktop"
  "niri|$DOTFILES/.config/autostart/org.gnome.DejaDup.Monitor.desktop:$HOME/.config/autostart/org.gnome.DejaDup.Monitor.desktop"
  "niri|$DOTFILES/.config/autostart/geoclue-demo-agent.desktop:$HOME/.config/autostart/geoclue-demo-agent.desktop"
  "niri|$DOTFILES/.config/autostart/print-applet.desktop:$HOME/.config/autostart/print-applet.desktop"
  "niri|$DOTFILES/.config/autostart/dotfiles-gtk-solid.desktop:$HOME/.config/autostart/dotfiles-gtk-solid.desktop"
  "niri|$DOTFILES/.config/gtk-4.0/gtk.css:$HOME/.config/gtk-4.0/gtk.css"
  "niri|$DOTFILES/.config/gtk-4.0/frosted.css:$HOME/.config/gtk-4.0/frosted.css"
  "niri|$DOTFILES/.config/gtk-3.0/frosted.css:$HOME/.config/gtk-3.0/frosted.css"
)
# adw-gtk3 draws GTK 3 apps with libadwaita's named colours, so they take the
# theme's (.config/gtk-3.0/{variant}.css) as libadwaita apps do. Ubuntu doesn't
# package it; its release goes here, with the version it was in a file beside.
ADW_GTK3_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/themes"
# xwayland-satellite has no --version, so the build records what it installed.
XWS_STAMP=/usr/local/share/dotfiles/xwayland-satellite.version
# swaylock-effects is patched (patches/swaylock-effects/), and only a build
# that applied the patches writes this, so an unpatched one gets rebuilt.
SLE_STAMP=/usr/local/share/dotfiles/swaylock-effects.version
# Waybar likewise (patches/waybar/, and patches/waybar/22.04/ there), and its
# meson options too.
WAYBAR_STAMP=/usr/local/share/dotfiles/waybar.version

# Newest release tag of GitHub repo $1, without a leading v. github_latest only
# matches X.Y.Z, and niri numbers its releases YY.MM.
github_latest_tag() {
  curl -fsIL "https://github.com/$1/releases/latest" 2>/dev/null \
    | grep -i '^location:' | grep -oP '/tag/v?\K[0-9][0-9.]*' | tail -1
}

# Short hash of the swaylock-effects patches, kept in its stamp.
sle_patch_hash() {
  cat "$DOTFILES"/patches/swaylock-effects/*.patch | sha256sum | cut -c1-12
}

# The Waybar patches this machine applies, and their short hash for its stamp.
waybar_patches() {
  printf '%s\n' "$DOTFILES"/patches/waybar/*.patch
  niri_old_ubuntu && printf '%s\n' "$DOTFILES"/patches/waybar/22.04/*.patch
}
# Waybar's meson options. rfkill is off unless enabled, and the Bluetooth
# module needs it to tell a switched-off adapter (format-disabled).
waybar_options() {
  printf '%s\n' --buildtype=release -Ddefault_library=static -Dman-pages=disabled -Dtests=disabled -Drfkill=enabled
  niri_old_ubuntu && echo --force-fallback-for=fmt,spdlog
}
# The short hash of the patches and the options, for the stamp. A change to
# either rebuilds Waybar like a version bump would.
waybar_build_hash() {
  local patches; mapfile -t patches < <(waybar_patches)
  { cat "${patches[@]}"; waybar_options; } | sha256sum | cut -c1-12
}

niri_installed_version() {
  case "$1" in
    niri)               [[ -x "$NIRI_BIN" ]] && "$NIRI_BIN" --version 2>/dev/null | awk '{print $2}' ;;
    # A Waybar built before libplayerctl-dev was a dependency has no media
    # player module (mpris), so it counts as missing and gets rebuilt; so does
    # one built with other patches than today's (its stamp's hash).
    waybar)             [[ -x /usr/local/bin/waybar && -f "$WAYBAR_STAMP" ]] || return 0
                        ldd /usr/local/bin/waybar | grep -q libplayerctl || return 0
                        local wv wh; read -r wv wh < "$WAYBAR_STAMP"
                        [[ "$wh" == "$(waybar_build_hash)" ]] && echo "$wv" ;;
    xwayland-satellite) [[ -x /usr/local/bin/xwayland-satellite && -f "$XWS_STAMP" ]] && cat "$XWS_STAMP" ;;
    adw-gtk3)           [[ -f "$ADW_GTK3_DIR/adw-gtk3-dark/dotfiles.version" ]] && cat "$ADW_GTK3_DIR/adw-gtk3-dark/dotfiles.version" ;;
    # The stamp also records which patches the build applied, so changing a
    # patch rebuilds it like a version bump would.
    swaylock-effects)   [[ -x /usr/local/bin/swaylock && -f "$SLE_STAMP" ]] || return 0
                        local v h; read -r v h < "$SLE_STAMP"
                        [[ "$h" == "$(sle_patch_hash)" ]] && echo "$v" ;;
  esac
}

# A shallow clone of tag $1 of $2 into $3, without the LFS filter .gitconfig
# sets up: --niri can run before --setup has installed git-lfs, and none of
# these repos use it.
clone_tag() {
  git -c filter.lfs.process= -c filter.lfs.smudge=cat -c filter.lfs.required=false \
    -c advice.detachedHead=false clone -q --depth 1 --branch "$1" "$2" "$3"
}

# Clones tag $3 of repo $2 (owner/name on GitHub, or a full URL elsewhere) and
# builds it; $1 names the build log. The tree lives under ~/.cache rather than
# /tmp, since niri's takes 2 GB, and is deleted once installed. Runs the rest
# of the arguments in the checkout.
build_github_tag() {
  local name="$1" repo="$2" tag="$3"; shift 3
  local cache="${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles" src log
  src="$cache/build/$name"; log="$cache/$name-build.log"
  [[ "$repo" == *://* ]] || repo="https://github.com/$repo.git"
  mkdir -p "$cache/build"; rm -rf "$src"
  {
    clone_tag "$tag" "$repo" "$src" && cd "$src" && "$@"
  } >"$log" 2>&1 || { tail -5 "$log" >&2; echo "full log: $log" >&2; return 1; }
  rm -rf "$src"
}

# The install steps, run inside the checkout by build_github_tag.
# niri's release profile keeps line tables for backtraces, 130 MB of them;
# stripped, the binary is about 30 MB. On 22.04 it links /opt/niri-deps'
# libinput and libdisplay-info, and leaves out screen sharing (see NIRI_DEPS).
# The unit names niri by a bare name (or /usr/bin/niri in older releases); the
# full path doesn't depend on the user manager's PATH.
niri_build_install() {
  local args=(--release --locked) env=()
  if niri_old_ubuntu; then
    args+=(--no-default-features --features "dbus,systemd")
    env=(PKG_CONFIG_PATH="$NIRI_DEPS/lib/pkgconfig"
      RUSTFLAGS="-L native=$NIRI_DEPS/lib -C link-arg=-Wl,-rpath,$NIRI_DEPS/lib")
  fi
  env "${env[@]}" "$HOME/.cargo/bin/cargo" build "${args[@]}" \
    && sudo install -m 755 -s target/release/niri /usr/local/bin/ \
    && sudo install -m 755 resources/niri-session /usr/local/bin/ \
    && sudo install -Dm 644 resources/niri.desktop -t /usr/local/share/wayland-sessions/ \
    && sudo install -Dm 644 resources/niri-portals.conf -t /usr/local/share/xdg-desktop-portal/ \
    && sudo install -Dm 644 resources/niri.service resources/niri-shutdown.target -t /etc/systemd/user/ \
    && sudo sed -i "s|^ExecStart=niri |ExecStart=$NIRI_BIN |; s|/usr/bin/niri|$NIRI_BIN|" /etc/systemd/user/niri.service
}

xws_build_install() {
  local version="$1"
  "$HOME/.cargo/bin/cargo" build --release --locked \
    && sudo install -m 755 target/release/xwayland-satellite /usr/local/bin/ \
    && sudo install -Dm 644 /dev/null "$XWS_STAMP" \
    && printf '%s\n' "$version" | sudo tee "$XWS_STAMP" >/dev/null
}

# gtk-layer-shell and spdlog are newer than 24.04 has, so meson builds them as
# subprojects; static, so nothing beyond the waybar binary lands in /usr/local.
# On 22.04 it also takes fmt from a subproject (22.04's fmt 8 doesn't compile
# with its gcc 11 here), wayland-protocols from /opt/niri-deps, and the patches
# in patches/waybar/22.04/ for gcc 11. The patches in patches/waybar/ apply
# everywhere.
waybar_build_install() {
  local version="$1" patch opts pc=""
  while read -r patch; do
    git apply "$patch" || return 1
  done < <(waybar_patches)
  mapfile -t opts < <(waybar_options)
  niri_old_ubuntu && pc="$NIRI_DEPS/share/pkgconfig"
  PKG_CONFIG_PATH="$pc" meson setup build --prefix=/usr/local "${opts[@]}" \
    && ninja -C build \
    && sudo install -m 755 build/waybar /usr/local/bin/ \
    && sudo install -Dm 644 /dev/null "$WAYBAR_STAMP" \
    && printf '%s %s\n' "$version" "$(waybar_build_hash)" | sudo tee "$WAYBAR_STAMP" >/dev/null
}

# swaylock-effects: swaylock plus a clock (and effects we don't use), for
# .local/bin/lock-screen. Only the binary goes to /usr/local/bin, where it wins
# over apt's swaylock on PATH; apt's stays installed for /etc/pam.d/swaylock,
# the PAM config both use to check the password.
# The patches in patches/swaylock-effects/ are applied first; second-time-zone
# adds the extra clock line lock-screen asks for.
swaylock_effects_build_install() {
  local version="$1" patch
  for patch in "$DOTFILES"/patches/swaylock-effects/*.patch; do
    git apply "$patch" || return 1
  done
  meson setup build --buildtype=release -Dman-pages=disabled -Dgdk-pixbuf=enabled \
    && ninja -C build \
    && sudo install -m 755 build/swaylock /usr/local/bin/swaylock \
    && sudo install -Dm 644 /dev/null "$SLE_STAMP" \
    && printf '%s %s\n' "$version" "$(sle_patch_hash)" | sudo tee "$SLE_STAMP" >/dev/null
}

# Builds one of the source-built tools when it is missing or off its pin. $1 is the versions
# file key, $2 the GitHub repo, $3 the tag prefix ("v" or nothing), $4 the step.
install_niri_component() {
  local key="$1" repo="$2" prefix="$3" step="$4" pin want have
  pin=$(tool_pin "$key")
  if [[ -n "$pin" ]]; then
    want="$pin"
  else
    run_spin_capture "checking latest $key..." want github_latest_tag "$repo"
    [[ -n "$want" ]] || { log_error "$key" "could not resolve the latest release — network down?"; return 1; }
  fi
  have=$(niri_installed_version "$key")
  needs_install "$key" "$have" "$want" "$pin" || return 0
  run_spin "building $key $want (a few minutes)..." build_github_tag "$key" "$repo" "$prefix$want" "$step" "$want" \
    && log_ok "$key $want installed in /usr/local/bin" \
    || { log_error "$key" "build failed"; return 1; }
}

# adw-gtk3 $1's release, unpacked beside rather than over the old copy, so a
# failed download leaves that one in place. Without its GTK 4 part: that needs
# GTK 4.16's CSS variables, and on 24.04's 4.14 every plain GTK 4 app logged
# hundreds of parse errors. GTK's own Adwaita draws those apps instead, and
# libadwaita apps never use a GTK theme.
adw_gtk3_download() {
  local want="$1" tmp
  tmp=$(mktemp -d -p "$SCRIPT_TMPDIR") \
    && curl -fsSL -o "$tmp/adw-gtk3.tar.xz" \
      "https://github.com/lassekongo83/adw-gtk3/releases/download/v$want/adw-gtk3v$want.tar.xz" \
    && tar -xJf "$tmp/adw-gtk3.tar.xz" -C "$tmp" \
    && [[ -d "$tmp/adw-gtk3" && -d "$tmp/adw-gtk3-dark" ]] \
    && rm -rf "$tmp/adw-gtk3/gtk-4.0" "$tmp/adw-gtk3-dark/gtk-4.0" \
    && mkdir -p "$ADW_GTK3_DIR" \
    && rm -rf "$ADW_GTK3_DIR/adw-gtk3" "$ADW_GTK3_DIR/adw-gtk3-dark" \
    && mv "$tmp/adw-gtk3" "$tmp/adw-gtk3-dark" "$ADW_GTK3_DIR/" \
    && echo "$want" > "$ADW_GTK3_DIR/adw-gtk3-dark/dotfiles.version"
}

install_adw_gtk3() {
  local pin want have
  pin=$(tool_pin adw-gtk3)
  if [[ -n "$pin" ]]; then
    want="$pin"
  else
    run_spin_capture "checking latest adw-gtk3..." want github_latest_tag lassekongo83/adw-gtk3
    [[ -n "$want" ]] || { log_error "adw-gtk3" "could not resolve the latest release — network down?"; return 1; }
  fi
  have=$(niri_installed_version adw-gtk3)
  needs_install adw-gtk3 "$have" "$want" "$pin" || return 0
  run_spin "downloading adw-gtk3 $want..." adw_gtk3_download "$want" \
    && log_ok "adw-gtk3 $want in ${ADW_GTK3_DIR/#$HOME/\~}" \
    || { log_error "adw-gtk3" "download failed"; return 1; }
}

# ── niri desktop on Ubuntu 22.04 ──
# The builds NIRI_DEPS describes. Libraries go to /opt/niri-deps; the tools
# 22.04 lacks or has too old to /usr/local/bin, where they win over apt's on
# PATH. None of them reports its version the same way, so each install writes
# a stamp beside xwayland-satellite's.
old_stamp() { echo "/usr/local/share/dotfiles/$1.version"; }

# sudo has its own PATH, without ~/.local/bin where uv puts meson.
meson_sudo_install() { sudo "$(command -v meson)" install -C build --quiet; }

# The XML protocol definitions, which Waybar, fuzzel and Xwayland need newer
# than 22.04's 1.25.
wayland_protocols_build_install() {
  meson setup build --prefix="$NIRI_DEPS" --libdir=lib -Dtests=false \
    && ninja -C build \
    && meson_sudo_install
}

# libinput for niri. Its udev rules and helpers stay in the prefix too: the
# system's 1.20 keeps the ones in /lib/udev. The tools in bin/ have no rpath,
# so they need LD_LIBRARY_PATH=/opt/niri-deps/lib.
libinput_build_install() {
  meson setup build --prefix="$NIRI_DEPS" --libdir=lib --buildtype=release \
      -Dudev-dir="$NIRI_DEPS/lib/udev" -Ddebug-gui=false -Dtests=false -Ddocumentation=false -Dlibwacom=false \
    && ninja -C build \
    && meson_sudo_install
}

# Monitor EDID parsing for niri, which 22.04 doesn't package. Static, so niri
# needs nothing of it at run time.
libdisplay_info_build_install() {
  meson setup build --prefix="$NIRI_DEPS" --libdir=lib --buildtype=release -Ddefault_library=static \
    && ninja -C build \
    && meson_sudo_install
}

# libwayland 1.21 or newer, for Xwayland alone, so in a prefix of its own:
# niri's rpath must not reach it.
libwayland_build_install() {
  meson setup build --prefix="$NIRI_DEPS/xwayland" --libdir=lib --buildtype=release \
      -Ddocumentation=false -Dtests=false -Ddtd_validation=false \
    && ninja -C build \
    && meson_sudo_install
}

# Xwayland 23.1, the oldest xwayland-satellite runs with; 22.04 has 22.1.
# GNOME runs /usr/bin/Xwayland by its full path, so the link in /usr/local/bin
# reaches only xwayland-satellite. Keyboard layouts come from the system's xkb.
xwayland_build_install() {
  local xw="$NIRI_DEPS/xwayland"
  PKG_CONFIG_PATH="$xw/lib/pkgconfig:$NIRI_DEPS/share/pkgconfig" meson setup build --prefix="$xw" \
      --libdir=lib --buildtype=release -Dc_link_args="-Wl,-rpath,$xw/lib" -Dxvfb=false -Dlibdecor=false \
      -Dxwayland_eglstream=false -Ddocs=false -Ddevel-docs=false \
      -Dxkb_dir=/usr/share/X11/xkb -Dxkb_bin_dir=/usr/bin -Dxkb_output_dir=/var/lib/xkb \
    && ninja -C build \
    && meson_sudo_install \
    && sudo ln -sfn "$xw/bin/Xwayland" /usr/local/bin/Xwayland
}

# 22.04's swayidle (1.7) only speaks KDE's idle protocol, which niri lacks.
swayidle_build_install() {
  PKG_CONFIG_PATH="$NIRI_DEPS/share/pkgconfig" meson setup build --buildtype=release -Dman-pages=disabled \
    && ninja -C build \
    && sudo install -m 755 build/swayidle /usr/local/bin/swayidle
}

# fuzzel needs pixman 0.46 (22.04 has 0.40, 24.04 0.42): static, in its own
# prefix so no other build links it. fcft, its font library, is newer than
# 22.04's too, so it is built in as a subproject.
pixman_build_install() {
  meson setup build --prefix="$NIRI_DEPS/pixman" --libdir=lib --buildtype=release -Ddefault_library=static \
      -Dtests=disabled -Ddemos=disabled -Dgtk=disabled -Dlibpng=disabled \
    && ninja -C build \
    && meson_sudo_install
}

fuzzel_build_install() {
  local fcft; fcft=$(tool_pin fcft)
  [[ -n "$fcft" ]] || { echo "fcft needs a pin in versions"; return 1; }
  clone_tag "$fcft" https://codeberg.org/dnkl/fcft.git subprojects/fcft \
    && PKG_CONFIG_PATH="$NIRI_DEPS/pixman/lib/pkgconfig:$NIRI_DEPS/share/pkgconfig" meson setup build \
      --buildtype=release -Ddefault_library=static -Dfcft:grapheme-shaping=disabled \
      -Dfcft:run-shaping=disabled -Dfcft:test-text-shaping=false -Dfcft:docs=disabled \
    && ninja -C build \
    && sudo install -m 755 build/fuzzel /usr/local/bin/fuzzel
}

# Builds one of the 22.04 components when it is missing or off its pin. $1 is
# the versions file key, $2 the repo URL, $3 the tag prefix, $4 the step, $5 a
# file the install leaves, which must still be there.
install_old_component() {
  local key="$1" url="$2" prefix="$3" step="$4" file="$5" want have=""
  want=$(tool_pin "$key")
  [[ -n "$want" ]] || { log_error "$key" "needs a pin in versions (the 22.04 builds take no \"latest\")"; return 1; }
  [[ -e "$file" && -f "$(old_stamp "$key")" ]] && have=$(<"$(old_stamp "$key")")
  needs_install "$key" "$have" "$want" "$want" || return 0
  run_spin "building $key $want..." build_github_tag "$key" "$url" "$prefix$want" "$step" \
    && sudo install -Dm 644 /dev/null "$(old_stamp "$key")" \
    && printf '%s\n' "$want" | sudo tee "$(old_stamp "$key")" >/dev/null \
    && log_ok "$key $want installed" \
    || { log_error "$key" "build failed"; return 1; }
}

# cliphist publishes static binaries, so no Go toolchain is needed.
install_cliphist() {
  local want have tmp="$SCRIPT_TMPDIR/cliphist"
  want=$(tool_pin cliphist)
  [[ -n "$want" ]] || { log_error "cliphist" "needs a pin in versions"; return 1; }
  # cliphist prints its version to stderr.
  have=$(command_exists cliphist && cliphist version 2>&1 | awk '$1 == "version" { print $2 }')
  needs_install "cliphist" "$have" "$want" "$want" || return 0
  run_spin "downloading cliphist $want..." curl -fsSL -o "$tmp" \
      "https://github.com/sentriz/cliphist/releases/download/v$want/v$want-linux-amd64" \
    && sudo install -m 755 "$tmp" /usr/local/bin/cliphist \
    && log_ok "cliphist $want installed in /usr/local/bin" \
    || { log_error "cliphist" "download failed"; return 1; }
}

# What niri itself needs, before it is built.
install_niri_old_deps() {
  local fd=https://gitlab.freedesktop.org
  install_old_component wayland-protocols "$fd/wayland/wayland-protocols.git" "" wayland_protocols_build_install \
      "$NIRI_DEPS/share/pkgconfig/wayland-protocols.pc" \
    && install_old_component libinput "$fd/libinput/libinput.git" "" libinput_build_install \
      "$NIRI_DEPS/lib/libinput.so.10" \
    && install_old_component libdisplay-info "$fd/emersion/libdisplay-info.git" "" libdisplay_info_build_install \
      "$NIRI_DEPS/lib/libdisplay-info.a"
}

# The session's tools that 22.04 lacks or has too old.
install_niri_old_session() {
  local fd=https://gitlab.freedesktop.org
  install_old_component libwayland "$fd/wayland/wayland.git" "" libwayland_build_install \
      "$NIRI_DEPS/xwayland/lib/libwayland-client.so.0" \
    && install_old_component xwayland "$fd/xorg/xserver.git" xwayland- xwayland_build_install /usr/local/bin/Xwayland
  install_old_component swayidle https://github.com/swaywm/swayidle.git v swayidle_build_install /usr/local/bin/swayidle
  install_cliphist
}

# fuzzel on every release (see NIRI_BIN's comment). apt's, where it is still
# installed from before, stays behind /usr/local/bin's on PATH.
install_fuzzel() {
  install_old_component pixman https://gitlab.freedesktop.org/pixman/pixman.git pixman- pixman_build_install \
      "$NIRI_DEPS/pixman/lib/libpixman-1.a" \
    && install_old_component fuzzel https://codeberg.org/dnkl/fuzzel.git "" fuzzel_build_install /usr/local/bin/fuzzel
}

# Newest stable version of crate $1 on crates.io (its API wants a User-Agent).
crates_latest() {
  curl -fsSL -A "dotfiles-install" "https://crates.io/api/v1/crates/$1" 2>/dev/null \
    | grep -oP '"max_stable_version":"\K[0-9.]+'
}

# The session's tools from crates.io, as Ubuntu doesn't package them: bluetui,
# the Bluetooth manager Waybar opens in kitty, and wl-gammarelay-rs, which holds
# the screens' colours for .local/bin/night-light and changes them without the
# flicker of restarting wlsunset. Each crate's binary has its name.
NIRI_CRATES=(bluetui wl-gammarelay-rs)

# Builds crate $1 in a scratch root, so cargo's install records don't land in
# ~/.local, then copies just the binary to ~/.local/bin.
install_crate() {
  local crate=$1 latest have root="$SCRIPT_TMPDIR/$1"
  have=$(command_exists "$crate" && "$crate" --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+')
  run_spin_capture "checking latest $crate..." latest crates_latest "$crate"
  if [[ -z "$latest" ]]; then
    [[ -n "$have" ]] && { log_skip "$crate $have (could not check latest)"; return; }
    log_error "$crate" "could not resolve the latest release — network down?"; return 1
  fi
  needs_install "$crate" "$have" "$latest" "" || return 0
  run_spin "building $crate $latest..." "$HOME/.cargo/bin/cargo" install --locked --root "$root" "$crate@$latest" \
    && install -Dm 755 "$root/bin/$crate" "$HOME/.local/bin/$crate" \
    && log_ok "$crate $latest installed in ~/.local/bin" \
    || { log_error "$crate" "build failed"; return 1; }
}

# The keyboard layout is per machine, so it goes in the untracked local.kdl the
# config includes, copied from GNOME's first input source. Never overwritten.
write_niri_local() {
  local local_kdl="$HOME/.config/niri/local.kdl" layout variant src
  [[ -f "$local_kdl" ]] && { log_skip ".config/niri/local.kdl (machine-local, kept)"; return; }
  src=$(gsettings get org.gnome.desktop.input-sources sources 2>/dev/null | grep -oP "\('xkb', '\K[^']+" | head -1)
  layout="${src%%+*}"; variant=""; [[ "$src" == *+* ]] && variant="${src#*+}"
  local variant_line=""
  [[ -n "$variant" ]] && variant_line=$'\n'"            variant \"$variant\""
  mkdir -p "${local_kdl%/*}"
  cat > "$local_kdl" <<EOF
// This machine's niri settings, included by ~/.config/niri/config.kdl and not
// tracked by the dotfiles repo. The layout was copied from GNOME's.
input {
    keyboard {
        xkb {
            layout "${layout:-us}"${variant_line}
        }
    }
}

// Monitors: \`niri msg outputs\` lists them. For example:
// output "eDP-1" {
//     scale 1
//     position x=0 y=0
// }
EOF
  log_ok ".config/niri/local.kdl (keyboard layout ${layout:-us}${variant:+ $variant})"
}

# Each screen at the scale GNOME uses for it, from GNOME's saved layouts
# (~/.config/monitors.xml): the laptop's by its connector, a monitor by niri's
# "make model serial" name, made as niri makes it: the maker's name from the
# PNP ID table libdisplay-info is built from, or PNP(XYZ) for a code it lacks,
# and Unknown for a serial of 0. Left to itself niri picks a scale by pixel
# density: 125% on a 14" 1920x1200 panel that GNOME shows at 100%. Each screen
# is added to local.kdl once, so a scale set there by hand stays; one GNOME
# never saw keeps niri's pick.
niri_gnome_scales() {
  local local_kdl="$HOME/.config/niri/local.kdl" found name scale want filter i
  local -a added=()
  [[ -f "$local_kdl" ]] || return 0
  [[ -f "$HOME/.config/monitors.xml" ]] || { log_skip "screen scales (no GNOME layout, niri picks)"; return; }
  found=$(python3 - "$HOME/.config/monitors.xml" "$local_kdl" 2>/dev/null <<'EOF'
import collections, re, sys, xml.etree.ElementTree as ET
xml_path, kdl_path = sys.argv[1:]
makers = {}
try:
    for line in open("/usr/share/hwdata/pnp.ids", encoding="utf-8", errors="replace"):
        code, _, maker = line.rstrip("\n").partition("\t")
        makers[code] = maker
except OSError:
    pass
have = {m.replace('\\"', '"').replace("\\\\", "\\").lower()
        for m in re.findall(r'^output "((?:[^"\\]|\\.)*)"', open(kdl_path).read(), re.M)}
scales = collections.defaultdict(collections.Counter)
for lm in ET.parse(xml_path).getroot().iter("logicalmonitor"):
    for spec in lm.iterfind("monitor/monitorspec"):
        connector, vendor, product, serial = (spec.findtext(k, "") for k in ("connector", "vendor", "product", "serial"))
        if connector.startswith("eDP"):
            name = connector
        else:
            if not serial or re.fullmatch(r"0x0+", serial, re.I):
                serial = "Unknown"
            name = f"{makers.get(vendor) or f'PNP({vendor})'} {product} {serial}"
        scales[name][lm.findtext("scale", "1")] += 1
for name, seen in scales.items():
    if name.lower() in have or (name.startswith("eDP") and any(h.startswith("edp") for h in have)):
        continue
    print(f"{name}\t{seen.most_common(1)[0][0]}")
EOF
  )
  [[ -n "$found" ]] || { log_skip "screen scales (in local.kdl already)"; return; }
  {
    echo
    echo "// Each screen at the scale GNOME uses for it, copied from ~/.config/monitors.xml"
    echo "// by install.sh --niri; left to itself niri picks one by pixel density."
    while IFS=$'\t' read -r name scale; do
      name=${name//\\/\\\\}; name=${name//\"/\\\"}
      printf 'output "%s" {\n    scale %s\n}\n' "$name" "$scale"
      added+=("$name $scale")
    done <<<"$found"
  } >> "$local_kdl"
  # swaybg 1.0 (22.04) keeps drawing at the old size after a scale change, so
  # it's restarted, but only once niri has applied the new scales to the screens
  # connected now: it reloads a moment after the file changes, and a swaybg
  # started before that draws at the old size again. Up to 5 s.
  if [[ -n "$NIRI_SOCKET" ]]; then
    want=$(jq -Rn '[inputs | split("\t") | {n: (.[0] | ascii_downcase), s: (.[1] | tonumber)}]' <<<"$found")
    filter='[.[] | select(.logical) | . as $o
      | ("\(.make) \(.model) \(.serial // "Unknown")" | ascii_downcase) as $id
      | $want[] | select(.n == ($o.name | ascii_downcase) or .n == $id)
      | $o.logical.scale == .s]'
    if niri msg -j outputs 2>/dev/null | jq -e --argjson want "$want" "$filter | length > 0" &>/dev/null; then
      for (( i = 0; i < 50; i++ )); do
        niri msg -j outputs 2>/dev/null | jq -e --argjson want "$want" "$filter | all" &>/dev/null && break
        sleep 0.1
      done
      restart_swaybg
    fi
  fi
  log_ok "screen scales as in GNOME: $(IFS=,; echo "${added[*]}" | sed 's/,/, /g')"
}

# swaybg restarted through niri, so it stays in the session rather than tied to
# this terminal: on a new wallpaper, or a new scale it wouldn't redraw for.
restart_swaybg() {
  [[ -n "$NIRI_SOCKET" ]] && pgrep -x swaybg >/dev/null || return 0
  pkill -x swaybg
  niri msg action spawn-sh -- 'exec swaybg -m fill -i ~/.config/niri/wallpaper' &>/dev/null
}

# VS Code picks its secret store by recognising the desktop, and doesn't know
# niri: it then offers "weaker encryption", which would stick in GNOME too.
# Naming the store outright means the same gnome-keyring in both sessions.
# argv.json is VS Code's per-machine file (with comments), so this edits it in
# place, and only when it exists and names no store yet.
vscode_use_keyring() {
  local argv="$HOME/.vscode/argv.json"
  [[ -f "$argv" ]] || return 0
  grep -q '"password-store"' "$argv" && { log_skip "VS Code password store (already set)"; return; }
  sed -i '0,/{/s//{\n\t"password-store": "gnome-libsecret",/' "$argv" \
    && log_ok "VS Code password store → gnome-keyring (~/.vscode/argv.json)" \
    || log_error "VS Code" "could not edit ~/.vscode/argv.json"
}

# Thunar as the app for folders (xdg-open ., links to a folder), in place of
# GNOME Files: it starts at once and doesn't wait on GNOME's Tracker indexer.
# mimeapps.list is per user, so GNOME's session uses it too.
default_file_manager() {
  command_exists xdg-mime && [[ -f /usr/share/applications/thunar.desktop ]] || return 0
  [[ "$(xdg-mime query default inode/directory)" == thunar.desktop ]] \
    && { log_skip "file manager: Thunar"; return; }
  xdg-mime default thunar.desktop inode/directory \
    && log_ok "file manager → Thunar (folders, xdg-open)" \
    || log_error "file manager" "xdg-mime default failed"
}

# Launchers whose icon fuzzel can't show get a copy that names one it can
# (.local/bin/launcher-icons, which niri also runs at login).
launcher_icons() {
  local fixed err
  err=$(mktemp)
  fixed=$("$DOTFILES/.local/bin/launcher-icons" 2>"$err")
  if [[ -s "$err" ]]; then
    SPIN_ERR_DETAIL=$(<"$err")
    log_error "launcher icons" "some icons could not be converted"
  fi
  rm -f "$err"
  if [[ -n "$fixed" ]]; then
    log_ok "launcher icons: ${fixed//$'\n'/, }"
  else
    log_skip "launcher icons"
  fi
}

# The community wallpapers (.config/niri/wallpapers/sources), recoloured for
# each theme variant into ~/.local/share/wallpapers; ones already made are
# kept. Not fatal: the themes' own glow wallpapers need no download.
fetch_wallpapers() {
  local out
  run_spin_capture "fetching and recolouring wallpapers..." out "$DOTFILES/.local/bin/wallpaper" --fetch
  if [[ "$out" == *" 0 failed"* ]]; then
    log_ok "wallpapers: ${out#wallpaper: }"
  else
    log_error "wallpapers" "${out:-could not fetch} — network down? re-run ./install.sh --niri"
  fi
}

# Ubuntu 22.04's mako (1.6) ships an AppArmor profile under which it can't
# run: it may read only ~/.config/mako/config itself, not the theme file in
# this repo that it links to, and may not claim the notification service on
# D-Bus. mako quit at login, so no notification or OSD showed. The profile's
# local override allows both, and nothing more.
mako_apparmor_allow() {
  local profile=/etc/apparmor.d/fr.emersion.Mako local=/etc/apparmor.d/local/fr.emersion.Mako
  local rules="# dotfiles (install.sh): mako's config links to a theme file in the repo,
# and the shipped profile lets it neither read that nor claim the
# notification service, so mako can't start at all.
owner $DOTFILES/.config/mako/*.conf r,
dbus send bus=session path=/org/freedesktop/DBus interface=org.freedesktop.DBus member={RequestName,ReleaseName} peer=(name=org.freedesktop.DBus),
dbus (send, receive) bus=session path=/org/freedesktop/Notifications,
dbus (send, receive) bus=session path=/fr/emersion/Mako,"
  [[ -f "$profile" ]] || return 0
  if [[ "$(cat "$local" 2>/dev/null)" == "$rules" ]]; then
    log_skip "mako AppArmor (allowed)"
    return
  fi
  echo "$rules" | sudo tee "$local" >/dev/null \
    && sudo apparmor_parser -r "$profile" \
    && log_ok "mako AppArmor: may read its theme files and run the notification service" \
    || log_error "mako" "could not extend its AppArmor profile ($local)"
}

# snapd-desktop-integration installs theme snaps matching the GTK and icon
# themes, for snap apps. With Papirus icons it tries at every login, asking for
# a password. Without its snap-themes-control plug it leaves themes alone and
# keeps doing the rest; snapd remembers a manual disconnect across refreshes.
snap_theme_installs_off() {
  command_exists snap || return 0
  local slot
  slot=$(snap connections snapd-desktop-integration 2>/dev/null | awk '$1 == "snap-themes-control" { print $3 }')
  [[ -n "$slot" && "$slot" != "-" ]] || { log_skip "snap theme installs (off)"; return; }
  sudo snap disconnect snapd-desktop-integration:snap-themes-control \
    && log_ok "snap theme installs off (snapd-desktop-integration)" \
    || log_error "snapd-desktop-integration" "could not disconnect snap-themes-control"
}

install_niri_desktop() {
  local missing=() dep crate pkgs=("${NIRI_BUILD_DEPS[@]}" "${FUZZEL_BUILD_DEPS[@]}" "${WAYBAR_BUILD_DEPS[@]}" "${NIRI_SESSION_PKGS[@]}")
  niri_old_ubuntu && pkgs+=("${NIRI_OLD_BUILD_DEPS[@]}")
  for dep in "${pkgs[@]}"; do
    # On 22.04, built from source instead (install_niri_old_*).
    niri_old_ubuntu && [[ " ${NIRI_OLD_NOT_IN_APT[*]} " == *" $dep "* ]] && continue
    pkg_installed "$dep" || missing+=("$dep")
  done
  if (( ${#missing[@]} )); then
    run_spin "installing ${#missing[@]} apt packages..." apt_get install -y "${missing[@]}" \
      && log_ok "apt: ${missing[*]}" \
      || { log_error "niri" "apt install failed: ${missing[*]}"; return 1; }
  else
    log_skip "build dependencies and session tools (apt)"
  fi
  [[ -x "$HOME/.cargo/bin/cargo" ]] || install_rust
  command_exists meson || install_uv_tool meson "Meson"

  if niri_old_ubuntu; then
    install_niri_old_deps || return 1
  fi
  install_niri_component niri niri-wm/niri v niri_build_install || return 1
  install_niri_component xwayland-satellite Supreeeme/xwayland-satellite v xws_build_install
  niri_old_ubuntu && install_niri_old_session
  install_fuzzel
  install_niri_component waybar Alexays/Waybar "" waybar_build_install
  install_niri_component swaylock-effects jirutka/swaylock-effects v swaylock_effects_build_install
  install_adw_gtk3
  for crate in "${NIRI_CRATES[@]}"; do install_crate "$crate"; done

  local section_l src dst
  for entry in "${NIRI_LINKS[@]}"; do
    link_parts "$entry" section_l src dst
    make_link "$src" "$dst"
  done
  # systemd --user turns ~/.config/autostart into services only when it starts
  # or reloads, and it outlives logging out: without this, an autostart file
  # linked above (nm-applet's, turning it off) waits for a reboot.
  systemctl --user daemon-reload 2>/dev/null
  # Each gtk.css imports session.css, which niri points at frosted.css at login
  # and GNOME at /dev/null. Until the first login it must exist, and once it
  # does it is theirs to keep.
  local gtk session
  for gtk in 3.0 4.0; do
    session="$HOME/.config/gtk-$gtk/session.css"
    if [[ -e "$session" || -L "$session" ]]; then
      log_skip "${session#"$HOME/"} (kept, niri and GNOME relink it)"
    else
      mkdir -p "${session%/*}"
      ln -s /dev/null "$session" && log_linked "${session#"$HOME/"} → /dev/null (niri relinks it at login)" \
        || log_error "${session#"$HOME/"}" "could not create it"
    fi
  done
  write_niri_local
  niri_gnome_scales
  fetch_wallpapers
  ensure_login_path
  vscode_use_keyring
  default_file_manager
  launcher_icons
  snap_theme_installs_off
  mako_apparmor_allow
  mako_unit_off
}

# The niri config starts mako itself (spawn-at-startup), but mako-notifier also
# enables mako.service for every user's graphical session, so a second copy
# started at each login, found the notification name taken and failed. Masked
# for this user only: GNOME, which shows its own notifications, never needs it.
mako_unit_off() {
  [[ "$(systemctl --user is-enabled mako.service 2>/dev/null)" == masked ]] \
    && { log_skip "mako.service (masked; niri starts mako)"; return; }
  systemctl --user mask mako.service &>/dev/null && systemctl --user reset-failed mako.service &>/dev/null
  [[ "$(systemctl --user is-enabled mako.service 2>/dev/null)" == masked ]] \
    && log_ok "mako.service masked (niri starts mako; it was a failing second copy)" \
    || log_error "mako" "could not mask mako.service — run: systemctl --user mask mako.service"
}

cmd_niri() {
  echo
  banner
  comp_remember niri
  section "niri desktop"
  # sudo -n first: with a NOPASSWD rule, sudo -v can still insist on a password.
  sudo -n true 2>/dev/null || sudo -v || { log_error "sudo" "authentication failed — cannot continue"; return 1; }
  # The builds take longer than sudo's timestamp lasts.
  ( while kill -0 "$$" 2>/dev/null; do sudo -n true; sleep 50; done ) &>/dev/null &
  SUDO_KEEPALIVE_PID=$!
  install_niri_desktop || return 1

  # The theme files need niri on PATH to be linked, so apply the saved theme
  # again now that it is.
  local family="catppuccin" variant="mocha"
  [[ -f "$HOME/.config/theme/current" ]] && read -r family variant < "$HOME/.config/theme/current"
  section "Theme"
  apply_theme "$family" "$variant"

  echo
  if (( FAIL_COUNT > 0 )); then
    echo -e "\r\033[K  ${RED}${BOLD}Done with ${FAIL_COUNT} error(s).${RESET} ${SUBTEXT}See the ✗ lines above.${RESET}"
  else
    echo -e "\r\033[K  ${MAUVE}${BOLD}Done!${RESET} ${TEXT}Log out, pick niri from the gear on the login screen. Super+Shift+/ lists the keys.${RESET}"
  fi
  echo
}

# Prompts "<label> [<default>]: " and stores the reply, or the default when the
# reply is empty, in the variable named by $3.
ask_default() {
  local label="$1" default="$2" reply
  if [[ -n "$default" ]]; then
    printf "\r\033[K  ${TEXT}%s [%s]: ${RESET}" "$label" "$default"
  else
    printf "\r\033[K  ${TEXT}%s: ${RESET}" "$label"
  fi
  reset_tty_for_read; read -r reply
  printf -v "$3" '%s' "${reply:-$default}"
}

# Copies a profile template to its machine-local file. People edit that file
# afterwards, so one that no longer matches the template is replaced only on a
# yes. install -m 600: a copy would keep the template's group-write bit, and
# ssh refuses to read an included file that has it.
install_profile_file() {
  local profile="$1" src="$2" dst="$3"
  local name="${dst#"$HOME/"}" reply
  if [[ -f "$dst" ]] && ! cmp -s "$src" "$dst"; then
    printf "\r\033[K  ${TEXT}%s differs from the %s template. Replace it? [y/N] ${RESET}" "$name" "$profile"
    reset_tty_for_read; read -r reply
    [[ "$reply" =~ ^[Yy]$ ]] || { log_skip "$name kept as it is"; return; }
  fi
  install -m 600 "$src" "$dst"
  log_ok "$name set to $profile profile"
}

# Name and email are asked for rather than built in, so anyone can run this.
# The profile only picks which ~/.zshrc.local and ~/.ssh/config.local templates
# to start from.
configure_identity() {
  section "Identity"

  local cfg="$HOME/.gitconfig.local" current_name="" current_email=""
  if [[ -f "$cfg" ]]; then
    current_name=$(git config --file "$cfg" user.name 2>/dev/null)
    current_email=$(git config --file "$cfg" user.email 2>/dev/null)
  fi

  # A file written before user.name moved out of .gitconfig has only the
  # email, so it falls through to the prompts instead of being skipped.
  if [[ -n "$current_name" && -n "$current_email" ]]; then
    log_skip "already configured as $current_name <$current_email>"
    printf "\r\033[K  ${TEXT}Change it? [y/N] ${RESET}"
    local reply; reset_tty_for_read; read -r reply
    [[ "$reply" =~ ^[Yy]$ ]] || return
  fi

  # First run: offer the full name from the account's GECOS field.
  [[ -n "$current_name" ]] || current_name=$(getent passwd "$USER" | cut -d: -f5 | cut -d, -f1)

  local name email
  ask_default "Git name" "$current_name" name
  ask_default "Git email" "$current_email" email
  [[ -n "$name" ]] || { log_warn "no name given — skipping"; return; }
  [[ "$email" == ?*@?* ]] || { log_warn "'$email' is not an email address — skipping"; return; }

  echo -e "\r\033[K  ${TEXT}Select profile:${RESET}"
  echo -e "\r\033[K    ${GREEN}1)${RESET} ${TEXT}personal${RESET}"
  echo -e "\r\033[K    ${GREEN}2)${RESET} ${TEXT}work      — adds a local-network SSH block${RESET}"
  printf "\r\033[K  ${TEXT}Choice [1/2]: ${RESET}"

  local choice profile; reset_tty_for_read; read -r choice
  case "$choice" in
    1) profile="personal" ;;
    2) profile="work" ;;
    *) log_warn "invalid choice — skipping"; return ;;
  esac

  # git config --file sets only these two keys, so anything else kept in the
  # file (a signing key, say) survives, and it quotes the name correctly.
  git config --file "$cfg" user.name "$name"
  git config --file "$cfg" user.email "$email"
  log_ok "git identity set to $name <$email>"

  install_profile_file "$profile" "$DOTFILES/.zshrc.local.$profile" "$HOME/.zshrc.local"

  mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
  install_profile_file "$profile" "$DOTFILES/.ssh/config.local.$profile" "$HOME/.ssh/config.local"
}

# The theme's per-machine symlinks in $HOME, each pointing at a repo file, as
# "target:link:label" lines for stub $1 (label $2). apply_theme makes them and
# verify_theme_links checks them, so the two read one list.
theme_pointers() {
  local stub="$1" label="$2"
  local pointers=(
    "$DOTFILES/.config/kitty/${stub}.conf:$HOME/.config/kitty/current-theme.conf:kitty theme → ${label}"
    "$DOTFILES/.config/bat/config.${stub}:$HOME/.config/bat/config:bat theme → ${label}"
    "$DOTFILES/.config/fzf/${stub}.sh:$HOME/.config/fzf/active.sh:fzf theme → ${label}"
    "$DOTFILES/.config/eza/${stub}.yml:$HOME/.config/eza/theme.yml:eza theme → ${label}"
    "$DOTFILES/.config/btop/themes/${stub}.theme:$HOME/.config/btop/themes/active.theme:btop theme → ${label}"
    "$DOTFILES/.config/zsh-syntax-highlighting/${stub}.zsh:$HOME/.config/zsh-syntax-highlighting/active.zsh:zsh-syntax-highlighting theme → ${label}"
    "$DOTFILES/.config/lazygit/${stub}.yml:$HOME/.config/lazygit/active-theme.yml:lazygit theme → ${label}"
    "$DOTFILES/.config/p10k/${stub}.zsh:$HOME/.config/p10k/active.zsh:Powerlevel10k theme → ${label}"
    "$DOTFILES/.config/yazi/${stub}.toml:$HOME/.config/yazi/theme.toml:yazi theme → ${label}"
  )
  # The niri session's own tools, only where --niri installed it.
  if [[ -x "$NIRI_BIN" ]]; then
    # The wallpaper: the theme's glow, unless one of the community wallpapers
    # is picked (Super+Alt+W, .local/bin/wallpaper). Each variant has its own
    # recoloured copy, so switching between variants of a family keeps the
    # same picture in the new colours.
    local wp_target wp_cur wp_store="${XDG_DATA_HOME:-$HOME/.local/share}/wallpapers"
    wp_target="$DOTFILES/.config/niri/wallpapers/${stub}.svg"
    wp_cur=$(readlink "$HOME/.config/niri/wallpaper" 2>/dev/null)
    [[ "$wp_cur" == "$wp_store/"* && -f "$wp_store/$stub/${wp_cur##*/}" ]] && wp_target="$wp_store/$stub/${wp_cur##*/}"
    pointers+=(
      "$DOTFILES/.config/niri/${stub}.kdl:$HOME/.config/niri/theme.kdl:niri theme → ${label}"
      "$DOTFILES/.config/waybar/${stub}.css:$HOME/.config/waybar/theme.css:Waybar theme → ${label}"
      "$DOTFILES/.config/waybar/${stub}.jsonc:$HOME/.config/waybar/theme.jsonc:Waybar's themed icons → ${label}"
      "$DOTFILES/.config/fuzzel/${stub}.ini:$HOME/.config/fuzzel/fuzzel.ini:fuzzel theme → ${label}"
      "$DOTFILES/.config/mako/${stub}.conf:$HOME/.config/mako/config:mako theme → ${label}"
      "$DOTFILES/.config/swaylock/${stub}.conf:$HOME/.config/swaylock/config:swaylock theme → ${label}"
      "$DOTFILES/.config/gtk-3.0/${stub}.css:$HOME/.config/gtk-3.0/colors.css:GTK apps' colours → ${label}"
      # GTK 3 reads only gtk.css: the colours above and its fixes for adw-gtk3.
      # It was the colours' link itself before, so it's relinked here too.
      "$DOTFILES/.config/gtk-3.0/gtk.css:$HOME/.config/gtk-3.0/gtk.css:GTK 3 apps' styles"
      "$wp_target:$HOME/.config/niri/wallpaper:wallpaper → ${wp_target##*/}"
    )
  fi
  printf '%s\n' "${pointers[@]}"
}

apply_theme() {
  local family="$1" variant="$2"
  local stub label delta_feature

  case "$family" in
    catppuccin)
      local cap; cap="$(tr '[:lower:]' '[:upper:]' <<<"${variant:0:1}")${variant:1}"
      stub="$variant"
      label="Catppuccin $cap"
      delta_feature="catppuccin-$variant"
      ;;
    gruvbox)
      local vcap; vcap="$(tr '[:lower:]' '[:upper:]' <<<"${variant:0:1}")${variant:1}"
      stub="gruvbox-$variant"
      label="Gruvbox $vcap"
      delta_feature="gruvbox-$variant"
      ;;
    dracula)
      # Single-variant theme — no light/dark split, so no variant suffix on
      # filenames/labels (unlike gruvbox, which reserves room for one).
      stub="dracula"
      label="Dracula"
      delta_feature="dracula"
      ;;
  esac

  mkdir -p "$HOME/.config/kitty" "$HOME/.config/bat" "$HOME/.config/fzf" "$HOME/.config/eza" \
    "$HOME/.config/btop/themes" "$HOME/.config/zsh-syntax-highlighting" "$HOME/.config/lazygit" \
    "$HOME/.config/p10k" "$HOME/.config/yazi"

  local pointers
  mapfile -t pointers < <(theme_pointers "$stub" "$label")
  if [[ -x "$NIRI_BIN" ]]; then
    mkdir -p "$HOME/.config/niri" "$HOME/.config/waybar" "$HOME/.config/fuzzel" \
      "$HOME/.config/mako" "$HOME/.config/swaylock" "$HOME/.config/gtk-3.0"
    # The wallpaper's link was wallpaper.svg before the per-variant copies.
    [[ -L "$HOME/.config/niri/wallpaper.svg" ]] && rm -f "$HOME/.config/niri/wallpaper.svg"
  fi

  for entry in "${pointers[@]}"; do
    local target="${entry%%:*}" rest="${entry#*:}"
    local link="${rest%%:*}" plabel="${rest#*:}"
    rm -f "$link"
    if ln -s "$target" "$link"; then
      log_ok "${SUBTEXT}$plabel${RESET}"
    else
      log_error "$plabel" "could not symlink $link"
    fi
  done

  # btop.conf is machine-local (btop rewrites it on exit), so it can't be
  # symlinked from the repo like the others — just set the two keys that
  # matter instead of the whole file: color_theme points at the "active"
  # symlink above, and theme_background off lets kitty's translucent
  # background show through btop the way it does everywhere else.
  local btop_conf="$HOME/.config/btop/btop.conf" key value
  for key in color_theme theme_background; do
    case "$key" in
      color_theme)      value='"active"' ;;
      theme_background) value=false ;;
    esac
    if [[ -f "$btop_conf" ]] && grep -q "^$key" "$btop_conf"; then
      sed -i "s/^$key.*/$key = $value/" "$btop_conf"
    else
      printf '%s = %s\n' "$key" "$value" >> "$btop_conf"
    fi
  done
  log_ok "${SUBTEXT}btop color_theme → active, theme background off${RESET}"

  # delta's theme goes in an untracked file that .gitconfig includes last, so
  # picking a theme leaves the repo's .gitconfig unchanged.
  mkdir -p "$HOME/.config/delta"
  printf '[delta]\n\tfeatures = %s\n' "$delta_feature" > "$HOME/.config/delta/theme.gitconfig" \
    && log_ok "${SUBTEXT}delta theme → ${label}${RESET}" \
    || log_error "delta theme" "could not write ~/.config/delta/theme.gitconfig"

  command_exists bat && bat cache --build &>/dev/null

  # GRUB's boot menu, where --setup pointed GRUB_THEME at the dotfiles' folder.
  # Only an actual change needs sudo, so re-applying the same theme asks for
  # no password.
  if grub_theme_managed; then
    grub_theme_activate "$stub"
    case $? in
      0) log_ok "${SUBTEXT}GRUB boot menu → ${label}${RESET}" ;;
      1) log_ok "${SUBTEXT}GRUB boot menu → ${label} (already)${RESET}" ;;
      *) log_error "GRUB boot menu" "could not copy grub/themes/$stub into $GRUB_THEME_DIR" ;;
    esac
  fi

  # Plymouth's boot splash, where --setup made it the dotfiles'. Where the
  # initramfs carries Plymouth, a change means rebuilding it.
  if splash_managed; then
    splash_activate "$stub"
    case $? in
      0) log_ok "${SUBTEXT}boot splash → ${label}${RESET}"
         splash_initramfs_has_plymouth && splash_rebuild ;;
      1) log_ok "${SUBTEXT}boot splash → ${label} (already)${RESET}" ;;
      *) log_error "boot splash" "could not copy plymouth/themes/$stub into $SPLASH_DIR" ;;
    esac
  fi

  # The login screen's background, where --setup made it the wallpaper: the
  # theme may have changed the picture (each variant has its own copies).
  if login_bg_managed; then
    login_bg_activate
    case $? in
      0) log_ok "${SUBTEXT}login screen → $(basename "$(login_bg_image)")${RESET}" ;;
      1) log_ok "${SUBTEXT}login screen → $(basename "$(login_bg_image)") (already)${RESET}" ;;
      *) log_error "login screen" "could not build $LOGIN_RES" ;;
    esac
  fi

  # GTK 3 apps in adw-gtk3, which takes the theme's colours, where --niri
  # installed it, or else in the Yaru accent closest to the theme; and Papirus
  # icons where installed (--niri installs them too). Both are GNOME-wide
  # settings, so GNOME follows too.
  if command_exists gsettings; then
    local yaru=purple gtk_theme
    [[ "$family" == gruvbox ]] && yaru=olive
    gtk_theme="Yaru-$yaru-dark"
    [[ -d "$ADW_GTK3_DIR/adw-gtk3-dark" ]] && gtk_theme=adw-gtk3-dark
    if [[ -d "$ADW_GTK3_DIR/$gtk_theme" || -d "/usr/share/themes/$gtk_theme" ]]; then
      gsettings set org.gnome.desktop.interface gtk-theme "$gtk_theme" \
        && log_ok "${SUBTEXT}GTK theme → $gtk_theme${RESET}"
    fi
    if [[ -d /usr/share/icons/Papirus-Dark ]]; then
      local icons=Papirus-Dark accent
      accent=$(grep -oP '@define-color accent_bg_color\s+\K#[0-9a-fA-F]{6}' "$DOTFILES/.config/gtk-3.0/${stub}.css" 2>/dev/null)
      [[ -n "$accent" ]] && papirus_folders "$accent" && icons="${PAPIRUS_FOLDERS##*/}"
      gsettings set org.gnome.desktop.interface icon-theme "$icons" \
        && log_ok "${SUBTEXT}icon theme → $icons${RESET}"
    fi
    write_gtk3_settings

    # Text Editor draws the text itself with a GtkSourceView colour scheme,
    # which the GTK theme doesn't reach. The repo's schemes take the variants'
    # names; whichever editor this release has gets the setting, and an open
    # window switches at once.
    local editor_key
    for editor_key in "org.gnome.gedit.preferences.editor scheme" "org.gnome.TextEditor style-scheme"; do
      # shellcheck disable=SC2086 # schema and key, split on purpose
      gsettings writable $editor_key &>/dev/null || continue
      # shellcheck disable=SC2086
      gsettings set $editor_key "$stub" \
        && log_ok "${SUBTEXT}Text Editor colours → ${label}${RESET}"
    done
  fi

  # niri reloads its own config; open kitty windows, a running Waybar and mako
  # need telling, and swaybg restarting on the new wallpaper (through niri, so
  # it stays in the session rather than tied to this terminal).
  pkill -USR1 -x kitty 2>/dev/null
  pkill -USR2 -x waybar 2>/dev/null
  command_exists makoctl && makoctl reload &>/dev/null
  restart_swaybg
  # The lock screen's PNG of the new wallpaper (.local/bin/lock-screen).
  [[ -n "$NIRI_SOCKET" ]] && command_exists lock-screen && { lock-screen --prepare &>/dev/null & }
  return 0
}

# The same GTK settings in ~/.config/gtk-3.0/settings.ini, for GTK 3 apps that
# run under X11 (STM32CubeIDE and other Eclipse-based IDEs force it). Under
# GNOME they get the settings over XSETTINGS from gnome-settings-daemon; niri
# has nothing that serves XSETTINGS, so without this file they'd fall back to
# light Yaru. GNOME's own values win wherever it runs, so the file is harmless
# there.
write_gtk3_settings() {
  local key val out="$HOME/.config/gtk-3.0/settings.ini"
  local -A gtk=([gtk-theme]=gtk-theme-name [icon-theme]=gtk-icon-theme-name
                [font-name]=gtk-font-name [cursor-theme]=gtk-cursor-theme-name
                [cursor-size]=gtk-cursor-theme-size)
  mkdir -p "${out%/*}"
  {
    echo "# Written by ./install.sh --theme from GNOME's settings; see write_gtk3_settings."
    echo "[Settings]"
    for key in gtk-theme icon-theme font-name cursor-theme cursor-size; do
      val=$(gsettings get org.gnome.desktop.interface "$key" 2>/dev/null) || continue
      val=${val#uint32 }; val=${val//\'/}
      echo "${gtk[$key]}=$val"
    done
    [[ $(gsettings get org.gnome.desktop.interface color-scheme 2>/dev/null) == *dark* ]] \
      && echo "gtk-application-prefer-dark-theme=1"
  } > "$out.tmp" && mv "$out.tmp" "$out" \
    && log_ok "${SUBTEXT}GTK 3 settings.ini (for X11 apps) → $(gsettings get org.gnome.desktop.interface gtk-theme | tr -d "'")${RESET}" \
    || log_error "GTK 3 settings" "could not write ${out#"$HOME/"}"
}

# Papirus's folders in the theme's accent $1 rather than its blue: an icon
# theme in front of Papirus-Dark with recoloured copies of its blue folder
# icons, and the links its plain names (folder.svg, user-home.svg, ...) make
# to them. Papirus draws a folder in three shades of one colour, the darker
# two 80% and 35% of the first, so any accent gets the same. 16 px folders
# are grey outlines in Papirus-Dark, so they stay.
PAPIRUS_FOLDERS="${XDG_DATA_HOME:-$HOME/.local/share}/icons/Papirus-Dark-dotfiles"
papirus_folders() {
  local accent="$1" src=/usr/share/icons/Papirus-Dark tmp="$PAPIRUS_FOLDERS.new" size dir real i dark glyph
  local r=$((16#${accent:1:2})) g=$((16#${accent:3:2})) b=$((16#${accent:5:2}))
  local -a dirs=() files=() links=() targets=()
  printf -v dark '#%02x%02x%02x' $((r * 80 / 100)) $((g * 80 / 100)) $((b * 80 / 100))
  printf -v glyph '#%02x%02x%02x' $((r * 35 / 100)) $((g * 35 / 100)) $((b * 35 / 100))
  rm -rf "$tmp"
  for size in 22 24 32 48 64; do
    dir="${size}x${size}/places"
    [[ -d "$src/$dir" ]] || continue
    mkdir -p "$tmp/$dir" || return 1
    real=$(readlink -f "$src/$dir")
    # The blue variants: files recoloured, links among them copied as links.
    mapfile -t files < <(find "$src/$dir/" -maxdepth 1 -type f \( -name '*-blue.svg' -o -name '*-blue-*.svg' \))
    mapfile -t links < <(find "$src/$dir/" -maxdepth 1 -type l)
    (( ${#files[@]} )) || continue
    cp -t "$tmp/$dir" "${files[@]}" \
      && sed -i -e "s/#5294e2/$accent/gI" -e "s/#4877b1/$dark/gI" -e "s/#1d344f/$glyph/gI" "$tmp/$dir"/*.svg \
      || return 1
    # Every link that ends at one of them, beside it in the same directory.
    mapfile -t targets < <(readlink -f -- "${links[@]}")
    for i in "${!links[@]}"; do
      [[ "${targets[i]%/*}" == "$real" && "${targets[i]##*/}" =~ -blue(-|\.svg$) ]] \
        && cp -P "${links[i]}" "$tmp/$dir/"
    done
    ln -s "${size}x${size}" "$tmp/${size}x${size}@2x"
    dirs+=("$dir" "${size}x${size}@2x/places")
  done
  (( ${#dirs[@]} )) || return 1
  {
    echo "[Icon Theme]"
    echo "Name=${PAPIRUS_FOLDERS##*/}"
    echo "Comment=Papirus-Dark with folders in the colour theme's accent ($accent), made by install.sh --theme"
    echo "Inherits=Papirus-Dark"
    echo "Directories=$(IFS=,; echo "${dirs[*]}")"
    for dir in "${dirs[@]}"; do
      printf '\n[%s]\nContext=Places\nSize=%s\n' "$dir" "${dir%%x*}"
      [[ "$dir" == *@2x/* ]] && echo "Scale=2"
      echo "Type=Fixed"
    done
  } > "$tmp/index.theme" || return 1
  rm -rf "$PAPIRUS_FOLDERS" && mv "$tmp" "$PAPIRUS_FOLDERS"
}

configure_theme() {
  section "Theme"

  local theme_file="$HOME/.config/theme/current"
  local legacy_file="$HOME/.config/catppuccin/flavor"
  local family="" variant=""

  if [[ -f "$theme_file" ]]; then
    read -r family variant < "$theme_file"
  elif [[ -f "$legacy_file" ]]; then
    # Migrate from the old Catppuccin-only state file.
    family="catppuccin"; variant=$(<"$legacy_file")
  fi

  # Latte and Gruvbox Light were dropped — fall back rather than pointing at
  # files that no longer exist if an old state file still names one of them.
  [[ "$family" == "catppuccin" && "$variant" == "latte" ]] && variant="mocha"
  [[ "$family" == "gruvbox" && "$variant" == "light" ]] && variant="dark"

  if [[ -n "$family" && -n "$variant" ]]; then
    log_skip "currently set to $family $variant"
    printf "\r\033[K  ${TEXT}Change it? [y/N] ${RESET}"
    local reply; reset_tty_for_read; read -r reply
    if [[ ! "$reply" =~ ^[Yy]$ ]]; then
      apply_theme "$family" "$variant"
      return
    fi
  fi

  echo -e "\r\033[K  ${TEXT}Select theme:${RESET}"
  echo -e "\r\033[K    ${GREEN}1)${RESET} ${TEXT}Catppuccin Frappé${RESET}"
  echo -e "\r\033[K    ${GREEN}2)${RESET} ${TEXT}Catppuccin Macchiato${RESET}"
  echo -e "\r\033[K    ${GREEN}3)${RESET} ${TEXT}Catppuccin Mocha${RESET}"
  echo -e "\r\033[K    ${GREEN}4)${RESET} ${TEXT}Gruvbox Dark${RESET}"
  echo -e "\r\033[K    ${GREEN}5)${RESET} ${TEXT}Dracula${RESET}"
  printf "\r\033[K  ${TEXT}Choice [1-5]: ${RESET}"

  local choice; reset_tty_for_read; read -r choice
  case "$choice" in
    1) family="catppuccin"; variant="frappe" ;;
    2) family="catppuccin"; variant="macchiato" ;;
    3) family="catppuccin"; variant="mocha" ;;
    4) family="gruvbox";    variant="dark" ;;
    5) family="dracula";    variant="dark" ;;
    *) log_warn "invalid choice — defaulting to Catppuccin Mocha"; family="catppuccin"; variant="mocha" ;;
  esac

  mkdir -p "$(dirname "$theme_file")"
  printf '%s %s\n' "$family" "$variant" > "$theme_file"
  rm -f "$legacy_file"
  log_ok "theme saved: $family $variant"

  apply_theme "$family" "$variant"
}

set_default_terminal() {
  section "Default terminal"
  local kitty_bin="$HOME/.local/kitty.app/bin/kitty"

  if ! command_exists gsettings; then
    log_warn "gsettings not found — skipping (not a GNOME session?)"; return
  fi

  local current; current=$(gsettings get org.gnome.desktop.default-applications.terminal exec 2>/dev/null | tr -d "'")
  if [[ "$current" == "$kitty_bin" ]]; then
    log_skip "Kitty (already default terminal)"; return
  fi

  gsettings set org.gnome.desktop.default-applications.terminal exec "$kitty_bin" \
    && gsettings set org.gnome.desktop.default-applications.terminal exec-arg '-e' \
    && log_ok "Kitty set as default terminal" \
    || log_warn "could not set default terminal — run manually: gsettings set org.gnome.desktop.default-applications.terminal exec '$kitty_bin'"
}

# The account's login shell, not $SHELL: $SHELL keeps the old value for the
# rest of the session, so a re-run before logging out would change it again.
# Through sudo, whose credential is still cached from the start of --setup:
# plain chsh asks for the password itself, and with its output hidden that
# prompt was invisible and the run looked hung.
set_default_shell() {
  section "Default shell"
  local zsh_bin; zsh_bin=$(command -v zsh)
  if [[ "$(getent passwd "$USER" | cut -d: -f7)" == "$zsh_bin" ]]; then
    log_skip "Zsh (already default)"; return
  fi
  if sudo chsh -s "$zsh_bin" "$USER" >/dev/null; then
    log_ok "Zsh set as default shell"
    NEED_RESTART=true
  else
    log_warn "could not change shell — run manually: chsh -s \$(which zsh)"
  fi
}

# ── Commands ───────────────────────────────────────────────────────────────────

# ── Verification ───────────────────────────────────────────────────────────────
# Every step above reports what it *did*, which is not the same as the result
# working. These checks exercise the tools instead of just looking for them on
# PATH — compile and run real code, cross-compile for bare-metal Arm, drive clangd,
# build a throwaway CMake project — so a PATH collision, a half-extracted tree
# or a binary missing a shared library surfaces here rather than in the middle
# of real work days later. Two real regressions this would have caught
# immediately: apt's arm-none-eabi-gcc shadowing the newer /opt one, and
# upstream's lldb being unable to start for want of libpython3.11.
#
# Nothing here needs sudo, deliberately — it runs after cmd_setup drops the
# sudo keepalive, and must not re-prompt for a password at the very end.
# Failures go through log_error, so they count toward FAIL_COUNT and the exit
# status, and a --setup run can't report success over a broken toolchain.

VERIFY_LABEL_W=18
VERIFY_TMP=""

# Runs one check behind a spinner and prints a single aligned line. The check's
# stdout becomes the trailing detail on success and the reason on failure, so
# each verify_* below is simply "do the thing, echo a one-line summary".
vcheck() {
  local label="$1"; shift
  local out padded
  padded=$(printf "%-${VERIFY_LABEL_W}s" "$label")
  if run_spin_capture "checking ${label}..." out "$@"; then
    out="${out%%$'\n'*}"
    log_ok "${padded}${out:+ — ${out}}"
  else
    out="${out%%$'\n'*}"
    log_error "$padded" "${out:-check failed}"
  fi
}

# First/last meaningful line of a captured error, with bash's "script: line N:"
# prefix stripped so the reason reads as the tool's own message rather than as
# an install.sh backtrace. Blank lines are dropped — compilers like to emit
# them around diagnostics.
verify_err()      { sed 's/^[^:]*: line [0-9]*: //' "$1" 2>/dev/null | grep -v '^[[:space:]]*$' | head -1; }
verify_err_last() { sed 's/^[^:]*: line [0-9]*: //' "$1" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -1; }

verify_versions() {
  local t pair key id pin have off=""
  for t in gcc g++; do
    command_exists "$t" || { echo "$t not found on PATH"; return 1; }
  done
  for pair in clang:clang clang:clang++ cmake:cmake ninja:ninja armgcc:arm-none-eabi-gcc; do
    comp_wanted "${pair%%:*}" || continue
    command_exists "${pair#*:}" || { echo "${pair#*:} not found on PATH"; return 1; }
  done
  # A pin that isn't what's installed means a build here no longer matches
  # the other machines. LLVM's pin is checked in verify_clang_tools.
  for pair in arm-gcc:armgcc cmake:cmake ninja:ninja uv:uv clang:clang ruff:ruff; do
    key=${pair%%:*}; id=${pair#*:}
    comp_wanted "$id" || continue
    pin=$(tool_pin "$key"); [[ -n "$pin" ]] || continue
    have=$(tool_installed_version "$key")
    [[ "$have" == "$pin" ]] || off+="$key ${have:-missing} (pinned $pin), "
  done
  [[ -z "$off" ]] || { echo "not at the pinned version: ${off%, } — run ./install.sh --setup"; return 1; }
  local out pinned=""
  out="gcc $(gcc -dumpfullversion 2>/dev/null)"
  [[ -n "$(llvm_pin)" ]] && pinned=" (pinned)"
  comp_wanted clang && out+=" · clang $(clang --version 2>/dev/null | grep -oP '\d+\.\d+\.\d+' | head -1)$pinned"
  comp_wanted cmake && out+=" · cmake $(cmake --version 2>/dev/null | head -1 | grep -oP '\d+\.\d+\.\d+')"
  comp_wanted ninja && out+=" · ninja $(ninja --version 2>/dev/null)"
  comp_wanted armgcc && out+=" · arm $(arm-none-eabi-gcc -dumpfullversion 2>/dev/null)"
  printf '%s' "$out"
}

verify_native_compile() {
  local d="$VERIFY_TMP" cc rc
  local -a ccs=(gcc) cxxs=(g++)
  local say='gcc, g++'
  # clang comes from the clang part or from /opt/llvm, lld only from LLVM tools.
  if comp_wanted clang || comp_wanted llvm; then ccs+=(clang); cxxs+=(clang++); say+=', clang, clang++'; fi
  for cc in "${ccs[@]}"; do
    "$cc" "$d/t.c" -o "$d/native" 2>"$d/err" || { echo "$cc: $(verify_err "$d/err")"; return 1; }
    "$d/native"; rc=$?
    (( rc == 42 )) || { echo "$cc built a binary that exited $rc, expected 42"; return 1; }
  done
  for cc in "${cxxs[@]}"; do
    "$cc" "$d/t.cpp" -o "$d/native" 2>"$d/err" || { echo "$cc: $(verify_err "$d/err")"; return 1; }
    "$d/native"; rc=$?
    (( rc == 42 )) || { echo "$cc built a binary that exited $rc, expected 42"; return 1; }
  done
  say+=' compile and run'
  if comp_wanted llvm; then
    clang -fuse-ld=lld "$d/t.c" -o "$d/native" 2>"$d/err" \
      || { echo "clang -fuse-ld=lld: $(verify_err "$d/err")"; return 1; }
    say+='. lld links'
  fi
  echo "$say"
}

verify_arm_cross() {
  local d="$VERIFY_TMP"
  arm-none-eabi-gcc -c "$d/arm.c" -o "$d/arm.o" 2>"$d/err" \
    || { echo "compile: $(verify_err "$d/err")"; return 1; }
  # --specs=nosys.specs links against newlib with syscall stubs, which is what
  # proves the bundled libc and its headers actually came out of the tarball.
  arm-none-eabi-gcc --specs=nosys.specs "$d/arm.c" -o "$d/arm.elf" 2>"$d/err" \
    || { echo "newlib link: $(verify_err "$d/err")"; return 1; }
  command_exists arm-none-eabi-gdb || { echo 'arm-none-eabi-gdb not on PATH'; return 1; }
  echo "bare-metal object + newlib link ($(arm-none-eabi-size "$d/arm.elf" 2>/dev/null | awk 'NR==2{print $1}') bytes .text), gdb present"
}

verify_clang_tools() {
  local d="$VERIFY_TMP"
  # A pin that isn't the active version means something upgraded past it — an
  # older checkout's --setup, or a hand-edited pin file. Worth failing on: the
  # editors and every build would silently be using a version work declined.
  local pin; pin=$(llvm_pin)
  if [[ -n "$pin" ]]; then
    local active; active=$(llvm_installed_version)
    [[ "$active" == "$pin" ]] \
      || { echo "LLVM is pinned to $pin but /opt/llvm is ${active:-unset} — run ./install.sh --llvm $pin"; return 1; }
  fi
  clangd --check="$d/t.cpp" >"$d/err" 2>&1 || { echo 'clangd --check failed to parse a plain C++ file'; return 1; }
  printf 'int  main( ){return 0 ;}\n' | clang-format >/dev/null 2>"$d/err" \
    || { echo "clang-format: $(verify_err "$d/err")"; return 1; }
  clang-tidy --version >/dev/null 2>&1 || { echo 'clang-tidy will not run'; return 1; }
  if command_exists lldb; then
    lldb --batch -o quit >/dev/null 2>"$d/err" || { echo "lldb will not start: $(verify_err "$d/err")"; return 1; }
  fi
  echo 'clangd parses, clang-format formats, clang-tidy and lldb run'
}

# bindgen, bpftrace and anything else driving the libclang C API resolve their
# builtin headers (limits.h, stddef.h, …) from the *library's* own install
# prefix — not from the clang driver on PATH. So libclang can be installed and
# loadable while its headers are absent, and nothing complains until a
# downstream build dies with "'limits.h' file not found". That is exactly what
# happened here: removing the apt LLVM 18 tooling took libclang-common-18-dev
# (which owns /usr/lib/llvm-18/lib/clang/18/include) while libclang1-18 stayed
# behind for bpftrace, and a Rust bindgen build broke. Checking the driver
# alone does not catch this, hence a check per libclang install.
# Only the NEWEST apt libclang is checked, because that is the one a
# version-agnostic consumer picks up. Older runtime-only libclangs are left
# alone on purpose: Ubuntu ships libclang1-15 for qdoc-qt5 with no
# libclang-common-15-dev and no lib/clang tree at all, which is correct for
# that package and would otherwise be a permanent false failure here.
verify_libclang() {
  local newest dir report=""
  # shellcheck disable=SC2010  # the names are libclang-<major>.so*, nothing exotic
  newest=$(ls /usr/lib/x86_64-linux-gnu/libclang-*.so* 2>/dev/null \
    | grep -oP '(?<=libclang-)\d+' | sort -n | tail -1)
  if [[ -n "$newest" ]]; then
    dir=$(ls -d "/usr/lib/llvm-${newest}/lib/clang/"*/include 2>/dev/null | head -1)
    [[ -n "$dir" && -f "$dir/limits.h" ]] \
      || { echo "libclang-${newest} cannot find its builtin headers — install libclang-common-${newest}-dev"; return 1; }
    report="apt libclang-${newest}"
  fi
  if [[ -e /opt/llvm/lib/libclang.so ]]; then
    dir=$(ls -d /opt/llvm/lib/clang/*/include 2>/dev/null | head -1)
    [[ -n "$dir" && -f "$dir/limits.h" ]] \
      || { echo '/opt/llvm libclang is missing its builtin headers — the tarball extracted incompletely'; return 1; }
    report="${report:+$report + }/opt/llvm"
  fi
  [[ -n "$report" ]] || { echo 'no libclang found on the system'; return 1; }

  # A file-existence check cannot catch the failure that actually happened:
  # /opt/llvm's headers were present the whole time, but libclang could not
  # resolve them at runtime once clang-sys loaded it via `llvm-config --libdir`.
  # The enforceable invariant is therefore about llvm-config itself — our tree's
  # copy must stay off PATH. A distro llvm-config (/usr/bin, matching apt's
  # libclang) is fine and deliberately allowed.
  if command_exists llvm-config; then
    local cfg; cfg=$(readlink -f "$(command -v llvm-config)")
    [[ "$cfg" != /opt/* ]] \
      || { echo "llvm-config on PATH resolves into ${cfg%/bin/*} — it redirects clang-sys/CMake LLVM discovery there and breaks bindgen builds; remove /usr/local/bin/llvm-config"; return 1; }
  fi

  echo "${report} resolve limits.h/stddef.h; no /opt llvm-config shadowing discovery"
}

verify_cmake_ninja() {
  local d="$VERIFY_TMP/proj"
  mkdir -p "$d" || return 1
  printf 'cmake_minimum_required(VERSION 3.20)\nproject(verify C)\nadd_executable(verify main.c)\n' > "$d/CMakeLists.txt"
  cp "$VERIFY_TMP/t.c" "$d/main.c"
  cmake -S "$d" -B "$d/build" -G Ninja >"$VERIFY_TMP/err" 2>&1 \
    || { echo "configure: $(verify_err_last "$VERIFY_TMP/err")"; return 1; }
  cmake --build "$d/build" >"$VERIFY_TMP/err" 2>&1 \
    || { echo "build: $(verify_err_last "$VERIFY_TMP/err")"; return 1; }
  [[ -x "$d/build/verify" ]] || { echo 'build reported success but produced no binary'; return 1; }
  echo 'configured and built a throwaway project with the Ninja generator'
}

verify_cli_tools() {
  local d="$VERIFY_TMP" t pair id
  local -a seen=()
  # Part id and the command it puts on PATH. Only the parts in this run count.
  for pair in bat:bat delta:delta fzf:fzf ripgrep:rg fd:fd jq:jq eza:eza zoxide:zoxide direnv:direnv \
      dust:dust duf:duf yazi:yazi btop:btop lazygit:lazygit glab:glab gh:gh tree-sitter:tree-sitter \
      bw:bw uv:uv nvim:nvim serial:ports luals:lua-language-server difftastic:difft fastfetch:fastfetch; do
    id=${pair%%:*}; t=${pair#*:}
    comp_wanted "$id" || continue
    command_exists "$t" || { echo "$t not found on PATH"; return 1; }
    seen+=("$t")
  done
  command_exists git-lfs || { echo 'git-lfs not found on PATH'; return 1; }
  # On PATH is not enough: a prebuilt linked against a newer glibc than the
  # host's is found fine and then dies on startup.
  comp_wanted tree-sitter && { tree-sitter --version >/dev/null 2>&1 || { echo "tree-sitter won't run: $(tree-sitter --version 2>&1 | head -1)"; return 1; }; }
  comp_wanted bw && { bw --version >/dev/null 2>&1 || { echo "bw won't run: $(bw --version 2>&1 | head -1)"; return 1; }; }
  comp_wanted uv && { uv --version >/dev/null 2>&1 || { echo "uv won't run: $(uv --version 2>&1 | head -1)"; return 1; }; }
  for pair in dust:dust duf:duf yazi:yazi glab:glab gh:gh difftastic:difft fastfetch:fastfetch; do
    comp_wanted "${pair%%:*}" || continue
    t=${pair#*:}
    "$t" --version >/dev/null 2>&1             || { echo "$t won't run: $("$t" --version 2>&1 | head -1)"; return 1; }
  done
  comp_wanted direnv && { direnv version >/dev/null 2>&1 || { echo "direnv won't run: $(direnv version 2>&1 | head -1)"; return 1; }; }
  # The config is JSON the tool reads at every run, so a wrong key shows up here.
  comp_wanted fastfetch && { fastfetch --config "$DOTFILES/.config/fastfetch/config.jsonc" --pipe >/dev/null 2>"$d/err" \
    || { echo "fastfetch config: $(head -1 "$d/err")"; return 1; }; }
  comp_wanted ripgrep && { rg -q needle "$d/hay" || { echo 'rg matched nothing in a file that contains the pattern'; return 1; }; }
  comp_wanted fd && { [[ -n "$(fd -t f hay "$d" 2>/dev/null)" ]] || { echo 'fd found no file that exists'; return 1; }; }
  comp_wanted jq && { printf '{"a":1}' | jq -e '.a == 1' >/dev/null 2>&1 || { echo 'jq filter returned the wrong result'; return 1; }; }
  comp_wanted bat && { printf 'x\n' | bat --plain >/dev/null 2>&1 || { echo 'bat failed to render'; return 1; }; }
  comp_wanted fzf && { printf 'a\nb\n' | fzf --filter=a >/dev/null 2>&1 || { echo 'fzf --filter failed'; return 1; }; }
  comp_wanted eza && { eza "$d" >/dev/null 2>&1 || { echo 'eza failed to list a directory'; return 1; }; }
  comp_wanted nvim && { nvim --headless +q >/dev/null 2>&1 || { echo 'nvim failed to start headless'; return 1; }; }
  comp_wanted serial && { ports >/dev/null 2>&1 || { echo "ports failed: $(ports 2>&1 | head -1)"; return 1; }; }
  # kitty --version runs without them; only opening a window loads the GLFW
  # backends, so a missing X11/Wayland library shows up only at first launch.
  local so missing
  if comp_wanted kitty; then
    for so in "$HOME"/.local/kitty.app/lib/kitty-extensions/kitty.glfw-*.so; do
      [[ -e "$so" ]] || continue
      missing=$(ldd "$so" 2>/dev/null | awk '/not found/ {print $1}' | tr '\n' ' ')
      [[ -z "$missing" ]] || { echo "kitty cannot open a window: ${missing% } missing (run --setup)"; return 1; }
    done
  fi
  git lfs version >/dev/null 2>&1              || { echo "git-lfs won't run: $(git lfs version 2>&1 | head -1)"; return 1; }
  comp_wanted luals && { lua-language-server --version >/dev/null 2>&1 || { echo "lua-language-server won't run: $(lua-language-server --version 2>&1 | head -1)"; return 1; }; }
  local list; list=$(IFS=,; echo "${seen[*]}"); list=${list//,/, }
  echo "${list}${list:+, }git-lfs all run$(comp_wanted kitty && echo '. kitty can open a window')"
}

# A plugin off its pinned commit means this shell runs different plugin code
# from the other machines.
verify_zsh_plugins() {
  local custom="${ZSH_CUSTOM:-$HOME/.oh-my-zsh/custom}" rel name pin have off="" pinned=0
  for rel in "${!OMZ_REPOS[@]}"; do
    name=$(basename "$rel")
    [[ -d "$custom/$rel/.git" ]] || { echo "$name is not installed (run --setup)"; return 1; }
    pin=$(tool_pin "$name"); [[ -n "$pin" ]] || continue
    have=$(git -C "$custom/$rel" rev-parse HEAD 2>/dev/null)
    [[ "$have" == "$pin" ]] || off+="$name ${have:0:7} (pinned ${pin:0:7}), "
    (( ++pinned ))
  done
  [[ -z "$off" ]] || { echo "not at the pinned commit: ${off%, } — run ./install.sh --setup"; return 1; }
  local plugins=$(( ${#OMZ_REPOS[@]} - 1 ))
  if (( pinned == ${#OMZ_REPOS[@]} )); then
    echo "Powerlevel10k and $plugins plugins at their pinned commits"
  else
    echo "Powerlevel10k and $plugins plugins installed; $pinned at their pinned commits, the rest track latest"
  fi
}

# A dangling symlink is the signature failure of this install model: /opt trees
# are replaced wholesale on upgrade, so anything still pointing into an old
# versioned path silently breaks. The stable /opt/{llvm,cmake,arm-gcc} aliases
# exist to prevent exactly this; this check is what proves they are working.
verify_symlinks() {
  local d l broken=0 list=""
  for d in "$HOME/.local/bin" /usr/local/bin /opt/arm-gcc/bin /opt/llvm/bin /opt/cmake/bin; do
    [[ -d "$d" ]] || continue
    while IFS= read -r l; do
      [[ -n "$l" ]] || continue
      broken=$(( broken + 1 )); list+="$(basename "$l") "
    done < <(find "$d" -maxdepth 1 -xtype l 2>/dev/null)
  done
  (( broken == 0 )) || { echo "${broken} dangling: ${list% }"; return 1; }
  echo 'no dangling links in ~/.local/bin, /usr/local/bin or /opt'
}

# Every LINKS link, and NIRI_LINKS' where niri is installed, points at its repo
# file. make_link keeps a file it was told not to replace, an entry added by a
# pull is missing until the next run, and niri's spawn-at-startup of a missing
# script fails silently.
verify_links() {
  local entry section_l src dst n=0 bad="" fix=() main=false niri=false
  local -a entries=("${LINKS[@]}")
  [[ -x "$NIRI_BIN" ]] && entries+=("${NIRI_LINKS[@]}")
  for entry in "${entries[@]}"; do
    link_parts "$entry" section_l src dst
    n=$(( n + 1 ))
    [[ "$(readlink "$dst")" == "$src" ]] && continue
    if [[ -e "$dst" || -L "$dst" ]]; then bad+="${dst/#$HOME/\~} (not the repo's link), "
    else bad+="${dst/#$HOME/\~} (missing), "; fi
    if [[ "$section_l" == niri ]]; then niri=true; else main=true; fi
  done
  [[ $main == true ]] && fix+=("./install.sh")
  [[ $niri == true ]] && fix+=("./install.sh --niri")
  [[ -z "$bad" ]] || { echo "${bad%, } — run $(IFS=,; echo "${fix[*]}" | sed 's/,/ and /')"; return 1; }
  echo "$n links point into the repo"
}

# Only --theme (or --link) makes the theme's links, so a pull that adds one
# leaves it missing here until then.
verify_theme_links() {
  local stub; stub=$(theme_stub)
  [[ -n "$stub" ]] || { echo 'no theme picked (run --theme)'; return 1; }
  local entry target link n=0 bad=""
  while IFS= read -r entry; do
    target="${entry%%:*}"; link="${entry#*:}"; link="${link%%:*}"
    n=$(( n + 1 ))
    [[ -e "$link" && "$(readlink -f "$link")" == "$(readlink -f "$target")" ]] || bad+="${link#"$HOME/"} "
  done < <(theme_pointers "$stub" "")
  [[ -z "$bad" ]] || { echo "not on $stub: ${bad% } (run --theme)"; return 1; }
  echo "$n links on $stub"
}

# install.sh is ~3,800 lines of bash that nothing else exercises line by line, so
# lint it here, with the shell scripts in .local/bin: a bug like
# `local a="$1" b="$a"` passes bash -n and every smoke test, and just quietly
# never does its job. Warnings and up only; style and info notes are advice,
# not defects. The scripts are picked by their #! line, so the Python ones
# (waybar-calendar) are left out.
verify_shell_lint() {
  command_exists shellcheck || { echo 'shellcheck not found on PATH (run --setup)'; return 1; }
  local scripts=("$DOTFILES/install.sh") f out
  for f in "$DOTFILES"/.local/bin/*; do
    head -1 "$f" | grep -qE '^#!.*(ba|/)sh' && scripts+=("$f")
  done
  out=$(shellcheck -S warning -f gcc "${scripts[@]}" 2>&1)
  [[ -z "$out" ]] || { echo "$(wc -l <<<"$out") shellcheck warning(s), first: $(head -1 <<<"$out" | sed "s|^$DOTFILES/||")"; return 1; }
  echo "install.sh and $(( ${#scripts[@]} - 1 )) scripts in .local/bin pass shellcheck (warnings and up)"
}

# The group database, not `id -nG` with no argument: a user added during this
# --setup run is a member from the next login, and the check should already
# pass rather than tell them to fix what --setup just did.
verify_serial_access() {
  local rule
  [[ " $(id -nG "$USER") " == *" dialout "* ]] \
    || { echo "$USER not in dialout (run --setup)"; return 1; }
  for rule in "${UDEV_RULES[@]}"; do
    cmp -s "$DOTFILES/etc/udev/rules.d/$rule" "/etc/udev/rules.d/$rule" \
      || { echo "/etc/udev/rules.d/$rule missing or out of date (run --setup)"; return 1; }
  done
  echo 'in dialout; FTDI latency rule installed'
}

# The source build, not apt's: the package's 4.6.0 is what this replaces, and
# both at once would fight over the unit.
verify_ser2net() {
  local v; v=$(ser2net_installed_version)
  [[ -n "$v" ]] || { echo "$SER2NET_BIN missing (run --ser2net)"; return 1; }
  ! pkg_installed ser2net || { echo "apt's ser2net is installed beside the source build (run --ser2net)"; return 1; }
  cmp -s "$DOTFILES/etc/systemd/system/$SER2NET_UNIT" "/etc/systemd/system/$SER2NET_UNIT" \
    || { echo "/etc/systemd/system/$SER2NET_UNIT missing or out of date (run --ser2net)"; return 1; }
  echo "ser2net $v (gensio $(gensio_installed_version)) from source; unit installed"
}

# Only run where --niri installed it: the source builds and the crates.io tools
# are present and the config, with its theme and local includes, parses.
verify_niri() {
  local key v versions=""
  for key in niri xwayland-satellite waybar swaylock-effects adw-gtk3; do
    v=$(niri_installed_version "$key")
    # A build from older patches or options counts as not installed.
    [[ -n "$v" ]] || { echo "$key missing or out of date (run --niri)"; return 1; }
    versions+="$key $v, "
  done
  for key in "${NIRI_CRATES[@]}"; do
    command_exists "$key" || { echo "$key missing (run --niri)"; return 1; }
  done
  [[ -f "$(old_stamp fuzzel)" ]] || { echo "fuzzel not built from source (run --niri)"; return 1; }
  versions+="fuzzel $(<"$(old_stamp fuzzel)"), "
  if niri_old_ubuntu; then
    for key in wayland-protocols libinput libdisplay-info libwayland xwayland swayidle pixman; do
      [[ -f "$(old_stamp "$key")" ]] || { echo "$key missing (run --niri)"; return 1; }
    done
    ldd "$NIRI_BIN" | grep -q "$NIRI_DEPS/lib/libinput" \
      || { echo "niri doesn't load its libinput from $NIRI_DEPS (run --niri)"; return 1; }
    versions+="22.04 builds in $NIRI_DEPS, "
  fi
  "$NIRI_BIN" validate &>/dev/null || { echo ".config/niri/config.kdl does not parse (niri validate)"; return 1; }
  echo "${versions%, }; config valid"
}

# dpkg -C rather than `apt-get check` on purpose: it needs no sudo, and this
# runs after the keepalive is dropped.
# Only where --setup installs the rule (epp_rule_wanted): the files match the
# repo, the profile watcher runs, and every core's EPP is what set-epp says the
# profile and charger call for (--print shares its table rather than copying it).
verify_amd_epp() {
  local f
  for f in "${EPP_FILES[@]}"; do
    cmp -s "$DOTFILES/$f" "/$f" || { echo "/$f missing or out of date (run --setup)"; return 1; }
  done
  if pkg_installed power-profiles-daemon; then
    systemctl is-active --quiet "$EPP_UNIT" || { echo "$EPP_UNIT not running (run --setup)"; return 1; }
  fi
  local want got; want=$(/usr/local/sbin/set-epp --print)
  got=$(sort -u /sys/devices/system/cpu/cpu*/cpufreq/energy_performance_preference)
  [[ "$got" == "$want" ]] || { echo "EPP is ${got//$'\n'/,}, expected $want for the profile and charger"; return 1; }
  local profile s power="on battery"; profile=$(powerprofilesctl get 2>/dev/null)
  for s in /sys/class/power_supply/*; do
    [[ "$(cat "$s/type")" == Mains && "$(cat "$s/online")" == 1 ]] && power="on the charger"
  done
  echo "EPP $want (${profile:-no profile daemon}, $power)"
}

verify_zram() {
  local size; size=$(awk '$1 ~ /^\/dev\/zram/ { printf "%.1fG", $3/1048576 }' /proc/swaps)
  [[ -n "$size" ]] || { echo 'no zram swap active (run --setup)'; return 1; }
  cmp -s "$DOTFILES/etc/sysctl.d/99-zram.conf" /etc/sysctl.d/99-zram.conf \
    || { echo '/etc/sysctl.d/99-zram.conf missing or out of date (run --setup)'; return 1; }
  [[ "$(cat /proc/sys/vm/swappiness)" == 150 ]] || { echo "vm.swappiness is $(cat /proc/sys/vm/swappiness), expected 150"; return 1; }
  echo "$size zram swap, swappiness 150"
}

verify_logs_firewall() {
  local out=()
  if comp_wanted journal; then
    cmp -s "$DOTFILES/$JOURNAL_CAP" "/$JOURNAL_CAP" || { echo "/$JOURNAL_CAP missing or out of date (run --setup)"; return 1; }
    out+=("journal capped at 500M")
  fi
  if comp_wanted ufw; then
    grep -qx 'ENABLED=yes' /etc/ufw/ufw.conf 2>/dev/null || { echo 'ufw is off (run --setup, or: sudo ufw enable)'; return 1; }
    out+=("ufw on, incoming blocked by default")
  fi
  local joined="${out[0]}" i
  for i in "${out[@]:1}"; do joined+=", $i"; done
  echo "$joined"
}

# Only where --setup took over GRUB_THEME: grub.cfg loads the fixed folder, and
# the folder holds the theme ~/.config/theme/current names.
verify_grub_theme() {
  local stub; stub=$(theme_stub); stub=${stub:-mocha}
  diff -rq -x '*.pf2' "$DOTFILES/grub/themes/$stub" "$GRUB_THEME_DIR" &>/dev/null \
    || { echo "the boot menu isn't in $stub (run --theme)"; return 1; }
  local cfg; cfg=$(grub_cfg)
  # Root-only and no sudo at hand: a missing file isn't the same as a wrong one.
  [[ -n "$cfg" ]] || { echo "boot menu in $stub (grub.cfg is root-only: rerun after sudo -v to check it)"; return 0; }
  grep -qE "^[[:space:]]*set theme=.*grub/themes/dotfiles/theme\.txt" <<<"$cfg" \
    || { echo "grub.cfg doesn't load $GRUB_THEME_DIR (run: sudo update-grub)"; return 1; }
  local fonts="Terminus"
  grep -qE "^[[:space:]]*loadfont .*grub/themes/dotfiles/terminus-20\.pf2" <<<"$cfg" \
    || fonts="GRUB's Unifont (Terminus not loaded: run --setup)"
  echo "boot menu in $stub, $fonts"
}

# Only where --setup made the dotfiles' splash Plymouth's theme: the folder
# holds the current theme, and so does the initramfs, where it carries Plymouth.
verify_boot_splash() {
  local stub; stub=$(theme_stub); stub=${stub:-mocha}
  diff -rq -x background.png "$DOTFILES/plymouth/themes/$stub" "$SPLASH_DIR" &>/dev/null \
    || { echo "the splash isn't in $stub (run --theme)"; return 1; }
  if splash_initramfs_has_plymouth; then
    splash_in_initramfs "$stub" \
      || { echo "the initramfs holds another splash (run: sudo update-initramfs -u -k all)"; return 1; }
    echo "boot splash in $stub, in the initramfs too"
  else
    echo "boot splash in $stub"
  fi
}

verify_dpkg_state() {
  local out; out=$(dpkg -C 2>&1)
  [[ -z "$out" ]] || { echo 'dpkg reports half-configured or broken packages'; return 1; }
  echo 'package database consistent, nothing half-configured'
}

verify_install() {
  section "Verification"
  VERIFY_TMP=$(mktemp -d -p "$SCRIPT_TMPDIR") || { log_error "Verification" "could not create a temp directory"; return; }

  # Fixtures shared by several checks. main() returns 42 so the compile checks
  # can tell "ran correctly" apart from "exited 0 because it never ran".
  printf 'int main(void){return 42;}\n' > "$VERIFY_TMP/t.c"
  printf '#include <vector>\nint main(){std::vector<int> v{1,2};return v.size()==2?42:1;}\n' > "$VERIFY_TMP/t.cpp"
  printf 'int main(void){return 0;}\n' > "$VERIFY_TMP/arm.c"
  printf 'needle\n' > "$VERIFY_TMP/hay"

  vcheck "toolchains"        verify_versions
  vcheck "native compile"    verify_native_compile
  comp_wanted armgcc && vcheck "ARM cross-compile" verify_arm_cross
  comp_wanted llvm && vcheck "clang tools"       verify_clang_tools
  comp_wanted llvm && comp_wanted clang && vcheck "libclang"          verify_libclang
  comp_wanted cmake && comp_wanted ninja && vcheck "cmake + ninja"     verify_cmake_ninja
  vcheck "CLI tools"         verify_cli_tools
  vcheck "zsh plugins"       verify_zsh_plugins
  vcheck "symlinks"          verify_symlinks
  vcheck "dotfile links"     verify_links
  vcheck "theme links"       verify_theme_links
  comp_wanted serial && vcheck "serial ports"      verify_serial_access
  comp_wanted ser2net && vcheck "ser2net"           verify_ser2net
  epp_rule_wanted && vcheck "CPU power rule" verify_amd_epp
  pkg_installed zram-tools && vcheck "zram swap" verify_zram
  { comp_wanted journal || comp_wanted ufw; } && vcheck "logs + firewall"   verify_logs_firewall
  grub_theme_managed && vcheck "GRUB theme" verify_grub_theme
  splash_managed && vcheck "boot splash" verify_boot_splash
  login_bg_managed && vcheck "login screen" verify_login_background
  comp_wanted niri && [[ -x "$NIRI_BIN" ]] && vcheck "niri desktop" verify_niri
  comp_wanted shellcheck && vcheck "shell lint"        verify_shell_lint
  vcheck "dpkg state"        verify_dpkg_state

  rm -rf "$VERIFY_TMP"; VERIFY_TMP=""
}

# ── Components and the install menu ─────────────────────────────────────────────
# One row per part of the setup, in the order --setup runs them (apt first,
# Rust before tree-sitter, uv before the tools it installs, Oh My Zsh before the
# symlinks). The menu shows them by step instead, in COMP_STEPS order. A row is
#   id|step|label|detail|needs|flags|probe|run|section|version key
# needs    comma list of ids this part cannot work without. "rust@oldglibc"
#          counts only where glibc is older than 2.39.
# flags    L the dotfiles can't work without it, so it is always installed.
#          O optional. Off by default unless it is installed already, so an
#            update run never stops keeping an installed part current.
# probe    a command that succeeds when the part is installed.
# run      what --setup calls, empty for steps that always run on their own.
# section  the heading its run prints under.
# version key  the key in the versions file that pins it ("llvm" has its own
#          file, see llvm_pin).
# Details carry no colon and no semicolon. The menu and --help print them.
COMP_STEPS=("Base" "Command-line tools" "Build toolchain" "Python and editor tooling"
  "Applications" "Serial ports" "Power and memory" "Logs and firewall"
  "Boot and login screen" "Desktop")
COMPONENTS=(
  'apt|Base|System packages|git, curl, unzip, zsh, build tools||L|||System update|'
  'links|Base|Dotfile symlinks|every config, linked from this repo||L|||Dotfile symlinks|'
  'bat|Command-line tools|bat|the zsh-bat plugin, fzf previews||L|command_exists bat|install_release bat|Command-line tools|'
  'delta|Command-line tools|delta|git pager, set in .gitconfig||L|command_exists delta|install_release delta|Command-line tools|'
  'difftastic|Command-line tools|difftastic|syntax-aware diffs, git dft|||command_exists difft|install_release difftastic|Command-line tools|'
  'fzf|Command-line tools|fzf|.zshrc and fzf-tab use it||L|command_exists fzf|install_release fzf|Command-line tools|'
  'eza|Command-line tools|eza|ls with icons, fzf previews|||command_exists eza|install_release eza|Command-line tools|'
  'ripgrep|Command-line tools|ripgrep|fast recursive search|||command_exists rg|install_release ripgrep|Command-line tools|'
  'fd|Command-line tools|fd|fast find, the fzf backend|||command_exists fd|install_release fd|Command-line tools|'
  'zoxide|Command-line tools|zoxide|smarter cd|||command_exists zoxide|install_release zoxide|Command-line tools|'
  'direnv|Command-line tools|direnv|loads .envrc on cd|||command_exists direnv|install_release direnv|Command-line tools|'
  'dust|Command-line tools|dust|du with a tree|||command_exists dust|install_release dust|Command-line tools|'
  'duf|Command-line tools|duf|df as a table|||command_exists duf|install_release duf|Command-line tools|'
  'yazi|Command-line tools|yazi|terminal file manager|||command_exists yazi|install_release yazi|Command-line tools|'
  'btop|Command-line tools|btop|resource monitor|||command_exists btop|install_release btop|Command-line tools|'
  'jq|Command-line tools|jq|Claude Code status line reads JSON|||command_exists jq|install_release jq|Command-line tools|'
  'lazygit|Command-line tools|lazygit|terminal UI for git|||command_exists lazygit|install_release lazygit|Command-line tools|'
  'glab|Command-line tools|glab|GitLab CLI|||command_exists glab|install_release glab|Command-line tools|'
  'fastfetch|Command-line tools|fastfetch|system summary, replaces neofetch|||command_exists fastfetch|install_release fastfetch|Command-line tools|'
  'gh|Command-line tools|gh|GitHub CLI|||command_exists gh|install_gh|Command-line tools|'
  'bw|Command-line tools|Bitwarden CLI|git credential helper for HTTPS remotes|||command_exists bw|install_bw|Command-line tools|'
  'uv|Python and editor tooling|uv|Python versions, projects and venvs|||command_exists uv|install_uv|Python|'
  'cmake|Build toolchain|CMake|build system generator|||command_exists cmake|install_cmake|Build toolchain|cmake'
  'ninja|Build toolchain|ninja|build system, used with CMake|||command_exists ninja|install_release ninja|Build toolchain|ninja'
  'meson|Build toolchain|Meson|build system, used for the niri builds|uv||command_exists meson|install_uv_tool meson Meson|Build toolchain|'
  'armgcc|Build toolchain|ARM GNU Toolchain|arm-none-eabi gcc and gdb|||command_exists arm-none-eabi-gcc|install_arm_gcc|Build toolchain|arm-gcc'
  'llvm|Build toolchain|LLVM tools|clangd, clang-format, clang-tidy and lld|||command_exists clangd|install_llvm_clang_tools\nllvm_libstdcxx|Build toolchain|llvm'
  'clang|Build toolchain|clang compiler|clang and clang++, C23 needs 19 or newer|||command_exists clang|install_clang_compiler\nensure_clang_libstdcxx|Build toolchain|clang'
  'rust|Build toolchain|Rust|rustup, stable|||[[ -x $HOME/.cargo/bin/rustc ]]|install_rust|Build toolchain|'
  'tree-sitter|Python and editor tooling|tree-sitter CLI|compiles parsers, built with cargo on older systems|rust@oldglibc||command_exists tree-sitter|install_tree_sitter_cli|Editor tooling|'
  'ruff|Python and editor tooling|Ruff|Python linter and formatter|uv||command_exists ruff|install_uv_tool ruff Ruff|Editor tooling|ruff'
  'basedpyright|Python and editor tooling|basedpyright|Python type checker|uv||command_exists basedpyright|install_uv_tool basedpyright basedpyright|Editor tooling|'
  'shellcheck|Python and editor tooling|shellcheck|shell linter, --verify runs it|uv||command_exists shellcheck|install_uv_tool shellcheck-py shellcheck|Editor tooling|'
  'stylua|Python and editor tooling|StyLua|Lua formatter|||command_exists stylua|install_release StyLua|Editor tooling|'
  'luals|Python and editor tooling|lua-language-server|Lua language server for Neovim|||command_exists lua-language-server|install_lua_language_server\nremove_mason|Editor tooling|'
  'omz|Base|Oh My Zsh|the zsh framework .zshrc loads||L|[[ -d $HOME/.oh-my-zsh ]]|install_omz|Shell and fonts|'
  'zshp|Base|Zsh plugins|Powerlevel10k, autosuggestions, fzf-tab and more|omz|L||install_omz_plugins|Shell and fonts|'
  'fonts|Base|Fonts|FiraCode Nerd Font and Maple Mono NL|||probe_fonts|install_fonts|Shell and fonts|'
  'kitty|Applications|Kitty|GPU terminal, set as the default terminal||O|[[ -x $HOME/.local/kitty.app/bin/kitty ]]|install_kitty|Applications|'
  'nvim|Applications|Neovim|pinned release, treesitter needs 0.12 or newer|tree-sitter,ripgrep|O|command_exists nvim|install_neovim|Applications|'
  'vscode|Applications|Visual Studio Code|Microsoft apt repo||O|command_exists code|install_vscode|Applications|'
  'claude|Applications|Claude Code|native installer, updates itself|jq|O|command_exists claude|install_claude|Applications|'
  'kicad|Applications|KiCad|from the official KiCad PPA, series set by kicad in versions||O|command_exists kicad|install_kicad|Applications|kicad'
  'mcuviewer|Applications|MCUViewer|closed source, installs the .deb you download||O|pkg_installed mcuviewer|install_mcuviewer|Applications|'
  'serial|Serial ports|Serial port access|dialout group, FTDI rule and the ports tool|||probe_serial|install_serial_access|Serial ports|'
  'ser2net|Serial ports|ser2net|newest build from source, for ports share|serial||[[ -x /usr/local/sbin/ser2net ]]|install_ser2net|Serial ports|'
  'epp|Power and memory|CPU power rule|AMD laptops only, follows the power profile|||[[ -e /etc/udev/rules.d/99-amd-epp.rules ]]|install_amd_epp|Power and memory|'
  'zram|Power and memory|zram swap|compressed swap in RAM|||pkg_installed zram-tools|install_zram|Power and memory|'
  'journal|Logs and firewall|Journal cap|system logs kept to 500M|||[[ -e /etc/systemd/journald.conf.d/50-max-size.conf ]]|install_journal_cap|Logs and firewall|'
  'ufw|Logs and firewall|Firewall|ufw, incoming blocked|||command_exists ufw|install_firewall|Logs and firewall|'
  'grub|Boot and login screen|GRUB theme|boot menu in the theme colours|||grub_theme_managed|install_grub_theme|Boot menu, splash and login screen|'
  'splash|Boot and login screen|Boot splash|Plymouth, carries on from the menu|||splash_managed|install_boot_splash|Boot menu, splash and login screen|'
  'loginbg|Boot and login screen|Login background|the wallpaper behind the login screen|||login_bg_managed|install_login_background|Boot menu, splash and login screen|'
  'niri|Desktop|niri session|niri, Waybar, fuzzel and swaylock built from source|uv,ninja,rust,kitty,jq,fonts|O|[[ -x $NIRI_BIN ]]|install_niri_desktop|niri desktop|niri'
)

COMP_IDS=()
declare -A C_STEP C_LABEL C_DETAIL C_NEEDS C_FLAGS C_PROBE C_RUN C_SECTION C_VKEY
declare -A SEL VER WHY ON NEEDS_NOW INST REPO_PIN
COMP_SELECTION_FILE="$HOME/.config/dotfiles/components"

# clang from /opt/llvm needs GCC's C++ headers too. With the clang part in the
# run, its own step installs them.
llvm_libstdcxx() { comp_on clang || ensure_clang_libstdcxx; }

comp_load() {
  local row id step label detail needs flags probe run sec vkey
  COMP_IDS=()
  for row in "${COMPONENTS[@]}"; do
    # A run is one command, or several joined by the two characters \n.
    IFS='|' read -r id step label detail needs flags probe run sec vkey <<<"$row"
    COMP_IDS+=("$id")
    C_STEP[$id]=$step; C_LABEL[$id]=$label; C_DETAIL[$id]=$detail; C_NEEDS[$id]=$needs
    C_FLAGS[$id]=$flags; C_PROBE[$id]=$probe; C_RUN[$id]=${run//\\n/;}; C_SECTION[$id]=$sec; C_VKEY[$id]=$vkey
  done
  # Slow lookups are made once here and not at every redraw of the menu.
  local n key old=false
  glibc_old && old=true
  for id in "${COMP_IDS[@]}"; do
    NEEDS_NOW[$id]=" "
    for n in ${C_NEEDS[$id]//,/ }; do
      if [[ "$n" == *@oldglibc ]]; then $old && NEEDS_NOW[$id]+="${n%@oldglibc} "; else NEEDS_NOW[$id]+="$n "; fi
    done
    key=${C_VKEY[$id]}
    if [[ -n "$key" ]]; then
      REPO_PIN[$key]=$(comp_repo_pin "$key")
      [[ -n "${VER[$id]:-}" ]] || VER[$id]=$(comp_current_pin "$id")
    fi
  done
}

probe_fonts()  { fc-list 2>/dev/null | grep -qi "FiraCode Nerd"; }
probe_serial() { getent group dialout | grep -qw "$USER"; }

comp_installed() {
  [[ -n "${C_PROBE[$1]}" ]] || return 1
  if [[ -z "${INST[$1]:-}" ]]; then eval "${C_PROBE[$1]}" &>/dev/null && INST[$1]=1 || INST[$1]=0; fi
  [[ "${INST[$1]}" == 1 ]]
}
comp_locked()    { [[ "${C_FLAGS[$1]}" == *L* ]]; }
comp_optional()  { [[ "${C_FLAGS[$1]}" == *O* ]]; }

# Whether glibc is too old for tree-sitter's prebuilt binary.
glibc_old() {
  local g; g=$(getconf GNU_LIBC_VERSION 2>/dev/null | grep -oP '\d+\.\d+')
  [[ -n "$g" ]] && version_lt "$g" 2.39
}

# Everything on by default: the whole setup, apart from the optional parts that
# aren't installed here.
comp_defaults() {
  local id
  for id in "${COMP_IDS[@]}"; do
    if comp_locked "$id"; then SEL[$id]=1
    elif comp_optional "$id"; then
      # KiCad whose files are gone still starts ticked, so the run repairs it.
      if comp_installed "$id" || { [[ "$id" == kicad ]] && pkg_installed kicad; }; then SEL[$id]=1; else SEL[$id]=0; fi
    else SEL[$id]=1; fi
  done
}

# A machine that ran --setup before this menu existed has no saved choice. It
# got the whole setup then, so that is what it keeps, with the optional parts as
# they are installed. Where a choice is saved, it is used, and a part added
# since then takes its default.
comp_load_saved() {
  local line id
  [[ -f "$COMP_SELECTION_FILE" ]] || return 0
  while IFS= read -r line; do
    line=${line%%#*}; line=${line// /}
    id=${line#[+-]}
    [[ -n "$id" && -n "${C_LABEL[$id]+x}" ]] || continue
    comp_locked "$id" && continue
    [[ "$line" == +* ]] && SEL[$id]=1 || SEL[$id]=0
  done < "$COMP_SELECTION_FILE"
}

comp_save() {
  local id
  mkdir -p "${COMP_SELECTION_FILE%/*}"
  {
    echo "# The parts install.sh --setup keeps up to date on this machine."
    echo "# + is on, - is off. Written by the install menu, safe to edit."
    for id in "${COMP_IDS[@]}"; do
      comp_locked "$id" || { [[ "${SEL[$id]}" == 1 ]] && echo "+$id" || echo "-$id"; }
    done
  } > "$COMP_SELECTION_FILE"
}

# --with, --without and --only take ids or labels in lowercase. Unknown ones
# stop the run, so a typo can't quietly leave something out.
comp_apply_list() {
  local val="$1" mode="$2" tok id found
  for tok in ${val//,/ }; do
    [[ "$tok" == none ]] && continue
    found=""
    for id in "${COMP_IDS[@]}"; do
      [[ "$tok" == "$id" || "$tok" == "${C_LABEL[$id],,}" ]] && { found=$id; break; }
    done
    [[ -n "$found" ]] || { echo -e "\n  ${RED}Unknown part:${RESET} $tok ${SUBTEXT}(./install.sh --components lists them)${RESET}\n"; return 1; }
    SEL[$found]=$mode
  done
}

# Turns the choice into ON (what runs) and WHY (what pulled a part in).
comp_close() {
  local id n changed=true
  ON=(); WHY=()
  for id in "${COMP_IDS[@]}"; do
    if comp_locked "$id" || [[ "${SEL[$id]}" == 1 ]]; then ON[$id]=1; fi
  done
  while $changed; do
    changed=false
    for id in "${COMP_IDS[@]}"; do
      [[ -n "${ON[$id]:-}" ]] || continue
      for n in ${NEEDS_NOW[$id]}; do
        [[ -z "${ON[$n]:-}" ]] && { ON[$n]=1; changed=true; }
      done
    done
  done
  # The first part in the run that needs a part is the one named as its reason.
  for id in "${COMP_IDS[@]}"; do
    [[ -n "${ON[$id]:-}" ]] && ! comp_locked "$id" || continue
    for n in "${COMP_IDS[@]}"; do
      [[ -n "${ON[$n]:-}" && "${NEEDS_NOW[$n]}" == *" $id "* ]] && { WHY[$id]=${C_LABEL[$n]}; break; }
    done
  done
  return 0
}

comp_on() { [[ -n "${ON[$1]:-}" ]]; }

# Whether part $1 is part of this run. Checks use it, so one part left out
# isn't reported as broken.
comp_wanted() {
  [[ ${#ON[@]} -gt 0 ]] || comp_choose false
  comp_on "$1"
}

# ── Version picks ──
# A part with a version key can be moved off its pin for this machine only. The
# pick is stored the way the versions file stores it, in
# ~/.config/dotfiles/versions (LLVM keeps its own file, as --llvm writes it).

# The pin the repo's versions file sets, or latest.
comp_repo_pin() {
  local v
  v=$(awk -F= -v k="$1" '{ sub(/#.*/, ""); gsub(/[[:space:]]/, "") } $1 == k { print $2; exit }' "$VERSIONS_FILE" 2>/dev/null)
  printf '%s' "${v:-latest}"
}

# The version in force on this machine now.
comp_current_pin() {
  local key="${C_VKEY[$1]}" v
  if [[ "$key" == llvm ]]; then v=$(llvm_pin); else v=$(tool_pin "$key"); fi
  printf '%s' "${v:-latest}"
}

comp_pick() { printf '%s' "${VER[$1]}"; }

# Whether $2 is a version the part with versions-file key $1 can install.
# latest is left out for clang, where no pin means /opt/llvm's own clang.
comp_version_ok() {
  local key="$1" v="$2"
  if [[ "$v" == latest ]]; then [[ "$key" != clang ]]; return; fi
  case "$key" in
    llvm)    [[ "$v" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] ;;
    kicad)   [[ "$v" =~ ^[0-9]+(\.[0-9]+)?$ ]] ;;
    clang)   [[ "$v" =~ ^[0-9]+$ ]] ;;
    arm-gcc) [[ "$v" =~ ^[0-9]+\.[0-9]+\.rel[0-9]+$ ]] ;;
    niri)    [[ "$v" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] ;;
    *)       [[ "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] ;;
  esac
}

# Writes (or drops) the local override for versions-file key $1.
version_override_set() {
  local key="$1" value="$2" tmp
  mkdir -p "${VERSIONS_LOCAL%/*}"
  tmp=$(mktemp -p "$SCRIPT_TMPDIR")
  [[ -f "$VERSIONS_LOCAL" ]] && awk -F= -v k="$key" '{ t=$0; sub(/#.*/, "", t); gsub(/[[:space:]]/, "", t); split(t, a, "="); if (a[1] != k) print }' "$VERSIONS_LOCAL" > "$tmp"
  [[ -n "$value" ]] && echo "$key=$value" >> "$tmp"
  cat "$tmp" > "$VERSIONS_LOCAL"
  rm -f "$tmp"
}

# Stores each pick that differs from what is in force. A pick equal to the
# repo's pin drops the override, so the machine follows the repo again.
comp_apply_versions() {
  local id key pick repo
  for id in "${COMP_IDS[@]}"; do
    key=${C_VKEY[$id]}; [[ -n "$key" && -n "${VER[$id]:-}" ]] || continue
    comp_on "$id" || continue
    pick=${VER[$id]}; repo=$(comp_repo_pin "$key")
    [[ "$pick" == "$(comp_current_pin "$id")" ]] && continue
    if [[ "$key" == llvm ]]; then
      if [[ "$pick" == "$repo" ]]; then rm -f "$LLVM_PIN_FILE"
      elif [[ "$pick" == latest || "$pick" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        mkdir -p "${LLVM_PIN_FILE%/*}"; printf '%s\n' "$pick" > "$LLVM_PIN_FILE"
      else
        local want; run_spin_capture "resolving LLVM $pick..." want llvm_resolve_version "$pick"
        if [[ "$want" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
          mkdir -p "${LLVM_PIN_FILE%/*}"; printf '%s\n' "$want" > "$LLVM_PIN_FILE"
          pick=$want
        else
          log_error "LLVM" "could not resolve '$pick', the pin stays"; continue
        fi
      fi
    elif [[ "$pick" == "$repo" ]]; then version_override_set "$key" ""
    else version_override_set "$key" "$pick"; fi
    if [[ "$pick" == "$repo" ]]; then log_ok "${C_LABEL[$id]} back on the pin, $pick"
    else log_ok "${C_LABEL[$id]} version → $pick (this machine only)"; fi
  done
}

# ── The menu ──
MENU_ACTIVE=false
menu_enter() {
  MENU_ACTIVE=true
  tput smcup 2>/dev/null; tput civis 2>/dev/null; stty -echo 2>/dev/null
}
menu_leave() {
  [[ "$MENU_ACTIVE" == true ]] || return 0
  MENU_ACTIVE=false
  tput cnorm 2>/dev/null; tput rmcup 2>/dev/null; stty sane 2>/dev/null
  return 0
}

# Sets MENU_KEY to up, down, left, right, space, enter, quit, all, none, ver,
# edit or other.
menu_key() {
  local k rest
  IFS= read -rsn1 k || { MENU_KEY=quit; return; }
  case "$k" in
    $'\e')
      # The rest of an arrow key can lag on a slow link, a bare Esc does nothing.
      IFS= read -rsn2 -t 0.3 rest
      case "$rest" in
        '[A') MENU_KEY=up ;; '[B') MENU_KEY=down ;; '[C') MENU_KEY=right ;; '[D') MENU_KEY=left ;;
        *) MENU_KEY=other ;;
      esac ;;
    ' ') MENU_KEY=space ;;
    '')  MENU_KEY=enter ;;
    q|Q) MENU_KEY=quit ;;
    a)   MENU_KEY=all ;;
    n)   MENU_KEY=none ;;
    v)   MENU_KEY=ver ;;
    e)   MENU_KEY=edit ;;
    j)   MENU_KEY=down ;; k) MENU_KEY=up ;; h) MENU_KEY=left ;; l) MENU_KEY=right ;;
    *)   MENU_KEY=other ;;
  esac
}

# The ids of step $1 in menu order.
comp_step_ids() {
  local id
  for id in "${COMP_IDS[@]}"; do [[ "${C_STEP[$id]}" == "$1" ]] && echo "$id"; done
}

# Pads or cuts $1 to $2 columns.
fit() {
  local s="$1" w=$2
  (( w < 1 )) && return 0
  (( ${#s} > w )) && s="${s:0:w-1}…"
  printf '%s%*s' "$s" $(( w - ${#s} )) ''
}

# The version of part $1 that is installed now, for the menu. Empty when it
# isn't installed or has no version to show. Read once, then kept, because some
# programs are slow to start.
declare -A HAVE
comp_have_compute() {
  local id="$1" out="" cmd=""
  if comp_installed "$id"; then
    case "$id" in
      kicad|mcuviewer) out=$(dpkg-query -W -f='${Version}' "$id" 2>/dev/null) ;;
      cmake|ninja|uv|ruff) out=$(tool_installed_version "$id") ;;
      clang)   cmd="clang --version" ;;
      armgcc)  out=$(tool_installed_version arm-gcc) ;;
      llvm)    out=$(llvm_installed_version) ;;
      niri)    out=$(niri_installed_version niri) ;;
      ser2net) out=$(ser2net_installed_version) ;;
      rust)    cmd="$HOME/.cargo/bin/rustc --version" ;;
      kitty)   cmd="$HOME/.local/kitty.app/bin/kitty --version" ;;
      vscode)  cmd="code --version" ;;
      ripgrep) cmd="rg --version" ;;
      difftastic) cmd="difft --version" ;;
      luals)   cmd="lua-language-server --version" ;;
      direnv)  cmd="direnv version" ;;
      bat|delta|fzf|eza|fd|zoxide|dust|duf|yazi|btop|jq|lazygit|glab|gh|bw|fastfetch|meson|nvim|claude|tree-sitter|basedpyright|shellcheck|stylua)
               cmd="$id --version" ;;
    esac
    # shellcheck disable=SC2086  # a command and its one flag
    [[ -n "$cmd" ]] && out=$(timeout 5 $cmd 2>/dev/null | head -3)
    out=$(grep -oP '\d+\.\d+(\.\d+)?(\.rel\d+)?' <<<"$out" | head -1)
  fi
  printf '%s' "$out"
}

# The menu reads every part's version before it opens, all at once, so no step
# waits on a slow program. This is done before the terminal is set up for the
# menu because some programs (Node and Bun ones) put the terminal back as they
# found it when they exit, which would undo the menu's settings.
comp_have_prefetch() {
  local id
  printf '  %bReading installed versions...%b' "$SUBTEXT" "$RESET"
  for id in "${COMP_IDS[@]}"; do
    ( comp_have_compute "$id" > "$SCRIPT_TMPDIR/have.$id.tmp" && mv "$SCRIPT_TMPDIR/have.$id.tmp" "$SCRIPT_TMPDIR/have.$id" ) </dev/null &>/dev/null &
  done
  wait
}

comp_have() {
  local id="$1"
  if [[ -z "${HAVE[$id]+x}" ]]; then
    if [[ -f "$SCRIPT_TMPDIR/have.$id" ]]; then HAVE[$id]=$(<"$SCRIPT_TMPDIR/have.$id")
    else HAVE[$id]=$(comp_have_compute "$id"); fi
  fi
  printf '%s' "${HAVE[$id]}"
}

# One row of a step, on one line.
menu_row() {
  local id="$1" cur="$2" mark color status="" scolor chip="" lead=' '
  local on=${ON[$id]:-} held=""
  [[ -n "$on" ]] && ! comp_locked "$id" && held=${WHY[$id]:-}
  if comp_locked "$id"; then mark='[■]'; color=$MAUVE; status=required; scolor=$MAUVE
  elif [[ -n "$held" ]]; then mark='[■]'; color=$YELLOW; status="needed by $held"; scolor=$YELLOW
  elif [[ -n "$on" ]]; then mark='[x]'; color=$GREEN; scolor=$SUBTEXT
  else mark='[ ]'; color=$SUBTEXT; scolor=$SUBTEXT; fi
  if [[ -z "$status" ]]; then
    if comp_installed "$id"; then status=installed
    elif [[ "$id" == kicad ]] && pkg_installed kicad; then status="files missing"; scolor=$YELLOW
    else status=new; fi
  fi
  if [[ -n "${C_VKEY[$id]}" ]]; then
    local pick repo; pick=${VER[$id]}; repo=${REPO_PIN[${C_VKEY[$id]}]}
    chip="‹ $pick"; [[ "$pick" == "$repo" && "$repo" != latest ]] && chip+=" pinned"; chip+=" ›"
  fi
  [[ "$id" == "$cur" ]] && lead='❯'
  # The version column is there only on a step that has a version to pick. The
  # description has the room that is left. Where there is none, the line under
  # the list shows the description of the row the cursor is on.
  local dw=$(( MENU_COLS - 62 - MENU_CHIPW - 3 )) showhave=true
  (( dw < 24 )) && dw=0
  (( MENU_COLS < 64 + MENU_CHIPW )) && showhave=false
  MENU_DETAIL_COL=$(( dw > 0 ))
  printf ' %b%s%b %b%s%b %b%s%b ' "$MAUVE" "$lead" "$RESET" "$color" "$mark" "$RESET" \
    "$TEXT$BOLD" "$(fit "${C_LABEL[$id]}" 20)" "$RESET"
  (( dw > 0 )) && printf '%b%s%b ' "$SUBTEXT" "$(fit "${C_DETAIL[$id]}" "$dw")" "$RESET"
  $showhave && printf '%b%s%b ' "$TEXT" "$(fit "$(comp_have "$id")" 11)" "$RESET"
  (( MENU_CHIPW > 0 )) && printf '%b%s%b ' "$YELLOW" "$(fit "$chip" $((MENU_CHIPW - 1)))" "$RESET"
  printf '%b%s%b\n' "$scolor" "$(fit "$status" 22)" "$RESET"
}

menu_draw() {
  local step="$1" idx="$2" cur="$3" total=${#COMP_STEPS[@]} i n=0 id ids=()
  MENU_COLS=$(tput cols 2>/dev/null || echo 100); (( MENU_COLS < 90 )) && MENU_COLS=90
  local lines; lines=$(tput lines 2>/dev/null || echo 30)
  printf '\033[H\033[2J'
  banner
  printf '\n  '
  for ((i = 0; i <= total; i++)); do
    if (( i == idx )); then printf '%b━━━%b ' "$MAUVE" "$RESET"; elif (( i < idx )); then printf '%b━━━%b ' "$SUBTEXT" "$RESET"; else printf '%b───%b ' '\033[2m' "$RESET"; fi
  done
  if (( idx == total )); then
    printf '\n\n  %bStep %d of %d%b  %b%bReview%b\n\n' "$SUBTEXT" $((idx + 1)) $((total + 1)) "$RESET" "$BLUE" "$BOLD" "$RESET"
    return
  fi
  printf '\n\n  %bStep %d of %d%b  %b%b%s%b  %b%s%b\n\n' "$SUBTEXT" $((idx + 1)) $((total + 1)) "$RESET" "$BLUE" "$BOLD" "$step" "$RESET" "$SUBTEXT" "${MENU_BLURB[$idx]}" "$RESET"
  mapfile -t ids < <(comp_step_ids "$step")
  MENU_CHIPW=0
  for id in "${ids[@]}"; do [[ -n "${C_VKEY[$id]}" ]] && MENU_CHIPW=24; done
  # a step taller than the window scrolls so the cursor row stays in view
  local room=$(( lines - 12 )) first=0
  (( room < 5 )) && room=5
  for i in "${!ids[@]}"; do [[ "${ids[$i]}" == "$cur" ]] && first=$(( i - room + 1 )); done
  (( first < 0 )) && first=0
  for ((i = first; i < ${#ids[@]} && n < room; i++, n++)); do menu_row "${ids[$i]}" "$cur"; done
  (( first + room < ${#ids[@]} )) && printf '   %b… %d more below%b\n' "$SUBTEXT" $(( ${#ids[@]} - first - room )) "$RESET"
  # With no description column, say what the part under the cursor is.
  (( MENU_DETAIL_COL )) || printf '\n   %b%s%b\n' "$SUBTEXT" "${C_DETAIL[$cur]}" "$RESET"
}

MENU_BLURB=(
  "The dotfiles need these, so they are always installed."
  "The shell and git configs call the required ones."
  "For C, C++ and bare-metal Arm builds."
  "uv comes in with any Python tool."
  "Optional. Installed ones are ticked and stay up to date."
  "For USB-serial adapters."
  "Laptop tweaks."
  "System hygiene."
  "Themed to match. Changes system files."
  "Optional. The niri session takes about 15 minutes to build."
)

menu_review() {
  local id n=0 count=${#ON[@]} k=3 w lines cols
  lines=$(tput lines 2>/dev/null || echo 30); cols=$(tput cols 2>/dev/null || echo 100)
  # More columns when the list would run off a short window.
  while (( (count + k - 1) / k > lines - 14 && k < 6 )); do k=$((k + 1)); done
  w=$(( (cols - 4) / k ))
  # Narrow cells keep the name and drop the note.
  local lw=18 nw
  (( w < 26 )) && lw=$(( w - 4 ))
  nw=$(( w - lw - 5 )); (( nw < 6 )) && nw=0
  printf '  %b%d parts will be installed or kept up to date.%b A + marks one pulled in by another.\n' "$TEXT" "$count" "$RESET"
  printf '  %bUnticking a part never uninstalls it. Version picks off the pin stay on this machine only.%b\n\n' "$SUBTEXT" "$RESET"
  for id in "${COMP_IDS[@]}"; do
    comp_on "$id" || continue
    local mark='✓' color=$GREEN note=""
    comp_locked "$id" && { mark='■'; color=$MAUVE; }
    [[ -n "${WHY[$id]:-}" ]] && { mark='+'; color=$YELLOW; note=" needed by ${WHY[$id]}"; }
    [[ -n "${C_VKEY[$id]}" ]] && note=" ${VER[$id]}$note"
    printf '  %b%s%b %s%b%s%b' "$color" "$mark" "$TEXT" "$(fit "${C_LABEL[$id]}" "$lw")" "$SUBTEXT" "$(fit "$note" "$nw")" "$RESET"
    (( ++n % k == 0 )) && printf '\n'
  done
  (( n % k )) && printf '\n'
}

# --niri, --kicad and --ser2net install one part on their own. Where a choice
# is saved they tick it in it, so the next --setup keeps that part current.
comp_remember() {
  [[ -f "$COMP_SELECTION_FILE" ]] || return 0
  comp_load; comp_defaults; comp_load_saved
  SEL[$1]=1
  comp_save
}

# Runs the menu. Returns 1 when the person quits without installing.
menu_run() {
  local idx=0 total=${#COMP_STEPS[@]} step ids cur pos=0 key
  comp_have_prefetch
  menu_enter
  comp_close
  while :; do
    comp_close
    if (( idx < total )); then
      step=${COMP_STEPS[$idx]}
      mapfile -t ids < <(comp_step_ids "$step")
      (( pos >= ${#ids[@]} )) && pos=$(( ${#ids[@]} - 1 ))
      cur=${ids[$pos]}
      menu_draw "$step" "$idx" "$cur"
    else
      menu_draw "" "$idx" ""
      menu_review
    fi
    printf '\n  %b↑ ↓ move   Space ticks   v next version   e type a version   ← → step   q quit%b' "$SUBTEXT" "$RESET"
    if (( idx == total )); then printf '\n  %bEnter installs, ← goes back%b' "$SUBTEXT" "$RESET"; fi
    menu_key
    case "$MENU_KEY" in
      quit) menu_leave; return 1 ;;
      up)   (( idx < total && pos > 0 )) && pos=$((pos - 1)) ;;
      down) (( idx < total && pos < ${#ids[@]} - 1 )) && pos=$((pos + 1)) ;;
      left) (( idx > 0 )) && { idx=$((idx - 1)); pos=0; } ;;
      right|enter)
        if (( idx == total )); then [[ "$MENU_KEY" == enter ]] && { menu_leave; return 0; }
        else idx=$((idx + 1)); pos=0; fi ;;
      space)
        (( idx < total )) && ! comp_locked "$cur" && [[ -z "${WHY[$cur]:-}" ]] && SEL[$cur]=$(( 1 - ${SEL[$cur]:-0} )) ;;
      all|none)
        if (( idx < total )); then
          local x v=1; [[ "$MENU_KEY" == none ]] && v=0
          for x in "${ids[@]}"; do comp_locked "$x" || SEL[$x]=$v; done
        fi ;;
      ver)
        if (( idx < total )) && [[ -n "${C_VKEY[$cur]}" ]]; then
          local repo pick; repo=${REPO_PIN[${C_VKEY[$cur]}]}; pick=${VER[$cur]}
          if [[ "$pick" == "$repo" && "$repo" != latest ]]; then
            comp_version_ok "${C_VKEY[$cur]}" latest && VER[$cur]=latest
          else
            VER[$cur]=$repo
          fi
        fi ;;
      edit)
        if (( idx < total )) && [[ -n "${C_VKEY[$cur]}" ]]; then
          local typed
          tput cnorm 2>/dev/null; stty sane 2>/dev/null
          printf '\n\n  %b%s version (latest, 19, 19.1.7 ...), Enter keeps it: %b' "$TEXT" "${C_LABEL[$cur]}" "$RESET"
          IFS= read -r typed
          stty -echo 2>/dev/null; tput civis 2>/dev/null
          if [[ -z "$typed" ]]; then :
          elif comp_version_ok "${C_VKEY[$cur]}" "$typed"; then VER[$cur]=$typed
          else printf '  %b%s does not take that version.%b' "$YELLOW" "${C_LABEL[$cur]}" "$RESET"; sleep 1.5; fi
        fi ;;
    esac
  done
}

# The command that would repeat this run without the menu.
comp_resolved_command() {
  local id on="" 
  for id in "${COMP_IDS[@]}"; do
    comp_locked "$id" && continue
    [[ "${SEL[$id]}" == 1 ]] && on+="${on:+,}$id"
  done
  local pins="" key
  for id in "${COMP_IDS[@]}"; do
    key=${C_VKEY[$id]}
    [[ -n "$key" ]] && comp_on "$id" && [[ "${VER[$id]}" != "${REPO_PIN[$key]}" ]] && pins+=" --pin $key=${VER[$id]}"
  done
  echo "./install.sh --setup --only ${on:-none}$pins"
}

comp_print_plan() {
  local id last="" ver
  echo -e "  ${SUBTEXT}Order the run follows. Nothing is installed in a dry run.${RESET}"
  for id in "${COMP_IDS[@]}"; do
    comp_on "$id" || continue
    [[ -n "${C_RUN[$id]}" ]] || continue
    [[ "${C_SECTION[$id]}" != "$last" ]] && { last=${C_SECTION[$id]}; section "$last"; }
    ver=""; [[ -n "${C_VKEY[$id]}" ]] && ver=" $(comp_pick "$id")"
    log_skip "${C_LABEL[$id]}$ver${WHY[$id]:+ (needed by ${WHY[$id]})}"
  done
}

# --pin key=version sets this machine's version for the part with that
# versions-file key.
comp_apply_pins() {
  local pin key v id found
  for pin in "${OPT_PINS[@]}"; do
    key=${pin%%=*}; v=${pin#*=}; found=""
    for id in "${COMP_IDS[@]}"; do
      [[ -n "${C_VKEY[$id]}" && "${C_VKEY[$id]}" == "$key" ]] || continue
      comp_version_ok "$key" "$v" || { echo -e "\n  ${RED}Not a version $key takes:${RESET} $v\n"; return 1; }
      VER[$id]=$v; found=$id
    done
    [[ -n "$found" ]] || { echo -e "\n  ${RED}No part has a version key named${RESET} $key ${SUBTEXT}(${RESET}cmake, ninja, arm-gcc, llvm, clang, ruff, kicad, niri${SUBTEXT})${RESET}\n"; return 1; }
  done
  return 0
}

# Picks the parts for --setup and the menu: this machine's saved choice, else
# the defaults, then --with, --without and --only. $1 is true for the menu.
comp_choose() {
  local interactive="$1"
  comp_load
  comp_defaults
  comp_load_saved
  if [[ -n "$OPT_ONLY" ]]; then
    local id; for id in "${COMP_IDS[@]}"; do SEL[$id]=0; done
    comp_apply_list "$OPT_ONLY" 1 || return 1
  fi
  [[ -n "$OPT_WITH" ]]    && { comp_apply_list "$OPT_WITH" 1 || return 1; }
  [[ -n "$OPT_WITHOUT" ]] && { comp_apply_list "$OPT_WITHOUT" 0 || return 1; }
  comp_apply_pins || return 1
  if [[ "$interactive" == true ]]; then menu_run || return 2; fi
  comp_close
  return 0
}

# ── KiCad ──
# From KiCad's own PPA, one per series (kicad-10.0-releases and so on). The pin
# in the versions file is a series. "latest" is the newest series the PPA has
# for this release. Another series' list is removed first, so a move between
# series is a change of PPA and then a normal upgrade.
kicad_latest_series() {
  local codename series best="" n
  codename=$(. /etc/os-release && echo "$VERSION_CODENAME")
  for n in 12 11 10 9 8; do
    series="$n.0"
    if curl -fsI "https://ppa.launchpadcontent.net/kicad/kicad-$series-releases/ubuntu/dists/$codename/Release" &>/dev/null; then best=$series; break; fi
  done
  printf '%s' "$best"
}

install_kicad() {
  local pin series have list want_list
  pin=$(tool_pin kicad)
  if [[ -z "$pin" ]]; then
    run_spin_capture "checking the newest KiCad series..." series kicad_latest_series
    [[ -n "$series" ]] || { log_error "KiCad" "could not find a KiCad series — network down? re-run once it is back"; return; }
  else
    series=${pin%%.*}.0
  fi
  have=$(dpkg-query -W -f='${Version}' kicad 2>/dev/null | grep -oP '^\d+')
  command_exists add-apt-repository || run_spin "installing add-apt-repository..." apt_get install -y software-properties-common
  # add-apt-repository writes the PPA's dots as underscores in the file name.
  want_list="kicad-ubuntu-kicad-${series//./_}-releases"
  for list in /etc/apt/sources.list.d/kicad-ubuntu-kicad-*-releases-*; do
    [[ -e "$list" && "$list" != *"$want_list"* ]] && sudo rm -f "$list" && log_ok "removed the ${list##*/} source (another KiCad series)"
  done
  if ! compgen -G "/etc/apt/sources.list.d/$want_list-*" >/dev/null; then
    run_spin "adding the KiCad $series PPA..." sudo env DEBIAN_FRONTEND=noninteractive add-apt-repository -y "ppa:kicad/kicad-$series-releases" \
      && log_ok "KiCad $series PPA" || { log_error "KiCad" "could not add ppa:kicad/kicad-$series-releases"; return; }
  else
    log_skip "KiCad $series PPA"
  fi
  run_spin "fetching package lists..." apt_get update -qq
  if [[ -n "$have" && "$have" -gt "${series%%.*}" ]]; then
    log_warn "KiCad $have is installed and the pin is $series — apt can't move it down, remove it first to switch"
    return
  fi
  # The libraries and footprints come as separate packages. Each installed one
  # moves to the new series with kicad, or the program would find old data.
  local -a pkgs broken=(); local p
  mapfile -t pkgs < <(dpkg-query -W -f='${binary:Package} ${db:Status-Status}\n' 'kicad*' 2>/dev/null | awk '$2 == "installed" {print $1}')
  run_spin "installing KiCad $series..." apt_get install -y kicad \
    && run_spin "upgrading the KiCad libraries..." apt_get install -y --only-upgrade "${pkgs[@]}" \
    && log_ok "KiCad $(dpkg-query -W -f='${Version}' kicad 2>/dev/null | grep -oP '^\d+\.\d+\.\d+')" \
    || { log_error "KiCad" "apt install failed"; return; }
  # A package apt thinks is installed can have lost its files (the kicad program
  # and its launchers, say). A newer version put them back above, and the same
  # version needs a reinstall.
  for p in kicad "${pkgs[@]}"; do dpkg -V "$p" 2>/dev/null | grep -q '^missing' && broken+=("$p"); done
  (( ${#broken[@]} )) || return 0
  run_spin "putting back the files of ${broken[*]}..." apt_get install -y --reinstall "${broken[@]}" \
    && log_ok "KiCad files restored" \
    || log_error "KiCad" "files are missing from ${broken[*]} and a reinstall failed"
}

# MCUViewer (github.com/klonyyy/MCUViewer) went closed source, its GitHub
# releases carry no files and its downloads sit on mcuviewer.com under an EULA
# with no direct link. So this installs the .deb you downloaded there, the
# newest MCUViewer-*.deb in ~/Downloads, and never moves an installed copy to
# an older one. It needs gdb 12.1 or newer, which Ubuntu 22.04 and later have.
install_mcuviewer() {
  local deb have want
  deb=$(ls -1t "$HOME"/Downloads/MCUViewer-*.deb 2>/dev/null | head -1)
  have=$(dpkg-query -W -f='${Version}' mcuviewer 2>/dev/null)
  if [[ -z "$deb" ]]; then
    if [[ -n "$have" ]]; then log_skip "MCUViewer $have (no newer .deb in ~/Downloads)"
    else log_warn "MCUViewer isn't installed. Download its .deb from https://mcuviewer.com/#downloads into ~/Downloads and run ./install.sh --mcuviewer"
    fi
    return
  fi
  want=$(grep -oP '\d+\.\d+\.\d+' <<<"${deb##*/}" | head -1)
  if [[ -n "$have" ]] && ! dpkg --compare-versions "$want" gt "$have"; then
    log_skip "MCUViewer $have (${deb##*/} is not newer)"; return
  fi
  command_exists gdb || run_spin "installing gdb..." apt_get install -y gdb
  run_spin "installing ${deb##*/}..." apt_get install -y "$deb" \
    && log_ok "MCUViewer $(dpkg-query -W -f='${Version}' mcuviewer 2>/dev/null)" \
    || log_error "MCUViewer" "could not install $deb"
}

cmd_mcuviewer() {
  banner
  comp_remember mcuviewer
  section "MCUViewer"
  # sudo -n first: with a NOPASSWD rule, sudo -v can still insist on a password.
  sudo -n true 2>/dev/null || sudo -v || { log_error "sudo" "authentication failed — cannot continue"; return 1; }
  install_mcuviewer
}

cmd_kicad() {
  banner
  comp_remember kicad
  section "KiCad"
  # sudo -n first: with a NOPASSWD rule, sudo -v can still insist on a password.
  sudo -n true 2>/dev/null || sudo -v || { log_error "sudo" "authentication failed — cannot continue"; return 1; }
  install_kicad
}

# ./install.sh --components, the ids --with, --without and --only take.
cmd_components() {
  local step id flags
  comp_load
  comp_defaults
  comp_load_saved
  echo
  for step in "${COMP_STEPS[@]}"; do
    echo -e "  ${BLUE}${BOLD}${step}${RESET}"
    for id in $(comp_step_ids "$step"); do
      flags=""
      comp_locked "$id" && flags=" ${MAUVE}always${RESET}"
      comp_optional "$id" && flags=" ${YELLOW}optional${RESET}"
      printf '    %b%-14s%b %s%b\n' "$TEXT" "$id" "$SUBTEXT" "${C_LABEL[$id]}" "$flags"
    done
  done
  echo
}

# --setup installs the parts in COMPONENTS that are chosen. In the menu (plain
# ./install.sh) the person chooses. Otherwise this machine's saved choice
# applies, or the defaults when there is none, then --with, --without and --only.
cmd_setup() {
  local interactive="${1:-false}" rc niri_new=false id last=""
  echo
  banner

  comp_choose "$interactive"; rc=$?
  (( rc == 2 )) && { echo -e "\r\033[K  ${SUBTEXT}Nothing installed.${RESET}"; echo; return 0; }
  (( rc == 0 )) || { FAIL_COUNT=$((FAIL_COUNT + 1)); return 1; }

  echo
  echo -e "\r\033[K  ${SUBTEXT}$(comp_resolved_command)${RESET}"
  if [[ "$DRY_RUN" == true ]]; then
    comp_print_plan
    echo
    return 0
  fi
  comp_on niri && [[ ! -x "$NIRI_BIN" ]] && niri_new=true
  if [[ "$interactive" == true || -n "$OPT_ONLY$OPT_WITH$OPT_WITHOUT" ]]; then comp_save; fi

  # Everything after this needs sudo, so without it there is nothing to continue
  # into: each later step would fail in turn and bury the one real cause.
  install_apt_packages || {
    echo
    echo -e "\r\033[K  ${RED}${BOLD}Stopped.${RESET} ${SUBTEXT}sudo is needed; run ./install.sh --setup from a terminal.${RESET}"
    echo
    exit 1
  }
  comp_apply_versions

  # One header per group, the parts beneath it, and only for groups that have
  # a part in this run. The order is the catalogue's and it is load-bearing.
  for id in "${COMP_IDS[@]}"; do
    comp_on "$id" && [[ -n "${C_RUN[$id]}" ]] || continue
    [[ "${C_SECTION[$id]}" != "$last" ]] && { last=${C_SECTION[$id]}; section "$last"; }
    eval "${C_RUN[$id]}"
  done

  # Nothing past this point needs sudo — stop refreshing the credential so the
  # background loop can't contend with the interactive [y/N] prompts below for
  # the controlling terminal.
  if [[ -n "$SUDO_KEEPALIVE_PID" ]]; then
    kill "$SUDO_KEEPALIVE_PID" 2>/dev/null
    wait "$SUDO_KEEPALIVE_PID" 2>/dev/null
  fi

  section "Dotfile symlinks"
  local section_l src dst
  for entry in "${LINKS[@]}"; do
    link_parts "$entry" section_l src dst
    make_link "$src" "$dst"
  done
  merge_claude_settings
  fix_ssh_modes
  ensure_login_path

  configure_theme
  configure_identity
  comp_on kitty && set_default_terminal
  set_default_shell

  # Last, so it validates the finished system rather than a half-built one.
  verify_install

  echo
  if (( FAIL_COUNT > 0 )); then
    echo -e "\r\033[K  ${RED}${BOLD}Done with ${FAIL_COUNT} error(s).${RESET} ${SUBTEXT}See the ✗ lines above; re-run ./install.sh --setup to retry.${RESET}"
  elif [[ "$NEED_RESTART" == true ]]; then
    echo -e "\r\033[K  ${MAUVE}${BOLD}Done!${RESET} ${YELLOW}Log out and back in, then open Kitty: the new login shell (Zsh) and group memberships start with the next session.${RESET}"
  else
    echo -e "\r\033[K  ${MAUVE}${BOLD}Done!${RESET} ${TEXT}Everything is set up.${RESET}"
  fi
  if [[ $niri_new == true && -x "$NIRI_BIN" ]]; then
    echo -e "\r\033[K  ${TEXT}For niri: log out, pick it from the gear on the login screen. Super+Shift+/ lists the keys.${RESET}"
  fi
  echo
}

# Same checks --setup ends with, on their own, so the system can be re-checked
# without sitting through a full run (nothing here needs sudo either).
cmd_verify() {
  echo
  banner

  verify_install

  echo
  if (( FAIL_COUNT > 0 )); then
    echo -e "\r\033[K  ${RED}${BOLD}${FAIL_COUNT} check(s) failed.${RESET} ${SUBTEXT}See the ✗ lines above.${RESET}"
  else
    echo -e "\r\033[K  ${MAUVE}${BOLD}All good!${RESET} ${TEXT}Everything checks out.${RESET}"
  fi
  echo
}

# The interactive steps --setup ends with, each runnable on its own so changing
# the theme or the git profile doesn't mean sitting through a full bootstrap.
cmd_theme() {
  echo
  banner

  configure_theme

  echo
  echo -e "\r\033[K  ${MAUVE}${BOLD}Done!${RESET} ${TEXT}Open a new terminal (or run exec zsh) to pick up the prompt and shell colors.${RESET}"
  echo
}

cmd_login_bg() {
  echo
  banner
  section "Login screen background"
  install_login_background
  echo
}

cmd_identity() {
  echo
  banner

  configure_identity

  echo
  echo -e "\r\033[K  ${MAUVE}${BOLD}Done!${RESET} ${TEXT}Open a new terminal (or run exec zsh) to load the profile.${RESET}"
  echo
}

cmd_link() {
  echo
  banner

  local section_l src dst last_section=""
  for entry in "${LINKS[@]}"; do
    link_parts "$entry" section_l src dst
    if [[ "$section_l" != "$last_section" ]]; then
      section "$section_l"
      last_section="$section_l"
    fi
    make_link "$src" "$dst"
  done
  merge_claude_settings
  fix_ssh_modes
  ensure_login_path

  configure_theme

  echo
  echo -e "\r\033[K  ${MAUVE}${BOLD}Done!${RESET} ${TEXT}Restart your shell to apply changes.${RESET}"
  echo
}

cmd_clean() {
  echo
  banner

  section "Removing symlinks"
  local section_l src dst
  for entry in "${LINKS[@]}" "${NIRI_LINKS[@]}"; do
    link_parts "$entry" section_l src dst
    remove_link "$src" "$dst"
  done

  # Per-machine theme pointers (created by configure_theme, not in LINKS)
  local pointers=(
    "$HOME/.config/kitty/current-theme.conf:$DOTFILES/.config/kitty/"
    "$HOME/.config/bat/config:$DOTFILES/.config/bat/"
    "$HOME/.config/fzf/active.sh:$DOTFILES/.config/fzf/"
    "$HOME/.config/eza/theme.yml:$DOTFILES/.config/eza/"
    "$HOME/.config/btop/themes/active.theme:$DOTFILES/.config/btop/themes/"
    "$HOME/.config/zsh-syntax-highlighting/active.zsh:$DOTFILES/.config/zsh-syntax-highlighting/"
    "$HOME/.config/lazygit/active-theme.yml:$DOTFILES/.config/lazygit/"
    "$HOME/.config/p10k/active.zsh:$DOTFILES/.config/p10k/"
    "$HOME/.config/yazi/theme.toml:$DOTFILES/.config/yazi/"
    "$HOME/.config/niri/theme.kdl:$DOTFILES/.config/niri/"
    "$HOME/.config/waybar/theme.css:$DOTFILES/.config/waybar/"
    "$HOME/.config/waybar/theme.jsonc:$DOTFILES/.config/waybar/"
    "$HOME/.config/fuzzel/fuzzel.ini:$DOTFILES/.config/fuzzel/"
    "$HOME/.config/mako/config:$DOTFILES/.config/mako/"
    "$HOME/.config/swaylock/config:$DOTFILES/.config/swaylock/"
    "$HOME/.config/gtk-3.0/colors.css:$DOTFILES/.config/gtk-3.0/"
    "$HOME/.config/gtk-3.0/gtk.css:$DOTFILES/.config/gtk-3.0/"
    "$HOME/.config/niri/wallpaper:$DOTFILES/.config/niri/wallpapers/"
    "$HOME/.config/niri/wallpaper:${XDG_DATA_HOME:-$HOME/.local/share}/wallpapers/"
    "$HOME/.config/niri/wallpaper.svg:$DOTFILES/.config/niri/wallpapers/"
  )
  for entry in "${pointers[@]}"; do
    local link="${entry%%:*}" prefix="${entry#*:}"
    if [[ -L "$link" && "$(readlink "$link")" == "$prefix"* ]]; then
      rm "$link" && log_unlinked "${link#"$HOME/"}"
    fi
  done

  echo
  echo -e "\r\033[K  ${MAUVE}${BOLD}Done!${RESET} ${TEXT}All dotfile symlinks removed.${RESET}"
  echo
}

# Chooses which LLVM version the toolchain runs, and records it so --setup keeps
# honouring it instead of quietly upgrading back to latest on the next run.
cmd_llvm() {
  local spec="${1:-}"
  echo
  banner

  local pin; pin=$(llvm_pin)

  # No argument is a read-only status report — deliberately no sudo, so asking
  # "what am I on?" never prompts for a password.
  if [[ -z "$spec" ]]; then
    section "LLVM/Clang tools"
    local active; active=$(llvm_installed_version)
    if [[ -n "$pin" ]]; then
      log_ok "pinned to $pin ($(llvm_pin_source))"
    else
      log_skip "tracking latest — --setup upgrades to the newest release"
    fi
    # Sized behind a spinner: du over a couple of 12GB trees takes several
    # seconds, and a status command that looks hung is worse than a slow one.
    local listing
    run_spin_capture "measuring LLVM trees under /opt..." listing llvm_status_rows "$active"
    if [[ -z "$listing" ]]; then
      log_warn "no LLVM tree under /opt — run ./install.sh --setup"
    else
      local row
      while IFS= read -r row; do
        [[ "$row" == active* ]] && log_ok "${row#active }" || log_skip "${row#ondisk }"
      done <<< "$listing"
    fi
    echo
    return
  fi

  if [[ "$spec" == clean ]]; then
    section "LLVM/Clang tools"
    if [[ -z "$(llvm_installed_version)" ]]; then
      log_error "LLVM/Clang tools" "/opt/llvm does not resolve to a version — refusing to prune"
      echo; return
    fi
    sudo -v || { log_error "LLVM/Clang tools" "sudo required to remove trees under /opt"; echo; return; }
    llvm_report_prune 1
    log_skip "kept $(llvm_installed_version) (active)"
    echo
    return
  fi

  # default drops this machine's override and goes back to the versions file.
  # Nothing is installed here; the next --setup applies it.
  if [[ "$spec" == default ]]; then
    section "LLVM/Clang tools"
    rm -f "$LLVM_PIN_FILE"
    pin=$(llvm_pin)
    log_ok "override removed — ${pin:+pinned to $pin by the }${pin:-tracking latest per the }dotfiles versions file; run ./install.sh --setup to apply"
    echo; return
  fi

  if [[ ! "$spec" =~ ^(latest|[0-9]+(\.[0-9]+){0,2})$ ]]; then
    section "LLVM/Clang tools"
    log_error "LLVM/Clang tools" "unrecognised version '$spec' — expected latest, 18, 18.1, 18.1.8, default, or clean"
    echo; return
  fi

  section "LLVM/Clang tools"
  local want
  run_spin_capture "resolving '$spec'..." want llvm_resolve_version "$spec"
  if [[ ! "$want" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    log_error "LLVM/Clang tools" "could not resolve '$spec' to a release version"
    echo; return
  fi

  # Prove the release actually exists before touching the pin file. Writing a
  # pin first and failing after would leave every later --setup run trying to
  # install a version that does not exist.
  local asset
  run_spin_capture "checking LLVM $want is published for $ARCH_LLVM..." asset llvm_asset "$want"
  if [[ -z "$asset" ]]; then
    log_error "LLVM/Clang tools" "no Linux $ARCH_LLVM release asset for $want — pin unchanged${pin:+ (still $pin)}"
    echo; return
  fi

  # "latest" is written rather than the file removed, because without the
  # file the versions file's pin applies again.
  mkdir -p "$(dirname "$LLVM_PIN_FILE")"
  if [[ "$spec" == latest ]]; then
    printf 'latest\n' > "$LLVM_PIN_FILE"
    log_ok "tracking latest ($want) on this machine (~/${LLVM_PIN_FILE#"$HOME"/})"
  else
    printf '%s\n' "$want" > "$LLVM_PIN_FILE"
    log_ok "pinned to $want (~/${LLVM_PIN_FILE#"$HOME"/})"
  fi

  local installed; installed=$(llvm_installed_version)
  if [[ "$installed" == "$want" ]]; then
    log_skip "LLVM/Clang tools $want already active"
    echo; return
  fi

  # Prime sudo visibly, before any spinner starts: a password prompt drawn
  # underneath a redrawing spinner line is unreadable. Same reason
  # install_apt_packages primes it up front during --setup.
  sudo -v || { log_error "LLVM/Clang tools" "sudo required to install under /opt"; echo; return; }
  llvm_activate "$want"

  echo
  if (( FAIL_COUNT > 0 )); then
    echo -e "\r\033[K  ${RED}${BOLD}Done with ${FAIL_COUNT} error(s).${RESET} ${SUBTEXT}See the ✗ lines above.${RESET}"
  else
    echo -e "\r\033[K  ${MAUVE}${BOLD}Done!${RESET} ${TEXT}clang, clangd, clang-format, clang-tidy and lld are now $want.${RESET}"
  fi
  echo
}

usage() {
  comp_load
  echo
  banner
  echo
  echo -e "  ${TEXT}${BOLD}Usage:${RESET}"
  echo -e "    ${GREEN}./install.sh${RESET}               ${SUBTEXT}Open the install menu in a terminal, or create dotfile symlinks without one${RESET}"
  echo -e "    ${GREEN}./install.sh -s, --setup${RESET}   ${SUBTEXT}The same install without the menu, on this machine's saved choice or the defaults${RESET}"
  echo -e "    ${GREEN}./install.sh --with a,b${RESET}    ${SUBTEXT}Add parts to the choice (see --components), also --without a,b and --only a,b${RESET}"
  echo -e "    ${GREEN}./install.sh --dry-run${RESET}     ${SUBTEXT}Show what would run, in order, and install nothing${RESET}"
  echo -e "    ${GREEN}./install.sh --components${RESET}  ${SUBTEXT}List every part and the id that --with, --without and --only take${RESET}"
  echo -e "    ${GREEN}./install.sh --link${RESET}        ${SUBTEXT}Create dotfile symlinks${RESET}"
  echo -e "    ${GREEN}./install.sh -c, --clean${RESET}   ${SUBTEXT}Remove all dotfile symlinks${RESET}"
  echo -e "    ${GREEN}./install.sh -v, --verify${RESET}  ${SUBTEXT}Check the installed toolchain works${RESET}"
  echo -e "    ${GREEN}./install.sh --theme${RESET}       ${SUBTEXT}Pick or re-apply the color theme, nothing else${RESET}"
  echo -e "    ${GREEN}./install.sh --identity${RESET}    ${SUBTEXT}Set your git name and email, pick the personal or work profile, nothing else${RESET}"
  echo -e "    ${GREEN}./install.sh --llvm${RESET}        ${SUBTEXT}Show the LLVM pin, the active version and what's on disk${RESET}"
  echo -e "    ${GREEN}./install.sh --kicad${RESET}       ${SUBTEXT}Install or update KiCad at the series in the versions file, nothing else${RESET}"
  echo -e "    ${GREEN}./install.sh --mcuviewer${RESET}   ${SUBTEXT}Install the MCUViewer .deb you downloaded into ~/Downloads, nothing else${RESET}"
  echo -e "    ${GREEN}./install.sh --ser2net${RESET}     ${SUBTEXT}Build the newest ser2net and gensio from source, for ports share, nothing else${RESET}"
  echo -e "    ${GREEN}./install.sh --niri${RESET}        ${SUBTEXT}Add the niri tiling session to the login screen (builds niri, xwayland-satellite, Waybar)${RESET}"
  echo -e "    ${GREEN}./install.sh --login-bg${RESET}    ${SUBTEXT}Put the current wallpaper behind the login screen (after changing it), nothing else${RESET}"
  echo -e "    ${GREEN}./install.sh -h, --help${RESET}    ${SUBTEXT}Show this help message${RESET}"
  echo
  echo -e "  ${TEXT}${BOLD}The menu:${RESET}"
  echo -e "    ${SUBTEXT}One step for each group of parts, then a review. ↑ ↓ move, Space ticks, ← → change step, q quits.${RESET}"
  echo -e "    ${SUBTEXT}Parts the dotfiles can't work without are always on. Ticking a part ticks what it needs, and that${RESET}"
  echo -e "    ${SUBTEXT}stays ticked while it is needed. Applications and the desktop are optional, and ones already${RESET}"
  echo -e "    ${SUBTEXT}installed start ticked so they stay up to date. Unticking a part never uninstalls it.${RESET}"
  echo -e "    ${SUBTEXT}The choice is saved in ~/.config/dotfiles/components, and --setup uses it from then on.${RESET}"
  echo
  echo -e "  ${TEXT}${BOLD}Tool versions:${RESET}"
  echo -e "    ${SUBTEXT}LLVM, the clang compiler, the Arm toolchain, CMake, Ninja, Ruff, KiCad and the niri desktop are installed at the${RESET}"
  echo -e "    ${SUBTEXT}versions in the repo's versions file, and Powerlevel10k and the zsh plugins at the commits it pins.${RESET}"
  echo -e "    ${SUBTEXT}Override one per machine in ~/.config/dotfiles/versions, or in the menu with v (pin or latest) and e (type one).${RESET}"
  echo
  echo -e "  ${TEXT}${BOLD}Choosing an LLVM version:${RESET}"
  echo -e "    ${GREEN}./install.sh --llvm 19.1.7${RESET} ${SUBTEXT}Pin this machine to an exact version (also accepts 19 or 19.1 for newest in that series)${RESET}"
  echo -e "    ${GREEN}./install.sh --llvm latest${RESET}  ${SUBTEXT}Track the newest release on this machine${RESET}"
  echo -e "    ${GREEN}./install.sh --llvm default${RESET} ${SUBTEXT}Drop the override and follow the versions file again${RESET}"
  echo -e "    ${GREEN}./install.sh --llvm clean${RESET}   ${SUBTEXT}Drop every inactive LLVM tree under /opt${RESET}"
  echo -e "    ${SUBTEXT}The override is stored in ~/.config/llvm/version and honoured by --setup, so a run${RESET}"
  echo -e "    ${SUBTEXT}can't quietly move you off it. The previous version is kept under /opt, so switching${RESET}"
  echo -e "    ${SUBTEXT}back is a symlink repoint, not a download.${RESET}"
  echo
  echo -e "  ${TEXT}${BOLD}The parts:${RESET}"
  local step id flag
  for step in "${COMP_STEPS[@]}"; do
    echo -e "    ${TEXT}${BOLD}${step}${RESET}"
    for id in $(comp_step_ids "$step"); do
      flag=""; comp_optional "$id" && flag=" (optional)"
      printf '      %b%-20s %b%s%s%b\n' "$SUBTEXT" "${C_LABEL[$id]}" "$TEXT" "${C_DETAIL[$id]}" "$flag" "$RESET"
    done
  done
  echo -e "    ${TEXT}${BOLD}Configuration${RESET}"
  echo -e "      ${SUBTEXT}Dotfile symlinks${RESET}"
  echo -e "      ${SUBTEXT}Theme                ${TEXT}pick Catppuccin (frappe/macchiato/mocha), Gruvbox Dark, or Dracula for kitty, bat, nvim, fzf, eza, btop, lazygit, delta, Powerlevel10k, yazi and the niri session${RESET}"
  echo -e "      ${SUBTEXT}Default terminal     ${TEXT}Kitty via gsettings, when Kitty is part of the run${RESET}"
  echo -e "      ${SUBTEXT}Default shell        ${TEXT}Zsh via chsh${RESET}"
  echo -e "      ${SUBTEXT}Verification         ${TEXT}runs the checks for the parts in the run${RESET}"
  echo
  echo -e "  ${TEXT}${BOLD}Notes:${RESET}"
  echo -e "    ${SUBTEXT}Safe to run from bash. It installs Zsh and sets it as default shell.${RESET}"
  echo -e "    ${SUBTEXT}Each step is skipped if already up to date.${RESET}"
  echo -e "    ${SUBTEXT}-c only removes symlinks pointing to this repo. It never touches /opt or apt.${RESET}"
  echo -e "    ${SUBTEXT}--llvm with no argument is read-only and never asks for sudo.${RESET}"
  echo -e "    ${SUBTEXT}Exits non-zero if any step failed. See the ✗ lines and end-of-run summary.${RESET}"
  echo
}

# ── Entry point ────────────────────────────────────────────────────────────────

# Sourced by a test, not run, so stop before parsing arguments.
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

MODE=""; LLVM_ARG=""; OPT_WITH=""; OPT_WITHOUT=""; OPT_ONLY=""; DRY_RUN=false; OPT_PINS=()
while (( $# )); do
  case "$1" in
    -s | --setup)  MODE="setup" ;;
    --link)        MODE="link" ;;
    -c | --clean)  MODE="clean" ;;
    -v | --verify) MODE="verify" ;;
    --theme)       MODE="theme" ;;
    --identity)    MODE="identity" ;;
    --llvm)        MODE="llvm"; LLVM_ARG="${2:-}"; (( $# > 1 )) && shift ;;
    --ser2net)     MODE="ser2net" ;;
    --kicad)       MODE="kicad" ;;
    --mcuviewer)   MODE="mcuviewer" ;;
    --niri)        MODE="niri" ;;
    --login-bg)    MODE="login-bg" ;;
    --components)  MODE="components" ;;
    --dry-run)     DRY_RUN=true ;;
    --with)        OPT_WITH+="${OPT_WITH:+,}${2:-}"; (( $# > 1 )) && shift ;;
    --with=*)      OPT_WITH+="${OPT_WITH:+,}${1#*=}" ;;
    --without)     OPT_WITHOUT+="${OPT_WITHOUT:+,}${2:-}"; (( $# > 1 )) && shift ;;
    --without=*)   OPT_WITHOUT+="${OPT_WITHOUT:+,}${1#*=}" ;;
    --only)        OPT_ONLY="${2:-none}"; (( $# > 1 )) && shift ;;
    --only=*)      OPT_ONLY="${1#*=}" ;;
    --pin)         OPT_PINS+=("${2:-}"); (( $# > 1 )) && shift ;;
    --pin=*)       OPT_PINS+=("${1#*=}") ;;
    -h | --help)   MODE="help" ;;
    *)
      echo -e "\n  ${RED}Unknown option:${RESET} $1"
      usage; exit 1 ;;
  esac
  shift
done

# With no option the menu opens when there is a terminal to draw it on, and the
# symlinks are made as before when there is not (a script, a pipe).
if [[ -z "$MODE" ]]; then
  if [[ -t 0 && -t 1 ]]; then MODE="menu"; else MODE="link"; fi
fi

case "$MODE" in
  menu)       cmd_setup true ;;
  setup)      cmd_setup false ;;
  link)       cmd_link ;;
  clean)      cmd_clean ;;
  verify)     cmd_verify ;;
  theme)      cmd_theme ;;
  identity)   cmd_identity ;;
  llvm)       cmd_llvm "$LLVM_ARG" ;;
  ser2net)    cmd_ser2net ;;
  kicad)      cmd_kicad ;;
  mcuviewer)  cmd_mcuviewer ;;
  niri)       cmd_niri ;;
  login-bg)   cmd_login_bg ;;
  components) cmd_components ;;
  help)       usage ;;
esac

# Non-zero exit whenever any step logged an error, so scripted/cron use of
# --setup can actually detect a partial run instead of always seeing success.
exit $(( FAIL_COUNT > 0 ? 1 : 0 ))
