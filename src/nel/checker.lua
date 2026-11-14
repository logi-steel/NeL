-- Checker: catches mistakes before any Lua is generated.
--
--  * `:=` on a name that already exists in the same block
--  * `=:` on a name that doesn't exist (with a "did you mean" hint)
--  * changing a loop variable
--  * types: a variable keeps the type of its first value, typed
--    parameters must get a value of that type
--  * continue/break from shared code pasted outside of a loop
--
-- The checker only complains when it knows for sure. Values that come
-- from Lua code (library calls, fields of tables) have an unknown type.

local diag = require("nel.diag")
local expand = require("nel.expand")

local M = {}

local TYPE_NAME = { string = "string?", num = "num?", bool = "bool?", table = "table?", fnc = "fnc?", ["nil"] = "nil" }

local function tname(t) return TYPE_NAME[t] or (t .. "?") end

local LUA_GLOBALS = {}
for w in ([[_G _VERSION _ENV arg assert collectgarbage dofile error getmetatable ipairs
  load loadfile loadstring next pairs pcall print rawequal rawget rawlen rawset
  require select setmetatable tonumber tostring type xpcall unpack setfenv getfenv
  module coroutine debug io math os package string table utf8 bit bit32 jit love]]):gmatch("%S+") do
  LUA_GLOBALS[w] = true
end

local C = {}
C.__index = C

---------------------------------------------------------------- scopes

local function new_scope(parent, fn)
  return { parent = parent, names = {}, fn = fn or (parent and parent.fn) }
end

function C:lookup(scope, name)
  local s = scope
  while s do
    local info = s.names[name]
    if info then return info, s end
    s = s.parent
  end
end

