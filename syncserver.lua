-- syncserver: serves one folder over rednet to any number of syncclient
-- computers, and takes changes from syncupload. Run "syncserver help".
package.path = "/" .. fs.combine(fs.getDir(shell.getRunningProgram()), "?.lua") .. ";" .. package.path
local cli = require("lib.cli")
local net = require("lib.net")
local tree = require("lib.tree")
local features = require("lib.features")
local auth = features.keys and require("lib.auth")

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
 -q, --quiet        don't print, only log to
                    /filesync-server.log

Clients get the folder when they start, when the
server starts and after every upload. Files
edited on this computer are noticed the next time
anyone asks the server for its files (e.g.
"syncupload ls").]] .. (features.keys and [[

Uploads need the admin key, setting filesync.key:
 set filesync.key <secret>
(the same on the computers you upload from). The
admin can make user keys for some folders only
("syncupload key"). Without an admin key anyone
can change the files.]] or [[

This is syncserver-lite: no keys, anyone with a
modem can change the files.]]) .. [[

Needs a modem (wireless, ender or wired).]]

local SPEC = {
  ["-n"] = { "name", "string" }, ["--name"] = { "name", "string" },
  ["-q"] = { "quiet" }, ["--quiet"] = { "quiet" },
}
local OPTS = { "--name", "--quiet" }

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
if root == "" or tree.inside(root, "rom") then printError("Choose a folder, not /" .. root); return end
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
local files = {}
local startedAt, changes = os.epoch("utc"), 0
local version = startedAt .. ".0"   -- changes whenever the folder does
local lastScan = 0
local clients = {}    -- computer ID -> { label, version, seen, errors }
local announceTimer

local function adminKey() return cli.key(false) end
local keys = auth and auth.store(adminKey)

-- Re-reads the folder (at most once a second unless `force`); returns true
-- if anything changed.
local function rescan(force)
  local now = os.epoch("utc")
  if not force and now - lastScan < 1000 then return false end
  lastScan = now
  if not fs.isDir(root) then fs.makeDir(root) end
  local new = tree.scan(root)
  if tree.equal(new, files) then return false end
  files = new
  changes = changes + 1
  version = startedAt .. "." .. changes
  return true
end

local function announce()
  rednet.broadcast({ type = "changed", name = name, version = version }, net.PROTOCOL)
  local n, bytes = tree.count(files)
  log("Sent change notice: %s, %s", tree.files(n), tree.size(bytes))
end

-- After a change, wait a moment before telling the clients, so a batch of
-- uploads leads to one sync instead of one per file.
local function changed()
  announceTimer = os.startTimer(1)
end

-- Who sent a changing request (nil plus a message if refused).
local function sender(req)
  if not keys then return { admin = true } end
  return keys.check(req)
end

-- Checks that `who` may change every path given; returns the cleaned
-- paths, or nil plus a message.
local function paths(who, ...)
  local out = {}
  for i, p in ipairs({ ... }) do
    local clean, err = tree.clean(p)
    if not clean then return nil, err end
    if keys and not keys.allowed(who, clean) then
      return nil, "Your key can't change " .. (clean == "" and "/" or clean)
    end
    out[i] = clean
  end
  return table.unpack(out)
end

local function who2s(id, who)
  return "#" .. id .. (who.user and " (" .. who.user .. ")" or "")
end

---------------------------------------------------------------------------
-- Requests
---------------------------------------------------------------------------
local handlers = {}

function handlers.hello()
  if rescan() then changed() end
  local n, bytes = tree.count(files)
  return { type = "hello", name = name, version = version, files = n, bytes = bytes,
           keys = keys and adminKey() ~= nil or false }
end

function handlers.manifest()
  if rescan() then changed() end
  return { type = "manifest", version = version, files = files }
end

function handlers.get(_, req)
  local path, err = tree.clean(req.path)
  if not path then return nil, err end
  local full = fs.combine(root, path)
  if not fs.exists(full) or fs.isDir(full) then return nil, "No file " .. path end
  local data = tree.read(full)
  if not data then return nil, "Can't read " .. path end
  return { type = "file", path = path, data = data }
