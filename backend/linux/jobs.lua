-- Linux: the background jobs of backups and restores (on Windows, a hidden PowerShell; see backup.lua).
-- Same files as there: <name>_pid.txt while it runs, <name>_stop.txt to stop it between steps, and
-- <name>_done.txt with "ok", "cancelled" or "error: ..." at the end.
local fs = require("fs")
local utils = require("utils")
local shell = require("linux.shell")

local M = {}

M.quote = shell.quote

-- A list of quoted words for a sh "for" loop
function M.words(items)
    local quoted = {}
    for _, item in ipairs(items) do quoted[#quoted + 1] = shell.quote(item) end
    return table.concat(quoted, " ")
end

-- body: sh lines run with "set -e" (the first failing command ends the job with its error), which
-- may call check_stop between steps and the .zip functions of shell.lua; cleanup: sh lines run when
-- the job fails or is stopped
function M.start(dir, name, body, cleanup)
    local marker = fs.join(dir, name .. "_done.txt")
    local stop = fs.join(dir, name .. "_stop.txt")
    if fs.exists(marker) then fs.remove(marker) end
    if fs.exists(stop) then fs.remove(stop) end
    local script = fs.join(dir, name .. "_job.sh")
    local q = shell.quote
    -- The same script runs twice: once to follow the job, once ("work", in a shell of its own,
    -- where "set -e" holds) to do it
    utils.write_file(script, table.concat({
        "MARKER=" .. q(marker),
        "STOP=" .. q(stop),
        "ERRORS=" .. q(fs.join(dir, name .. "_errors.txt")),
        "check_stop() { if [ -e \"$STOP\" ]; then echo cancelled >&2; exit 1; fi; }",
        shell.ZIP_FUNCTIONS,
        "if [ \"$1\" = work ]; then",
        "  set -e",
        body,
        "  check_stop",
        "  exit 0",
        "fi",
        "echo $$ > " .. q(fs.join(dir, name .. "_pid.txt")),
        "if sh \"$0\" work 2>\"$ERRORS\"; then",
        "  echo ok > \"$MARKER\"",
        "else",
        cleanup or ":",
        "  if [ -e \"$STOP\" ]; then echo cancelled > \"$MARKER\"",
        "  else",
        "    last=$(tail -n 1 \"$ERRORS\")",
        "    printf 'error: %s\\n' \"${last:-failed}\" > \"$MARKER\"",
        "  fi",
        "fi",
        "rm -f \"$ERRORS\"",
        "",
    }, "\n"))
    shell.spawn(script)
end

-- Ends a job's process with the programs it started (its own session: kill the whole group);
-- returns whether it still runs
function M.kill(pid)
    pid = math.floor(tonumber(pid) or 0)
    if pid <= 1 then return false end
    shell.run(string.format("kill -TERM -- -%d 2>/dev/null || kill -TERM %d 2>/dev/null; sleep 0.5", pid, pid))
    local output = shell.run(string.format("kill -0 %d 2>/dev/null && echo running", pid))
    return output:match("running") ~= nil
end

return M
