local logger = require("logger")
local common = require("launchers.common")
local platform = require("platform")

-- Every launcher module exposes: id, name, os ("windows" / "linux"), discover() and optionally prepare()
local M = {
    list = {
        require("launchers.xbox"),
        require("launchers.epic"),
        require("launchers.gog"),
        require("launchers.ea"),
        require("launchers.battlenet"),
        require("launchers.amazon"),
        require("launchers.ubisoft"),
        require("launchers.itch"),
        require("launchers.riot"),
        -- Linux
        require("launchers.heroic"),
    },
}

function M.available()
    local os_name = platform.os
    local out = {}
    for _, launcher in ipairs(M.list) do
        if launcher.os == os_name then
            out[#out + 1] = launcher
        end
    end
    return out
end

function M.prepare_all()
    -- The launch helper is a PowerShell script: Windows only
    if platform.windows then
        local ok, err = pcall(common.prepare)
        if not ok then
            logger:error("prepare common failed: " .. tostring(err))
        end
    end
    for _, launcher in ipairs(M.available()) do
        if launcher.prepare then
            local ok, err = pcall(launcher.prepare)
            if not ok then
                logger:error("prepare " .. launcher.id .. " failed: " .. tostring(err))
            end
        end
    end
end

-- Runs every available launcher; a failing launcher is reported but doesn't stop the others
function M.scan(enabled, paths)
    local result = { launchers = {}, games = {} }
    for _, launcher in ipairs(M.available()) do
        local entry = { id = launcher.id, name = launcher.name, enabled = enabled[launcher.id] ~= false, count = 0,
            supports_path = launcher.supports_path == true, installed = true }
        if launcher.is_installed then
            local ok_installed, installed = pcall(launcher.is_installed, paths[launcher.id])
            entry.installed = ok_installed and installed == true
        end
        if entry.enabled then
            local custom = paths[launcher.id]
            if custom == "" then custom = nil end
            local ok, games, problems = pcall(launcher.discover, custom)
            if ok then
                entry.count = #games
                -- Some of the launcher's files couldn't be read: shown, and its games aren't removed
                if type(problems) == "table" and problems.unreadable then entry.unreadable = problems.unreadable end
                for _, game in ipairs(games) do
                    result.games[#result.games + 1] = game
                end
            else
                entry.error = tostring(games)
                logger:error("scan " .. launcher.id .. " failed: " .. entry.error)
            end
        end
        result.launchers[#result.launchers + 1] = entry
    end
    return result
end

return M
