-- Runs syncserver, syncclient and syncupload together on simulated
-- computers and checks that the clients end up with the server's files, and
-- that keys allow exactly what they should.
--     lua5.2 tests/run.lua [-v]
-- SIM_DIST=dist (or dist/min) runs the built bundles instead of the sources.
package.path = arg[0]:gsub("run%.lua$", "?.lua") .. ";" .. package.path
local sim = require("ccsim")
local t = require("testlib")
sim.verbose = arg[1] == "-v"
local check, upload, inSync, snapshot = t.check, t.upload, t.inSync, t.snapshot

local sniffed = {}
sim.sniff = function(from, to, msg, proto)
  sniffed[#sniffed + 1] = { from = from.id, to = to.id, msg = msg, proto = proto }
end

---------------------------------------------------------------------------
local ADMIN = { ["filesync.key"] = "admin-secret" }
local server = sim.computer({ id = 1, name = "server", settings = ADMIN, files = {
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
local up = sim.computer({ id = 4, name = "admin", settings = ADMIN, files = {
  ["new.adi"] = "brand new ad",
  ["pack/x.adi"] = "x", ["pack/deep/y.adi"] = "y",
} })
local thief = sim.computer({ id = 5, name = "thief", settings = { ["filesync.key"] = "guess" },
  files = { ["evil.adi"] = "evil" } })
local nokey = sim.computer({ id = 6, name = "nokey", input = { "wrong" }, files = { ["evil.adi"] = "evil" } })
local bob = sim.computer({ id = 7, name = "bob", files = { ["bob.adi"] = "bob's ad", ["bob2.adi"] = "more" } })
local replayer = sim.computer({ id = 8, name = "replayer" })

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

-- uploads with the admin key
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

-- a file changed here is uploaded again, and clients get the new version
sim.writeFile(up, "new.adi", "brand new ad v2!")
out = upload(up, "put", "new.adi")
sim.step(3000)
check(early.files["ads/new.adi"] == "brand new ad v2!", "changed file reaches the clients")
sim.writeFile(up, "pack/x.adi", "X")
out = upload(up, "put", "pack", "packs/pack1")
check(out:find("1 uploaded, 1 unchanged", 1, true) and server.files["ads/packs/pack1/x.adi"] == "X",
      "re-putting a folder sends a file changed here (same size)")

-- mirror: remove what's not in the local folder
up.files["pack/x.adi"] = nil
sim.writeFile(up, "pack/z.adi", "z")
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
check(out:find("Lobby", 1, true) and out:find("Station", 1, true) and out:find("2 of 2 clients up to date", 1, true),
      "status shows the clients")
out = upload(up, "get", "summer", "copy")
check(up.files["copy/1.adi"] == "summer one", "get a folder")

-- wrong keys, paths outside the folder
out = upload(thief, "put", "evil.adi")
check(out:find("Wrong key", 1, true) and not server.files["ads/evil.adi"], "wrong key refused")
out = upload(nokey, "put", "evil.adi")
check(out:find("Wrong key", 1, true) and not server.files["ads/evil.adi"], "asked for key, wrong one refused")
out = upload(up, "put", "new.adi", "../escape.adi")
check(out:find("outside", 1, true) and not server.files["escape.adi"], "paths can't leave the folder")

-- user keys
out = upload(up, "whoami")
check(out:find("Admin key", 1, true), "whoami: admin")
out = upload(up, "key", "add", "bob", "shops/bob", "-o", "bobkey")
local bobKey = up.files["bobkey"] and up.files["bobkey"]:match("^(%S+)")
check(bobKey and bobKey:find("^bob:%x+$") and out:find(bobKey, 1, true), "key add makes a key (and its file)")
check(server.dirs["ads/shops/bob"], "key add makes the folder")
bob.files["bobkey"] = up.files["bobkey"]
out = upload(bob, "login", "bobkey")
check(bob.settings["filesync.key"] == bobKey and out:find("shops/bob", 1, true), "login with a key file")
out = upload(bob, "put", "bob.adi", "shops/bob/")
check(server.files["ads/shops/bob/bob.adi"] == "bob's ad", "user key uploads into its folder")
out = upload(bob, "put", "bob.adi")
check(out:find("can't change", 1, true) and not server.files["ads/bob.adi"], "user key can't upload elsewhere")
out = upload(bob, "mv", "shops/bob/bob.adi", "stolen.adi")
check(out:find("can't change", 1, true) and server.files["ads/shops/bob/bob.adi"], "user key can't move files out")
out = upload(bob, "rm", "summer/1.adi")
check(out:find("can't change", 1, true) and server.files["ads/summer/1.adi"], "user key can't delete elsewhere")
out = upload(bob, "key", "list")
check(out:find("Only the admin key", 1, true), "user key can't manage keys")
out = upload(up, "key", "set", "bob", "shops/bob", "shops/bob-extra")
out = upload(bob, "put", "bob2.adi", "shops/bob-extra/")
check(server.files["ads/shops/bob-extra/bob2.adi"] == "more", "key set adds a folder")
out = upload(up, "key", "list")
check(out:find("bob: shops/bob, shops/bob-extra", 1, true), "key list")
out = upload(bob, "rm", "shops/bob")
check(server.dirs["ads/shops/bob"] and not server.files["ads/shops/bob/bob.adi"], "rm of own folder empties it")
upload(bob, "put", "bob.adi", "shops/bob/")

-- nothing secret goes over the air, and recorded requests can't be replayed
local leaked, lastPut = false, nil
for _, s in ipairs(sniffed) do
  local text = sim.serialize(s.msg)
  if text:find("admin-secret", 1, true) or text:find(bobKey:match(":(.*)"), 1, true) then leaked = true end
  if s.from == bob.id and s.msg.type == "put" then lastPut = s.msg end
end
check(not leaked and lastPut, "keys are never sent")
local answer
sim.runFn(replayer, function(env)
  env.rednet.open("back")
  env.rednet.send(1, lastPut, "filesync")
  while true do
    local _, id, msg = env.os.pullEvent("rednet_message")
    if id == 1 and msg.re == lastPut.rid then answer = msg; return end
  end
end)
sim.step(5000, function() return replayer.done end)
check(answer and answer.err == "Request already used", "replayed request refused")
sim.step(61000)
answer = nil
sim.runFn(replayer, function(env)
  env.rednet.open("back")
  env.rednet.send(1, lastPut, "filesync")
  while true do
    local _, id, msg = env.os.pullEvent("rednet_message")
    if id == 1 and msg.re == lastPut.rid then answer = msg; return end
  end
end)
sim.step(5000, function() return replayer.done end)
check(answer and answer.err and answer.err:find("too old", 1, true), "request older than a minute refused")

-- keys survive a server restart; renewing and removing keys
sim.run(server, "syncserver.lua", "ads")
sim.step(3000)
out = upload(bob, "whoami")
check(out:find("Key bob", 1, true), "user keys survive a server restart")
out = upload(up, "key", "renew", "bob")
local newKey = out:match("(bob:%x+)")
check(newKey and newKey ~= bobKey, "key renew")
out = upload(bob, "whoami")
check(out:find("Wrong key", 1, true), "old key stops working after renew")
bob.settings["filesync.key"] = newKey
out = upload(up, "key", "rm", "bob")
out = upload(bob, "put", "bob.adi", "shops/bob/again.adi")
check(out:find("Wrong key", 1, true) and not server.files["ads/shops/bob/again.adi"], "removed key stops working")

-- rm / with the admin key
out = upload(up, "rm", "/", "-y")
check(next(snapshot(server, "ads")) == nil, "rm / empties the folder")
sim.step(3000)
check(inSync(server, early) and next(snapshot(early, "ads")) == nil, "clients emptied too")

-- editing on the server itself: noticed when someone asks
sim.writeFile(server, "ads/local.adi", "edited on the server")
sim.step(3000)
check(early.files["ads/local.adi"] == nil, "server doesn't look for local edits by itself")
upload(up, "ls")
sim.step(3000)
check(early.files["ads/local.adi"] == "edited on the server" and inSync(server, late),
      "local edits on the server reach clients after a request")

-- a client that was out of range catches up when it restarts
late.online = false
upload(up, "put", "new.adi", "while-away.adi")
sim.step(3000)
check(late.files["ads/while-away.adi"] == nil, "offline client missed the change")
late.online = true
sim.run(late, "syncclient.lua", "ads", "-s", "main")
sim.step(3000)
check(inSync(server, late), "offline client caught up at restart")

-- the server restarting tells everyone
sim.writeFile(server, "ads/restart.adi", "x")
sim.run(server, "syncserver.lua", "ads")
sim.step(3000)
check(inSync(server, early) and inSync(server, late), "server restart syncs clients")

t.finish(sim)
