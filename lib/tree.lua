-- tree: a synced folder as a manifest (every file and subfolder with its
-- size and CRC-32), safe relative paths, and file reading/writing.
local hash = require("lib.hash")

local M = {}

-- A relative path inside the synced folder, normalised ("a//b/./c" ->
-- "a/b/c", "/" or "" -> ""), or nil plus a message if it isn't one (it
-- leaves the folder with "..", or has characters CC filenames can't have).
function M.clean(path)
  if type(path) ~= "string" then return nil, "Not a path" end
  if path:find('[%c"%*:<>%?|]') then return nil, "Invalid characters in " .. path end
  local p = fs.combine("", path)
  if p == ".." or p:sub(1, 3) == "../" then return nil, path .. " is outside the synced folder" end
  return p
end

-- Whole file as a string (binary), or nil.
function M.read(path)
  local f = fs.open(path, "rb")
  if not f then return nil end
  local s = f.readAll() or ""
  f.close()
  return s
end

-- Writes a whole file, so that other programs never see it half written:
-- the data goes to a temporary file first, which then replaces `path`.
-- Missing parent folders are created; a folder in the way is replaced.
-- Returns true, or nil plus a message.
function M.write(path, data)
  local tmp = "/.filesync.tmp"
  local f = fs.open(tmp, "wb")
  if not f then return nil, "Can't write " .. tmp end
  f.write(data)
  f.close()
  local ok, err = pcall(function()
    local dir = fs.getDir(path)
    if dir ~= "" then M.makeDir(dir) end
    if fs.exists(path) then fs.delete(path) end
    fs.move(tmp, path)
  end)
  if not ok then
    if fs.exists(tmp) then fs.delete(tmp) end
    return nil, tostring(err)
  end
  return true
end

-- Creates a folder and its parents, replacing files in the way.
function M.makeDir(path)
  if fs.isDir(path) then return end
  local parent = fs.getDir(path)
  if parent ~= "" and parent ~= ".." then M.makeDir(parent) end
  if fs.exists(path) then fs.delete(path) end
  fs.makeDir(path)
end

-- Sorted list of the keys of a table.
function M.keys(t)
  local out = {}
  for k in pairs(t) do out[#out + 1] = k end
  table.sort(out)
  return out
end

-- Scans `root` into a manifest: { [relative path] = entry }, where a file's
-- entry is { size = n, crc = "8 hex digits" } and a folder's is
-- { dir = true }. `cache` (optional, the previous scan's
-- result) avoids re-reading files whose size and modification time haven't
-- changed. `yield` is passed on to the CRC calculation.
function M.scan(root, cache, yield)
  local files = {}
  if not fs.isDir(root) then return files end
  local function walk(rel)
    for _, name in ipairs(fs.list(fs.combine(root, rel))) do
      local relPath = rel == "" and name or rel .. "/" .. name
      local full = fs.combine(root, relPath)
      if fs.isDir(full) then
        files[relPath] = { dir = true }
        walk(relPath)
      else
        local attr = fs.attributes(full)
        local modified = attr.modified or attr.modification or 0
        local old = cache and cache[relPath]
        if old and not old.dir and old.size == attr.size and old.modified == modified then
          files[relPath] = old
        else
          local data = M.read(full)
          if data then
            files[relPath] = { size = #data, crc = hash.crc32(data, yield), modified = modified }
          end
        end
      end
    end
  end
  walk("")
  return files
end

-- The manifest as sent over rednet (without local details like
-- modification times).
function M.public(files)
  local out = {}
  for path, e in pairs(files) do
    out[path] = e.dir and { dir = true } or { size = e.size, crc = e.crc }
  end
  return out
end

-- A short fingerprint of a whole manifest: equal fingerprints mean equal
-- folders.
function M.digest(files)
  local lines = {}
  for _, path in ipairs(M.keys(files)) do
    local e = files[path]
    lines[#lines + 1] = e.dir and path .. "/" or ("%s %d %s"):format(path, e.size, e.crc)
  end
  return hash.crc32(table.concat(lines, "\n"))
end

-- Counts the files (not folders) and their total size.
function M.count(files)
  local n, bytes = 0, 0
  for _, e in pairs(files) do
    if not e.dir then n = n + 1; bytes = bytes + e.size end
  end
  return n, bytes
end

-- "1 file", "3 files"
function M.files(n)
  return n == 1 and "1 file" or n .. " files"
end

-- "12 B", "3.4 KB", "1.2 MB"
function M.size(bytes)
  if bytes < 1024 then return bytes .. " B" end
  if bytes < 1024 * 1024 then return ("%.1f KB"):format(bytes / 1024) end
  return ("%.1f MB"):format(bytes / 1024 / 1024)
end

-- True if `path` is `prefix` or inside it ("" contains everything).
function M.inside(path, prefix)
  return prefix == "" or path == prefix or path:sub(1, #prefix + 1) == prefix .. "/"
end

return M
