--[[
FFXI Questlog - Japanese text drawn by Windows.

Ashita's ImGui font has no Japanese letters, and an addon can't add them to it. So when it lacks them, FFXI Questlog
asks Windows (GDI) to draw each Japanese string with a Windows Japanese font (Meiryo, MS Gothic, Yu Gothic) into a
small texture of our own, and shows that texture in the window with the draw list's AddImage. Only public calls:
GDI, D3DX's texture-from-memory (as the item icons use) and ImGui's AddImage. Nothing of ImGui's is changed.

  M.setup(font_dir)                    -> true, or false and why
  M.size(s, px, wrap)                  -> w, h   (wrap: line width in pixels, 0 = one line; '\n' always breaks)
  M.draw(dl, x, y, s, px, wrap, col)   -> w, h   (dl: the real ImGui draw list; col: ImU32)
  M.frame()                            once a frame: a few new textures per frame, so a new screen never stalls
  M.release()                          on unload: fonts and the device context
]]
local M = { cache = {}, n = 0, made = 0, bytes = 0, good = 0, bad = 0, PER_FRAME = 12, MAX = 400, MAX_BYTES = 48 * 1024 * 1024 }
-- Windows Japanese fonts, file in Windows\Fonts -> GDI face name; the first one there is used
M.FONTS = { { 'meiryo.ttc', 'Meiryo' }, { 'msgothic.ttc', 'MS Gothic' }, { 'YuGothM.ttc', 'Yu Gothic Medium' }, { 'YuGothR.ttc', 'Yu Gothic' } }
-- letters a line may not start with (Japanese line breaking): small kana, the long-vowel mark, closing marks
local NOSTART = {}
for _, c in ipairs({ 0x3001, 0x3002, 0xFF0C, 0xFF0E, 0x30FB, 0xFF1A, 0xFF1B, 0xFF1F, 0xFF01, 0x30FC, 0x300D, 0x300F,
                     0xFF09, 0xFF3D, 0xFF5D, 0x3009, 0x300B, 0x3011, 0x3041, 0x3043, 0x3045, 0x3047, 0x3049, 0x3063,
                     0x3083, 0x3085, 0x3087, 0x308E, 0x30A1, 0x30A3, 0x30A5, 0x30A7, 0x30A9, 0x30C3, 0x30E3, 0x30E5,
                     0x30E7, 0x30EE, 0x30F5, 0x30F6, 0x29, 0x2C, 0x2E, 0x21, 0x3F, 0x3A }) do NOSTART[c] = true end

local ffi, d3d, g, k32
local DECL = {
    'typedef struct { long cx, cy; } QL_SIZE;',
    'typedef struct { unsigned long biSize; long biWidth, biHeight; unsigned short biPlanes, biBitCount; unsigned long biCompression, biSizeImage; long biXPelsPerMeter, biYPelsPerMeter; unsigned long biClrUsed, biClrImportant; } QL_BMIH;',
    'void* CreateCompatibleDC(void* dc);',
    'void* CreateFontW(int h, int w, int esc, int ori, int weight, unsigned long it, unsigned long un, unsigned long st, unsigned long cs, unsigned long op, unsigned long cp, unsigned long q, unsigned long pf, const wchar_t* face);',
    'void* CreateDIBSection(void* dc, const QL_BMIH* bmi, unsigned int usage, void** bits, void* sec, unsigned long off);',
    'void* SelectObject(void* dc, void* obj);',
    'int DeleteObject(void* obj);',
    'int DeleteDC(void* dc);',
    'int GetTextExtentPoint32W(void* dc, const wchar_t* s, int n, QL_SIZE* sz);',
    'int GetTextExtentExPointW(void* dc, const wchar_t* s, int n, int max, int* fit, int* dx, QL_SIZE* sz);',
    'int TextOutW(void* dc, int x, int y, const wchar_t* s, int n);',
    'unsigned long SetTextColor(void* dc, unsigned long c);',
    'int SetBkMode(void* dc, int mode);',
    'int GdiFlush(void);',
    'int MultiByteToWideChar(unsigned int cp, unsigned long fl, const char* s, int n, wchar_t* w, int wn);',
}

