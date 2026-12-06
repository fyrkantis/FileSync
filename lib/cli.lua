-- cli: shell helpers shared by the filesync programs: help, completion,
-- options, start-up files, logging.
local M = {}

-- True for the usual ways of asking for help.
function M.isHelp(a)
  return a == "help" or a == "-h" or a == "--help" or a == "-?"
end

-- Registers a completion function for the running program (if the shell
-- supports it). fn(shell, index, text, previous) as for shell.setCompletionFunction.
function M.registerCompletion(fn)
  if shell.setCompletionFunction then
    shell.setCompletionFunction(shell.getRunningProgram(), fn)
  end
end

-- Loads cc.shell.completion, or nil on very old CraftOS versions.
function M.completion()
  local ok, c = pcall(require, "cc.shell.completion")
  return ok and c or nil
end

-- Appends the items of `list` to `out` (for combining completion results).
-- Returns out.
function M.addChoices(out, list)
  for _, v in ipairs(list) do out[#out + 1] = v end
  return out
end

-- Parses options. `spec` maps every option spelling to { name, value } where
-- value is nil (a flag, set to true), "string" or "number". Returns the
-- options table and the list of other arguments, or nil plus a message.
function M.parse(args, spec)
  local opts, rest = {}, {}
  local i = 1
  while i <= #args do
    local a = args[i]
    local o = spec[a]
    if o then
      if o[2] then
        local v = args[i + 1]
        if v == nil then return nil, a .. " needs a value" end
        if o[2] == "number" then
          v = tonumber(v)
          if not v or v < 0 then return nil, a .. " needs a number" end
        end
        opts[o[1]] = v
        i = i + 2
      else
        opts[o[1]] = true
        i = i + 1
      end
    elseif a:sub(1, 1) == "-" and #a > 1 then
      return nil, "Unknown option " .. a
    else
      rest[#rest + 1] = a
      i = i + 1
    end
  end
  return opts, rest
end

-- Quotes an argument for the shell if it needs it.
function M.quote(a)
  if a == "" or a:find("[%s\"]") then return '"' .. a:gsub('"', "'") .. '"' end
  return a
end

-- Writes /startup/<name>.lua so that the running program starts with
-- `args` at every boot (replacing an earlier one).
function M.startup(name, args)
  local cmd = { "/" .. shell.getRunningProgram() }
  for _, a in ipairs(args) do cmd[#cmd + 1] = M.quote(a) end
  local line = table.concat(cmd, " ")
  local path = "/startup/" .. name .. ".lua"
  if fs.exists("/startup") and not fs.isDir("/startup") then
    return nil, "/startup is a file: add this line to it yourself:\n" .. line
  end
  local f = fs.open(path, "w")
  if not f then return nil, "Can't write " .. path end
  f.write("-- written by \"" .. name .. " setup\"\nshell.run(" .. ("%q"):format(line) .. ")\n")
  f.close()
  return path, line
end

-- "<program> setup" for programs that don't start at boot: makes the
-- startup run "<program> --register", so filename completion survives
-- reboots.
function M.setupCompletion(name)
  local path = "/startup/" .. name .. "-complete.lua"
  local f = fs.open(path, "w")
  if not f then printError("Can't write " .. path); return end
  f.write(("shell.run(%q, \"--register\")\n"):format("/" .. shell.getRunningProgram()))
  f.close()
  print("Added completion to " .. path .. ".")
end

-- Returns log(fmt, ...): prints "[time] message" (unless quiet) and, if
-- `file` is given, appends it there too (the file is cut back to its newest
-- half when it grows past 16 KB).
function M.logger(quiet, file)
  return function(fmt, ...)
    local time = os.date and os.date("%H:%M:%S") or textutils.formatTime(os.time(), true)
    local text = ("[%s] " .. fmt):format(time, ...)
    if not quiet then print(text) end
    if file then
      if fs.exists(file) and fs.getSize(file) > 16384 then
        local h = fs.open(file, "r")
        local old = h.readAll() or ""
        h.close()
        old = old:sub(-8192):gsub("^[^\n]*\n", "")
        h = fs.open(file, "w")
        h.write(old)
        h.close()
      end
      local h = fs.open(file, "a")
      if h then h.writeLine(text); h.close() end
    end
  end
end

-- Returns a function to call often during long work: it yields every ~2s
-- (avoiding "too long without yielding"). Events that arrive meanwhile are
-- passed to onEvent(ev) (if given) instead of being lost; Ctrl+T raises
-- "Terminated".
function M.yielder(onEvent)
  local last = os.epoch("utc")
  return function()
    if os.epoch("utc") - last > 2000 then
      os.queueEvent("filesync_yield")
      while true do
        local ev = { os.pullEventRaw() }
        if ev[1] == "filesync_yield" then break
        elseif ev[1] == "terminate" then error("Terminated", 0)
        elseif onEvent then onEvent(ev) end
      end
      last = os.epoch("utc")
    end
  end
end

-- Reads the shared key: setting filesync.key, else asks (if `ask`).
function M.key(ask)
  local key = settings.get("filesync.key")
  if (key == nil or key == "") and ask then
    write("Key: ")
    key = read("*")
  end
  if key == "" then key = nil end
  return key
end

return M
