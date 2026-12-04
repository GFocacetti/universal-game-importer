local logger = require("logger")
local millennium = require("millennium")
local cjson = require("json")
local launchers = require("launchers.registry")
local state = require("state")
local platform = require("platform")
require("images") -- registers the ugi_sgdb_* / ugi_download* / ugi_missing_images calls
require("info") -- registers the ugi_http_get / ugi_epic_namespace / ugi_info_* calls
require("backup") -- registers the ugi_backup_* / ugi_cleanup / ugi_custom_* / ugi_open_folder / ugi_shortcuts / ugi_pick_game calls
require("achievements") -- registers the ugi_achievements call
require("update") -- registers the ugi_update_check / ugi_update_install calls
require("frames") -- registers the ugi_frame_* calls

-- Frontend calls. Arguments arrive by name; JSON strings keep complex data intact.

-- a_options: JSON { enabled = { [id] = bool }, paths = { [id] = "custom folder" } }
function ugi_scan(a_options)
    local ok, options = pcall(cjson.decode, a_options or "{}")
    if not ok or type(options) ~= "table" then options = {} end
    local result = launchers.scan(type(options.enabled) == "table" and options.enabled or {},
        type(options.paths) == "table" and options.paths or {})
    logger:info("scan: " .. #result.games .. " games")
    local json = cjson.encode(result)
    logger:info("scan: result encoded, " .. #json .. " bytes")
    return json
end

-- a_paths: JSON list of programs; returns the JSON list of those that are gone. A program on a drive
-- that isn't there (an external disk unplugged) is not counted as gone.
function ugi_missing_files(a_paths)
    local fs = require("fs")
    local ok, paths = pcall(cjson.decode, a_paths or "[]")
    local missing = {}
    -- On Windows the file functions here don't see paths with letters outside the system's code page
    -- (è, ü, 日本...): such a program would count as gone though it's there. PowerShell checks those.
    local wide = {}
    if ok and type(paths) == "table" then
        for _, path in ipairs(paths) do
            path = tostring(path)
            local drive
            if platform.linux then
                drive = require("linux.files").volume_root(path)
            else
                drive = path:match("^%a:\\") or path:match("^\\\\[^\\]+\\[^\\]+\\")
            end
            if not platform.linux and path:find("[\128-\255]") then
                wide[#wide + 1] = path
            elseif drive and fs.exists(drive) and not fs.exists(path) then
                missing[#missing + 1] = path
            end
        end
    end
    if #wide > 0 then
        local utils = require("utils")
        local common = require("launchers.common")
        local list = fs.join(require("paths").data_dir(), "missing_paths.json")
        utils.write_file(list, cjson.encode(wide))
        local ok_ps, gone = pcall(common.run_powershell_json, "missing", [[
$paths = Get-Content -LiteralPath ']] .. list:gsub("'", "''") .. [[' -Raw -Encoding UTF8 | ConvertFrom-Json
$out = @(foreach ($p in $paths) {
  $root = [IO.Path]::GetPathRoot($p)
  if ($root -and (Test-Path -LiteralPath $root) -and -not (Test-Path -LiteralPath $p)) { $p }
})
ConvertTo-Json -InputObject $out -Compress
]])
        -- If the check can't run, nothing counts as gone
        for _, path in ipairs(ok_ps and type(gone) == "table" and gone or {}) do missing[#missing + 1] = tostring(path) end
        if fs.exists(list) then fs.remove(list) end
    end
    return #missing > 0 and cjson.encode(missing) or "[]"
end

function ugi_get_state()
    return cjson.encode(state.load())
end

function ugi_save_state(json)
    local ok, decoded = pcall(cjson.decode, json or "")
    if not ok or type(decoded) ~= "table" then
        logger:error("ugi_save_state: invalid json")
        return false
    end
    state.save(decoded)
    return true
end

-- "Redline 0.9.3" or "Millennium v3.6.3": Redline also answers millennium.version(), with the Millennium version it is
-- compatible with, so only redline_version (which Millennium lacks) tells them apart
local function host()
    if millennium.redline_version then return "Redline " .. tostring(millennium.redline_version()) end
    return "Millennium " .. tostring(millennium.version())
end

local function on_load()
    logger:info("UGI backend loading, " .. host() .. ", " .. platform.os)
    -- Ready first: nothing slow may run before this, or Steam's startup waits for it
    millennium.ready()
    launchers.prepare_all()
end

local function on_unload()
    logger:info("UGI backend unloaded")
end

local function on_frontend_loaded()
    logger:info("UGI frontend loaded")
end

return {
    on_load = on_load,
    on_unload = on_unload,
    on_frontend_loaded = on_frontend_loaded,
}
