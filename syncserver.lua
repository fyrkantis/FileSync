-- syncserver: serves one folder over rednet to any number of syncclient
-- computers, and takes changes from syncupload. Run "syncserver help".
package.path = "/" .. fs.combine(fs.getDir(shell.getRunningProgram()), "?.lua") .. ";" .. package.path
local cli = require("lib.cli")
local net = require("lib.net")
local tree = require("lib.tree")
local hash = require("lib.hash")

local USAGE = [[
Usage:
 syncserver <folder> [options]
 syncserver setup <folder> [options]
                  start it like this at every boot
 syncserver help  this text
Options:
 -n, --name <name>  server name clients look for
                    (default: setting
                    filesync.name, else "main")
 -i, --interval <s> look for changes made on
                    this computer every s seconds
                    (default 5, 0 = never)
 -q, --quiet        don't print, only log to
                    /filesync-server.log

Clients get the folder when they start, when the
server starts and after every change (uploads, or
files edited on this computer).
Uploads need the key in setting filesync.key,
set it with: set filesync.key <secret>
(the same on every computer running syncupload).
Without a key anyone can change the files.
Needs a modem (wireless, ender or wired).]]

local SPEC = {
  ["-n"] = { "name", "string" }, ["--name"] = { "name", "string" },
  ["-i"] = { "interval", "number" }, ["--interval"] = { "interval", "number" },
  ["-q"] = { "quiet" }, ["--quiet"] = { "quiet" },
}
local OPTS = { "--name", "--interval", "--quiet" }

