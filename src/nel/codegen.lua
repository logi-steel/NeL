-- Codegen: turns the NeL tree into Lua source.
--
-- Every statement is written on the same line number it had in the .nel
-- file, so runtime errors from Lua point at the right line of NeL code.

local parser = require("nel.parser")

local M = {}

local LUA_KEYWORDS = parser.LUA_KEYWORDS

local function is_lua_ident(s)
  return s:match("^[%a_][%w_]*$") ~= nil and not LUA_KEYWORDS[s]
end

local function quote(s)
  return '"' .. (s:gsub('[%c"\\]', function(c)
    if c == "\n" then return "\\n" end
    if c == "\r" then return "\\r" end
    if c == "\t" then return "\\t" end
    if c == '"' then return '\\"' end
    if c == "\\" then return "\\\\" end
    return string.format("\\%03d", c:byte())
  end)) .. '"'
end
M.quote = quote

-- small helpers put at the top of the generated file, only when used
local PRELUDE_ORDER = { "__nel_ts", "__nel_read", "__nel_iter", "__nel_each" }
local PRELUDE = {
  __nel_ts = "local __nel_ts = tostring;",
  __nel_read = "local __nel_read = function(p) if p ~= nil then io.write(p) io.flush() end return io.read('*l') end;",
  __nel_iter = "local __nel_iter = function(t, ...) local mt = getmetatable(t) if type(t) ~= 'table' or (type(mt) == 'table' and mt.__call) then return t, ... end local i, n, k = 0, nil, nil return function() if not n then i = i + 1 local v = rawget(t, i) if v ~= nil then return i, v end n = i - 1 end while true do local v k, v = next(t, k) if k == nil then return nil end if not (type(k) == 'number' and k >= 1 and k <= n and k % 1 == 0) then return k, v end end end end;",
  __nel_each = "local __nel_each = function(t, ...) local mt = getmetatable(t) if type(t) ~= 'table' or (type(mt) == 'table' and mt.__call) then return t, ... end local f = __nel_iter(t) return function() local _, v = f() return v end end;",
}

local LUAOP = { ["="] = "==", ["!="] = "~=" }

---------------------------------------------------------------- output buffer

local Out = {}
Out.__index = Out

local function new_out()
  return setmetatable({ lines = {}, buf = {}, line = 1, indent = 0, fresh = true, nosync = 0 }, Out)
end

