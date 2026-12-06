-- auth: upload keys. Left out of the -lite builds (features.keys).
--
-- The server has one admin key (setting filesync.key on the server). The
-- admin can make user keys, each allowed to change only some folders (e.g.
-- one per advertiser). A user key looks like "name:secret"; uploaders keep
-- whichever key they have in setting filesync.key.
--
-- Keys are never sent. A changing request carries the user name (if any),
-- the time and mac = HMAC-SHA256(key, request, including its unique id). The server refuses requests
-- that are more than a minute old (all computers on a Minecraft server share
-- one clock) or that it has already seen, so recorded requests can't be
-- replayed. New user keys are sent back to the admin encrypted with the
-- admin key.
local hash = require("lib.hash")
local tree = require("lib.tree")
local net = require("lib.net")

local M = {}

M.WINDOW = 60000 -- ms a signed request stays valid
M.FILE = "/.filesync-keys"

-- The user name in a key ("name:secret"), or nil for an admin key.
function M.userOf(key)
  return key:match("^([%w_%-%.]+):")
end

-- True if `name` can be a user name.
function M.validName(name)
  return type(name) == "string" and #name <= 32 and name:find("^[%w_%-%.]+$") ~= nil
end

-- The text a request's MAC covers.
function M.signed(req)
  local folders = type(req.folders) == "table" and table.concat(req.folders, "\0") or ""
  local fields = { req.type, req.rid, req.user or "", req.time, req.path or "", req.to or "", req.name or "",
                   folders, type(req.data) == "string" and #req.data or "" }
  for i = 1, 9 do fields[i] = tostring(fields[i]) end
  return table.concat(fields, "\n")
end

-- Signs a request with a key (adds rid, user, time and mac). Returns req.
function M.sign(key, req)
  req.rid = req.rid or net.newId()
  req.user = M.userOf(key)
  req.time = os.epoch("utc")
  req.mac = hash.hmac(key, M.signed(req))
  return req
end

-- A new random secret (20 hex digits).
function M.newSecret()
  local parts = {}
  for i = 1, 8 do parts[i] = tostring(math.random(0, 0x3FFFFFFF)) end
  parts[#parts + 1] = tostring(os.epoch("utc")) .. tostring(os.clock()) .. tostring({}) .. os.getComputerID()
  return hash.hex(hash.sha256(table.concat(parts, "|"))):sub(1, 20)
end

-- Encrypts (or decrypts) a short string (at most 32 bytes) for the holder
-- of `key`, tied to one request's mac. Encrypted strings are hex.
local function pad(key, mac)
  return hash.sha256(key .. "\0seal\0" .. mac)
end

function M.seal(key, mac, s)
  local p, out = pad(key, mac), {}
  for i = 1, #s do out[i] = string.char(bit32.bxor(s:byte(i), p:byte(i))) end
  return hash.hex(table.concat(out))
end

function M.unseal(key, mac, hex)
  local p, out = pad(key, mac), {}
  for i = 1, #hex / 2 do
    out[i] = string.char(bit32.bxor(tonumber(hex:sub(i * 2 - 1, i * 2), 16), p:byte(i)))
  end
  return table.concat(out)
end

-- Checks a list of folders for a user key: returns the cleaned list, or nil
-- plus a message.
function M.cleanFolders(list)
  if type(list) ~= "table" or #list == 0 then return nil, "Give at least one folder" end
  local out, seen = {}, {}
  for _, f in ipairs(list) do
    local p, err = tree.clean(f)
    if not p then return nil, err end
    if p == "" then return nil, "User keys can't have the whole folder (that's the admin key)" end
    if not seen[p] then seen[p] = true; out[#out + 1] = p end
  end
  table.sort(out)
  return out
end

-- The server's key store: user keys (saved in M.FILE) and the requests seen
-- lately. adminKey() returns the current admin key or nil.
function M.store(adminKey)
  local self = { users = {} }
  local seen = {}

  if fs.exists(M.FILE) then
    local f = fs.open(M.FILE, "r")
    local data = textutils.unserialize(f.readAll() or "")
    f.close()
    if type(data) == "table" then self.users = data end
  end

  function self.save()
    local f = fs.open(M.FILE, "w")
    f.write(textutils.serialize(self.users))
    f.close()
  end

  -- Who sent a request: { admin = true } or { user = name, folders = {...} },
  -- or nil plus a message. Without an admin key everyone is admin.
  function self.check(req)
    local admin = adminKey()
    if not admin then return { admin = true, open = true } end
    if type(req.mac) ~= "string" or type(req.time) ~= "number" then return nil, "This server needs a key" end
    local now = os.epoch("utc")
    if math.abs(now - req.time) > M.WINDOW then return nil, "Request too old (or the clocks differ)" end
    for mac, t in pairs(seen) do
      if now - t > 2 * M.WINDOW then seen[mac] = nil end
    end
    if seen[req.mac] then return nil, "Request already used" end
    local text, who = M.signed(req), nil
    local u = type(req.user) == "string" and self.users[req.user]
    if u and hash.hmac(req.user .. ":" .. u.secret, text) == req.mac then
      who = { user = req.user, folders = u.folders }
    elseif hash.hmac(admin, text) == req.mac then
      who = { admin = true }
    else
      return nil, "Wrong key"
    end
    seen[req.mac] = now
    return who
  end

  -- True if `who` may change `path`.
  function self.allowed(who, path)
    if who.admin then return true end
    for _, f in ipairs(who.folders) do
      if tree.inside(path, f) then return true end
    end
    return false
  end

  -- True if `path` is one of the user's own folders (which they may empty,
  -- but not delete or move).
  function self.isOwnFolder(who, path)
    if who.admin then return path == "" end
    for _, f in ipairs(who.folders) do
      if path == f then return true end
    end
    return false
  end

  return self
end

return M