local function completeArgs(sh, index, text, previous)
  local c = cli.completion()
  if not c then return {} end
  local prev = previous[#previous]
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
if #rest ~= 1 then printError("Give one folder (\"syncserver help\" for usage)"); return end
local root = shell.resolve(rest[1])
if root == "" or root == "rom" or tree.inside(root, "rom") then printError("Choose a folder, not " .. (root == "" and "/" or root)); return end
if fs.exists(root) and not fs.isDir(root) then printError(root .. " is a file"); return end

if isSetup then
  -- the folder as an absolute path, since start-up runs in /
  for i, a in ipairs(args) do
    if a == rest[1] and not (SPEC[args[i - 1]] and SPEC[args[i - 1]][2]) then args[i] = "/" .. root; break end
  end
  local path, line = cli.startup("syncserver", args)
  if not path then printError(line); return end
  print("Wrote " .. path .. ":")
  print(" " .. line)
  print("It starts at every boot from now on.")
  return
end

local name = opts.name or settings.get("filesync.name") or "main"
local interval = opts.interval or 5
local log = cli.logger(opts.quiet, "/filesync-server.log")

if net.open() == 0 then printError("No modem found: attach a wireless, ender or wired modem"); return end
if not fs.exists(root) then fs.makeDir(root) end
local hostOk, hostErr = pcall(rednet.host, net.PROTOCOL, name)
if not hostOk then
  printError("Can't use the name " .. name .. ": " .. tostring(hostErr))
  printError("Another server already has it? Choose another with -n")
  return
end

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------
local files, digest = {}, nil
local nonces = {}     -- computer ID -> the nonce its next signed request must use
local clients = {}    -- computer ID -> { label, digest, seen, errors }
local queue = {}      -- events that arrived while we were busy
local announceTimer, scanTimer

local yield = cli.yielder(function(ev) queue[#queue + 1] = ev end)

-- Re-reads the folder; returns true if anything changed.
local function rescan()
  if not fs.isDir(root) then fs.makeDir(root) end
  files = tree.scan(root, files, yield)
  local d = tree.digest(files)
  if d ~= digest then digest = d; return true end
  return false
end

local function announce()
  rednet.broadcast({ type = "changed", name = name, digest = digest }, net.PROTOCOL)
  local n, bytes = tree.count(files)
  log("Sent change notice: %s, %s (%s)", tree.files(n), tree.size(bytes), digest)
end

-- After a change, wait a moment before telling the clients, so a batch of
-- uploads leads to one sync instead of one per file.
local function changed()
  announceTimer = os.startTimer(1)
end

local function newNonce(id)
  nonces[id] = net.token()
  return nonces[id]
end

-- Checks a changing request's signature. Returns true, or nil plus a message.
local function authorised(id, req)
  local key = cli.key(false)
  if not key then return true end
  local nonce = nonces[id]
  nonces[id] = nil
  if not nonce or type(req.mac) ~= "string" then return nil, "This server needs a key" end
  if hash.hmac(key, net.signed(nonce, req)) ~= req.mac then return nil, "Wrong key" end
  return true
end

---------------------------------------------------------------------------
-- Requests
---------------------------------------------------------------------------
local handlers = {}

function handlers.hello(id)
  local n, bytes = tree.count(files)
  return { type = "hello", name = name, digest = digest, files = n, bytes = bytes,
           needsKey = cli.key(false) ~= nil, nonce = newNonce(id) }
end

function handlers.manifest()
  return { type = "manifest", digest = digest, files = tree.public(files) }
end

function handlers.get(_, req)
  local path, err = tree.clean(req.path)
  if not path then return nil, err end
  local e = files[path]
  if not e or e.dir then return nil, "No file " .. path end
  local data = tree.read(fs.combine(root, path))
  if not data then return nil, "Can't read " .. path end
  return { type = "file", path = path, data = data, crc = hash.crc32(data, yield) }
end

function handlers.put(id, req)
  local ok, err = authorised(id, req)
  if not ok then return nil, err end
  local path
  path, err = tree.clean(req.path)
  if not path then return nil, err end
  if path == "" then return nil, "No file name given" end
  if type(req.data) ~= "string" then return nil, "No data" end
  if hash.crc32(req.data, yield) ~= req.crc then return nil, "Damaged in transfer, try again" end
  ok, err = tree.write(fs.combine(root, path), req.data)
  if not ok then return nil, err end
  log("#%d uploaded %s (%s)", id, path, tree.size(#req.data))
  return { type = "done" }
end

function handlers.delete(id, req)
  local ok, err = authorised(id, req)
  if not ok then return nil, err end
  local path
  path, err = tree.clean(req.path)
  if not path then return nil, err end
  local full = fs.combine(root, path)
  if path == "" then
    for _, f in ipairs(fs.list(root)) do fs.delete(fs.combine(root, f)) end
    log("#%d deleted everything", id)
  else
    if not fs.exists(full) then return nil, "No file or folder " .. path end
    fs.delete(full)
    log("#%d deleted %s", id, path)
  end
  return { type = "done" }
end

function handlers.move(id, req)
  local ok, err = authorised(id, req)
  if not ok then return nil, err end
  local from, to
  from, err = tree.clean(req.path)
  if not from then return nil, err end
  to, err = tree.clean(req.to)
  if not to then return nil, err end
  if from == "" or to == "" then return nil, "Can't move the whole folder" end
  if tree.inside(to, from) then return nil, "Can't move a folder into itself" end
  local src, dst = fs.combine(root, from), fs.combine(root, to)
  if not fs.exists(src) then return nil, "No file or folder " .. from end
  if fs.exists(dst) then return nil, to .. " already exists" end
  local parent = fs.getDir(dst)
  if parent ~= "" then tree.makeDir(parent) end
  ok, err = pcall(fs.move, src, dst)
  if not ok then return nil, tostring(err) end
  log("#%d moved %s to %s", id, from, to)
  return { type = "done" }
end

function handlers.mkdir(id, req)
  local ok, err = authorised(id, req)
  if not ok then return nil, err end
  local path
  path, err = tree.clean(req.path)
  if not path then return nil, err end
  if path == "" then return nil, "No folder name given" end
  local full = fs.combine(root, path)
  if fs.exists(full) and not fs.isDir(full) then return nil, path .. " is a file" end
  tree.makeDir(full)
  log("#%d made folder %s", id, path)
  return { type = "done" }
end

function handlers.status()
  local list, now = {}, os.epoch("utc")
  for cid, c in pairs(clients) do
    list[#list + 1] = { id = cid, label = c.label, current = c.digest == digest,
                        ago = math.floor((now - c.seen) / 1000), errors = c.errors }
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  return { type = "status", name = name, digest = digest, clients = list }
end

function handlers.synced(id, req)
  local first = clients[id] == nil
  clients[id] = { label = type(req.label) == "string" and req.label or nil, digest = req.digest,
                  seen = os.epoch("utc"), errors = tonumber(req.errors) or 0 }
  if first or req.digest ~= digest or (tonumber(req.errors) or 0) > 0 then
    log("#%d%s is %s%s", id, req.label and " (" .. tostring(req.label) .. ")" or "",
        req.digest == digest and "up to date" or "behind",
        (tonumber(req.errors) or 0) > 0 and ", " .. req.errors .. " errors" or "")
  end
end

local CHANGES = { put = true, delete = true, move = true, mkdir = true }

local function handle(id, req)
  local handler = type(req.type) == "string" and handlers[req.type]
  if not handler then return end
  local ok, answer, err = pcall(handler, id, req)
  if not ok then answer, err = nil, tostring(answer) end
  if req.rid == nil then return end -- "synced" and anything else without an answer
  if not answer then
    answer = { type = "error", ok = false, err = err }
    if CHANGES[req.type] then answer.nonce = newNonce(id) end
  elseif CHANGES[req.type] then
    answer.nonce = newNonce(id)
    if rescan() then changed() end
  end
  net.reply(id, req, answer)
end

---------------------------------------------------------------------------
-- Main loop
---------------------------------------------------------------------------
rescan()
local n, bytes = tree.count(files)
log("Serving /%s as \"%s\" from computer #%d", root, name, os.getComputerID())
log("%s, %s", tree.files(n), tree.size(bytes))
if not cli.key(false) then log("No key set: anyone can upload (set filesync.key <secret>)") end
announce()
if interval > 0 then scanTimer = os.startTimer(interval) end

while true do
  local ev = table.remove(queue, 1) or { os.pullEvent() }
  local isMsg, id, msg = net.message(ev)
  if isMsg then
    handle(id, msg)
  elseif ev[1] == "timer" and ev[2] == announceTimer then
    announceTimer = nil
    announce()
  elseif ev[1] == "timer" and ev[2] == scanTimer then
    if rescan() then
      log("Files changed on this computer")
      changed()
    end
    scanTimer = os.startTimer(interval)
  end
end
