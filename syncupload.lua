-- syncupload: adds, removes and lists the files on a syncserver from any
-- computer with a modem. Run "syncupload help".
package.path = "/" .. fs.combine(fs.getDir(shell.getRunningProgram()), "?.lua") .. ";" .. package.path
local cli = require("lib.cli")
local net = require("lib.net")
local tree = require("lib.tree")
local features = require("lib.features")
local auth = features.keys and require("lib.auth")

local USAGE = [[
Usage:
 syncupload ls [path]      list the server's files
 syncupload put <file|folder> [path]
                  upload to path (default: same
                  name); a folder's files go into
                  folder path, only new/changed
   -m, --mirror   also delete what's in the
                  server's folder but not here
 syncupload get <path> [to]  download
 syncupload rm <path> ...  delete files/folders
                  (/ = everything, asks first)
 syncupload mv <path> <to> move or rename
 syncupload mkdir <path>   make a folder
 syncupload status         server and clients
]] .. (features.keys and [[
 syncupload login [file]   save your key here
 syncupload whoami         what your key may do
 syncupload key ...        user keys (admin):
   key add <name> <folder> ... [-o <file>]
                  new key for these folders
   key set <name> <folder> ...  change folders
   key renew <name> [-o <file>]  new secret
   key rm <name>
   key list
]] or "") .. [[
 syncupload setup          completion at boot
 syncupload help           this text
Options:
 -s, --server <name|id>  default: setting
                  filesync.server, else the only one
 -y, --yes        don't ask before overwriting or
                  deleting everything

Paths on the server are relative to its folder.
Changes reach all clients within seconds.]] .. (features.keys and [[

Your key is setting filesync.key: the admin key
(the server's filesync.key) can change anything,
a user key ("name:secret", from "key add") only
its folders. -o writes a new key to a file (e.g.
on a floppy disk) for "syncupload login <file>".]] or [[

This is syncupload-lite: no keys (it only works
with servers that don't use any).]])

local SPEC = {
  ["-s"] = { "server", "string" }, ["--server"] = { "server", "string" },
  ["-m"] = { "mirror" }, ["--mirror"] = { "mirror" },
  ["-y"] = { "yes" }, ["--yes"] = { "yes" },
  ["-o"] = { "output", "string" }, ["--output"] = { "output", "string" },
}
local COMMANDS = { "ls", "put", "get", "rm", "mv", "mkdir", "status", "setup", "help" }
if features.keys then cli.addChoices(COMMANDS, { "login", "whoami", "key" }) end

local function completeArgs(sh, index, text, previous)
  local c = cli.completion()
  if not c then return {} end
  local prev = previous[#previous]
  if prev == "-s" or prev == "--server" then return {} end
  if prev == "-o" or prev == "--output" then return c.file(sh, text, previous, false) end
  if text:sub(1, 1) == "-" then
    local o = { "--server", "--yes" }
    if previous[2] == "put" then o[#o + 1] = "--mirror" end
    if previous[2] == "key" then o[#o + 1] = "--output" end
    return c.choice(sh, text, previous, o, true)
  end
  if index == 1 then return c.choice(sh, text, previous, COMMANDS, true) end
  if previous[2] == "key" and index == 2 then
    return c.choice(sh, text, previous, { "add", "set", "renew", "rm", "list" }, true)
  end
  -- local paths: what put uploads, where get saves to, login's key file
  if (previous[2] == "put" and index == 2) or (previous[2] == "get" and index == 3)
     or (previous[2] == "login" and index == 2) then
    return c.dirOrFile(sh, text, previous, true)
  end
  return {}
end
cli.registerCompletion(completeArgs)

local function colour(c)
  if term.isColour() then term.setTextColour(c) end
end

local function ask(question, yes)
  if yes then return true end
  colour(colours.yellow)
  write(question .. " [y/N] ")
  colour(colours.white)
  local a = read()
  return a:lower():sub(1, 1) == "y"
end

---------------------------------------------------------------------------
-- Talking to the server
---------------------------------------------------------------------------
local server = {}  -- id, name, keys (uploads need one), key (ours), files, bytes

local function connect(which)
  if net.open() == 0 then error("No modem found: attach a wireless, ender or wired modem", 0) end
  local id, err = net.find(which or settings.get("filesync.server"))
  if not id then error(err, 0) end
  local hello
  hello, err = net.request(id, { type = "hello" })
  if not hello then error(err, 0) end
  server = { id = id, name = hello.name, keys = hello.keys, files = hello.files, bytes = hello.bytes }
end

local function request(msg)
  local answer, err = net.request(server.id, msg)
  if not answer then error(err, 0) end
  return answer
end

-- Sends a request signed with our key (if the server wants one). Returns
-- the answer, or nil plus the server's message. Key problems stop the
-- command.
local function signed(msg)
  if server.keys then
    if not auth then error("This server uses keys: use the full syncupload, not -lite", 0) end
    server.key = server.key or cli.key(true)
    if not server.key then error("No key given", 0) end
    auth.sign(server.key, msg)
  end
  local answer, err = net.request(server.id, msg)
  if not answer and (err == "Wrong key" or err == "This server needs a key" or err:find("^Request ")) then
    error(err, 0)
  end
  return answer, err
end

-- A signed change: returns true, or false plus the server's message.
local function change(msg)
  local answer, err = signed(msg)
  return answer ~= nil, err
end

local function manifest()
  return request({ type = "manifest" }).files
end

local function remotePath(p)
  local clean, err = tree.clean(p or "")
  if not clean then error(err, 0) end
  return clean
end

---------------------------------------------------------------------------
-- Commands
---------------------------------------------------------------------------
local commands = {}

function commands.ls(rest)
  local base = remotePath(rest[1])
  local files = manifest()
  if base ~= "" and not files[base] then error("No file or folder " .. base .. " on the server", 0) end
  local lines, total, count = {}, 0, 0
  local isColour = term.isColour()
  colour(colours.yellow)
  print(("%s (#%d)%s"):format(server.name, server.id, base ~= "" and ": " .. base or ""))
  colour(colours.white)
  local width = term.getSize()
  for _, path in ipairs(tree.keys(files)) do
    if tree.inside(path, base) and path ~= base or (base == path and not files[path].dir) then
      local e = files[path]
      local rel = base ~= "" and path ~= base and path:sub(#base + 2) or path
      local depth = select(2, rel:gsub("/", ""))
      local label = (" "):rep(depth * 2 + 1) .. fs.getName(rel) .. (e.dir and "/" or "")
      if e.dir then
        lines[#lines + 1] = { label, colours.lightBlue }
      else
        local size = tree.size(e.size)
        lines[#lines + 1] = { label .. (" "):rep(math.max(1, width - #label - #size)) .. size, colours.white }
        total, count = total + e.size, count + 1
      end
    end
  end
  local _, height = term.getSize()
  for i, l in ipairs(lines) do
    if isColour then term.setTextColour(l[2]) end
    print(l[1])
    if i % (height - 2) == 0 and i < #lines then
      colour(colours.lightGrey)
      write("Any key for more")
      os.pullEvent("key")
      if term.clearLine then term.clearLine(); term.setCursorPos(1, select(2, term.getCursorPos())) else print() end
    end
  end
  colour(colours.lightGrey)
  print(("%s, %s"):format(tree.files(count), tree.size(total)))
  colour(colours.white)
end

-- Uploads one local file; returns true if it worked.
local function putFile(localPath, path)
  local data = tree.read(localPath)
  if not data then printError("Can't read " .. localPath); return false end
  write(("%s (%s) "):format(path, tree.size(#data)))
  local ok, err = change({ type = "put", path = path, data = data })
  if ok then colour(colours.green); print("ok") else colour(colours.red); print(err) end
  colour(colours.white)
  return ok
end

function commands.put(rest, opts)
  if not rest[1] then error("put what? (syncupload put <file|folder> [path])", 0) end
  local src = shell.resolve(rest[1])
  if not fs.exists(src) then error("No file or folder " .. rest[1], 0) end
  if src == "" then error("Can't upload the whole computer: choose a folder", 0) end
  local files = manifest()
  local target = rest[2] and remotePath(rest[2]) or fs.getName(src)

  if not fs.isDir(src) then
    -- into a folder that exists (or "path/" or "/"), keeping the name
    if target == "" or (files[target] and files[target].dir) or (rest[2] or ""):sub(-1) == "/" then
      target = fs.combine(target, fs.getName(src))
    end
    if files[target] and files[target].dir then error(target .. " is a folder on the server", 0) end
    if not putFile(src, target) then error("Upload failed", 0) end
    return
  end

  -- a folder: only what's new, or changed here since it was last uploaded
  -- (all computers on a Minecraft server share one clock)
  local here = tree.scan(src)
  local sent, same, failed, deleted = 0, 0, 0, 0
  if target ~= "" and files[target] and not files[target].dir then
    error(target .. " is a file on the server", 0)
  end
  if target ~= "" and not files[target] then change({ type = "mkdir", path = target }) end
  for _, rel in ipairs(tree.keys(here)) do
    local e, path = here[rel], target == "" and rel or target .. "/" .. rel
    local r = files[path]
    if e.dir then
      if not r or not r.dir then
        if r then change({ type = "delete", path = path }) end
        local ok, err = change({ type = "mkdir", path = path })
        if not ok then printError(path .. ": " .. err); failed = failed + 1 end
      end
    elseif not tree.differs(r, e) then
      same = same + 1
    else
      if r and r.dir then change({ type = "delete", path = path }) end
      if putFile(fs.combine(src, rel), path) then sent = sent + 1 else failed = failed + 1 end
    end
  end
  if opts.mirror then
    local gone = {}
    for path in pairs(files) do
      if path ~= target and tree.inside(path, target) then
        local rel = target == "" and path or path:sub(#target + 2)
        if not here[rel] then gone[#gone + 1] = path end
      end
    end
    table.sort(gone)
    local lastDeleted
    for _, path in ipairs(gone) do
      if not (lastDeleted and tree.inside(path, lastDeleted)) then
        local ok, err = change({ type = "delete", path = path })
        if ok then
          colour(colours.orange); print("deleted " .. path); colour(colours.white)
          deleted, lastDeleted = deleted + 1, path
        else
          printError(path .. ": " .. err); failed = failed + 1
        end
      end
    end
  end
  print(("%d uploaded, %d unchanged%s%s"):format(sent, same,
    opts.mirror and ", " .. deleted .. " deleted" or "", failed > 0 and ", " .. failed .. " FAILED" or ""))
  if failed > 0 then error("Some changes failed", 0) end
end

function commands.get(rest, opts)
  if not rest[1] then error("get what? (syncupload get <path> [to])", 0) end
  local path = remotePath(rest[1])
  local files = manifest()
  local e = path == "" and { dir = true } or files[path]
  if not e then error("No file or folder " .. path .. " on the server", 0) end
  local dest = shell.resolve(rest[2] or (path == "" and server.name or fs.getName(path)))
  local function fetch(remote, to)
    local f = request({ type = "get", path = remote })
    local ok, err = tree.write(to, f.data)
    if not ok then error(err, 0) end
    print(("%s -> /%s (%s)"):format(remote, to, tree.size(#f.data)))
  end
  if not e.dir then
    if fs.isDir(dest) then dest = fs.combine(dest, fs.getName(path)) end
    if fs.exists(dest) and not ask("Overwrite /" .. dest .. "?", opts.yes) then return end
    fetch(path, dest)
    return
  end
  local n = 0
  for _, p in ipairs(tree.keys(files)) do
    if p ~= path and tree.inside(p, path) then
      local to = fs.combine(dest, path == "" and p or p:sub(#path + 2))
      if files[p].dir then tree.makeDir(to) else fetch(p, to); n = n + 1 end
    end
  end
  tree.makeDir(dest)
  print(("%s saved in /%s"):format(tree.files(n), dest))
end

function commands.rm(rest, opts)
  if not rest[1] then error("rm what? (syncupload rm <path>)", 0) end
  local any = false
  for _, p in ipairs(rest) do
    local path = remotePath(p)
    if path == "" and not ask("Delete EVERYTHING on server " .. server.name .. "?", opts.yes) then return end
    local ok, err = change({ type = "delete", path = path })
    if ok then print("Deleted " .. (path == "" and "everything" or path)) else printError(err) end
    any = any or ok
  end
  if not any then error("Nothing deleted", 0) end
end

function commands.mv(rest)
  if #rest ~= 2 then error("syncupload mv <path> <to>", 0) end
  local from, to = remotePath(rest[1]), remotePath(rest[2])
  local files = manifest()
  -- "mv a.adi folder" moves into a folder that exists
  if files[to] and files[to].dir then to = fs.combine(to, fs.getName(from)) end
  local ok, err = change({ type = "move", path = from, to = to })
  if not ok then error(err, 0) end
  print(("Moved %s to %s"):format(from, to))
end

function commands.mkdir(rest)
  if not rest[1] then error("syncupload mkdir <path>", 0) end
  for _, p in ipairs(rest) do
    local ok, err = change({ type = "mkdir", path = remotePath(p) })
    if not ok then error(err, 0) end
  end
end

function commands.status()
  local s = request({ type = "status" })
  colour(colours.yellow)
  print(("Server %s (#%d): %s, %s"):format(server.name, server.id, tree.files(server.files or 0),
    tree.size(server.bytes or 0)))
  colour(colours.white)
  print(server.keys and "Uploads need a key" or "No keys: anyone can upload")
  if #s.clients == 0 then print("No clients have checked in yet"); return end
  local rows = { colours.lightGrey, { "ID", "Label", "State", "Seen" } }
  local function ago(sec)
    if sec < 60 then return sec .. "s ago" end
    if sec < 3600 then return math.floor(sec / 60) .. "m ago" end
    return math.floor(sec / 3600) .. "h ago"
  end
  local upToDate = 0
  for _, c in ipairs(s.clients) do
    local state = c.current and "current" or "behind"
    if c.errors and c.errors > 0 then state = state .. " (" .. c.errors .. " err)" end
    rows[#rows + 1] = c.current and (c.errors or 0) == 0 and colours.green or colours.orange
    rows[#rows + 1] = { "#" .. c.id, c.label or "-", state, ago(c.ago) }
    if c.current then upToDate = upToDate + 1 end
  end
  textutils.pagedTabulate(table.unpack(rows))
  colour(colours.white)
  print(("%d of %d clients up to date"):format(upToDate, #s.clients))
end

---------------------------------------------------------------------------
-- Keys (not in syncupload-lite)
---------------------------------------------------------------------------
if features.keys then
  local function describe(who)
    if who.open then
      print("The server has no admin key: anyone can change everything")
    elseif who.admin then
      print("Admin key: you can change everything and manage keys")
    else
      print(("Key %s: you can change %s"):format(who.user, table.concat(who.folders, ", ")))
    end
  end

  function commands.whoami()
    if not server.keys then describe({ open = true }); return end
    local who, err = signed({ type = "whoami" })
    if not who then error(err, 0) end
    describe(who)
  end

  -- "login [file]": saves a key (typed, or read from a file) as this
  -- computer's filesync.key, after checking it with the server.
  function commands.login(rest)
    local key
    if rest[1] then
      key = tree.read(shell.resolve(rest[1]))
      if not key then error("Can't read " .. rest[1], 0) end
      key = key:match("^%s*(.-)%s*$")
    else
      write("Key: ")
      key = read("*")
    end
    if key == "" then error("No key given", 0) end
    if server.keys then
      server.key = key
      local who, err = signed({ type = "whoami" })
      if not who then error(err, 0) end
      describe(who)
    end
    settings.set("filesync.key", key)
    settings.save()
    print("Saved as setting filesync.key")
  end

  -- Shows a new key and writes it to `file` if given.
  local function showKey(msg, answer, file)
    local key = auth.unseal(server.key, msg.mac, answer.sealed)
    colour(colours.yellow)
    print("Key for " .. answer.name .. ":")
    print(" " .. key)
    colour(colours.white)
    if file then
      local path = shell.resolve(file)
      local f = fs.open(path, "w")
      if not f then error("Can't write " .. file, 0) end
      f.write(key .. "\n")
      f.close()
      print("Written to /" .. path .. ", for:")
      print(" syncupload login /" .. path)
    else
      print("On their computer: syncupload login")
    end
  end

  local function needAdmin()
    if not server.keys then
      error("The server has no admin key (set filesync.key on it), or is syncserver-lite", 0)
    end
  end

  local keyCommands = {}

  function keyCommands.add(rest, opts)
    if #rest < 2 then error("syncupload key add <name> <folder> ...", 0) end
    local msg = { type = "keyadd", name = rest[1], folders = { table.unpack(rest, 2) } }
    local answer, err = signed(msg)
    if not answer then error(err, 0) end
    showKey(msg, answer, opts.output)
  end

  function keyCommands.set(rest)
    if #rest < 2 then error("syncupload key set <name> <folder> ...", 0) end
    local answer, err = signed({ type = "keyset", name = rest[1], folders = { table.unpack(rest, 2) } })
    if not answer then error(err, 0) end
    print(("Key %s can now change %s"):format(rest[1], table.concat(rest, ", ", 2)))
  end

  function keyCommands.renew(rest, opts)
    if #rest ~= 1 then error("syncupload key renew <name>", 0) end
    local msg = { type = "keyrenew", name = rest[1] }
    local answer, err = signed(msg)
    if not answer then error(err, 0) end
    print("The old key of " .. rest[1] .. " no longer works.")
    showKey(msg, answer, opts.output)
  end

  function keyCommands.rm(rest)
    if #rest ~= 1 then error("syncupload key rm <name>", 0) end
    local answer, err = signed({ type = "keyrm", name = rest[1] })
    if not answer then error(err, 0) end
    print("Removed key " .. rest[1] .. " (their files stay)")
  end

  function keyCommands.list()
    local answer, err = signed({ type = "keylist" })
    if not answer then error(err, 0) end
    if #answer.keys == 0 then print("No user keys yet (syncupload key add)"); return end
    for _, k in ipairs(answer.keys) do
      colour(colours.yellow); write(k.name)
      colour(colours.white); print(": " .. table.concat(k.folders, ", "))
    end
  end

  function commands.key(rest, opts)
    local sub = table.remove(rest, 1)
    if not keyCommands[sub] then error("syncupload key add|set|renew|rm|list", 0) end
    needAdmin()
    keyCommands[sub](rest, opts)
  end
end

---------------------------------------------------------------------------
-- Main
---------------------------------------------------------------------------
local args = { ... }
if args[1] == "--register" then return end
if #args == 0 or cli.isHelp(args[1]) then textutils.pagedPrint(USAGE); return end
if args[1] == "setup" then cli.setupCompletion("syncupload"); return end

local cmd = table.remove(args, 1)
if not commands[cmd] then printError("Unknown command " .. cmd .. " (\"syncupload help\" for usage)"); return end
local opts, rest = cli.parse(args, SPEC)
if not opts then printError(rest); return end
if opts.mirror and cmd ~= "put" then printError("--mirror only goes with put"); return end
if opts.output and cmd ~= "key" then printError("--output only goes with key add/renew"); return end

local ok, err = pcall(function()
  connect(opts.server)
  commands[cmd](rest, opts)
end)
colour(colours.white)
if not ok then
  if term.getCursorPos and term.getCursorPos() > 1 then print() end
  printError(err)
end
