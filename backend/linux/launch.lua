-- Linux: the launch helper of imported games (on Windows: conhost + PowerShell, see launchers/common.lua).
-- Steam starts the shortcut on the system itself (outside its runtime's container) and counts the game as
-- running while the helper runs. The helper asks the launcher to start the game, then waits while a program
-- of the game's folder runs: a native one, or a Windows one under Wine / Proton (its path then reads
-- "Z:\home\...").
local fs = require("fs")
local utils = require("utils")
local logger = require("logger")
local paths = require("paths")

local M = {}

local SCRIPT = [==[
#!/bin/sh
# ugi_launch.sh <launcher> <what to start> <game folder> [seconds without the game before it counts as closed]
LAUNCHER="$1"; START="$2"; DIR="${3%/}"; CLOSED="${4:-10}"
# Steam's overlay library is not for the launcher (an Electron app)
unset LD_PRELOAD
has() { command -v "$1" >/dev/null 2>&1; }
start_game() {
  case "$LAUNCHER" in
    heroic)
      # Heroic installed from the system's packages, as a Flatpak, or whatever opens heroic:// links
      if has heroic; then setsid heroic --no-gui "$START" >/dev/null 2>&1 </dev/null &
      elif has flatpak && flatpak info com.heroicgameslauncher.hgl >/dev/null 2>&1; then
        setsid flatpak run com.heroicgameslauncher.hgl --no-gui "$START" >/dev/null 2>&1 </dev/null &
      else setsid xdg-open "$START" >/dev/null 2>&1 </dev/null &
      fi ;;
    *) setsid xdg-open "$START" >/dev/null 2>&1 </dev/null & ;;
  esac
}
# A program of the game: its working folder is in the game's folder, or its command line names a file there,
# as a Linux path or as Wine shows it. This script's own command line has the folder without the final "/".
# The folder as text to look for in command lines, read by grep from a file: on grep's own command line it
# would find itself. \134 is "\".
WINE_DIR="Z:$(printf '%s' "$DIR" | tr '/' '\134')"
PATTERNS="$(mktemp)"
trap 'rm -f "$PATTERNS"' EXIT
printf '%s/\n%s\134\n' "$DIR" "$WINE_DIR" > "$PATTERNS"
running() {
  [ -n "$(find /proc -mindepth 2 -maxdepth 2 -name cwd \( -lname "$DIR" -o -lname "$DIR/*" \) -print -quit 2>/dev/null)" ] && return 0
  grep -l -a -F -i -f "$PATTERNS" /proc/[0-9]*/cmdline 2>/dev/null | grep -q -v "^/proc/$$/"
}

start_game
[ -n "$DIR" ] || exit 0
# The game starts within 5 minutes. A launcher getting the game ready (Heroic downloading Proton's runtime
# on a first start) already counts: its command line names the game's program. Waiting for the launcher
# itself is no sign: Heroic stays open in the system tray.
waited=0
until running; do
  sleep 2; waited=$((waited + 2))
  if [ $waited -ge 300 ]; then exit 0; fi
done
# Then it runs until none of its programs has run for CLOSED seconds (a game handing over to another program)
without=0
while [ $without -lt "$CLOSED" ]; do
  sleep 2
  if running; then without=0; else without=$((without + 2)); fi
done
]==]

local function script_path()
    return fs.join(paths.data_dir(), "ugi_launch.sh")
end

-- Writes the helper (at every start: a new version of UGI may change it)
function M.prepare()
    local path = script_path()
    local ok, err = utils.write_file(path, SCRIPT)
    if not ok then
        logger:error("linux: cannot write the launch helper: " .. tostring(err))
        return
    end
    require("linux.shell").run("chmod 755 " .. require("linux.shell").quote(path))
end

-- A word between double quotes for Steam's launch options (Steam runs them through sh)
local function dq(text)
    return '"' .. tostring(text):gsub('[\\"$`]', "\\%0") .. '"'
end

-- The shortcut fields that start `start` through `launcher` and wait for the game in `dir`. The helper
-- runs in UGI's data folder: in the game's folder it would count itself as the game.
function M.through(launcher, start, dir)
    dir = tostring(dir or ""):gsub("/+$", "")
    return {
        exe = script_path(),
        start_dir = paths.data_dir(),
        launch_options = table.concat({ dq(launcher), dq(start), dq(dir) }, " "),
    }
end

return M
