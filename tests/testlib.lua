-- Helpers shared by the test scripts.
local sim = require("ccsim")
local M = {}

local failures = 0
function M.check(cond, what)
  if cond then print("ok   " .. what) else failures = failures + 1; print("FAIL " .. what) end
end

-- path -> content of every file (and "path/" -> true for every folder)
-- under `root` on a computer
function M.snapshot(c, root)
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

function M.inSync(server, client, sroot, croot)
  return same(M.snapshot(server, sroot or "ads"), M.snapshot(client, croot or "ads"))
end

-- Runs one syncupload command to completion on a computer; returns its output.
function M.upload(c, ...)
  c.out = {}
  sim.run(c, M.uploader or "syncupload.lua", ...)
  sim.step(60000, function() return c.done end)
  return table.concat(c.out, "\n")
end

function M.finish()
  for _, c in ipairs(sim.computers) do
    M.check(not c.error, c.name .. " didn't crash")
  end
  print(failures == 0 and "All passed" or failures .. " failed")
  os.exit(failures == 0 and 0 or 1)
end

return M
