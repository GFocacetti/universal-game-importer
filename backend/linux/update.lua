-- Linux: downloading a UGI release and copying it over the plugin (on Windows: curl.exe, tar.exe and
-- robocopy, see update.lua)
local fs = require("fs")
local http = require("http")
local logger = require("logger")
local shell = require("linux.shell")

local M = {}

-- Downloads the release zip and unpacks it in `unpacked`; returns whether it worked
function M.fetch(url, work, zip, unpacked)
    local q = shell.quote
    shell.run("rm -rf " .. q(work))
    fs.create_directories(unpacked)
    local res, err = http.download(url, zip)
    if not res or res.status ~= 200 then
        logger:error("update: download failed: " .. tostring(err or (res and res.status)))
        return false
    end
    local output, code = shell.run(shell.ZIP_FUNCTIONS .. "\nunzip_to " .. q(zip) .. " " .. q(unpacked) .. " 2>&1")
    if code ~= 0 then logger:error("update: unpacking failed: " .. output) end
    return code == 0
end

-- Copies the unpacked plugin over the installed one; returns the exit code (0: done)
function M.copy(source, plugin_dir)
    local _, code = shell.run("cp -R -f -- " .. shell.quote(source .. "/.") .. " " .. shell.quote(plugin_dir))
    return code
end

function M.remove(dir)
    shell.run("rm -rf " .. shell.quote(dir))
end

return M
