-- The system UGI runs on. Everything that differs on Linux lives in backend/linux/; the other modules
-- only ask this one which way to go.
local M = {}

-- Lua's own path separator: "\" on Windows, "/" everywhere else
M.os = package.config:sub(1, 1) == "\\" and "windows" or "linux"
M.windows = M.os == "windows"
M.linux = M.os == "linux"

return M