local function wide(s)
    local n = k32.MultiByteToWideChar(65001, 0, s, #s, nil, 0)
    local w = ffi.new('wchar_t[?]', n + 1)
    if n > 0 then k32.MultiByteToWideChar(65001, 0, s, #s, w, n) end
    return w, n
end
local function font(px)
    local f = M.fonts[px]
    if not f then
        f = g.CreateFontW(-px, 0, 0, 0, 400, 0, 0, 0, 128, 0, 0, 4, 0, M.wface)   -- 128 Shift-JIS, 4 grey antialias
        M.fonts[px] = f
    end
    return f
end
local function pow2(v) local p = 1 while p < v do p = p * 2 end return p end

function M.setup(dir)
    if M.dc then return true end
    local ok, why = pcall(function()
        ffi = require('ffi')
        for _, d in ipairs(DECL) do pcall(ffi.cdef, d) end
        g, k32 = M.gdi or ffi.load('gdi32'), M.k32 or ffi.load('kernel32')   -- (M.gdi / M.k32: the tests' stand-ins)
        for _, f in ipairs(M.FONTS) do
            local h = io.open(dir .. f[1], 'rb')
            if h then h:close() M.face = f[2] break end
        end
        if not M.face then error('no Japanese font in ' .. dir .. ' (Meiryo, MS Gothic, Yu Gothic)') end
        M.wface = wide(M.face)
        M.fonts = {}
        local dc = g.CreateCompatibleDC(nil)
        if dc == nil then error('no device context') end
        M.dc, M.sz, M.fit = dc, ffi.new('QL_SIZE'), ffi.new('int[1]')
        g.SetBkMode(dc, 1)                                      -- (transparent)
        g.SetTextColor(dc, 0xFFFFFF)                            -- white on black: the brightness becomes the alpha
    end)
    if ok then return true end
    M.release()
    return false, (tostring(why):gsub('^.-:%d+: ', ''))
end

-- Lines: Windows measures how much fits in the width; a line never starts with a closing mark or small kana, and an
-- English word is kept whole when it can be.
local function layout(s, px, wrap)
    local key = s .. '\0' .. px .. '\0' .. wrap
    local e = M.cache[key]
    if e then return e end
    if M.n >= M.MAX or M.bytes >= M.MAX_BYTES then              -- (timers make new strings: start over)
        M.cache, M.n, M.bytes = {}, 0, 0
        collectgarbage()                                        -- (the old textures are released as they're collected)
    end
    local dc = M.dc
    g.SelectObject(dc, font(px))
    local w, n = wide(s)
    g.GetTextExtentPoint32W(dc, w, 0, M.sz)
    local lh = math.max(tonumber(M.sz.cy), 1)
    local lines, mw, i = {}, 0, 0
    while i < n do
        local j = i
        while j < n and w[j] ~= 10 do j = j + 1 end              -- (to the line end)
        local len = j - i
        if wrap > 0 and len > 1 then
            g.GetTextExtentExPointW(dc, w + i, len, wrap, M.fit, nil, M.sz)
            local fit = math.max(1, tonumber(M.fit[0]))
            if fit < len then
                while fit > 1 and NOSTART[w[i + fit]] do fit = fit - 1 end
                if w[i + fit] < 128 and w[i + fit] ~= 32 and w[i + fit - 1] < 128 and w[i + fit - 1] ~= 32 then
                    local b = fit - 1                           -- (inside an English word: back to its space)
                    while b > 0 and w[i + b] ~= 32 do b = b - 1 end
                    if b > 0 then fit = b + 1 end
                end
                len = fit
            end
        end
        g.GetTextExtentPoint32W(dc, w + i, len, M.sz)
        lines[#lines + 1] = { i, len }
        mw = math.max(mw, tonumber(M.sz.cx))
        i = i + len
        if i < n and w[i] == 10 then i = i + 1                  -- (the line break itself)
        elseif i < n and w[i] == 32 then i = i + 1 end          -- (a wrapped line doesn't start with a space)
    end
    e = { w = mw, h = lh * math.max(#lines, 1), lh = lh, lines = lines, ws = w }
    M.cache[key], M.n = e, M.n + 1
    return e
end

-- The texture: Windows draws the lines into a bitmap, we turn it into a white picture whose alpha is the letters
-- (a TGA in memory, loaded the way the item icons are), so the draw list can tint it any colour.
local function texture(e, px)
    if M.made >= M.PER_FRAME then return nil end
    M.made = M.made + 1
    e.tried = true
    local tw, th = pow2(math.max(e.w, 1)), pow2(e.h)
    local dc = M.dc
    local bits = ffi.new('void*[1]')
    local bmi = ffi.new('QL_BMIH', { 40, tw, -th, 1, 32, 0, 0, 0, 0, 0, 0 })
    local bmp = g.CreateDIBSection(dc, bmi, 0, bits, nil, 0)
    if bmp == nil or bits[0] == nil then error('Windows made no bitmap ' .. tw .. 'x' .. th) end
    local old = g.SelectObject(dc, bmp)
    g.SelectObject(dc, font(px))
    ffi.fill(bits[0], tw * th * 4, 0)
    for li, l in ipairs(e.lines) do g.TextOutW(dc, 0, (li - 1) * e.lh, e.ws + l[1], l[2]) end
    g.GdiFlush()                                                -- (GDI draws in batches: finish before reading the bits)
    local size = 18 + tw * th * 4
    local tga = ffi.new('uint8_t[?]', size)
    tga[2], tga[12], tga[13], tga[14], tga[15], tga[16], tga[17] = 2, tw % 256, math.floor(tw / 256), th % 256, math.floor(th / 256), 32, 0x28
    local src = ffi.cast('uint8_t*', bits[0])
    for p = 0, tw * th - 1 do
        local o = p * 4
        local a = math.max(src[o], src[o + 1], src[o + 2])
        if a > 0 then tga[18 + o], tga[19 + o], tga[20 + o], tga[21 + o] = 255, 255, 255, a end
    end
    g.SelectObject(dc, old)
    g.DeleteObject(bmp)
    d3d = d3d or require('d3d8')
    local ptr = ffi.new('IDirect3DTexture8*[1]')
    local hr = ffi.C.D3DXCreateTextureFromFileInMemoryEx(d3d.get_device(), tga, size, tw, th, 1, 0, ffi.C.D3DFMT_A8R8G8B8,
            ffi.C.D3DPOOL_MANAGED, ffi.C.D3DX_DEFAULT, ffi.C.D3DX_DEFAULT, 0, nil, nil, ptr)
    if hr ~= ffi.C.S_OK then error(('D3DX made no texture (%08X)'):format(tonumber(hr) % 2 ^ 32)) end
    e.tex = d3d.gc_safe_release(ffi.cast('IDirect3DTexture8*', ptr[0]))
    e.ptr, e.u, e.v = tonumber(ffi.cast('uint32_t', e.tex)), e.w / tw, e.h / th
    M.bytes = M.bytes + tw * th * 4
    return e.ptr
end

function M.size(s, px, wrap)
    local e = layout(s, math.max(math.floor(px + 0.5), 6), math.floor(wrap or 0))
    return e.w, e.h
end
function M.draw(dl, x, y, s, px, wrap, col)
    px = math.max(math.floor(px + 0.5), 6)
    local e = layout(s, px, math.floor(wrap or 0))
    local p = e.ptr
    if not p and not e.tried and M.made < M.PER_FRAME then     -- (what failed is kept for /ql font)
        local ok, r = pcall(texture, e, px)
        if ok and r then M.good = M.good + 1 p = r else M.bad, M.err = M.bad + 1, ok and 'no texture' or tostring(r) end
    end
    if p then
        x, y = math.floor(x + 0.5), math.floor(y + 0.5)        -- (whole pixels: sharp)
        dl:AddImage(p, { x, y }, { x + e.w, y + e.h }, { 0, 0 }, { e.u, e.v }, col)
    end
    return e.w, e.h
end
function M.frame() M.made = 0 end                          -- (a string over the limit waits for the next frame)
function M.release()
    if g and M.fonts then for _, f in pairs(M.fonts) do g.DeleteObject(f) end end
    if g and M.dc then g.DeleteDC(M.dc) end
    M.dc, M.fonts, M.cache, M.n, M.bytes = nil, nil, {}, 0, 0
end
return M
