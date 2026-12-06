-- Tests the -lite builds (no keys): run after "python3 build.py", with
--     SIM_DIST=dist lua5.2 tests/lite.lua [-v]      (or SIM_DIST=dist/min)
package.path = arg[0]:gsub("lite%.lua$", "?.lua") .. ";" .. package.path
local sim = require("ccsim")
local t = require("testlib")
sim.verbose = arg[1] == "-v"
local check, upload, inSync = t.check, t.upload, t.inSync
if not os.getenv("SIM_DIST") then
  print("The -lite programs only exist as builds: run python3 build.py, then SIM_DIST=dist lua5.2 tests/lite.lua")
  os.exit(1)
end
t.uploader = "syncupload-lite.lua"

-- a lite server ignores keys, even if one is set
local server = sim.computer({ id = 1, name = "server", settings = { ["filesync.key"] = "ignored" },
  files = { ["ads/a.adi"] = "a" } })
local client = sim.computer({ id = 2, name = "client" })
local up = sim.computer({ id = 3, name = "uploader", files = { ["b.adi"] = "b" } })
local full = sim.computer({ id = 4, name = "full uploader", settings = { ["filesync.key"] = "whatever" },
  files = { ["c.adi"] = "c" } })

sim.run(server, "syncserver-lite.lua", "ads")
sim.run(client, "syncclient.lua", "ads")
sim.step(3000)
check(inSync(server, client), "client syncs from a lite server")

local out = upload(up, "put", "b.adi")
check(server.files["ads/b.adi"] == "b", "lite uploader puts without a key")
out = upload(up, "key", "list")
check(out:find("Unknown command key", 1, true), "lite uploader has no key commands")
out = upload(up, "status")
check(out:find("No keys", 1, true), "status: no keys")
t.uploader = "syncupload.lua"
out = upload(full, "put", "c.adi")
check(server.files["ads/c.adi"] == "c", "full uploader works with a lite server")
out = upload(full, "key", "list")
check(out:find("syncserver-lite", 1, true), "key commands explain that the lite server has none")
sim.step(3000)
check(inSync(server, client), "client follows")

-- a lite uploader against a server with keys
local keyed = sim.computer({ id = 5, name = "keyed server", settings = { ["filesync.key"] = "secret" } })
sim.run(keyed, "syncserver.lua", "other", "-n", "keyed")
sim.step(3000)
t.uploader = "syncupload-lite.lua"
out = upload(up, "put", "b.adi", "-s", "keyed")
check(out:find("full syncupload", 1, true) and not keyed.files["other/b.adi"], "lite uploader refused by a server with keys")

t.finish()
