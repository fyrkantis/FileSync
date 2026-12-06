-- net: the rednet side of filesync, shared by server, client and uploader.
--
-- Every message is a table with a `type`, sent with protocol "filesync".
-- A request carries a random `rid`; the answer carries it back as `re`.
-- A failed request is answered with { ok = false, err = message }.
--
--   client/uploader -> server       server -> asker
--   hello                            hello    name, version, files, bytes, keys
--   manifest                         manifest version, files
--   get     path                     file     path, data
--   put     path data                done
--   delete  path                     done
--   move    path to                  done
--   mkdir   path                     done
--   status                           status   version, clients
--   synced  version label errors     (no answer: a client's report)
--
--   with keys (see lib/auth.lua):
--   whoami                           whoami   admin, user, folders
--   keyadd  name folders             key      name, sealed
--   keyset  name folders             done
--   keyrenew name                    key      name, sealed
--   keyrm   name                     done
--   keylist                          keylist  keys
--
--   server -> everyone: changed  name, version   (at start-up and after changes)
--
-- `files` is a manifest (see lib/tree.lua). `version` changes whenever the
-- server's folder does. With keys, changing requests carry user, time and
-- mac (lib/auth.lua).
local M = {}

M.PROTOCOL = "filesync"
M.TIMEOUT = 10

-- Opens every modem on the computer for rednet. Returns how many there are.
function M.open()
  local n = 0
  for _, side in ipairs(peripheral.getNames()) do
    if peripheral.hasType(side, "modem") then
      if not rednet.isOpen(side) then rednet.open(side) end
      n = n + 1
    end
  end
  return n
end

local counter = 0
-- A request id that won't repeat.
function M.newId()
  counter = counter + 1
  return ("%d-%d-%d-%d"):format(os.getComputerID(), os.epoch("utc"), counter, math.random(0, 0x3FFFFFFF))
end

-- True if `ev` (from os.pullEvent) is a filesync message. Returns the sender
-- and message too.
function M.message(ev)
  if ev[1] == "rednet_message" and ev[4] == M.PROTOCOL and type(ev[3]) == "table" then
    return true, ev[2], ev[3]
  end
  return false
end

-- Sends `msg` to computer `id` and waits for its answer (at most `timeout`
-- seconds). Other events that arrive meanwhile go to onEvent(ev), if given.
-- Returns the answer, or nil plus a message.
function M.request(id, msg, timeout, onEvent)
  msg.rid = msg.rid or M.newId()
  rednet.send(id, msg, M.PROTOCOL)
  local timer = os.startTimer(timeout or M.TIMEOUT)
  while true do
    local ev = { os.pullEvent() }
    local isMsg, from, answer = M.message(ev)
    if isMsg and from == id and answer.re == msg.rid then
      os.cancelTimer(timer)
      if answer.ok == false then return nil, answer.err or "Failed" end
      return answer
    elseif ev[1] == "timer" and ev[2] == timer then
      return nil, "No answer from server #" .. id
    elseif onEvent then
      onEvent(ev)
    end
  end
end

-- Answers request `req` from computer `id`.
function M.reply(id, req, answer)
  answer.re = req.rid
  rednet.send(id, answer, M.PROTOCOL)
end

-- Finds a server. `server` may be a computer ID (number or digits), a
-- server name, or nil for "the only one there is". Returns its ID, or nil
-- plus a message.
function M.find(server)
  if server ~= nil and tonumber(server) then return tonumber(server) end
  if server ~= nil then
    local id = rednet.lookup(M.PROTOCOL, server)
    if id then return id end
    return nil, "No server called " .. server .. " found"
  end
  local ids = { rednet.lookup(M.PROTOCOL) }
  if #ids == 0 then return nil, "No server found" end
  if #ids > 1 then
    table.sort(ids)
    return nil, "Several servers found (#" .. table.concat(ids, ", #") .. "): choose one with -s"
  end
  return ids[1]
end

return M
