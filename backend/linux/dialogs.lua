-- Linux: the desktop's dialogs for picking a file or a folder (kdialog on KDE, else zenity), started on
-- their own like Windows' ones: the frontend asks ugi_dialog_result until the answer file is there.
local fs = require("fs")
local utils = require("utils")
local logger = require("logger")
local shell = require("linux.shell")

local M = {}

local NO_DIALOG = ":no-dialog"

local SCRIPT = [[
KIND="$1"; OUT="$2"; START="$3"
TMP="$OUT.part"
has() { command -v "$1" >/dev/null 2>&1; }
pick_kdialog() {
  case "$KIND" in
    backup) kdialog --getopenfilename "$START" 'UGI backup (*.zip)' ;;
    game) kdialog --getopenfilename "$START" ;;
    folder) kdialog --getexistingdirectory "$START" ;;
  esac
}
pick_zenity() {
  case "$KIND" in
    backup) zenity --file-selection --filename="$START/" --file-filter='UGI backup | *.zip' ;;
    game) zenity --file-selection --filename="$START/" ;;
    folder) zenity --file-selection --directory --filename="$START/" ;;
  esac
}
case "$XDG_CURRENT_DESKTOP" in *KDE*) kde=1 ;; *) kde= ;; esac
if [ -n "$kde" ] && has kdialog; then pick_kdialog > "$TMP" 2>/dev/null
elif has zenity; then pick_zenity > "$TMP" 2>/dev/null
elif has kdialog; then pick_kdialog > "$TMP" 2>/dev/null
else echo ']] .. NO_DIALOG .. [[' > "$TMP"
fi
mv -f "$TMP" "$OUT"
]]

-- kind: backup / game / folder; out: the answer file; start: the folder the dialog opens in
function M.start(kind, out, start)
    if fs.exists(out) then fs.remove(out) end
    local script = fs.join(require("paths").data_dir(), "dialog.sh")
    utils.write_file(script, SCRIPT)
    shell.spawn(script, kind, out, start or utils.getenv("HOME") or "/")
    return true
end

-- Folders that say nothing about the game: the name comes from the one above, or from the file
local PLAIN_FOLDERS = {
    bin = true, bin64 = true, bin32 = true, binaries = true, linux = true, linux64 = true, linux32 = true,
    x86_64 = true, x64 = true, x86 = true, amd64 = true, game = true, release = true, retail = true,
    shipping = true, win64 = true, win32 = true,
}
local NOT_A_GAME_FOLDER = {
    applications = true, appimages = true, appimage = true, downloads = true, desktop = true, games = true,
    programs = true, opt = true, usr = true, ["local"] = true, home = true, documents = true, apps = true,
}

local function clean(text)
    -- One mark at a time: they are several bytes each in UTF-8
    return (text:gsub("®", ""):gsub("™", ""):gsub("©", ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- A game's probable name from its program: its folder (above "bin" and the like), unless that is a
-- general folder (Downloads, Applications, the home folder); else the file's name without its
-- extension and its system or version tags ("Game-1.2-x86_64.AppImage" → "Game")
function M.game_name(path)
    local parts = {}
    for part in path:gmatch("[^/]+") do parts[#parts + 1] = part end
    local file = parts[#parts] or path
    local user = (utils.getenv("HOME") or ""):match("([^/]+)/?$")
    local i = #parts - 1
    while i >= 1 and PLAIN_FOLDERS[parts[i]:lower()] do i = i - 1 end
    local folder = i >= 2 and parts[i] or nil
    if folder and not NOT_A_GAME_FOLDER[folder:lower()] and folder ~= user and not folder:match("^%.") then
        return clean(folder)
    end
    local name = file:gsub("%.[%w]+$", "")
    for _ = 1, 3 do
        name = name:gsub("[-_. ]+[Xx]86[-_]?64$", ""):gsub("[-_. ]+[Aa][Mm][Dd]64$", ""):gsub("[-_. ]+[Ll]inux%d*$", "")
            :gsub("[-_. ]+v?%d+[%d%.]*$", "")
    end
    name = clean(name:gsub("_", " "))
    return name ~= "" and name or file
end

-- What the frontend gets from a dialog's answer file (as on Windows): the path, or for "game" the
-- JSON {"path","name"}; "" when cancelled
function M.answer(kind, raw)
    local path = raw:match("^[^\n]*") or ""
    if path == NO_DIALOG then
        logger:error("dialogs: neither kdialog nor zenity is installed, no file can be picked")
        return ""
    end
    if path == "" then return "" end
    if kind == "game" then return require("json").encode({ path = path, name = M.game_name(path) }) end
    return path
end

return M
