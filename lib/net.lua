-- net: the rednet side of filesync, shared by server, client and uploader.
--
-- Every message is a table with a `type`, sent with protocol "filesync".
-- A request carries a random `rid`; the answer carries it back as `re`.
--
--   client/uploader -> server       server -> asker
--   hello                            hello   name, nonce, digest, needsKey
--   manifest                         manifest files, digest
--   get     path                     file    path, data, crc
--   put     path data crc [mac]      done    nonce          (or ok=false, err)
--   delete  path [mac]               done    nonce
--   move    path to [mac]            done    nonce
--   mkdir   path [mac]               done    nonce
--   status                           status  clients
--   synced  digest label [errors]    (no answer; the client's report)
--
--   server -> everyone: changed  name, digest   (at start-up and after changes)
--
-- Changing requests are signed with the shared key (setting filesync.key):
-- mac = HMAC-SHA256(key, nonce .. request), with a nonce the server hands
-- out once (in "hello" and every "done"), so the key is never sent and a
-- recorded request can't be replayed.
local hash = require("lib.hash")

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
-- A random token that is hard to guess (for nonces and request ids).
function M.token()
  counter = counter + 1
  return hash.hex(hash.sha256(table.concat({
    tostring(math.random()), tostring(math.random()), tostring(os.epoch("utc")), tostring(os.clock()),
    tostring(os.getComputerID()), tostring(counter), tostring({}),
  }, "|"))):sub(1, 32)
end

-- The text a changing request's MAC covers.
function M.signed(nonce, req)
  return table.concat({ nonce, req.type, req.path or "", req.to or "", req.crc or "",
                        req.data and tostring(#req.data) or "" }, "\n")
end

function M.sign(key, nonce, req)
  req.mac = hash.hmac(key, M.signed(nonce, req))
  return req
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
-- Returns the answer, or nil plus a message (plus the server's error
-- answer, if there was one).
function M.request(id, msg, timeout, onEvent)
  msg.rid = M.token()
  rednet.send(id, msg, M.PROTOCOL)
  local timer = os.startTimer(timeout or M.TIMEOUT)
  while true do
    local ev = { os.pullEvent() }
    local isMsg, from, answer = M.message(ev)
    if isMsg and from == id and answer.re == msg.rid then
      os.cancelTimer(timer)
      if answer.ok == false then return nil, answer.err or "Failed", answer end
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
