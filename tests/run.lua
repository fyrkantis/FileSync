-- Runs syncserver, syncclient and syncupload together on simulated
-- computers and checks that the clients end up with the server's files.
--     lua5.2 tests/run.lua [-v]
package.path = arg[0]:gsub("run%.lua$", "?.lua") .. ";" .. package.path
local sim = require("ccsim")
sim.verbose = arg[1] == "-v"

local failures = 0
local function check(cond, what)
  if cond then print("ok   " .. what) else failures = failures + 1; print("FAIL " .. what) end
end

-- path -> content of every file under `root` on a computer
local function snapshot(c, root)
  local out = {}
  for p, data in pairs(c.files) do
    if p:sub(1, #root + 1) == root .. "/" then out[p:sub(#root + 2)] = data end
  end
  for p in pairs(c.dirs) do
    if p:sub(1, #root + 1) == root .. "/" then out[p:sub(#root + 2) .. "/"] = true end
  end
  return out
end

local function same(a, b)
  for k, v in pairs(a) do if b[k] ~= v then return false, k end end
  for k in pairs(b) do if a[k] == nil then return false, k end end
  return true
end

local function inSync(server, client, sroot, croot)
  local ok, diff = same(snapshot(server, sroot or "ads"), snapshot(client, croot or "ads"))
  return ok, diff
end

local function output(c) return table.concat(c.out, "\n") end
local function clearOut(c) c.out = {} end

-- an uploader computer runs one command to completion
local function upload(c, ...)
  clearOut(c)
  sim.run(c, "syncupload.lua", ...)
  sim.step(60000, function() return c.done end)
  return output(c)
end

---------------------------------------------------------------------------
local KEY = { ["filesync.key"] = "secret" }
local server = sim.computer({ id = 1, name = "server", settings = KEY, files = {
  ["ads/a.adi"] = "ADIMG 1\nsize 1 1\ndata\n0\n0\nf\n",
  ["ads/summer/1.adi"] = "summer one",
  ["ads/summer/2.adi"] = "summer two",
  ["ads/bin.dat"] = "\0\1\2\255\254 binary",
  ["notes.txt"] = "not synced",
} })
server.dirs["ads/empty"] = true
local early = sim.computer({ id = 2, name = "early", label = "Lobby", files = {
  ["ads/old.adi"] = "stale",
  ["ads/a.adi"] = "outdated",
  ["ads/summer"] = "a file where a folder should be",
} })
local late = sim.computer({ id = 3, name = "late", label = "Station" })
local up = sim.computer({ id = 4, name = "uploader", settings = KEY, files = {
  ["new.adi"] = "brand new ad",
  ["pack/x.adi"] = "x", ["pack/deep/y.adi"] = "y",
} })
local thief = sim.computer({ id = 5, name = "thief", settings = { ["filesync.key"] = "guess" },
  files = { ["evil.adi"] = "evil" } })
local nokey = sim.computer({ id = 6, name = "nokey", input = { "wrong" }, files = { ["evil.adi"] = "evil" } })

-- a client that starts before the server: finds it when the server announces itself
sim.run(early, "syncclient.lua", "ads")
sim.step(5000)
check(not early.done, "client waits for a server that isn't there yet")
sim.run(server, "syncserver.lua", "ads")
sim.step(3000)
check(inSync(server, early), "early client synced when the server started")
check(early.files["ads/old.adi"] == nil, "file the server doesn't have was deleted")
check(early.files["ads/bin.dat"] == "\0\1\2\255\254 binary", "binary file copied exactly")
check(early.dirs["ads/empty"], "empty folder copied")
check(early.files["notes.txt"] == nil, "only the folder is synced")

-- a client that starts after the server
sim.run(late, "syncclient.lua", "ads", "-s", "main")
sim.step(3000)
check(inSync(server, late), "late client synced at its start-up")

-- uploads
local out = upload(up, "put", "new.adi")
check(server.files["ads/new.adi"] == "brand new ad", "put a file")
out = upload(up, "put", "new.adi", "summer/")
check(server.files["ads/summer/new.adi"] == "brand new ad", "put a file into a folder")
out = upload(up, "put", "pack", "packs/pack1")
check(server.files["ads/packs/pack1/deep/y.adi"] == "y", "put a folder")
out = upload(up, "put", "pack", "packs/pack1")
check(out:find("0 uploaded, 2 unchanged", 1, true), "re-putting a folder sends nothing")
out = upload(up, "rm", "summer/2.adi")
check(server.files["ads/summer/2.adi"] == nil, "rm a file")
out = upload(up, "mv", "a.adi", "summer")
check(server.files["ads/summer/a.adi"] and not server.files["ads/a.adi"], "mv into a folder")
out = upload(up, "mkdir", "winter")
check(server.dirs["ads/winter"], "mkdir")
sim.step(3000)
check(inSync(server, early) and inSync(server, late), "clients follow the uploads")

-- mirror: remove what's not in the local folder
up.files["pack/x.adi"] = nil
up.files["pack/z.adi"] = "z"
up.mtime["pack/z.adi"] = sim.now
out = upload(up, "put", "pack", "packs/pack1", "--mirror")
check(server.files["ads/packs/pack1/z.adi"] == "z" and not server.files["ads/packs/pack1/x.adi"], "put --mirror")
check(server.files["ads/summer/1.adi"], "--mirror leaves the rest alone")

-- listing and status
out = upload(up, "ls")
check(out:find("summer/", 1, true) and out:find("1.adi", 1, true), "ls lists files")
out = upload(up, "ls", "packs")
check(out:find("deep/", 1, true) and not out:find("summer", 1, true), "ls of a folder")
sim.step(3000)
out = upload(up, "status")
check(out:find("Lobby", 1, true) and out:find("Station", 1, true) and out:find("2 of 2 clients up to date", 1, true), "status shows the clients")
out = upload(up, "get", "summer", "copy")
check(up.files["copy/1.adi"] == "summer one", "get a folder")

-- security
out = upload(thief, "put", "evil.adi")
check(out:find("Wrong key", 1, true) and not server.files["ads/evil.adi"], "wrong key refused")
out = upload(nokey, "put", "evil.adi")
check(out:find("Wrong key", 1, true) and not server.files["ads/evil.adi"], "asked for key, wrong one refused")
out = upload(up, "put", "new.adi", "../escape.adi")
check(out:find("outside", 1, true) and not server.files["escape.adi"], "paths can't leave the folder")
out = upload(up, "rm", "/", "-y")
check(next(snapshot(server, "ads")) == nil, "rm / empties the folder")
sim.step(3000)
check(inSync(server, early) and next(snapshot(early, "ads")) == nil, "clients emptied too")

-- editing on the server itself
sim.writeFile(server, "ads/local.adi", "edited on the server")
sim.step(8000)
check(early.files["ads/local.adi"] == "edited on the server" and inSync(server, late), "local edits on the server reach clients")

-- a client that was offline catches up by polling
late.online = false
upload(up, "put", "new.adi", "while-away.adi")
sim.step(3000)
check(late.files["ads/while-away.adi"] == nil, "offline client missed the change")
late.online = true
sim.step(65000)
check(inSync(server, late), "offline client caught up by polling")

-- the server restarting tells everyone
server.files["ads/restart.adi"] = "x"; server.mtime["ads/restart.adi"] = sim.now
sim.run(server, "syncserver.lua", "ads")
sim.step(3000)
check(inSync(server, early) and inSync(server, late), "server restart syncs clients")

for _, c in ipairs(sim.computers) do
  check(not c.error, c.name .. " didn't crash")
end
print(failures == 0 and "All passed" or failures .. " failed")
os.exit(failures == 0 and 0 or 1)
