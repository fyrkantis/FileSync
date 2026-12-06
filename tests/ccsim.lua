-- ccsim: just enough of CC: Tweaked to run the filesync programs on several
-- simulated computers in plain Lua 5.2 (in-memory files, rednet between the
-- computers, timers on a simulated clock). Used by tests/run.lua.
local M = {}

local REPO = arg and arg[0]:match("^(.*)/tests/[^/]*$") or "."
M.now = 0               -- simulated time in ms
M.computers = {}
local timers = {}       -- { at, id, computer }
local nextTimer = 0
local hosts = {}        -- protocol -> name -> id

local function deepcopy(v)
  if type(v) ~= "table" then return v end
  local t = {}
  for k, x in pairs(v) do t[deepcopy(k)] = deepcopy(x) end
  return t
end

-- A table as Lua source (for textutils.serialize and the tests).
function M.serialize(x)
  if type(x) == "table" then
    local parts = {}
    for k, y in pairs(x) do parts[#parts + 1] = "[" .. M.serialize(k) .. "]=" .. M.serialize(y) end
    return "{" .. table.concat(parts, ",") .. "}"
  elseif type(x) == "string" then return ("%q"):format(x)
  else return tostring(x) end
end

---------------------------------------------------------------------------
-- In-memory file system
---------------------------------------------------------------------------
local function combine(...)
  local parts = {}
  for _, p in ipairs({ ... }) do
    for seg in p:gmatch("[^/\\]+") do
      if seg == ".." then
        if #parts > 0 and parts[#parts] ~= ".." then parts[#parts] = nil else parts[#parts + 1] = ".." end
      elseif seg ~= "." then
        parts[#parts + 1] = seg
      end
    end
  end
  return table.concat(parts, "/")
end

local function makeFs(c)
  local fs = {}
  local files, dirs, mtime = c.files, c.dirs, c.mtime
  local function n(p) return combine(p) end
  fs.combine = combine
  function fs.getDir(p) p = n(p); return p:match("^(.*)/[^/]*$") or "" end
  function fs.getName(p) p = n(p); return p == "" and "root" or p:match("([^/]*)$") end
  function fs.exists(p) p = n(p); return p == "" or files[p] ~= nil or dirs[p] ~= nil end
  function fs.isDir(p) p = n(p); return p == "" or dirs[p] ~= nil end
  function fs.isReadOnly() return false end
  function fs.getSize(p) return #(files[n(p)] or "") end
  function fs.makeDir(p)
    p = n(p)
    local parts = ""
    for seg in p:gmatch("[^/]+") do
      parts = parts == "" and seg or parts .. "/" .. seg
      if files[parts] then error("/" .. parts .. ": File exists", 2) end
      dirs[parts] = true
    end
  end
  function fs.list(p)
    p = n(p)
    if not fs.isDir(p) then error("/" .. p .. ": Not a directory", 2) end
    local out, seen = {}, {}
    for _, t in ipairs({ files, dirs }) do
      for k in pairs(t) do
        local rest = p == "" and k or (k:sub(1, #p + 1) == p .. "/" and k:sub(#p + 2))
        if rest and rest ~= "" and not rest:find("/") and not seen[rest] then
          seen[rest] = true; out[#out + 1] = rest
        end
      end
    end
    table.sort(out)
    return out
  end
  function fs.delete(p)
    p = n(p)
    for _, t in ipairs({ files, dirs }) do
      for k in pairs(t) do
        if p == "" or k == p or k:sub(1, #p + 1) == p .. "/" then t[k] = nil end
      end
    end
  end
  function fs.move(a, b)
    a, b = n(a), n(b)
    if not fs.exists(a) then error("No such file", 2) end
    if fs.exists(b) then error("File exists", 2) end
    if fs.getDir(b) ~= "" then fs.makeDir(fs.getDir(b)) end
    for _, t in ipairs({ files, dirs, mtime }) do
      local moves = {}
      for k, v in pairs(t) do
        if k == a or k:sub(1, #a + 1) == a .. "/" then moves[k] = v end
      end
      for k, v in pairs(moves) do t[k] = nil; t[b .. k:sub(#a + 1)] = v end
    end
  end
  function fs.attributes(p)
    p = n(p)
    return { size = #(files[p] or ""), isDir = dirs[p] ~= nil, modified = mtime[p] or 0, modification = mtime[p] or 0 }
  end
  function fs.open(p, mode)
    p = n(p)
    if mode:sub(1, 1) == "r" then
      local data = files[p]
      if not data then return nil, "/" .. p .. ": No such file" end
      local pos = 1
      return {
        readAll = function() local s = data:sub(pos); pos = #data + 1; return s end,
        readLine = function()
          if pos > #data then return nil end
          local e = data:find("\n", pos, true) or #data + 1
          local s = data:sub(pos, e - 1); pos = e + 1; return s
        end,
        close = function() end,
      }
    end
    if dirs[p] then return nil, "/" .. p .. ": Is a directory" end
    if fs.getDir(p) ~= "" then fs.makeDir(fs.getDir(p)) end
    local buf = mode:sub(1, 1) == "a" and (files[p] or "") or ""
    files[p] = buf
    mtime[p] = M.now
    return {
      write = function(s) buf = buf .. tostring(s) end,
      writeLine = function(s) buf = buf .. tostring(s) .. "\n" end,
      flush = function() files[p] = buf end,
      close = function() files[p] = buf; mtime[p] = M.now end,
    }
  end
  return fs
end

---------------------------------------------------------------------------
-- Computers
---------------------------------------------------------------------------
function M.queue(c, ...)
  c.events[#c.events + 1] = table.pack(...)
end

local function startTimer(c, secs)
  nextTimer = nextTimer + 1
  timers[#timers + 1] = { at = M.now + math.floor(secs * 1000 + 0.5), id = nextTimer, c = c }
  return nextTimer
end

local function makeEnv(c, programPath)
  local env = setmetatable({}, { __index = _G })
  env._G = env
  c.out = c.out or {}
  local function emit(s) c.out[#c.out + 1] = s; if M.verbose then io.write(("[%s] %s\n"):format(c.name, s)) end end
  local line = ""
  env.write = function(s) line = line .. tostring(s) end
  env.print = function(...)
    local t = {}
    for i = 1, select("#", ...) do t[i] = tostring(select(i, ...)) end
    emit(line .. table.concat(t, " ")); line = ""
  end
  env.printError = function(...) env.print("ERROR: " .. table.concat({ ... }, " ")) end
  env.read = function() local a = table.remove(c.input, 1) or ""; emit(line .. a); line = ""; return a end
  env.sleep = function(s)
    local t = env.os.startTimer(s)
    repeat local _, id = env.os.pullEvent("timer") until id == t
  end
  env.fs = makeFs(c)
  env.bit32 = bit32
  local os_ = setmetatable({}, { __index = os })
  env.os = os_
  function os_.pullEventRaw(filter)
    while true do
      local ev = table.pack(coroutine.yield())
      if filter == nil or ev[1] == filter then return table.unpack(ev, 1, ev.n) end
    end
  end
  function os_.pullEvent(filter)
    local ev = table.pack(os_.pullEventRaw(filter))
    if ev[1] == "terminate" then error("Terminated", 0) end
    return table.unpack(ev, 1, ev.n)
  end
  function os_.queueEvent(...) M.queue(c, ...) end
  function os_.startTimer(s) return startTimer(c, s) end
  function os_.cancelTimer(id)
    for i, t in ipairs(timers) do if t.id == id then table.remove(timers, i); return end end
  end
  function os_.epoch() return M.now end
  function os_.clock() return M.now / 1000 end
  function os_.time() return (M.now / 50 / 1000) % 24 end
  function os_.getComputerID() return c.id end
  function os_.getComputerLabel() return c.label end
  env.settings = { get = function(k, d) local v = c.settings[k]; if v == nil then return d end; return v end,
                   set = function(k, v) c.settings[k] = v end, save = function() end }
  env.peripheral = {
    getNames = function() return c.modem and { "back" } or {} end,
    hasType = function(_, t) return t == "modem" end,
  }
  local rednet = {}
  env.rednet = rednet
  local open = false
  function rednet.open() open = true end
  function rednet.isOpen() return open end
  local function deliver(to, msg, proto)
    if M.sniff then M.sniff(c, to, msg, proto) end
    if to ~= c and to.modem and to.online then
      M.queue(to, "rednet_message", c.id, deepcopy(msg), proto)
    end
  end
  function rednet.send(id, msg, proto)
    assert(open, "rednet not open")
    for _, o in ipairs(M.computers) do if o.id == id then deliver(o, msg, proto) end end
    return true
  end
  function rednet.broadcast(msg, proto)
    assert(open, "rednet not open")
    for _, o in ipairs(M.computers) do deliver(o, msg, proto) end
  end
  function rednet.host(proto, name)
    hosts[proto] = hosts[proto] or {}
    local cur = hosts[proto][name]
    if cur and cur ~= c.id then error("Hostname in use", 2) end
    hosts[proto][name] = c.id
  end
  function rednet.lookup(proto, name)
    local out = {}
    for n, id in pairs(hosts[proto] or {}) do
      for _, o in ipairs(M.computers) do
        if o.id == id and o.online and (name == nil or n == name) then out[#out + 1] = id end
      end
    end
    table.sort(out)
    return table.unpack(out)
  end
  env.parallel = {
    waitForAny = function(...)
      local cos = {}
      for i, f in ipairs({ ... }) do cos[i] = coroutine.create(f) end
      local ev = { n = 0 }
      while true do
        for _, co in ipairs(cos) do
          local ok, err = coroutine.resume(co, table.unpack(ev, 1, ev.n))
          if not ok then error(err, 0) end
          if coroutine.status(co) == "dead" then return end
        end
        ev = table.pack(coroutine.yield())
      end
    end,
  }
  env.term = { isColour = function() return false end, setTextColour = function() end, getSize = function() return 51, 19 end }
  env.colours = setmetatable({}, { __index = function() return 1 end })
  env.textutils = {
    serialize = function(v) return M.serialize(v) end,
    unserialize = function(s)
      local f = load("return " .. s, "unserialize", "t", {})
      if not f then return nil end
      local ok, v = pcall(f)
      return ok and v or nil
    end,
    formatTime = function() return ("%06.1f"):format(M.now / 1000) end,
    pagedPrint = function(s) for l in (s .. "\n"):gmatch("(.-)\n") do env.print(l) end end,
    pagedTabulate = function(...)
      for _, row in ipairs({ ... }) do if type(row) == "table" then env.print(table.concat(row, "  ")) end end
    end,
  }
  env.shell = {
    resolve = function(p) return combine(p) end,
    getRunningProgram = function() return programPath end,
    run = function() return true end,
  }
  -- require from the repository, loaded into this computer's environment
  local loaded = {}
  env.package = { path = "", loaded = loaded, preload = {} }
  env.require = function(name)
    if loaded[name] then return loaded[name] end
    if env.package.preload[name] then
      loaded[name] = env.package.preload[name](name) or true
      return loaded[name]
    end
    if name == "cc.shell.completion" then error("not available") end
    local f = assert(loadfile(REPO .. "/" .. name:gsub("%.", "/") .. ".lua", "t", env))
    loaded[name] = f(name) or true
    return loaded[name]
  end
  return env
end

-- A new computer. opts: name, label, settings, files ({ path = content }).
function M.computer(opts)
  local c = {
    id = opts.id or #M.computers + 1, name = opts.name, label = opts.label, files = {}, dirs = {},
    mtime = {}, events = {}, settings = opts.settings or {}, input = opts.input or {}, modem = true,
    online = true,
  }
  for path, data in pairs(opts.files or {}) do
    local f = makeFs(c).open(path, "w"); f.write(data); f.close()
  end
  M.computers[#M.computers + 1] = c
  return c
end

-- Runs a program (path in the repository) on a computer with arguments.
-- Runs a Lua function as a program on a computer (it gets the computer's
-- environment as its argument).
function M.runFn(c, fn)
  local env = makeEnv(c, "test")
  c.co = coroutine.create(function() return fn(env) end)
  c.error, c.done = nil, false
  M.queue(c, "__start")
end

-- With SIM_DIST=dist (or dist/min) the built bundles run instead.
function M.run(c, program, ...)
  local env = makeEnv(c, program)
  local dir = os.getenv("SIM_DIST")
  local fn = assert(loadfile(REPO .. "/" .. (dir and dir .. "/" or "") .. program, "t", env))
  local args = table.pack(...)
  c.co = coroutine.create(function() return fn(table.unpack(args, 1, args.n)) end)
  c.error = nil
  c.done = false
  M.queue(c, "__start")
end

function M.writeFile(c, path, data)
  local f = makeFs(c).open(path, "w"); f.write(data); f.close()
end

-- Runs everything for `ms` simulated milliseconds (or until `untilFn()`).
function M.step(ms, untilFn)
  local stop = M.now + ms
  while true do
    local busy = false
    for _, c in ipairs(M.computers) do
      if c.co and not c.done and #c.events > 0 then
        busy = true
        local ev = table.remove(c.events, 1)
        local args = ev[1] == "__start" and {} or ev
        local ok, err = coroutine.resume(c.co, table.unpack(args, 1, args.n or #args))
        if not ok then c.error = err; c.done = true; io.write(("[%s] CRASH: %s\n"):format(c.name, tostring(err)))
        elseif coroutine.status(c.co) == "dead" then c.done = true end
      elseif c.co and c.done then
        c.events = {}
      end
    end
    if untilFn and untilFn() then return true end
    if not busy then
      table.sort(timers, function(a, b) return a.at < b.at end)
      local t = timers[1]
      if not t or t.at > stop then M.now = stop; return false end
      table.remove(timers, 1)
      M.now = math.max(M.now, t.at)
      if t.c.co and not t.c.done then M.queue(t.c, "timer", t.id) end
    end
  end
end

return M
