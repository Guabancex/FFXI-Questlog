--[[
FFXI Questlog - small helpers with no state, shared by the main file and the tests.
Author: Guabancex
]]--

local M = {}

-- Coordinates as Ashita shows them: x, y on the map, z the height (whole numbers).
function M.coords(x, map_y, height)
    local function r(v) return type(v) == 'number' and math.floor(v + 0.5) or 0 end
    return string.format('(%d, %d, %d)', r(x), r(map_y), r(height))
end

function M.rgb(hex, a)
    return { tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255, a or 1 }
end
function M.alpha(c, a) return { c[1], c[2], c[3], a } end

function M.xy(a, b) if type(a) == 'table' then return a.x or a[1], a.y or a[2] end return a, b end

function M.num(v, d) return type(v) == 'number' and v or d end

function M.mix(a, b, t)
    return { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, (a[4] or 1) + ((b[4] or 1) - (a[4] or 1)) * t }
end

-- Before 3.34.2 the addon was named 'FFXI Questlog', and Ashita keeps settings under the addon's name: move
-- config/addons/FFXI Questlog/* (each character's settings) into config/addons/FFXIQuestlog/, once.
-- list(dir) -> names in it; move(from, to) -> true if moved; done(dir) removes the old folder once it's empty.
function M.move_old_settings(root, list, move, done)
    local old, new = root .. '\\config\\addons\\FFXI Questlog\\', root .. '\\config\\addons\\FFXIQuestlog\\'
    local names = list(old)
    if not names then return 0 end
    local n = 0
    for _, f in ipairs(names) do
        if f ~= '.' and f ~= '..' and move(old .. f, new .. f) then n = n + 1 end   -- (one there already: kept)
    end
    done(old)
    return n
end
function M.win_fs()                                            -- the real list / move / done, through Windows
    local ffi = require('ffi')
    for _, d in ipairs({ 'typedef struct { unsigned long attr; unsigned long t[6]; unsigned long hi, lo, r0, r1; char name[260]; char alt[14]; } QL_FIND;',
                         'void* FindFirstFileA(const char* p, QL_FIND* d);', 'int FindNextFileA(void* h, QL_FIND* d);',
                         'int FindClose(void* h);', 'int MoveFileA(const char* a, const char* b);',
                         'int RemoveDirectoryA(const char* p);', 'int CreateDirectoryA(const char* p, void* sec);' }) do
        pcall(ffi.cdef, d)
    end
    local k = ffi.load('kernel32')
    local function list(dir)
        local d = ffi.new('QL_FIND')
        local h = k.FindFirstFileA(dir .. '*', d)
        if h == nil or ffi.cast('intptr_t', h) == -1 then return nil end
        local out = {}
        repeat out[#out + 1] = ffi.string(d.name) until k.FindNextFileA(h, d) == 0
        k.FindClose(h)
        return out
    end
    local function move(a, b)
        k.CreateDirectoryA((b:gsub('[^\\]+$', '')), nil)        -- (the new folder, if not there yet)
        return k.MoveFileA(a, b) ~= 0
    end
    return list, move, function(dir) k.RemoveDirectoryA((dir:gsub('\\$', ''))) end
end

return M
