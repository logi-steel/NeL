-- Diagnostics: errors that point at the exact spot in the source,
-- printed in the style of the Rust compiler.

local M = {}

-- file name -> full source text, so errors can show the offending line
M.sources = {}

local mt = {}
mt.__tostring = function(d) return M.format(d) end

function M.raise(d)
  error(setmetatable(d, mt), 0)
end

function M.is(e)
  return type(e) == "table" and getmetatable(e) == mt
end

function M.make(d)
  return setmetatable(d, mt)
end

local function get_line(src, n)
  local i = 1
  for text in (src .. "\n"):gmatch("([^\n]*)\n") do
    if i == n then return (text:gsub("\r$", "")) end
    i = i + 1
  end
end

-- number of characters (not bytes) in a UTF-8 string
local function width(s)
  local _, n = s:gsub("[^\128-\191]", "")
  return n
end

local function untab(s)
  return (s:gsub("\t", "    "))
end

local function snippet(out, file, line, col, len, label)
  local num = tostring(line)
  local pad = string.rep(" ", #num)
  out[#out + 1] = string.format("%s--> %s:%d:%d", pad, file, line, col or 1)
  local src = M.sources[file]
  local text = src and get_line(src, line)
  if not text then return end
  col = col or 1
  local before = untab(text:sub(1, col - 1))
  local marked = text:sub(col, col + (len or 1) - 1)
  local carets = math.max(1, width(untab(marked)))
  out[#out + 1] = pad .. " |"
  out[#out + 1] = num .. " | " .. untab(text)
  local mark = string.rep(" ", width(before)) .. string.rep("^", carets)
  if label then mark = mark .. " " .. label end
  out[#out + 1] = pad .. " | " .. mark
end

-- several diagnostics printed together
function M.list(diags)
  return setmetatable({ list = diags, count = #diags }, mt)
end

function M.format(d)
  if d.list then
    local parts = {}
    for i, one in ipairs(d.list) do parts[i] = M.format(one) end
    if #d.list > 1 then
      parts[#parts + 1] = "error: " .. #d.list .. " errors, nothing was compiled"
    end
    return table.concat(parts, "\n\n")
  end
  local out = {}
  out[#out + 1] = (d.severity or "error") .. ": " .. d.msg
  if d.file and d.line then
    snippet(out, d.file, d.line, d.col, d.len, d.label)
  end
  if d.hint then
    local pad = string.rep(" ", #tostring(d.line or ""))
    out[#out + 1] = pad .. " = help: " .. d.hint
  end
  for _, n in ipairs(d.notes or {}) do
    out[#out + 1] = "note: " .. n.msg
    if n.file and n.line then
      snippet(out, n.file, n.line, n.col, n.len, n.label)
    end
  end
  return table.concat(out, "\n")
end

return M
