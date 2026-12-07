-- Backup (a .zip in Documents\UGI backup), restore, and the clean-up before uninstalling.
-- A backup holds UGI's state, the custom artwork files of the given apps and the shortcut icons.
local fs = require("fs")
local utils = require("utils")
local cjson = require("json")
local logger = require("logger")
local millennium = require("millennium")
local common = require("launchers.common")
local paths = require("paths")
local platform = require("platform")

-- Custom artwork names in Steam's grid folder: grid, wide grid, hero, logo (+ position), icon
local SUFFIXES = { "p", "", "_hero", "_logo", "_icon" }

local grid_dirs = paths.grid_dirs

-- The Epic account's sign-in, kept in UGI's data folder (achievements.lua)
local EPIC_ACCOUNT = "epic_account.json"

-- A PowerShell single-quoted string
local function ps_quote(text)
    return "'" .. tostring(text):gsub("'", "''") .. "'"
end

-- Where backups go: "UGI backup" in Documents, or in the user's own folder when Documents can't be
-- written (moved to OneDrive, or protected by Windows' controlled folder access or an antivirus).
-- Tried by PowerShell, the program that writes the backups. Returns the folder and every existing one.
local function backup_dirs()
    if platform.linux then return require("linux.files").backup_dirs() end
    local found = common.run_powershell_json("documents", [[
$dirs = @((Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'UGI backup'), (Join-Path $env:USERPROFILE 'UGI backup'))
$usable = $null
foreach ($dir in $dirs) {
  try {
    New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop | Out-Null
    $probe = Join-Path $dir ('.ugi-write-test-' + $PID)
    [IO.File]::WriteAllText($probe, 'ok'); Remove-Item -LiteralPath $probe -Force
    $usable = $dir; break
  } catch {}
}
ConvertTo-Json -Compress @{ usable = $usable; all = @($dirs | Where-Object { Test-Path -LiteralPath $_ }) }
]])
    local result = type(found[1]) == "table" and found[1] or {}
    local fallback = fs.join(utils.getenv("USERPROFILE") or "C:\\", "UGI backup")
    local all = type(result.all) == "table" and result.all or {}
    return type(result.usable) == "string" and result.usable or fallback, all
end

local function backup_dir()
    return (backup_dirs())
end

local function staging(name)
    local dir = fs.join(paths.data_dir(), name)
    if fs.exists(dir) then fs.remove_all(dir) end
    fs.create_directories(dir)
    return dir
end

-- ---------- Background jobs ----------
-- Zipping, unzipping and copying hundreds of MB take longer than a backend call may last: they run
-- in a hidden PowerShell started on its own, and the frontend asks for their state until they end.

local function job_marker(name)
    return fs.join(paths.data_dir(), name .. "_done.txt")
end

local function job_pid(name)
    return fs.join(paths.data_dir(), name .. "_pid.txt")
end

-- Created by ugi_job_cancel: the job checks it between steps and stops by itself
local function job_stop(name)
    return fs.join(paths.data_dir(), name .. "_stop.txt")
end

local note = paths.log

-- cleanup: PowerShell lines run when the job fails (and by ugi_job_cancel's own clean-up)
local function start_job(name, body, cleanup)
    local dir = paths.data_dir()
    local marker = job_marker(name)
    if fs.exists(marker) then fs.remove(marker) end
    if fs.exists(job_stop(name)) then fs.remove(job_stop(name)) end
    local script = fs.join(dir, name .. "_job.ps1")
    utils.write_file(script, table.concat({
        "$ErrorActionPreference = 'Stop'",
        "$PID | Out-File -FilePath " .. ps_quote(job_pid(name)) .. " -Encoding ascii",
        -- Called between steps: a requested stop ends the job like an error, with its clean-up
        "function Check-Stop { if (Test-Path -LiteralPath " .. ps_quote(job_stop(name)) .. ") { throw 'cancelled' } }",
        "try {",
        body,
        "  Check-Stop",
        "  'ok' | Out-File -FilePath " .. ps_quote(marker) .. " -Encoding utf8",
        "} catch {",
        "  $failure = $_.Exception.Message",
        cleanup or "",
        "  $result = if ($failure -eq 'cancelled') { 'cancelled' } else { 'error: ' + $failure }",
        "  $result | Out-File -FilePath " .. ps_quote(marker) .. " -Encoding utf8",
        "}",
    }, "\n"))
    -- Start-Process makes a separate process that shares no handles with the backend, so the call
    -- returns at once (a child started otherwise would keep the backend waiting until it ends)
    common.run_powershell_json("job_start", string.format(
        "Start-Process -FilePath %s -ArgumentList '-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File \"%s\"' -WindowStyle Hidden; ConvertTo-Json @('ok')",
        ps_quote(common.POWERSHELL), script))
end

-- "running", "ok" or "error: ..."
function ugi_job_status(a_name)
    local marker = job_marker(tostring(a_name))
    if not fs.exists(marker) then return "running" end
    local text = (utils.read_file(marker) or ""):gsub("^\239\187\191", ""):gsub("%s+$", "")
    return text ~= "" and text or "running"
end

-- Stops a job and removes what it left half done (its "cleanup" paths)
local JOB_LEFTOVERS = {}

function ugi_job_cancel(a_name)
    local name = tostring(a_name)
    -- First the stop request (the job sees it between files); then the process is ended, for the
    -- long single steps like zipping
    utils.write_file(job_stop(name), "stop")
    local pid_path = job_pid(name)
    local pid = fs.exists(pid_path) and tonumber(((utils.read_file(pid_path) or ""):gsub("%D", ""))) or nil
    if pid and platform.linux then
        local running = require("linux.jobs").kill(pid)
        note(name .. " cancelled, process " .. pid .. (running and " still running" or " ended"))
    elseif pid then
        local out = common.run_powershell_json("job_cancel", string.format(
            "Stop-Process -Id %d -Force -ErrorAction SilentlyContinue; Start-Sleep -Milliseconds 500; ConvertTo-Json @([bool](Get-Process -Id %d -ErrorAction SilentlyContinue))",
            pid, pid))
        note(name .. " cancelled, process " .. pid .. (out[1] and " still running" or " ended"))
    end
    for _, path in ipairs(JOB_LEFTOVERS[name] or {}) do
        if fs.exists(path) then
            if fs.is_directory(path) then fs.remove_all(path) else fs.remove(path) end
        end
    end
    utils.write_file(job_marker(name), "cancelled")
    return true
end

local function ps_list(items)
    local quoted = {}
    for _, item in ipairs(items) do quoted[#quoted + 1] = ps_quote(item) end
    return "@(" .. table.concat(quoted, ",\n") .. ")"
end

-- a_state: UGI's state as JSON; b_appids: JSON list of the apps whose artwork goes in the backup.
-- Starts the "backup" job; returns {"path": "...zip", "files": n} or {"error": "..."}
function ugi_backup_export(a_state, b_appids)
    local ok, result = pcall(function()
        local ok_ids, appids = pcall(cjson.decode, b_appids or "[]")
        local wanted = {}
        for _, appid in ipairs(ok_ids and type(appids) == "table" and appids or {}) do
            for _, suffix in ipairs(SUFFIXES) do wanted[tostring(appid) .. suffix] = true end
        end
        local dir = staging("backup")
        utils.write_file(fs.join(dir, "state.json"), tostring(a_state))
        -- The Epic account's sign-in (achievements), so a restore after reinstalling keeps it
        local epic = fs.join(paths.data_dir(), EPIC_ACCOUNT)
        if fs.exists(epic) then utils.write_file(fs.join(dir, EPIC_ACCOUNT), utils.read_file(epic) or "") end

        -- One pass over Steam's grid folder (it can hold thousands of files)
        local files, seen = {}, {}
        for _, grid in ipairs(grid_dirs()) do
            for _, entry in ipairs(fs.list(grid) or {}) do
                if entry.is_file and wanted[fs.stem(entry.path)] and not seen[entry.name] then
                    seen[entry.name] = true
                    files[#files + 1] = entry.path
                end
            end
        end

        local zip = fs.join(backup_dir(), "UGI-backup-" .. os.date("%Y-%m-%d_%H-%M") .. ".zip")
        -- Built under a temporary name and moved next to the other backups only when complete,
        -- so a half-made backup never shows up nor can be restored
        local partial = fs.join(paths.data_dir(), "backup_partial.zip")
        local icons = fs.join(paths.data_dir(), "icons")
        -- The covers kept without their frame (frames.lua)
        local frames = fs.join(paths.data_dir(), "frames")
        JOB_LEFTOVERS.backup = { dir, partial }
        if platform.linux then
            local jobs = require("linux.jobs")
            local q = jobs.quote
            jobs.start(paths.data_dir(), "backup", table.concat({
                "  DIR=" .. q(dir),
                "  mkdir -p \"$DIR/grid\"",
                #files > 0 and ("  for f in " .. jobs.words(files) .. "; do check_stop; cp -f -- \"$f\" \"$DIR/grid/\"; done") or "",
                "  if [ -d " .. q(icons) .. " ]; then cp -R -- " .. q(icons) .. " \"$DIR/icons\"; fi",
                "  if [ -d " .. q(frames) .. " ]; then cp -R -- " .. q(frames) .. " \"$DIR/frames\"; fi",
                "  rm -f " .. q(partial),
                "  zip_dir \"$DIR\" " .. q(partial),
                "  check_stop",
                "  mv -f " .. q(partial) .. " " .. q(zip),
                "  rm -rf \"$DIR\"",
            }, "\n"), "  rm -f " .. q(partial) .. "\n  rm -rf " .. q(dir))
            logger:info("backup started: " .. zip .. " (" .. #files .. " artwork files)")
            return { path = zip, files = #files }
        end
        start_job("backup", table.concat({
            "  $dir = " .. ps_quote(dir),
            "  $grid = Join-Path $dir 'grid'",
            "  New-Item -ItemType Directory -Path $grid -Force | Out-Null",
            "  foreach ($f in " .. ps_list(files) .. ") { Check-Stop; Copy-Item -LiteralPath $f -Destination $grid -Force }",
            "  if (Test-Path -LiteralPath " .. ps_quote(icons) .. ") { Copy-Item -LiteralPath " .. ps_quote(icons) .. " -Destination (Join-Path $dir 'icons') -Recurse -Force }",
            "  if (Test-Path -LiteralPath " .. ps_quote(frames) .. ") { Copy-Item -LiteralPath " .. ps_quote(frames) .. " -Destination (Join-Path $dir 'frames') -Recurse -Force }",
            "  if (Test-Path -LiteralPath " .. ps_quote(partial) .. ") { Remove-Item -LiteralPath " .. ps_quote(partial) .. " -Force }",
            -- Windows' own zip writer: Compress-Archive is missing or broken on some PCs
            "  Add-Type -AssemblyName System.IO.Compression.FileSystem",
            "  [IO.Compression.ZipFile]::CreateFromDirectory($dir, " .. ps_quote(partial) .. ")",
            "  Check-Stop",
            "  Move-Item -LiteralPath " .. ps_quote(partial) .. " -Destination " .. ps_quote(zip) .. " -Force",
            "  Remove-Item -LiteralPath $dir -Recurse -Force",
        }, "\n"), table.concat({
            "  Remove-Item -LiteralPath " .. ps_quote(partial) .. " -Force -ErrorAction SilentlyContinue",
            "  Remove-Item -LiteralPath " .. ps_quote(dir) .. " -Recurse -Force -ErrorAction SilentlyContinue",
        }, "\n"))
        logger:info("backup started: " .. zip .. " (" .. #files .. " artwork files)")
        return { path = zip, files = #files }
    end)
    if not ok then
        logger:error("backup failed: " .. tostring(result))
        return cjson.encode({ error = tostring(result) })
    end
    return cjson.encode(result)
end

-- The backups in every backup folder, newest first: {"dir": "...", "files": [{"name", "path"}]}
function ugi_backup_list()
    local dir, all = backup_dirs()
    local files, seen = {}, {}
    for _, folder in ipairs(all) do
        for _, entry in ipairs(fs.list(folder) or {}) do
            if entry.is_file and entry.name:lower():match("%.zip$") and not seen[entry.path] then
                seen[entry.path] = true
                files[#files + 1] = { name = entry.name, path = entry.path }
            end
        end
    end
    table.sort(files, function(a, b) return a.name > b.name end)
    return cjson.encode({ dir = dir, files = files })
end

-- Moves a backup to the Recycle Bin (it can still be taken back from there)
function ugi_backup_delete(a_zip)
    local zip = tostring(a_zip)
    if not zip:lower():match("%.zip$") or not fs.exists(zip) then return false end
    if platform.linux then return require("linux.files").trash(zip) end
    common.run_powershell_json("backup_delete", string.format(
        "Add-Type -AssemblyName Microsoft.VisualBasic; [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(%s, 'OnlyErrorDialogs', 'SendToRecycleBin'); ConvertTo-Json @('ok')",
        ps_quote(zip)))
    return not fs.exists(zip)
end

-- Windows' dialogs: the backend starts one and returns at once, the frontend then asks
-- ugi_dialog_result until it was answered (a call waiting for the user would time out after 30 seconds)
local DIALOG_FILES = { backup = "backup_pick.json", game = "game_pick.json", folder = "folder_pick.txt" }

local function dialog_out(name)
    return fs.join(paths.data_dir(), DIALOG_FILES[name])
end

-- The dialog needs a single-threaded apartment; Start-Process: a separate process the backend doesn't wait for
local function start_dialog(script, out)
    if fs.exists(out) then fs.remove(out) end
    common.run_powershell_json("dialog_start", string.format(
        "Start-Process -FilePath %s -ArgumentList '-STA -WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File \"%s\"' -WindowStyle Hidden; ConvertTo-Json @('ok')",
        ps_quote(common.POWERSHELL), script))
    return true
end

-- a_name: backup / game / folder. Returns {"pending":true} while the dialog is open, then
-- {"value": ...}: the backup file, the game's JSON {"path","name"}, or the folder ("" if cancelled)
function ugi_dialog_result(a_name)
    local name = tostring(a_name or "")
    if not DIALOG_FILES[name] then return cjson.encode({ value = "" }) end
    local out = dialog_out(name)
    if not fs.exists(out) then return '{"pending":true}' end
    local raw = (utils.read_file(out) or ""):gsub("^\239\187\191", ""):gsub("^%s+", ""):gsub("%s+$", "")
    fs.remove(out)
    local value = raw
    if platform.linux then
        value = require("linux.dialogs").answer(name, raw)
    elseif name == "backup" then
        local ok, list = pcall(cjson.decode, raw)
        value = ok and type(list) == "table" and tostring(list[1] or "") or ""
    elseif name == "game" then
        value = raw:match("^{") and raw or ""
    end
    return cjson.encode({ value = value })
end

-- Lets the user pick a backup file anywhere (Windows' own dialog, above Steam); answer: ugi_dialog_result("backup")
function ugi_backup_pick()
    local dir = paths.data_dir()
    local script = fs.join(dir, "backup_pick.ps1")
    local out = dialog_out("backup")
    if platform.linux then return require("linux.dialogs").start("backup", out, backup_dir()) end
    utils.write_file(script, string.format([[
Add-Type -AssemblyName System.Windows.Forms
# An invisible window always on top, in the middle of the screen: the dialog opens over it, in
# front of Steam (with an owner never shown, Windows may open it behind)
$owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false; FormBorderStyle = 'None'; Opacity = 0; StartPosition = 'CenterScreen'; Width = 1; Height = 1 }
$owner.Show()
$owner.Activate()
$dialog = New-Object System.Windows.Forms.OpenFileDialog
$dialog.Filter = 'UGI backup (*.zip)|*.zip'
$dialog.InitialDirectory = %s
$picked = if ($dialog.ShowDialog($owner) -eq 'OK') { $dialog.FileName } else { '' }
ConvertTo-Json @($picked) | Out-File -FilePath %s -Encoding utf8
]], ps_quote(backup_dir()), ps_quote(out)))
    return start_dialog(script, out)
end

-- Lets the user pick a game's program (Windows' own dialog, above Steam). Answer (ugi_dialog_result("game")):
-- JSON {"path": "...", "name": "..."} with the name the game probably has, or "" if cancelled.
-- The name: the product name written in the program, unless it is an engine's or a launcher's;
-- otherwise the game's folder (above "bin", "Binaries\Win64" and the like); otherwise the file name.
function ugi_pick_game()
    local dir = paths.data_dir()
    local script = fs.join(dir, "game_pick.ps1")
    local out = dialog_out("game")
    if platform.linux then return require("linux.dialogs").start("game", out) end
    utils.write_file(script, string.format([[
Add-Type -AssemblyName System.Windows.Forms
# An invisible window always on top, in the middle of the screen: the dialog opens over it, in
# front of Steam (with an owner never shown, Windows may open it behind)
$owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false; FormBorderStyle = 'None'; Opacity = 0; StartPosition = 'CenterScreen'; Width = 1; Height = 1 }
$owner.Show()
$owner.Activate()
$dialog = New-Object System.Windows.Forms.OpenFileDialog
$dialog.Filter = 'Program (*.exe)|*.exe'
if (-not $dialog.ShowDialog($owner).Equals([System.Windows.Forms.DialogResult]::OK)) { '' | Out-File -FilePath %s -Encoding utf8; return }
$path = $dialog.FileName
$generic = '^(unity|unityplayer|unreal|unreal engine|ue4|ue5|ue4game|ue5game|game|launcher|bootstrap(per)?|main|app|application|client|win64|x64|.*shipping.*)$'
$marks = "[" + [char]0xAE + [char]0x2122 + [char]0xA9 + "]"
$clean = { param($t) if ($t) { ($t -replace $marks, "" -replace '\s+', ' ').Trim() } else { "" } }
$info = (Get-Item -LiteralPath $path).VersionInfo
$name = ''
foreach ($candidate in @((& $clean $info.ProductName), (& $clean $info.FileDescription))) {
  if ($candidate -and $candidate.Length -ge 2 -and $candidate -notmatch $generic) { $name = $candidate; break }
}
if (-not $name) {
  $folder = Split-Path -Parent $path
  while ($folder -and (Split-Path -Leaf $folder) -match '^(bin|bin64|bin32|binaries|win64|win32|x64|x86|game|release|retail|shipping)$') { $folder = Split-Path -Parent $folder }
  if ($folder -and (Split-Path -Parent $folder)) { $name = Split-Path -Leaf $folder }
}
if (-not $name) { $name = [System.IO.Path]::GetFileNameWithoutExtension($path) }
@{ path = $path; name = $name } | ConvertTo-Json -Compress | Out-File -FilePath %s -Encoding utf8
]], ps_quote(out), ps_quote(out)))
    return start_dialog(script, out)
end

-- A folder chosen in Windows' dialog; answer: ugi_dialog_result("folder")
function ugi_pick_folder()
    local dir = paths.data_dir()
    local script = fs.join(dir, "folder_pick.ps1")
    local out = dialog_out("folder")
    if platform.linux then return require("linux.dialogs").start("folder", out) end
    utils.write_file(script, string.format([[
Add-Type -AssemblyName System.Windows.Forms
# An invisible window always on top, in the middle of the screen: the dialog opens over it, in
# front of Steam (with an owner never shown, Windows may open it behind)
$owner = New-Object System.Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false; FormBorderStyle = 'None'; Opacity = 0; StartPosition = 'CenterScreen'; Width = 1; Height = 1 }
$owner.Show()
$owner.Activate()
# The file dialog (the one "Choose" for a program uses, which comes to the front), set to pick a
# folder: the folder dialog opens behind Steam and blocks UGI until it is closed
$dialog = New-Object System.Windows.Forms.OpenFileDialog -Property @{ ValidateNames = $false; CheckFileExists = $false; CheckPathExists = $true; FileName = 'Folder' }
$picked = if ($dialog.ShowDialog($owner).Equals([System.Windows.Forms.DialogResult]::OK)) { Split-Path -Parent $dialog.FileName } else { '' }
$picked | Out-File -FilePath %s -Encoding utf8
]], ps_quote(out)))
    return start_dialog(script, out)
end

-- Starts the "unzip" job for a backup; ugi_backup_state then reads what it holds
function ugi_backup_open(a_zip)
    local dir = staging("restore")
    if platform.linux then
        local jobs = require("linux.jobs")
        -- Backups made on Windows name their files "grid\123p.png": put back in their folders
        jobs.start(paths.data_dir(), "unzip", table.concat({
            "  DIR=" .. jobs.quote(dir),
            "  unzip_to " .. jobs.quote(a_zip) .. " \"$DIR\"",
            "  for f in \"$DIR\"/*\\\\*; do",
            "    [ -f \"$f\" ] || continue",
            "    rel=$(printf '%s' \"${f#\"$DIR\"/}\" | tr '\\\\' '/')",
            "    mkdir -p \"$DIR/$(dirname \"$rel\")\"",
            "    mv -f \"$f\" \"$DIR/$rel\"",
            "  done",
        }, "\n"))
        return true
    end
    start_job("unzip", "  Add-Type -AssemblyName System.IO.Compression.FileSystem\n  [IO.Compression.ZipFile]::ExtractToDirectory("
        .. ps_quote(a_zip) .. ", " .. ps_quote(dir) .. ")")
    return true
end

-- The unpacked backup's state.json ("" if it isn't a UGI backup)
function ugi_backup_state()
    local state = fs.join(paths.data_dir(), "restore", "state.json")
    return fs.exists(state) and (utils.read_file(state) or "") or ""
end


-- Puts the unpacked artwork back (the "restore" job copies it). a_appids: JSON {"old appid": new appid}
-- for shortcuts created again with another id; b_steam: JSON list of Steam apps (their icons also go
-- to Steam's library cache). Returns {"files": n, "icons": {"appid": "icon path"}} with the shortcut
-- icons to set once the job is over, or {"error": "..."}
function ugi_backup_restore(a_appids, b_steam)
    local ok_map, map = pcall(cjson.decode, a_appids or "{}")
    if not ok_map or type(map) ~= "table" then map = {} end
    local ok_steam, steam = pcall(cjson.decode, b_steam or "[]")
    local is_steam = {}
    for _, appid in ipairs(ok_steam and type(steam) == "table" and steam or {}) do is_steam[tostring(appid)] = true end

    local ok, result = pcall(function()
        local dir = fs.join(paths.data_dir(), "restore")
        local sources, targets = {}, {}
        local function copy(from, to)
            sources[#sources + 1] = from
            targets[#targets + 1] = to
        end
        -- The Epic sign-in from the backup, unless an account is already signed in here (newer)
        local epic_saved, epic_here = fs.join(dir, EPIC_ACCOUNT), fs.join(paths.data_dir(), EPIC_ACCOUNT)
        if fs.exists(epic_saved) and not fs.exists(epic_here) then
            utils.write_file(epic_here, utils.read_file(epic_saved) or "")
            note("restore: Epic account sign-in put back")
        end

        local count = 0
        local grids = grid_dirs()
        for _, entry in ipairs(fs.exists(fs.join(dir, "grid")) and fs.list(fs.join(dir, "grid")) or {}) do
            local old, rest = string.match(entry.is_file and entry.name or "", "^(%d+)(.*)$")
            if old then
                local appid = tostring(map[old] or old)
                if is_steam[appid] and rest:match("^_icon%.") then
                    -- Steam games read their icon from more places than the grid folder
                    local f = io.open(entry.path, "rb")
                    local bytes = f and f:read("*a")
                    if f then f:close() end
                    if bytes then require("icons").write_icon(appid, bytes, rest:match("%.(%w+)$")) end
                else
                    for _, grid in ipairs(grids) do copy(entry.path, fs.join(grid, appid .. rest)) end
                end
                count = count + 1
            end
        end

        local icons = {}
        local icons_dir = fs.join(paths.data_dir(), "icons")
        if not fs.exists(icons_dir) then fs.create_directories(icons_dir) end
        for _, entry in ipairs(fs.exists(fs.join(dir, "icons")) and fs.list(fs.join(dir, "icons")) or {}) do
            local old, rest = string.match(entry.is_file and entry.name or "", "^(%d+)(_icon%..+)$")
            if old then
                local appid = tostring(map[old] or old)
                icons[appid] = fs.join(icons_dir, appid .. rest)
                copy(entry.path, icons[appid])
            end
        end

        -- Covers kept without their frame, under the shortcut's new appid
        local frames_dir = fs.join(paths.data_dir(), "frames")
        if not fs.exists(frames_dir) then fs.create_directories(frames_dir) end
        for _, entry in ipairs(fs.exists(fs.join(dir, "frames")) and fs.list(fs.join(dir, "frames")) or {}) do
            local old, rest = string.match(entry.is_file and entry.name or "", "^(%d+)(_%d+%.%w+)$")
            if old then copy(entry.path, fs.join(frames_dir, tostring(map[old] or old) .. rest)) end
        end

        if platform.linux then
            local jobs = require("linux.jobs")
            local lines = {}
            for i = 1, #sources do
                lines[#lines + 1] = "  cp -f -- " .. jobs.quote(sources[i]) .. " " .. jobs.quote(targets[i])
            end
            lines[#lines + 1] = "  rm -rf " .. jobs.quote(dir)
            jobs.start(paths.data_dir(), "restore", table.concat(lines, "\n"))
            note("restore: " .. count .. " pictures, " .. #sources .. " copies started")
            return { files = count, icons = icons }
        end
        start_job("restore", table.concat({
            "  $from = " .. ps_list(sources),
            "  $to = " .. ps_list(targets),
            "  for ($i = 0; $i -lt $from.Count; $i++) { Copy-Item -LiteralPath $from[$i] -Destination $to[$i] -Force }",
            "  Remove-Item -LiteralPath " .. ps_quote(dir) .. " -Recurse -Force",
        }, "\n"))
        note("restore: " .. count .. " pictures, " .. #sources .. " copies started")
        return { files = count, icons = icons }
    end)
    if not ok then
        note("restore failed: " .. tostring(result))
        logger:error("restore failed: " .. tostring(result))
        return cjson.encode({ error = tostring(result) })
    end
    return cjson.encode(result)
end

-- ---------- Steam's non-Steam shortcuts (shortcuts.vdf, binary VDF) ----------

-- Reads one binary VDF map: 0x00 = nested map, 0x01 = string, 0x02 = 32-bit integer, 0x08 = end
local function read_vdf_map(data, pos)
    local map = {}
    while pos <= #data do
        local kind = data:byte(pos)
        pos = pos + 1
        if kind == 8 then return map, pos end
        local key_end = data:find("\0", pos, true)
        if not key_end then return map, #data + 1 end
        local key = data:sub(pos, key_end - 1):lower()
        pos = key_end + 1
        if kind == 0 then
            map[key], pos = read_vdf_map(data, pos)
        elseif kind == 1 then
            local value_end = data:find("\0", pos, true) or #data + 1
            map[key] = data:sub(pos, value_end - 1)
            pos = value_end + 1
        elseif kind == 2 then
            local b1, b2, b3, b4 = data:byte(pos, pos + 3)
            map[key] = (b1 or 0) + (b2 or 0) * 256 + (b3 or 0) * 65536 + (b4 or 0) * 16777216
            pos = pos + 4
        else
            return map, #data + 1
        end
    end
    return map, pos
end

-- Every non-Steam shortcut of every Steam user: [{appid, name, exe, start_dir, launch_options}]
function ugi_shortcuts()
    local list = {}
    local userdata = fs.join(millennium.steam_path(), "userdata")
    for _, user in ipairs(fs.exists(userdata) and fs.list(userdata) or {}) do
        local path = fs.join(user.path, "config", "shortcuts.vdf")
        if user.is_directory and fs.exists(path) then
            local f = io.open(path, "rb")
            local data = f and f:read("*a") or ""
            if f then f:close() end
            local ok, root = pcall(read_vdf_map, data, 1)
            for _, entry in pairs(ok and type(root) == "table" and type(root.shortcuts) == "table" and root.shortcuts or {}) do
                if type(entry) == "table" and entry.appid then
                    list[#list + 1] = {
                        appid = entry.appid,
                        name = entry.appname or "",
                        exe = entry.exe or "",
                        start_dir = entry.startdir or "", -- keys are read in lowercase
                        launch_options = entry.launchoptions or "",
                    }
                end
            end
        end
    end
    return cjson.encode(list)
end

-- Before uninstalling: removes what UGI wrote in its data folder (icons, game information, scripts, logs)
function ugi_cleanup()
    local dir = paths.data_dir()
    for _, entry in ipairs(fs.list(dir) or {}) do
        if entry.is_directory then fs.remove_all(entry.path) else fs.remove(entry.path) end
    end
    logger:info("cleanup: data folder emptied")
    return true
end

-- Opens a folder in Explorer
function ugi_open_folder(a_path)
    if platform.linux then
        require("linux.files").open_folder(tostring(a_path))
        return true
    end
    utils.exec(string.format('explorer.exe "%s"', tostring(a_path):gsub('"', "")))
    return true
end

-- ---------- Steam apps whose artwork UGI changed (to reset them on removal) ----------

local function customized_path()
    return fs.join(paths.data_dir(), "customized.json")
end

local function customized()
    -- utils.read_file fails on a missing file
    local path = customized_path()
    if not fs.exists(path) then return {} end
    local ok, list = pcall(cjson.decode, utils.read_file(path) or "{}")
    return ok and type(list) == "table" and list or {}
end

function ugi_custom_mark(a_appid)
    local list = customized()
    list[tostring(a_appid)] = true
    utils.write_file(customized_path(), cjson.encode(list))
    return true
end

-- Apps with custom artwork in Steam's grid folder, whoever set it (Steam's own dialog, Easy SteamGrid,
-- UGI). Non-Steam shortcuts have the top bit of their id set and are left out.
function ugi_custom_scan()
    local found, ids = {}, {}
    for _, grid in ipairs(grid_dirs()) do
        for _, entry in ipairs(fs.list(grid) or {}) do
            local id = entry.is_file and fs.stem(entry.path):match("^(%d+)p?$")
                or entry.is_file and fs.stem(entry.path):match("^(%d+)_hero$")
                or entry.is_file and fs.stem(entry.path):match("^(%d+)_logo$")
                or entry.is_file and fs.stem(entry.path):match("^(%d+)_icon$")
            local appid = tonumber(id or "")
            if appid and appid < 2147483648 and not found[appid] then
                found[appid] = true
                ids[#ids + 1] = appid
            end
        end
    end
    return cjson.encode(ids)
end

-- Same as ugi_custom_mark for a JSON list of apps, in one call
function ugi_custom_mark_many(a_appids)
    local ok, appids = pcall(cjson.decode, a_appids or "[]")
    local list = customized()
    for _, appid in ipairs(ok and type(appids) == "table" and appids or {}) do list[tostring(appid)] = true end
    utils.write_file(customized_path(), cjson.encode(list))
    return true
end

function ugi_custom_list()
    local ids = {}
    for appid in pairs(customized()) do ids[#ids + 1] = tonumber(appid) end
    return cjson.encode(ids)
end