end

function handlers.put(id, req)
  local who, err = sender(req)
  if not who then return nil, err end
  local path
  path, err = paths(who, req.path)
  if not path then return nil, err end
  if path == "" then return nil, "No file name given" end
  if type(req.data) ~= "string" then return nil, "No data" end
  if fs.isDir(fs.combine(root, path)) then return nil, path .. " is a folder" end
  local ok
  ok, err = tree.write(fs.combine(root, path), req.data)
  if not ok then return nil, err end
  log("%s uploaded %s (%s)", who2s(id, who), path, tree.size(#req.data))
  return { type = "done" }
end

function handlers.delete(id, req)
  local who, err = sender(req)
  if not who then return nil, err end
  local path
  path, err = paths(who, req.path)
  if not path then return nil, err end
  local full = fs.combine(root, path)
  if not fs.exists(full) then return nil, "No file or folder " .. path end
  if path == "" or (keys and keys.isOwnFolder(who, path)) then
    -- the whole folder / a user's own folder: empty it, keep the folder
    for _, f in ipairs(fs.list(full)) do fs.delete(fs.combine(full, f)) end
    log("%s emptied %s", who2s(id, who), path == "" and "everything" or path)
  else
    fs.delete(full)
    log("%s deleted %s", who2s(id, who), path)
  end
  return { type = "done" }
end

function handlers.move(id, req)
  local who, err = sender(req)
  if not who then return nil, err end
  local from, to = paths(who, req.path, req.to)
  if not from then return nil, to end
  if from == "" or to == "" then return nil, "Can't move the whole folder" end
  if keys and keys.isOwnFolder(who, from) then return nil, "Can't move your own folder" end
  if tree.inside(to, from) then return nil, "Can't move a folder into itself" end
  local src, dst = fs.combine(root, from), fs.combine(root, to)
  if not fs.exists(src) then return nil, "No file or folder " .. from end
  if fs.exists(dst) then return nil, to .. " already exists" end
  local parent = fs.getDir(dst)
  if parent ~= "" then tree.makeDir(parent) end
  local ok
  ok, err = pcall(fs.move, src, dst)
  if not ok then return nil, tostring(err) end
  log("%s moved %s to %s", who2s(id, who), from, to)
  return { type = "done" }
end

function handlers.mkdir(id, req)
  local who, err = sender(req)
  if not who then return nil, err end
  local path
  path, err = paths(who, req.path)
  if not path then return nil, err end
  if path == "" then return nil, "No folder name given" end
  local full = fs.combine(root, path)
  if fs.exists(full) and not fs.isDir(full) then return nil, path .. " is a file" end
  tree.makeDir(full)
  log("%s made folder %s", who2s(id, who), path)
  return { type = "done" }
end

function handlers.status()
  if rescan() then changed() end
  local list, now = {}, os.epoch("utc")
  for cid, c in pairs(clients) do
    list[#list + 1] = { id = cid, label = c.label, current = c.version == version,
                        ago = math.floor((now - c.seen) / 1000), errors = c.errors }
  end
  table.sort(list, function(a, b) return a.id < b.id end)
  return { type = "status", name = name, version = version, clients = list }
end

function handlers.synced(id, req)
  local first = clients[id] == nil
  local errors = tonumber(req.errors) or 0
  local label = type(req.label) == "string" and req.label or nil
  clients[id] = { label = label, version = req.version, seen = os.epoch("utc"), errors = errors }
  if first or req.version ~= version or errors > 0 then
    log("#%d%s is %s%s", id, label and " (" .. label .. ")" or "",
        req.version == version and "up to date" or "behind", errors > 0 and ", " .. errors .. " errors" or "")
  end
end

-- Changes to the files: the folder is re-read after each.
local CHANGES = { put = true, delete = true, move = true, mkdir = true }

---------------------------------------------------------------------------
-- Keys (admin only; not in syncserver-lite)
---------------------------------------------------------------------------
if keys then
  local function admin(req)
    if not adminKey() then return nil, "Set an admin key on the server first: set filesync.key <secret>" end
    local who, err = keys.check(req)
    if not who then return nil, err end
    if not who.admin then return nil, "Only the admin key can do that" end
    return who
  end

  local function makeFolders(list)
    for _, f in ipairs(list) do tree.makeDir(fs.combine(root, f)) end
  end

  local function newKey(req, name)
    local secret = auth.newSecret()
    keys.users[name].secret = secret
    keys.save()
    return { type = "key", name = name, sealed = auth.seal(adminKey(), req.mac, name .. ":" .. secret) }
  end

  function handlers.whoami(_, req)
    local who, err = sender(req)
    if not who then return nil, err end
    return { type = "whoami", admin = who.admin, open = who.open, user = who.user, folders = who.folders }
  end

  function handlers.keyadd(id, req)
    local ok, err = admin(req)
    if not ok then return nil, err end
    if not auth.validName(req.name) then return nil, "Names may have letters, digits, _ - . (32 at most)" end
    if keys.users[req.name] then return nil, "There already is a key called " .. req.name end
    local folders
    folders, err = auth.cleanFolders(req.folders)
    if not folders then return nil, err end
    makeFolders(folders)
    keys.users[req.name] = { folders = folders }
    log("#%d made key %s for %s", id, req.name, table.concat(folders, ", "))
    return newKey(req, req.name)
  end

  function handlers.keyset(id, req)
    local ok, err = admin(req)
    if not ok then return nil, err end
    local u = keys.users[req.name]
    if not u then return nil, "No key called " .. tostring(req.name) end
    local folders
    folders, err = auth.cleanFolders(req.folders)
    if not folders then return nil, err end
    makeFolders(folders)
    u.folders = folders
    keys.save()
    log("#%d gave key %s %s", id, req.name, table.concat(folders, ", "))
    return { type = "done" }
  end

  function handlers.keyrenew(id, req)
    local ok, err = admin(req)
    if not ok then return nil, err end
    if not keys.users[req.name] then return nil, "No key called " .. tostring(req.name) end
    log("#%d renewed key %s", id, req.name)
    return newKey(req, req.name)
  end

  function handlers.keyrm(id, req)
    local ok, err = admin(req)
    if not ok then return nil, err end
    if not keys.users[req.name] then return nil, "No key called " .. tostring(req.name) end
    keys.users[req.name] = nil
    keys.save()
    log("#%d removed key %s", id, req.name)
    return { type = "done" }
  end

  function handlers.keylist(_, req)
    local ok, err = admin(req)
    if not ok then return nil, err end
    local list = {}
    for _, n in ipairs(tree.keys(keys.users)) do
      list[#list + 1] = { name = n, folders = keys.users[n].folders }
    end
    return { type = "keylist", keys = list }
  end

  CHANGES.keyadd, CHANGES.keyset = true, true -- they may make folders
end

local function handle(id, req)
  local handler = type(req.type) == "string" and handlers[req.type]
  if not handler then
    if req.rid ~= nil then
      net.reply(id, req, { type = "error", ok = false, err = "This server can't do " .. tostring(req.type) })
    end
    return
  end
  local ok, answer, err = pcall(handler, id, req)
  if not ok then answer, err = nil, tostring(answer) end
  if answer and CHANGES[req.type] and rescan(true) then changed() end
  if req.rid == nil then return end -- "synced" has no answer
  net.reply(id, req, answer or { type = "error", ok = false, err = err })
end

---------------------------------------------------------------------------
-- Main loop
---------------------------------------------------------------------------
rescan(true)
local n, bytes = tree.count(files)
log("Serving /%s as \"%s\" from computer #%d", root, name, os.getComputerID())
log("%s, %s", tree.files(n), tree.size(bytes))
if not keys then
  log("syncserver-lite: anyone can upload")
elseif not adminKey() then
  log("No admin key set: anyone can upload (set filesync.key <secret>)")
end
announce()

while true do
  local ev = { os.pullEvent() }
  local isMsg, id, msg = net.message(ev)
  if isMsg then
    handle(id, msg)
  elseif ev[1] == "timer" and ev[2] == announceTimer then
    announceTimer = nil
    announce()
  end
end
