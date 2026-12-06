-- syncclient: keeps a folder on this computer an exact copy of the folder a
-- syncserver serves. Run "syncclient help".
package.path = "/" .. fs.combine(fs.getDir(shell.getRunningProgram()), "?.lua") .. ";" .. package.path
local cli = require("lib.cli")
local net = require("lib.net")
local tree = require("lib.tree")

local USAGE = [[
Usage:
 syncclient <folder> [options]
 syncclient setup <folder> [options]
                  start it like this at every boot
 syncclient help  this text
Options:
 -s, --server <name|id>  the server to copy
                    (default: setting
                    filesync.server, else the only
                    server there is)
 -r, --run <command>  run a program at the same
                    time, e.g. "adview ads -a"
                    (messages then only go to
                    /filesync-client.log)
 -q, --quiet        don't print, only log

The folder becomes an exact copy of the server's:
files the server doesn't have are DELETED.
It is updated at start-up and whenever the
server says something changed.
Needs a modem (wireless, ender or wired).]]

local SPEC = {
  ["-s"] = { "server", "string" }, ["--server"] = { "server", "string" },
  ["-r"] = { "run", "string" }, ["--run"] = { "run", "string" },
  ["-q"] = { "quiet" }, ["--quiet"] = { "quiet" },
}
local OPTS = { "--server", "--run", "--quiet" }

local function completeArgs(sh, index, text, previous)
  local c = cli.completion()
  if not c then return {} end
  local prev = previous[#previous]
  if prev == "-r" or prev == "--run" then return c.program(sh, text, previous, false) end
  if SPEC[prev] and SPEC[prev][2] then return {} end
  if text:sub(1, 1) == "-" then return c.choice(sh, text, previous, OPTS, true) end
  local out = {}
  if index == 1 then cli.addChoices(out, c.choice(sh, text, previous, { "help", "setup" }, true)) end
  return cli.addChoices(out, c.dir(sh, text, previous, true))
end
cli.registerCompletion(completeArgs)

---------------------------------------------------------------------------
-- Arguments
---------------------------------------------------------------------------
local args = { ... }
if args[1] == "--register" then return end
if #args == 0 or cli.isHelp(args[1]) then textutils.pagedPrint(USAGE); return end

local isSetup = args[1] == "setup"
if isSetup then table.remove(args, 1) end
local opts, rest = cli.parse(args, SPEC)
if not opts then printError(rest); return end
if #rest ~= 1 then printError("Give one folder (\"syncclient help\" for usage)"); return end
local root = shell.resolve(rest[1])
if root == "" or tree.inside(root, "rom") or tree.inside(root, "startup") then
  printError("Choose a folder of its own, not /" .. root .. ": everything the server doesn't have is deleted")
  return
end
if fs.exists(root) and not fs.isDir(root) then printError(root .. " is a file"); return end

if isSetup then
  for i, a in ipairs(args) do
    if a == rest[1] and not (SPEC[args[i - 1]] and SPEC[args[i - 1]][2]) then args[i] = "/" .. root; break end
  end
  local path, line = cli.startup("syncclient", args)
  if not path then printError(line); return end
  print("Wrote " .. path .. ":")
  print(" " .. line)
  print("It starts at every boot from now on.")
  return
end

local serverOpt = opts.server or settings.get("filesync.server")
local pinned = serverOpt and tonumber(serverOpt) -- a computer ID: only ever talk to it
local log = cli.logger(opts.quiet or opts.run ~= nil, "/filesync-client.log")

if net.open() == 0 then printError("No modem found: attach a wireless, ender or wired modem"); return end
if not fs.exists(root) then fs.makeDir(root) end

---------------------------------------------------------------------------
-- Syncing
---------------------------------------------------------------------------
local serverId = pinned
local pending = true   -- a sync is due
local lastError = nil  -- so a failing server isn't logged again every time
local retryTimer

-- Events that arrive while syncing: a change notice from the server makes
-- another sync due.
local function onEvent(ev)
  local isMsg, id, msg = net.message(ev)
  if isMsg and msg.type == "changed" then
    if serverId == nil and (serverOpt == nil or msg.name == serverOpt) then serverId = id end
    if id == serverId then pending = true end
  elseif ev[1] == "timer" and ev[2] == retryTimer then
    pending = true
  end
end

local function fail(err)
  if err ~= lastError then log("%s", err) end
  lastError = err
  if not pinned then serverId = nil end -- look the server up again next time
  return false
end

local function sync()
  if not serverId then
    local id, err = net.find(serverOpt)
    if not id then return fail(err) end
    serverId = id
  end
  local m, err = net.request(serverId, { type = "manifest" }, nil, onEvent)
  if not m then return fail(err) end
  if type(m.files) ~= "table" then return fail("Bad answer from server #" .. serverId) end
  if lastError then log("Connected to server #%d", serverId); lastError = nil end

  local here = tree.scan(root)
  local errors, got, removed = 0, 0, 0
  -- only paths that stay inside the folder
  local remote = {}
  for path, e in pairs(m.files) do
    if tree.clean(path) == path and path ~= "" and type(e) == "table" then remote[path] = e end
  end
  -- delete what the server doesn't have (parents come before children)
  for _, path in ipairs(tree.keys(here)) do
    local r, l = remote[path], here[path]
    local full = fs.combine(root, path)
    if (not r or (r.dir == true) ~= (l.dir == true)) and fs.exists(full) then
      fs.delete(full)
      removed = removed + 1
    end
  end
  -- folders, then files that are missing or different
  for _, path in ipairs(tree.keys(remote)) do
    local r, l = remote[path], here[path]
    if r.dir then
      tree.makeDir(fs.combine(root, path))
    elseif tree.differs(l, r) then
      local f, ferr = net.request(serverId, { type = "get", path = path }, nil, onEvent)
      if f and type(f.data) == "string" then
        local ok, werr = tree.write(fs.combine(root, path), f.data)
        if ok then got = got + 1 else errors = errors + 1; log("Can't write %s: %s", path, werr) end
      else
        errors = errors + 1
        log("Can't get %s: %s", path, ferr or "no data")
      end
    end
  end
  if got > 0 or removed > 0 then here = tree.scan(root) end
  if got > 0 or removed > 0 or errors > 0 then
    local n, bytes = tree.count(here)
    log("Synced: %d new/changed, %d removed%s. %s, %s", got, removed,
        errors > 0 and ", " .. errors .. " failed" or "", tree.files(n), tree.size(bytes))
  end
  rednet.send(serverId, { type = "synced", version = m.version, label = os.getComputerLabel(), errors = errors },
              net.PROTOCOL)
  return errors == 0
end

local function run()
  log("Keeping /%s in sync with %s", root,
      serverOpt and "server " .. serverOpt or "the server")
  while true do
    if pending then
      pending = false
      if not sync() then retryTimer = os.startTimer(10) end
    end
    onEvent({ os.pullEvent() })
  end
end

if opts.run then
  print("Syncing /" .. root .. " in the background, log: /filesync-client.log")
  parallel.waitForAny(run, function() shell.run(opts.run) end)
else
  run()
end