function C:visible_names(scope)
  local list, seen = {}, {}
  local s = scope
  while s do
    for n in pairs(s.names) do
      if not seen[n] then
        seen[n] = true
        list[#list + 1] = n
      end
    end
    s = s.parent
  end
  table.sort(list)
  return list
end

---------------------------------------------------------------- reporting

function C:report(severity, node, msg, hint, len)
  local notes = {}
  for i = #self.borrows, 1, -1 do
    local b = self.borrows[i]
    notes[#notes + 1] = {
      msg = "this code comes from `share " .. b.share_name .. "`, borrowed here",
      file = b.borrow_file, line = b.borrow_line, col = b.borrow_col, len = b.borrow_len,
    }
  end
  local d = diag.make({
    severity = severity, msg = msg, hint = hint, file = self.file,
    line = node.line, col = node.col, len = len or 1, notes = notes,
  })
  if severity == "error" then
    self.errors[#self.errors + 1] = d
  else
    self.warnings[#self.warnings + 1] = d
  end
end

function C:error(node, msg, hint, len) self:report("error", node, msg, hint, len) end
function C:warn(node, msg, hint, len) self:report("warning", node, msg, hint, len) end

---------------------------------------------------------------- declarations

function C:declare(scope, name_node, info)
  local name = name_node.name
  local old = scope.names[name]
  if old then
    local what = old.kind == "fnc" and "a function" or (old.kind == "param" and "a parameter" or (old.kind == "global" and "a global" or "a variable"))
    local hint = "change it with `" .. name .. " =: ...`, or pick another name"
    self:error(name_node, "`" .. name .. "` already exists in this block (as " .. what .. ", line " .. tostring(old.line) .. ")", hint, #name)
    return old
  end
  info.line = info.line or name_node.line
  scope.names[name] = info
  return info
end

local function sig_of(func)
  return { params = func.params, vararg = func.vararg }
end

---------------------------------------------------------------- expressions

local OPEN_ENDED = { Call = true, MethodCall = true, Vararg = true, Builtin = true }

function C:exprs(list, scope)
  local types = {}
  for i, e in ipairs(list) do types[i] = self:expr(e, scope) end
  return types
end

function C:check_args(sig, args, types, call, fname)
  local n = #args
  local open = n > 0 and OPEN_ENDED[args[n].tag]
  local params = sig.params
  if not sig.vararg and n > #params then
    self:error(args[#params + 1] or call, "`" .. fname .. "` takes " .. #params .. " argument" .. (#params == 1 and "" or "s") .. ", but " .. n .. " were given")
  end
  for i, p in ipairs(params) do
    if p.type then
      if i > n then
        if not open then
          self:error(call, "missing argument `" .. p.name .. "` (" .. tname(p.type) .. ") in the call to `" .. fname .. "`",
            "parameters with a type must always be given; leave the type out to make it optional", call.len)
        end
        break
      end
      local t = types[i]
      if not (i == n and open) and t and p.type ~= "any" and t ~= p.type then
        self:error(args[i], "argument `" .. p.name .. "` of `" .. fname .. "` must be " .. tname(p.type) .. ", but this is " .. tname(t))
      end
    end
  end
end

function C:expr(e, scope)
  local tag = e.tag
  if tag == "Number" then return "num" end
  if tag == "String" then return "string" end
  if tag == "True" or tag == "False" then return "bool" end
  if tag == "Nil" then return "nil" end
  if tag == "Vararg" then return nil end
  if tag == "Interp" then
    for _, p in ipairs(e.parts) do
      if p.kind == "expr" then self:expr(p.expr, scope) end
    end
    return "string"
  end
  if tag == "Name" then
    local info = self:lookup(scope, e.name)
    if info then return info.type end
    if not LUA_GLOBALS[e.name] then
      local near = expand.closest(e.name, self:visible_names(scope))
      if near then
        self:warn(e, "`" .. e.name .. "` isn't declared here, so it's read as a global (probably nil)",
          "did you mean `" .. near .. "`?", #e.name)
      end
    end
    return nil
  end
  if tag == "Index" then
    self:expr(e.obj, scope)
    self:expr(e.key, scope)
    return nil
  end
  if tag == "Call" then
    self:expr(e.fn, scope)
    local types = self:exprs(e.args, scope)
    if e.fn.tag == "Name" then
      local info = self:lookup(scope, e.fn.name)
      if info and info.sig then
        self:check_args(info.sig, e.args, types, { line = e.fn.line, col = e.fn.col, len = #e.fn.name }, e.fn.name)
      end
    end
    return nil
  end
  if tag == "MethodCall" then
    self:expr(e.obj, scope)
    self:exprs(e.args, scope)
    return nil
  end
  if tag == "Builtin" then
    self:exprs(e.args, scope)
    return nil
  end
  if tag == "Paren" then return self:expr(e.e, scope) end
  if tag == "Func" then
    self:func(e, scope, false)
    return "fnc"
  end
  if tag == "Table" then
    for _, f in ipairs(e.fields) do
      if f.key then self:expr(f.key, scope) end
      self:expr(f.value, scope)
    end
    return "table"
  end
  if tag == "Unop" then
    self:expr(e.e, scope)
    if e.op == "not" then return "bool" end
    return "num"
  end
  if tag == "Binop" then
    local lt = self:expr(e.l, scope)
    local rt = self:expr(e.r, scope)
    local op = e.op
    if op == ".." then return "string" end
    if op == "and" or op == "or" then
      if lt and lt == rt then return lt end
      return nil
    end
    if op == "=" or op == "!=" or op == "<" or op == ">" or op == "<=" or op == ">=" then return "bool" end
    return "num"
  end
  error("checker: unknown expression " .. tostring(tag))
end

---------------------------------------------------------------- statements

function C:func(f, scope, is_method)
  local fs = new_scope(scope, { loops = 0 })
  if is_method then fs.names.self = { kind = "param", line = f.line } end
  for _, p in ipairs(f.params) do
    fs.names[p.name] = { kind = "param", type = (p.type ~= "any") and p.type or nil, line = p.tok.line }
  end
  self:block(f.body, fs)
end

-- a new block: local functions are visible in all of it
function C:block(stmts, scope)
  for _, s in ipairs(stmts) do
    if s.tag == "FuncDecl" and s.kind == "local" then
      self:declare(scope, s.path[1], { kind = "fnc", type = "fnc", sig = sig_of(s.func), line = s.line })
    end
  end
  for _, s in ipairs(stmts) do self:stmt(s, scope) end
end

function C:loop_body(stmts, scope, vars)
  local inner = new_scope(scope)
  inner.fn.loops = inner.fn.loops + 1
  for _, v in ipairs(vars or {}) do
    self:declare(inner, v.node, { kind = "loop", type = v.type })
  end
  self:block(stmts, inner)
  inner.fn.loops = inner.fn.loops - 1
end

function C:check_assign_type(target, info, t)
  if info.type and t and t ~= "nil" and t ~= info.type then
    self:error(target, "`" .. target.name .. "` holds " .. tname(info.type) .. ", it can't take " .. tname(t),
      "use a new variable for the new value, or convert it with tostring() or tonumber()", #target.name)
  end
end

function C:stmt(s, scope)
  local tag = s.tag
  if tag == "Local" then
    local types = self:exprs(s.exprs, scope)
    local seen = {}
    for i, n in ipairs(s.names) do
      if seen[n.name] then
        self:error(n, "`" .. n.name .. "` appears twice in the same `:=`", nil, #n.name)
      else
        seen[n.name] = true
        local t = types[i]
        if t == "nil" then t = nil end
        if i == #s.exprs and i < #s.names and OPEN_ENDED[s.exprs[i].tag] then t = nil end
        self:declare(scope, n, { kind = "local", type = t })
      end
    end
  elseif tag == "Global" then
    local types = s.exprs and self:exprs(s.exprs, scope) or {}
    for i, n in ipairs(s.names) do
      local info = self:lookup(scope, n.name)
      if info and info.kind ~= "global" then
        self:error(n, "the global `" .. n.name .. "` would be hidden by the local `" .. n.name .. "` (line " .. tostring(info.line) .. ")",
          "rename one of them", #n.name)
      else
        local t = types[i]
        if t == "nil" then t = nil end
        self:declare(scope, n, { kind = "global", type = t })
      end
    end
  elseif tag == "Assign" then
    local types = self:exprs(s.exprs, scope)
    for i, tg in ipairs(s.targets) do
      if tg.tag == "Name" then
        local info = self:lookup(scope, tg.name)
        if not info then
          local near = expand.closest(tg.name, self:visible_names(scope))
          local hint
          if near then
            hint = "did you mean `" .. near .. "`? To create a new variable write `" .. tg.name .. " := ...`"
          elseif LUA_GLOBALS[tg.name] then
            hint = "`" .. tg.name .. "` is a Lua global; to change it, declare it first with `gbl " .. tg.name .. "`"
          else
            hint = "create it with `" .. tg.name .. " := ...`, or `gbl " .. tg.name .. "` if it's a global from another file"
          end
          self:error(tg, "`" .. tg.name .. "` doesn't exist, so `=:` has nothing to change", hint, #tg.name)
        elseif info.kind == "loop" then
          self:error(tg, "`" .. tg.name .. "` is a loop variable, it can't be changed", "copy it into a new variable first: `x := " .. tg.name .. "`", #tg.name)
        else
          self:check_assign_type(tg, info, types[i])
        end
      else
        self:expr(tg, scope)
      end
    end
  elseif tag == "CallStat" then
    self:expr(s.call, scope)
  elseif tag == "Do" then
    self:block(s.body, new_scope(scope))
  elseif tag == "If" then
    for i, cond in ipairs(s.conds) do
      self:expr(cond, scope)
      self:block(s.blocks[i], new_scope(scope))
    end
    if s.else_block then self:block(s.else_block, new_scope(scope)) end
  elseif tag == "While" then
    self:expr(s.cond, scope)
    self:loop_body(s.body, scope)
  elseif tag == "ForNum" then
    for _, part in ipairs({ s.start, s.stop, s.step }) do
      local t = self:expr(part, scope)
      if t and t ~= "num" then
        self:error(part, "loop bounds must be numbers, this is " .. tname(t))
      end
    end
    self:loop_body(s.body, scope, { { node = s.var, type = "num" } })
  elseif tag == "ForIn" then
    self:exprs(s.exprs, scope)
    local e = s.exprs[1]
    if #s.names == 1 and #s.exprs == 1 and e.tag == "Call" and e.fn.tag == "Name"
      and (e.fn.name == "pairs" or e.fn.name == "ipairs") and not self:lookup(scope, e.fn.name) then
      self:warn(s.names[1], "with one variable, `" .. e.fn.name .. "(...)` gives you the " .. (e.fn.name == "pairs" and "keys" or "indexes") .. ", not the values",
        "write `for v in t { }` for the values, or `for k, v in " .. e.fn.name .. "(t) { }`", #s.names[1].name)
    end
    local vars = {}
    for i, n in ipairs(s.names) do vars[i] = { node = n } end
    self:loop_body(s.body, scope, vars)
  elseif tag == "Repeat" then
    local t = self:expr(s.count, scope)
    if t and t ~= "num" then self:error(s.count, "`repeat` needs a number, this is " .. tname(t)) end
    self:loop_body(s.body, scope)
  elseif tag == "Continue" or tag == "Break" then
    if scope.fn.loops == 0 then
      self:error(s, "`" .. (tag == "Continue" and "continue" or "break") .. "` outside of a loop", nil, tag == "Continue" and 8 or 5)
    end
  elseif tag == "Return" then
    self:exprs(s.exprs, scope)
  elseif tag == "FuncDecl" then
    if s.kind == "global" then
      local n = s.path[1]
      local info = self:lookup(scope, n.name)
      if info and info.kind ~= "global" then
        self:error(n, "the global function `" .. n.name .. "` would be hidden by the local `" .. n.name .. "` (line " .. tostring(info.line) .. ")", "rename one of them", #n.name)
      else
        self:declare(scope, n, { kind = "global", type = "fnc", sig = sig_of(s.func) })
      end
    elseif s.kind == "field" then
      self:expr(s.path[1], scope)
    end
    self:func(s.func, scope, s.is_method)
  elseif tag == "Share" then
    -- checked where it is borrowed
  elseif tag == "Expanded" then
    local types = self:exprs(s.args, scope)
    self:check_args({ params = s.params }, s.args, types,
      { line = s.borrow_line, col = s.borrow_col, len = s.borrow_len }, s.share_name)
    local inner = new_scope(scope)
    for _, p in ipairs(s.params) do
      inner.names[p.name] = { kind = "param", type = (p.type ~= "any") and p.type or nil, line = p.tok.line }
    end
    local saved_file = self.file
    self.borrows[#self.borrows + 1] = s
    self.file = s.share_file
    self:block(s.body, inner)
    self.file = saved_file
    self.borrows[#self.borrows] = nil
  else
    error("checker: unknown statement " .. tostring(tag))
  end
end

-- returns the list of errors and the list of warnings
function M.check(tree, file)
  local c = setmetatable({ file = file, errors = {}, warnings = {}, borrows = {} }, C)
  local top = new_scope(nil, { loops = 0 })
  c:block(tree.body, top)
  return c.errors, c.warnings
end

return M
