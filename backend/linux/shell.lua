-- Linux: running the system's own programs. Millennium's utils.exec runs a command through /bin/sh
-- and waits for it; its output and exit status come back.
local utils = require("utils")

local M = {}

-- A single-quoted word for sh: nothing inside is expanded
function M.quote(text)
    return "'" .. (tostring(text):gsub("'", "'\\''")) .. "'"
end

-- Steam's own libraries (its runtime, the overlay) are left out of what the system's programs load:
-- with them, programs such as zenity, python3 or bsdtar may not start at all
local CLEAN_ENV = "env -u LD_PRELOAD -u LD_LIBRARY_PATH "

-- Steam's 64-bit client runs inside its runtime's container (pressure-vessel), where the system's
-- programs (bsdtar, kdialog, gio, curl...) are missing. Steam keeps a service beside it that starts
-- programs outside, on the system itself: every command goes through it. The home folder (and so
-- UGI's files) is the same path inside and outside.
local outside
local function host_prefix()
    if outside == nil then
        local bus = utils.getenv("SRT_LAUNCHER_SERVICE_ALONGSIDE_STEAM") or ""
        if utils.getenv("container") == "pressure-vessel" and bus ~= "" then
            outside = "steam-runtime-launch-client --bus-name=" .. M.quote(bus) .. " -- "
            require("logger"):info("linux: Steam runs in its runtime's container, commands go to the system through " .. bus)
        else
            outside = ""
        end
    end
    return outside
end

-- Runs a sh command and waits; returns its output and exit code
function M.run(command)
    local output, status = utils.exec(host_prefix() .. CLEAN_ENV .. "sh -c " .. M.quote(command))
    status = tonumber(status) or -1
    -- pclose hands back the wait status: the exit code is in its second byte
    if status > 255 then status = math.floor(status / 256) end
    return output or "", status
end

-- Starts a sh script on its own and returns at once: its own session (it outlives the call and
-- Steam's process group), no output kept (the call would otherwise wait for it to end)
function M.spawn(script, ...)
    local args = {}
    for _, arg in ipairs({ ... }) do args[#args + 1] = M.quote(arg) end
    utils.exec(host_prefix() .. CLEAN_ENV .. "sh -c " .. M.quote("setsid sh " .. M.quote(script) .. " "
        .. table.concat(args, " ") .. " >/dev/null 2>&1 </dev/null &") .. " >/dev/null 2>&1 </dev/null")
end

-- Whether a program is installed
function M.has(program)
    local output = M.run("command -v " .. M.quote(program) .. " >/dev/null 2>&1 && echo yes")
    return output:match("yes") ~= nil
end

-- sh functions making and opening .zip files with whatever the system has: bsdtar (libarchive, on
-- Arch and SteamOS), zip / unzip, or Python's own zipfile module
M.ZIP_FUNCTIONS = [[
has() { command -v "$1" >/dev/null 2>&1; }
zip_dir() {
  if has bsdtar; then (cd "$1" && bsdtar --format zip -cf "$2" -- *)
  elif has zip; then (cd "$1" && zip -q -r "$2" .)
  elif has python3; then (cd "$1" && python3 -m zipfile -c "$2" *)
  else echo "no program to make .zip files (bsdtar, zip or python3)" >&2; return 1; fi
}
unzip_to() {
  if has bsdtar; then bsdtar -xf "$1" -C "$2"
  elif has unzip; then unzip -q -o "$1" -d "$2"
  elif has python3; then python3 -m zipfile -e "$1" "$2"
  else echo "no program to open .zip files (bsdtar, unzip or python3)" >&2; return 1; fi
}
]]

return M
