-- Linux: the user's folders, the trash, opening a folder, removable disks
local fs = require("fs")
local utils = require("utils")
local shell = require("linux.shell")

local M = {}

local function home()
    return utils.getenv("HOME") or "/tmp"
end

-- The Documents folder as the desktop names it (~/.config/user-dirs.dirs, "Documenti" in Italian),
-- else ~/Documents
function M.documents()
    local config = utils.getenv("XDG_CONFIG_HOME")
    if not config or config == "" then config = fs.join(home(), ".config") end
    local f = io.open(fs.join(config, "user-dirs.dirs"), "r")
    if f then
        for line in f:lines() do
            local value = line:match('^%s*XDG_DOCUMENTS_DIR%s*=%s*"(.-)"%s*$')
            if value then
                value = value:gsub("^%$HOME", home())
                f:close()
                -- A Documents folder set to the home folder itself: none
                if value ~= home() and value ~= home() .. "/" then return value end
                return nil
            end
        end
        f:close()
    end
    return fs.join(home(), "Documents")
end

local function writable(dir)
    local ok = pcall(function()
        if not fs.exists(dir) then fs.create_directories(dir) end
    end)
    if not ok or not fs.exists(dir) then return false end
    local probe = fs.join(dir, ".ugi-write-test")
    local f = io.open(probe, "wb")
    if not f then return false end
    f:write("ok")
    f:close()
    os.remove(probe)
    return true
end

-- Like on Windows: "UGI backup" in Documents, or in the home folder when Documents can't be written.
-- Returns the folder and every existing one.
function M.backup_dirs()
    local dirs = {}
    local documents = M.documents()
    if documents then dirs[#dirs + 1] = fs.join(documents, "UGI backup") end
    dirs[#dirs + 1] = fs.join(home(), "UGI backup")
    local usable
    for _, dir in ipairs(dirs) do
        if writable(dir) then usable = dir; break end
    end
    local all = {}
    for _, dir in ipairs(dirs) do
        if fs.exists(dir) then all[#all + 1] = dir end
    end
    return usable or dirs[#dirs], all
end

-- Moves a file to the desktop's trash (it can still be taken back from there)
function M.trash(path)
    local q = shell.quote(path)
    shell.run(table.concat({
        "if command -v gio >/dev/null 2>&1; then gio trash -- " .. q,
        "elif command -v kioclient6 >/dev/null 2>&1; then kioclient6 move " .. q .. " trash:/",
        "elif command -v kioclient5 >/dev/null 2>&1; then kioclient5 move " .. q .. " trash:/",
        "elif command -v trash-put >/dev/null 2>&1; then trash-put -- " .. q,
        "fi",
    }, "\n"))
    return not fs.exists(path)
end

-- Opens a folder in the desktop's file manager
function M.open_folder(path)
    local script = fs.join(require("paths").data_dir(), "open_folder.sh")
    utils.write_file(script, 'exec xdg-open "$1"\n')
    shell.spawn(script, path)
end

-- The disk a program is on, when it can be unplugged (/run/media/<user>/<disk>, /media/..., /mnt/...);
-- else the root folder
function M.volume_root(path)
    return path:match("^(/run/media/[^/]+/[^/]+/)") or path:match("^(/media/[^/]+/[^/]+/)")
        or path:match("^(/mnt/[^/]+/)") or (path:match("^/") and "/") or nil
end

return M