function Out:newline()
  self.lines[#self.lines + 1] = table.concat(self.buf)
  self.buf = {}
  self.line = self.line + 1
  self.fresh = true
end

function Out:sync(line)
  if not line or self.nosync > 0 then return end
  while self.line < line do self:newline() end
end

function Out:w(s)
  if self.fresh then
    s = s:gsub("^ +", "")
    if s == "" then return end
    self.buf[#self.buf + 1] = string.rep("  ", self.indent)
    self.fresh = false
  end
  self.buf[#self.buf + 1] = s
end

-- start of a statement: separate it from anything already on the line
function Out:start()
  if not self.fresh and #self.buf > 0 then
    self.buf[#self.buf + 1] = " "
  end
end

function Out:finish()
  if #self.buf > 0 or self.fresh == false then self:newline() end
  return self.lines
end

---------------------------------------------------------------- generator

local G = {}
G.__index = G

function G:w(s) self.out:w(s) end
function G:sync(l) self.out:sync(l) end
function G:start() self.out:start() end

-- which helpers the generated code needs
function G:use(name)
  self.used[name] = true
  if name == "__nel_each" then self.used.__nel_iter = true end
end

-- does this loop body contain continue/break that belong to this loop?
local function scan_loop(stmts, info)
  for _, s in ipairs(stmts) do
    local tag = s.tag
    if tag == "Continue" then info.continue = true
    elseif tag == "Break" then info.brk = true
    elseif tag == "If" then
      for _, b in ipairs(s.blocks) do scan_loop(b, info) end
      if s.else_block then scan_loop(s.else_block, info) end
    elseif tag == "Do" or tag == "Expanded" then
      scan_loop(s.body, info)
    end
  end
  return info
end

-- every name mentioned anywhere inside a node
local function collect_names(node, set)
  if node.tag == "Name" then set[node.name] = true end
  for k, v in pairs(node) do
    if type(v) == "table" and k ~= "tok" and k ~= "op" then
      collect_names(v, set)
    end
  end
end

-- A local `fnc` is visible in its whole block. Lua needs it declared
-- before use, so functions used above their declaration (mutual recursion)
-- get a `local name` at the top of the block. The rest stay where they are,
-- which keeps the order of locals the same as in the source.
function G:block(stmts, no_last)
  local seen, hoist, hoisted = {}, {}, {}
  for _, s in ipairs(stmts) do
    if s.tag == "FuncDecl" and s.kind == "local" then
      local name = s.path[1].name
      if seen[name] and not hoisted[name] then
        hoist[#hoist + 1] = name
        hoisted[name] = true
      end
    end
    collect_names(s, seen)
  end
  if #hoist > 0 then
    self:start()
    self:w("local " .. table.concat(hoist, ", "))
  end
  local saved = self.hoisted
  self.hoisted = hoisted
  for i, s in ipairs(stmts) do
    self:stmt(s, (i == #stmts) and not no_last)
  end
  self.hoisted = saved
end

-- body of if/else/do/function, one indent deeper, closing brace synced
function G:inner(stmts, no_last)
  self.out.indent = self.out.indent + 1
  self:block(stmts, no_last)
  self.out.indent = self.out.indent - 1
  self:sync(stmts.end_line)
end

function G:kw(s)
  self:start()
  self:w(s)
end

function G:names(list)
  local t = {}
  for i, n in ipairs(list) do t[i] = n.name end
  self:w(table.concat(t, ", "))
end

function G:exprlist(list)
  for i, e in ipairs(list) do
    if i > 1 then self:w(", ") end
    self:expr(e)
  end
end

local function starts_with_paren(e)
  while true do
    if e.tag == "Paren" then return true end
    if e.tag == "Call" then e = e.fn
    elseif e.tag == "MethodCall" or e.tag == "Index" then e = e.obj
    else return false end
  end
end

function G:loop_body(body)
  local info = scan_loop(body, {})
  local ctx = { continue = info.continue, brk = info.brk }
  local saved = self.loopctx
  self.loopctx = ctx
  self.out.indent = self.out.indent + 1
  if not info.continue then
    self:block(body)
  elseif not self.lua51 then
    self.label_n = self.label_n + 1
    ctx.label = "__nel_continue_" .. self.label_n
    self:block(body, true)
    self:sync(body.end_line)
    self:kw("::" .. ctx.label .. "::")
  else
    self.label_n = self.label_n + 1
    if info.brk then
      ctx.flag = "__nel_brk_" .. self.label_n
      self:kw("local " .. ctx.flag .. " = false")
    end
    self:kw("repeat")
    self:block(body)
    self:sync(body.end_line)
    self:kw("until true")
    if ctx.flag then self:kw("if " .. ctx.flag .. " then break end") end
  end
  self.out.indent = self.out.indent - 1
  self:sync(body.end_line)
  self.loopctx = saved
end

-- `break` and `return` must be the last statement of a Lua block
function G:last_or_wrapped(is_last, text_fn)
  self:start()
  if not is_last then self:w("do ") end
  text_fn()
  if not is_last then self:w(" end") end
end

function G:funcpath(path)
  local ok = true
  for _, p in ipairs(path) do
    if not is_lua_ident(p.name) then ok = false end
  end
  return ok
end

function G:stmt(s, is_last)
  local tag = s.tag
  self:sync(s.line)
  if tag == "Local" then
    self:start()
    self:w("local ")
    self:names(s.names)
    if #s.exprs > 0 then
      self:w(" = ")
      self:exprlist(s.exprs)
    end
  elseif tag == "Global" then
    if s.exprs then
      self:start()
      self:names(s.names)
      self:w(" = ")
      self:exprlist(s.exprs)
    end
  elseif tag == "Assign" then
    self:start()
    if starts_with_paren(s.targets[1]) then self:w(";") end
    for i, t in ipairs(s.targets) do
      if i > 1 then self:w(", ") end
      self:expr(t)
    end
    self:w(" = ")
    self:exprlist(s.exprs)
  elseif tag == "CallStat" then
    self:start()
    if starts_with_paren(s.call) then self:w(";") end
    self:expr(s.call)
  elseif tag == "Do" then
    self:kw("do")
    self:inner(s.body)
    self:kw("end")
  elseif tag == "If" then
    self:kw("if ")
    self:expr(s.conds[1])
    self:w(" then")
    for i, b in ipairs(s.blocks) do
      if i > 1 then
        self:sync(b.else_line)
        self:kw("elseif ")
        self:expr(s.conds[i])
        self:w(" then")
      end
      self:inner(b)
    end
    if s.else_block then
      self:sync(s.else_line)
      self:kw("else")
      self:inner(s.else_block)
    end
    self:kw("end")
  elseif tag == "While" then
    self:kw("while ")
    self:expr(s.cond)
    self:w(" do")
    self:loop_body(s.body)
    self:kw("end")
  elseif tag == "ForNum" then
    self:kw("for " .. s.var.name .. " = ")
    self:expr(s.start)
    self:w(", ")
    self:expr(s.stop)
    if s.step then
      self:w(", ")
      self:expr(s.step)
    end
    self:w(" do")
    self:loop_body(s.body)
    self:kw("end")
  elseif tag == "ForIn" then
    local helper = (#s.names == 1) and "__nel_each" or "__nel_iter"
    self:use(helper)
    self:kw("for ")
    self:names(s.names)
    self:w(" in " .. helper .. "(")
    self:exprlist(s.exprs)
    self:w(") do")
    self:loop_body(s.body)
    self:kw("end")
  elseif tag == "Repeat" then
    self:kw("for __nel_r = 1, ")
    self:expr(s.count)
    self:w(" do")
    self:loop_body(s.body)
    self:kw("end")
  elseif tag == "Continue" then
    local ctx = self.loopctx
    if ctx.label then
      self:kw("goto " .. ctx.label)
    else
      self:last_or_wrapped(is_last, function() self:w("break") end)
    end
  elseif tag == "Break" then
    local ctx = self.loopctx
    if ctx and ctx.flag then
      self:kw(ctx.flag .. " = true")
    end
    self:last_or_wrapped(is_last, function() self:w("break") end)
  elseif tag == "Return" then
    self:last_or_wrapped(is_last, function()
      self:w("return")
      if #s.exprs > 0 then
        self:w(" ")
        self:exprlist(s.exprs)
      end
    end)
  elseif tag == "FuncDecl" then
    self:start()
    local path = s.path
    if s.kind == "local" then
      if self.hoisted[path[1].name] then
        self:w(path[1].name .. " = function")
      else
        self:w("local function " .. path[1].name)
      end
      self:funcbody(s.func, false)
    elseif s.kind == "global" then
      self:w("function " .. path[1].name)
      self:funcbody(s.func, false)
    elseif self:funcpath(path) then
      local parts = {}
      for i, p in ipairs(path) do parts[i] = p.name end
      local name
      if s.is_method then
        name = table.concat(parts, ".", 1, #parts - 1) .. ":" .. parts[#parts]
      else
        name = table.concat(parts, ".")
      end
      self:w("function " .. name)
      self:funcbody(s.func, false)
    else
      -- a field named like a Lua keyword: write it as an assignment
      self:w(path[1].name)
      for i = 2, #path do
        local p = path[i].name
        if is_lua_ident(p) then self:w("." .. p) else self:w("[" .. quote(p) .. "]") end
      end
      self:w(" = function")
      self:funcbody(s.func, s.is_method)
    end
  elseif tag == "Expanded" then
    -- code pasted in by `borrow`: its own scope, all on the line of the
    -- borrow so the lines after it stay in sync
    self.out.nosync = self.out.nosync + 1
    self:kw("do")
    if #s.params > 0 then
      local names = {}
      for i, p in ipairs(s.params) do names[i] = p.name end
      self:kw("local " .. table.concat(names, ", "))
      if #s.args > 0 then
        self:w(" = ")
        self:exprlist(s.args)
      end
    end
    self:block(s.body)
    self:kw("end")
    self.out.nosync = self.out.nosync - 1
  elseif tag == "Share" then
    -- shares produce no code where they are declared
  else
    error("codegen: unknown statement " .. tostring(tag))
  end
end

function G:funcbody(f, add_self)
  local params = {}
  if add_self then params[#params + 1] = "self" end
  for _, p in ipairs(f.params) do params[#params + 1] = p.name end
  if f.vararg then params[#params + 1] = "..." end
  self:w("(" .. table.concat(params, ", ") .. ")")
  local saved = self.loopctx
  self.loopctx = nil
  self:inner(f.body)
  self.loopctx = saved
  self:kw("end")
end

-- an expression that can be called or indexed directly in Lua
local PREFIX_OK = { Name = true, Index = true, Call = true, MethodCall = true, Paren = true, Builtin = true, Interp = true }

function G:prefix(e)
  if PREFIX_OK[e.tag] then
    self:expr(e)
  else
    self:w("(")
    self:expr(e)
    self:w(")")
  end
end

-- comma between list items; keeps items on their original lines
function G:separate(i, line)
  if i > 1 then self:w(",") end
  local before = self.out.line
  self:sync(line)
  if i > 1 and self.out.line == before then self:w(" ") end
end

function G:args(list)
  self:w("(")
  self.out.indent = self.out.indent + 1
  for i, a in ipairs(list) do
    self:separate(i, a.line)
    self:expr(a)
  end
  self.out.indent = self.out.indent - 1
  self:w(")")
end

function G:expr(e)
  local tag = e.tag
  if tag == "Nil" then self:w("nil")
  elseif tag == "True" then self:w("true")
  elseif tag == "False" then self:w("false")
  elseif tag == "Number" then self:w(e.text)
  elseif tag == "String" then self:w(quote(e.value))
  elseif tag == "Vararg" then self:w("...")
  elseif tag == "Interp" then
    self:use("__nel_ts")
    self:w("(")
    for i, p in ipairs(e.parts) do
      if i > 1 then self:w(" .. ") end
      if p.kind == "str" then
        self:w(quote(p.value))
      else
        self:w("__nel_ts(")
        self:expr(p.expr)
        self:w(")")
      end
    end
    self:w(")")
  elseif tag == "Func" then
    self:w("function")
    self:funcbody(e, false)
  elseif tag == "Table" then
    self:w("{")
    self.out.indent = self.out.indent + 1
    for i, f in ipairs(e.fields) do
      self:separate(i, f.line)
      if f.kind == "pos" then
        self:expr(f.value)
      elseif f.kind == "named" then
        if is_lua_ident(f.name) then
          self:w(f.name .. " = ")
        else
          self:w("[" .. quote(f.name) .. "] = ")
        end
        self:expr(f.value)
      else
        self:w("[")
        self:expr(f.key)
        self:w("] = ")
        self:expr(f.value)
      end
    end
    self.out.indent = self.out.indent - 1
    self:sync(e.end_line)
    self:w("}")
  elseif tag == "Name" then
    self:w(e.name)
  elseif tag == "Index" then
    self:prefix(e.obj)
    if e.dot and is_lua_ident(e.key.value) then
      self:w("." .. e.key.value)
    else
      self:w("[")
      self:expr(e.key)
      self:w("]")
    end
  elseif tag == "Call" then
    self:prefix(e.fn)
    self:args(e.args)
  elseif tag == "MethodCall" then
    self:prefix(e.obj)
    self:w(":" .. e.name)
    self:args(e.args)
  elseif tag == "Builtin" then
    if e.name == "println" then
      self:w("print")
    elseif e.name == "read" then
      self:use("__nel_read")
      self:w("__nel_read")
    end
    self:args(e.args)
  elseif tag == "Paren" then
    self:w("(")
    self:expr(e.e)
    self:w(")")
  elseif tag == "Binop" then
    self:expr(e.l)
    self:w(" " .. (LUAOP[e.op] or e.op) .. " ")
    self:expr(e.r)
  elseif tag == "Unop" then
    if e.op == "not" then
      self:w("not ")
    elseif e.op == "-" and e.e.tag == "Unop" and e.e.op == "-" then
      self:w("- ") -- `--` would start a Lua comment
    else
      self:w(e.op)
    end
    self:expr(e.e)
  else
    error("codegen: unknown expression " .. tostring(tag))
  end
end

-- opts.lua: "5.1" for Lua 5.1 output (no goto), anything else for 5.2+
function M.generate(chunk, opts)
  opts = opts or {}
  local g = setmetatable({
    out = new_out(), used = {}, label_n = 0,
    lua51 = opts.lua == "5.1",
  }, G)
  g:block(chunk.body)
  local lines = g.out:finish()
  local pre = {}
  for _, name in ipairs(PRELUDE_ORDER) do
    if g.used[name] then pre[#pre + 1] = PRELUDE[name] end
  end
  if #pre > 0 then
    local first = lines[1] or ""
    lines[1] = table.concat(pre, " ") .. (first ~= "" and (" " .. first) or "")
  end
  lines[#lines + 1] = "-- compiled from " .. (chunk.file or "?") .. " by NeL"
  return table.concat(lines, "\n") .. "\n"
end

return M
