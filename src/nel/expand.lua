-- share / borrow: pastes shared pieces of code where they are borrowed,
-- before the program is checked and turned into Lua.

local diag = require("nel.diag")
local lexer = require("nel.lexer")
local parser = require("nel.parser")

local M = {}

local function dir_of(file)
  return file:match("^(.*[/\\])") or ""
end

local function default_read(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

-- copy of a tree, tokens are shared because nothing changes them
local function deep_copy(t)
  local c = {}
  for k, v in pairs(t) do
    if type(v) == "table" and k ~= "tok" and k ~= "file_tok" and k ~= "op" then
      c[k] = deep_copy(v)
    else
      c[k] = v
    end
  end
  return c
end

local function closest(name, names)
  local best, best_d
  for _, n in ipairs(names) do
    local a, b = name, n
    local prev = {}
    for j = 0, #b do prev[j] = j end
    for i = 1, #a do
      local cur = { [0] = i }
      for j = 1, #b do
        local cost = (a:sub(i, i) == b:sub(j, j)) and 0 or 1
        cur[j] = math.min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
      end
      prev = cur
    end
    local d = prev[#b]
    if d <= 2 and d < #name and (not best_d or d < best_d) then best, best_d = n, d end
  end
  return best
end
M.closest = closest

local function collect(body, file)
  local shares, order = {}, {}
  for _, s in ipairs(body) do
    if s.tag == "Share" then
      if shares[s.name] then
        diag.raise({
          msg = "share `" .. s.name .. "` is defined twice", file = file,
          line = s.tok.line, col = s.tok.col, len = #s.name,
          notes = { { msg = "the first one is here", file = file, line = shares[s.name].tok.line, col = shares[s.name].tok.col, len = #s.name } },
        })
      end
      shares[s.name] = s
      order[#order + 1] = s.name
    end
  end
  return shares, order
end

local Ctx = {}
Ctx.__index = Ctx

function Ctx:shares_of(path, at_tok, from_file)
  if self.cache[path] then return self.cache[path], self.order[path] end
  local src = self.read(path)
  if not src then
    diag.raise({
      msg = "can't find `" .. path .. "` to borrow from", file = from_file,
      line = at_tok.line, col = at_tok.col, len = at_tok.len,
      hint = "`borrow name.thing` looks for `name.nel` next to this file",
    })
  end
  diag.sources[path] = src
  local tree = parser.parse(lexer.lex(src, path), path)
  local shares, order = collect(tree.body, path)
  self.cache[path], self.order[path] = shares, order
  return shares, order
end

function Ctx:expanded(b, file)
  -- arguments belong to the place of the borrow, they may contain borrows too
  self:walk(b.args, file)
  local share, target
  if b.file then
    target = dir_of(file) .. b.file .. ".nel"
    local shares, order = self:shares_of(target, b.file_tok, file)
    share = shares[b.name]
    if not share then
      local near = closest(b.name, order)
      diag.raise({
        msg = "`" .. b.file .. ".nel` has no share named `" .. b.name .. "`", file = file,
        line = b.tok.line, col = b.tok.col, len = #b.name,
        hint = near and ("did you mean `" .. near .. "`?") or (#order > 0 and ("it shares: " .. table.concat(order, ", ")) or "that file has no `share` at all"),
      })
    end
  else
    target = file
    local shares, order = self:shares_of(file)
    share = shares[b.name]
    if not share then
      local near = closest(b.name, order)
      diag.raise({
        msg = "there is no share named `" .. b.name .. "` in this file", file = file,
        line = b.tok.line, col = b.tok.col, len = #b.name,
        hint = near and ("did you mean `" .. near .. "`?") or "declare it at the top level with `share " .. b.name .. " { ... }`, or borrow from another file with `borrow file." .. b.name .. "`",
      })
    end
  end

  local key = target .. "\0" .. b.name
  for _, k in ipairs(self.stack) do
    if k == key then
      diag.raise({
        msg = "share `" .. b.name .. "` borrows itself", file = file,
        line = b.tok.line, col = b.tok.col, len = #b.name,
        hint = "shared code is pasted in, so it can't contain itself; use a function for recursion",
      })
    end
  end
  if #b.args > #share.params then
    diag.raise({
      msg = "`" .. b.name .. "` takes " .. #share.params .. " argument" .. (#share.params == 1 and "" or "s") .. ", but " .. #b.args .. " were given",
      file = file, line = b.tok.line, col = b.tok.col, len = #b.name,
    })
  end

  local body = deep_copy(share.body)
  self.stack[#self.stack + 1] = key
  self:walk(body, target)
  self.stack[#self.stack] = nil

  return {
    tag = "Expanded", line = b.line, col = b.col,
    params = share.params, args = b.args, body = body,
    share_name = b.name, share_file = target, share_line = share.line,
    borrow_file = file, borrow_line = b.tok.line, borrow_col = b.tok.col, borrow_len = #b.name,
  }
end

-- replace every Borrow statement in a (sub)tree
function Ctx:walk(node, file)
  if node.end_line then
    -- a list of statements
    for i, s in ipairs(node) do
      if s.tag == "Borrow" then
        node[i] = self:expanded(s, file)
      elseif s.tag ~= "Share" then
        self:walk(s, file)
      end
    end
    return
  end
  for k, v in pairs(node) do
    if type(v) == "table" and k ~= "tok" and k ~= "file_tok" and k ~= "op" and k ~= "params" then
      if not (v.tag == "Share") then self:walk(v, file) end
    end
  end
end

-- opts.read_file(path) -> source or nil, to load other .nel files
function M.expand(tree, file, opts)
  opts = opts or {}
  local ctx = setmetatable({ cache = {}, order = {}, stack = {}, read = opts.read_file or default_read }, Ctx)
  local shares, order = collect(tree.body, file)
  ctx.cache[file], ctx.order[file] = shares, order
  ctx:walk(tree.body, file)
  return tree
end

return M
