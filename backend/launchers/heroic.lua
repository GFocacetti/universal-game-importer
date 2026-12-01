-- Heroic Games Launcher (Linux): Epic games (through legendary), GOG (gogdl) and Amazon (nile) in one launcher.
-- Heroic keeps each store's installed games in its configuration folder: ~/.config/heroic, or the Flatpak's
-- ~/.var/app/com.heroicgameslauncher.hgl/config/heroic. The games keep the ids they have on Windows
-- ("epic:<app name>", "gog:<id>", "amazon:<id>"), so their information and achievements are found the same way.
local fs = require("fs")
local utils = require("utils")
local cjson = require("json")
local logger = require("logger")

local M = {
    id = "heroic",
    name = "Heroic",
    os = "linux",
    -- Its configuration folder, when it is somewhere else
    supports_path = true,
}

local function home()
    return utils.getenv("HOME") or ""
end

-- Heroic's configuration folders that exist: the given one, else the usual one and the Flatpak's
local function roots(custom)
    local list = {}
    if custom and custom ~= "" then
        list[1] = custom
    else
        local config = utils.getenv("XDG_CONFIG_HOME")
        if not config or config == "" then config = fs.join(home(), ".config") end
        list[1] = fs.join(config, "heroic")
        list[2] = fs.join(home(), ".var", "app", "com.heroicgameslauncher.hgl", "config", "heroic")
    end
    local found = {}
    for _, dir in ipairs(list) do
        if fs.exists(dir) and fs.is_directory(dir) then found[#found + 1] = dir end
    end
    return found
end

function M.is_installed(custom)
    return #roots(custom) > 0
end

local function read(path)
    if not fs.exists(path) then return nil end
    local f = io.open(path, "rb")
    if not f then return nil end
    local text = f:read("*a")
    f:close()
    return text
end

-- A small JSON file (the lists of installed games); nil when missing or unreadable
local function read_json(path, problems)
    local text = read(path)
    if not text then return nil end
    local ok, value = pcall(cjson.decode, text)
    if not ok or type(value) ~= "table" then
        problems.unreadable = (problems.unreadable or 0) + 1
        logger:error("heroic: cannot read " .. path)
        return nil
    end
    return value
end

-- JSON null comes back as a special value
local function value(x)
    if x == nil or type(x) == "userdata" then return nil end
    return x
end

local function folder_name(path)
    return tostring(path or ""):gsub("/+$", ""):match("([^/]+)$") or ""
end

-- The title of a game in one of Heroic's big library files, found without decoding them (they can hold
-- a whole account's library: decoding big JSON may bring Millennium's Lua host down)
local function title_in(path, id)
    local text = read(path)
    if not text then return nil end
    local at = text:find('"' .. id:gsub("%p", "%%%0") .. '"')
    if not at then return nil end
    local title = text:match('"title"%s*:%s*"(.-[^\\])"', at)
    if not title then return nil end
    local ok, decoded = pcall(cjson.decode, '"' .. title .. '"')
    return ok and decoded or title
end

local function launch(runner, app, dir)
    return require("linux.launch").through("heroic", "heroic://launch?appName=" .. app .. "&runner=" .. runner, dir)
end

local function add(games, seen, game, launch_fields)
    if seen[game.id] then return end
    seen[game.id] = true
    games[#games + 1] = require("launchers.common").with_launch(game, launch_fields)
end

-- Epic: legendary's installed.json, { [app name] = { title, install_path, is_dlc, ... } }
local function epic(root, games, seen, problems)
    local installed = read_json(fs.join(root, "legendaryConfig", "legendary", "installed.json"), problems)
    for app, g in pairs(installed or {}) do
        if type(g) == "table" and not value(g.is_dlc) and value(g.install_path) then
            add(games, seen, {
                id = "epic:" .. app,
                launcher = M.id,
                name = value(g.title) or app,
                kind = "game",
            }, launch("legendary", app, g.install_path))
        end
    end
end

-- GOG: gog_store/installed.json, { installed = [ { appName, install_path, is_dlc?, ... } ] }; the name
-- from the game's own goggame-<id>.info, else Heroic's library, else the folder
local function gog(root, games, seen, problems)
    local installed = read_json(fs.join(root, "gog_store", "installed.json"), problems)
    for _, g in ipairs(installed and value(installed.installed) or {}) do
        local app = value(g.appName)
        local dir = value(g.install_path)
        if app and dir and not value(g.is_dlc) then
            app = tostring(app)
            local info = read_json(fs.join(dir, "goggame-" .. app .. ".info"), {})
            local name = info and value(info.name)
                or title_in(fs.join(root, "store_cache", "gog_library.json"), app)
                or title_in(fs.join(root, "gog_store", "library.json"), app)
                or folder_name(dir)
            add(games, seen, { id = "gog:" .. app, launcher = M.id, name = name, kind = "game" }, launch("gog", app, dir))
        end
    end
end

-- Amazon: nile's installed.json, [ { id, path, version } ]; the name from Heroic's library
local function amazon(root, games, seen, problems)
    local installed = read_json(fs.join(root, "nile_config", "nile", "installed.json"), problems)
    for _, g in ipairs(installed or {}) do
        local app = value(g.id)
        local dir = value(g.path)
        if app and dir then
            app = tostring(app)
            local name = title_in(fs.join(root, "store_cache", "nile_library.json"), app)
                or title_in(fs.join(root, "nile_config", "nile", "library.json"), app)
                or folder_name(dir)
            add(games, seen, { id = "amazon:" .. app, launcher = M.id, name = name, kind = "game" }, launch("nile", app, dir))
        end
    end
end

function M.discover(custom)
    local games, seen, problems = {}, {}, {}
    for _, root in ipairs(roots(custom)) do
        for _, store in ipairs({ epic, gog, amazon }) do
            local ok, err = pcall(store, root, games, seen, problems)
            if not ok then
                problems.unreadable = (problems.unreadable or 0) + 1
                logger:error("heroic: " .. tostring(err))
            end
        end
    end
    return games, problems
end

-- An Epic game's store namespace (its information and achievements), from legendary's metadata
function M.epic_namespace(app, custom)
    for _, root in ipairs(roots(custom)) do
        local text = read(fs.join(root, "legendaryConfig", "legendary", "metadata", app .. ".json"))
        local namespace = text and text:match('"namespace"%s*:%s*"([^"]+)"')
        if namespace then return namespace end
    end
    return ""
end

-- The launch helper is written once Steam starts
function M.prepare()
    require("linux.launch").prepare()
end

return M
