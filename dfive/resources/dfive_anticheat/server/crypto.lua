-- ============================================================================
-- Pure-Lua 5.4 SHA-256, HMAC-SHA256, Constant-Time Compare & Stream XOR Cipher
-- Zero external dependencies — works on any FXServer (Windows / Linux)
-- ============================================================================

DFiveAC = DFiveAC or {}
local Crypto = {}
DFiveAC.Crypto = Crypto

local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
}

local function rrot(x, n)
    return ((x >> n) | (x << (32 - n))) & 0xffffffff
end

function Crypto.Sha256Raw(msg)
    msg = tostring(msg or '')
    local len = #msg
    local bitLen = len * 8
    local padLen = (56 - ((len + 1) % 64)) % 64
    msg = msg .. '\128' .. string.rep('\0', padLen) .. string.pack('>I8', bitLen)

    local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
    local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    local w = {}

    for i = 1, #msg, 64 do
        for j = 1, 16 do
            local off = i + (j - 1) * 4
            w[j] = string.unpack('>I4', msg, off)
        end
        for j = 17, 64 do
            local s0 = rrot(w[j - 15], 7) ~ rrot(w[j - 15], 18) ~ (w[j - 15] >> 3)
            local s1 = rrot(w[j - 2], 17) ~ rrot(w[j - 2], 19) ~ (w[j - 2] >> 10)
            w[j] = (w[j - 16] + s0 + w[j - 7] + s1) & 0xffffffff
        end

        local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
        for j = 1, 64 do
            local S1 = rrot(e, 6) ~ rrot(e, 11) ~ rrot(e, 25)
            local ch = (e & f) ~ ((~e & 0xffffffff) & g)
            local temp1 = (h + S1 + ch + K[j] + w[j]) & 0xffffffff
            local S0 = rrot(a, 2) ~ rrot(a, 13) ~ rrot(a, 22)
            local maj = (a & b) ~ (a & c) ~ (b & c)
            local temp2 = (S0 + maj) & 0xffffffff

            h, g, f = g, f, e
            e = (d + temp1) & 0xffffffff
            d, c, b = c, b, a
            a = (temp1 + temp2) & 0xffffffff
        end

        h0 = (h0 + a) & 0xffffffff
        h1 = (h1 + b) & 0xffffffff
        h2 = (h2 + c) & 0xffffffff
        h3 = (h3 + d) & 0xffffffff
        h4 = (h4 + e) & 0xffffffff
        h5 = (h5 + f) & 0xffffffff
        h6 = (h6 + g) & 0xffffffff
        h7 = (h7 + h) & 0xffffffff
    end

    return string.pack('>I4I4I4I4I4I4I4I4', h0, h1, h2, h3, h4, h5, h6, h7)
end

function Crypto.ToHex(raw)
    return (raw:gsub('.', function(c)
        return string.format('%02x', string.byte(c))
    end))
end

function Crypto.Sha256Hex(msg)
    return Crypto.ToHex(Crypto.Sha256Raw(msg))
end

function Crypto.HmacSha256Hex(key, msg)
    key = tostring(key or '')
    msg = tostring(msg or '')
    if #key > 64 then
        key = Crypto.Sha256Raw(key)
    end
    if #key < 64 then
        key = key .. string.rep('\0', 64 - #key)
    end

    local oPad, iPad = {}, {}
    for i = 1, 64 do
        local b = string.byte(key, i)
        oPad[i] = string.char(b ~ 0x5c)
        iPad[i] = string.char(b ~ 0x36)
    end

    local inner = Crypto.Sha256Raw(table.concat(iPad) .. msg)
    return Crypto.ToHex(Crypto.Sha256Raw(table.concat(oPad) .. inner))
end

function Crypto.ConstantTimeEquals(a, b)
    if type(a) ~= 'string' or type(b) ~= 'string' or #a ~= #b then
        return false
    end
    local diff = 0
    for i = 1, #a do
        diff = diff | (string.byte(a, i) ~ string.byte(b, i))
    end
    return diff == 0
end

function Crypto.RandomHex(bytes)
    local out = {}
    for i = 1, (bytes or 16) do
        out[i] = string.format('%02x', math.random(0, 255))
    end
    return table.concat(out)
end

-- Session-key XOR stream cipher (used for Dynamic In-Memory Client Loading)
function Crypto.XorStream(data, keyHex)
    local keyBytes = {}
    local klen = #keyHex
    for i = 1, klen do
        keyBytes[i] = string.byte(keyHex, i)
    end
    local out = {}
    for i = 1, #data do
        local kb = keyBytes[((i - 1) % klen) + 1]
        out[i] = string.char(string.byte(data, i) ~ ((kb + (i * 31)) & 0xff))
    end
    return table.concat(out)
end

-- Base64 encode/decode for safe JSON transport of encrypted chunks
local B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
function Crypto.Base64Encode(data)
    return ((data:gsub('.', function(x)
        local r, b = '', x:byte()
        for i = 8, 1, -1 do r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and '1' or '0') end
        return r
    end) .. '0000'):gsub('%d%d%d?%d?%d?%d?', function(x)
        if #x < 6 then return '' end
        local c = 0
        for i = 1, 6 do c = c + (x:sub(i, i) == '1' and 2 ^ (6 - i) or 0) end
        return B64:sub(c + 1, c + 1)
    end) .. ({ '', '==', '=' })[#data % 3 + 1])
end
