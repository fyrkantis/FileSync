-- hash: CRC-32 (fast, for spotting changed files) and SHA-256 / HMAC-SHA256
-- (for checking the upload key without sending it over the air).
local band, bor, bxor, bnot = bit32.band, bit32.bor, bit32.bxor, bit32.bnot
local rshift, lshift, rrotate = bit32.rshift, bit32.lshift, bit32.rrotate
local byte, char, format = string.byte, string.char, string.format

local M = {}

---------------------------------------------------------------------------
-- CRC-32 (the one zip and PNG use)
---------------------------------------------------------------------------
local CRC = {}
for i = 0, 255 do
  local c = i
  for _ = 1, 8 do
    if band(c, 1) ~= 0 then c = bxor(0xEDB88320, rshift(c, 1)) else c = rshift(c, 1) end
  end
  CRC[i] = c
end

-- CRC-32 of a string as 8 hex digits. `yield` (optional) is called between
-- 4 KB blocks, so long strings don't make the computer stop for too long.
function M.crc32(s, yield)
  local c = 0xFFFFFFFF
  for i = 1, #s, 4096 do
    local bytes = { byte(s, i, i + 4095) }
    for j = 1, #bytes do
      c = bxor(rshift(c, 8), CRC[band(bxor(c, bytes[j]), 0xFF)])
    end
    if yield then yield() end
  end
  return format("%08x", bnot(c))
end

---------------------------------------------------------------------------
-- SHA-256
---------------------------------------------------------------------------
local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

-- SHA-256 of a string, as 32 raw bytes.
function M.sha256(msg)
  local len = #msg
  msg = msg .. "\128" .. ("\0"):rep((55 - len) % 64)
  local bits = len * 8
  local tail = {}
  for i = 8, 1, -1 do tail[i] = char(bits % 256); bits = math.floor(bits / 256) end
  msg = msg .. table.concat(tail)

  local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
  local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
  local w = {}
  for chunk = 1, #msg, 64 do
    for i = 0, 15 do
      local a, b, c, d = byte(msg, chunk + i * 4, chunk + i * 4 + 3)
      w[i] = bor(lshift(a, 24), lshift(b, 16), lshift(c, 8), d)
    end
    for i = 16, 63 do
      local v, u = w[i - 15], w[i - 2]
      local s0 = bxor(rrotate(v, 7), rrotate(v, 18), rshift(v, 3))
      local s1 = bxor(rrotate(u, 17), rrotate(u, 19), rshift(u, 10))
      w[i] = band(w[i - 16] + s0 + w[i - 7] + s1, 0xFFFFFFFF)
    end
    local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
    for i = 0, 63 do
      local S1 = bxor(rrotate(e, 6), rrotate(e, 11), rrotate(e, 25))
      local ch = bxor(band(e, f), band(bnot(e), g))
      local t1 = h + S1 + ch + K[i + 1] + w[i]
      local S0 = bxor(rrotate(a, 2), rrotate(a, 13), rrotate(a, 22))
      local maj = bxor(band(a, b), band(a, c), band(b, c))
      h, g, f, e = g, f, e, band(d + t1, 0xFFFFFFFF)
      d, c, b, a = c, b, a, band(t1 + S0 + maj, 0xFFFFFFFF)
    end
    h0, h1, h2, h3 = band(h0 + a, 0xFFFFFFFF), band(h1 + b, 0xFFFFFFFF), band(h2 + c, 0xFFFFFFFF), band(h3 + d, 0xFFFFFFFF)
    h4, h5, h6, h7 = band(h4 + e, 0xFFFFFFFF), band(h5 + f, 0xFFFFFFFF), band(h6 + g, 0xFFFFFFFF), band(h7 + h, 0xFFFFFFFF)
  end
  local out = {}
  for i, v in ipairs({ h0, h1, h2, h3, h4, h5, h6, h7 }) do
    out[i] = char(rshift(v, 24), band(rshift(v, 16), 0xFF), band(rshift(v, 8), 0xFF), band(v, 0xFF))
  end
  return table.concat(out)
end

-- Raw bytes as lowercase hex.
function M.hex(s)
  return (s:gsub(".", function(c) return format("%02x", byte(c)) end))
end

-- HMAC-SHA256(key, msg) as 64 hex digits.
function M.hmac(key, msg)
  if #key > 64 then key = M.sha256(key) end
  key = key .. ("\0"):rep(64 - #key)
  local ipad, opad = {}, {}
  for i = 1, 64 do
    local k = byte(key, i)
    ipad[i] = char(bxor(k, 0x36))
    opad[i] = char(bxor(k, 0x5c))
  end
  return M.hex(M.sha256(table.concat(opad) .. M.sha256(table.concat(ipad) .. msg)))
end

return M
