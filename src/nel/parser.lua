-- Parser: turns tokens into a tree of statements and expressions.

local diag = require("nel.diag")

local M = {}

-- Lua keywords that NeL does not use. They can't be names, because the
-- generated Lua would break, and people usually type them out of habit.
local LUA_HINTS = {
  ["local"] = "variables are local by default in NeL, create one with `name := value`",
  ["function"] = "functions are declared with `fnc`",
  ["return"] = "NeL returns with `retrn`",
  ["end"] = "NeL closes blocks with `}`",
  ["then"] = "write `if condition { ... }`",
  ["do"] = "write `while condition { ... }`, a bare block is just `{ ... }`",
  ["elseif"] = "write `else if`",
  ["until"] = "NeL has no repeat-until, use `while`",
  ["goto"] = "NeL has no goto, use `continue` or `break`",
}
M.LUA_HINTS = LUA_HINTS

M.BUILTINS = { println = true, read = true }

local BINPRI = {
  ["or"] = { 1, 1 }, ["and"] = { 2, 2 },
  ["="] = { 3, 3 }, ["!="] = { 3, 3 }, ["<"] = { 3, 3 }, [">"] = { 3, 3 },
  ["<="] = { 3, 3 }, [">="] = { 3, 3 },
  [".."] = { 9, 8 },
  ["+"] = { 10, 10 }, ["-"] = { 10, 10 },
  ["*"] = { 11, 11 }, ["/"] = { 11, 11 }, ["%"] = { 11, 11 },
  ["^"] = { 14, 13 },
}
local UNARY_PRI = 12

local function describe(t)
  if t.t == "eof" then return "the end of the file" end
  if t.t == "str" or t.t == "istr" then return "a string" end
  if t.t == "num" then return "the number `" .. t.v .. "`" end
  if t.t == "type" then return "the type `" .. t.v .. "?`" end
  return "`" .. t.v .. "`"
end

local P = {}
P.__index = P

local function new_parser(tokens, file)
  return setmetatable({
    toks = tokens, i = 1, file = file,
    loop = 0,        -- loops around the current point (inside this function)
    fdepth = 0,      -- functions around the current point
    bdepth = 0,      -- blocks around the current point
    in_share = false,
  }, P)
end

function P:peek(k) return self.toks[self.i + (k or 0)] or self.toks[#self.toks] end
function P:next()
  local t = self.toks[self.i]
  if self.i < #self.toks then self.i = self.i + 1 end
  return t
end
function P:isop(v) local t = self:peek() return t.t == "op" and t.v == v end
function P:iskw(v) local t = self:peek() return t.t == "kw" and t.v == v end

function P:err(tok, msg, hint, len)
  diag.raise({ msg = msg, file = self.file, line = tok.line, col = tok.col, len = len or tok.len, hint = hint })
end

function P:expect_op(v, where)
  if not self:isop(v) then
    self:err(self:peek(), "expected `" .. v .. "`" .. (where and (" " .. where) or "") .. ", found " .. describe(self:peek()))
  end
  return self:next()
end

function P:name_node()
  local t = self:peek()
  if t.t == "name" then
    if LUA_HINTS[t.v] then
      self:err(t, "`" .. t.v .. "` is a Lua keyword, it can't be used as a name in NeL", LUA_HINTS[t.v])
    end
    if t.v:sub(1, 6) == "__nel_" then
      self:err(t, "names starting with `__nel_` are reserved for the compiler")
    end
    self:next()
    return { tag = "Name", name = t.v, line = t.line, col = t.col, tok = t }
  end
  if t.t == "kw" then self:err(t, "`" .. t.v .. "` is a keyword, it can't be used as a name") end
  if t.t == "type" then
    self:err(t, "unexpected type " .. describe(t), "types go right before parameter names: `fnc f (num? x)`")
  end
  self:err(t, "expected a name, found " .. describe(t))
end

-- names after `.` and `:` may be anything word-like, even keywords
function P:field_name()
  local t = self:peek()
  if t.t == "name" or t.t == "kw" then
    self:next()
    return { name = t.v, tok = t }
  end
  self:err(t, "expected a field name, found " .. describe(t))
end

---------------------------------------------------------------- blocks

function P:block(open)
  local stmts = {}
  self.bdepth = self.bdepth + 1
  while not self:isop("}") do
    if self:peek().t == "eof" then
      self:err(open, "this `{` is never closed", "add a `}`")
    end
    local s = self:statement()
    if s then stmts[#stmts + 1] = s end
  end
  self.bdepth = self.bdepth - 1
  local close = self:next()
  stmts.line = open.line
  stmts.end_line = close.line
  return stmts
end

function P:open_block(where)
  local t = self:peek()
  if not self:isop("{") then
    if t.t == "name" and (t.v == "then" or t.v == "do") then
      self:err(t, "expected `{` " .. where .. ", found `" .. t.v .. "`", "NeL uses braces, write `{` instead of `" .. t.v .. "`")
    end
    self:err(t, "expected `{` " .. where .. ", found " .. describe(t))
  end
  return self:block(self:next())
end

function P:loop_block(where)
  local saved = self.loop
  self.loop = self.loop + 1
  local b = self:open_block(where)
  self.loop = saved
  return b
end

function P:chunk()
  local stmts = {}
  while self:peek().t ~= "eof" do
    local t = self:peek()
    if t.t == "op" and t.v == "}" then self:err(t, "unexpected `}`", "there is no `{` for it to close") end
    local s = self:statement()
    if s then stmts[#stmts + 1] = s end
  end
  stmts.line = 1
  stmts.end_line = self:peek().line
  return stmts
end

---------------------------------------------------------------- statements

function P:statement()
  local t = self:peek()
  if t.t == "op" then
    if t.v == ";" then self:next() return nil end
    if t.v == "{" then
      local b = self:block(self:next())
      return { tag = "Do", body = b, line = t.line }
    end
  elseif t.t == "kw" then
    local v = t.v
    if v == "fnc" then return self:func_decl(nil) end
    if v == "gbl" then return self:gbl_stmt() end
    if v == "if" then return self:if_stmt() end
    if v == "while" then
      self:next()
      local cond = self:cond_expr()
      return { tag = "While", cond = cond, body = self:loop_block("after the `while` condition"), line = t.line }
    end
    if v == "for" then return self:for_stmt() end
    if v == "repeat" then return self:repeat_stmt() end
    if v == "continue" or v == "break" then
      self:next()
      if self.loop == 0 and not self.in_share then
        self:err(t, "`" .. v .. "` outside of a loop")
      end
      return { tag = v == "continue" and "Continue" or "Break", line = t.line, col = t.col, tok = t }
    end
    if v == "retrn" then return self:retrn_stmt() end
    if v == "share" then return self:share_stmt() end
    if v == "borrow" then return self:borrow_stmt() end
    if v == "else" then self:err(t, "`else` without an `if` before it") end
  elseif t.t == "name" and LUA_HINTS[t.v] then
    self:err(t, "`" .. t.v .. "` is Lua, not NeL", LUA_HINTS[t.v])
  end
  return self:expr_stmt()
end

function P:expr_stmt()
  local start = self:peek()
  if start.t ~= "name" and not (start.t == "op" and start.v == "(") then
    self:err(start, "expected a statement, found " .. describe(start))
  end
  local e = self:suffixedexp()
  if self:isop(",") or self:isop(":=") or self:isop("=:") then
    local targets = { e }
    while self:isop(",") do
      self:next()
      targets[#targets + 1] = self:suffixedexp()
    end
    local op = self:peek()
    if op.t == "op" and op.v == ":=" then
      self:next()
      for _, tg in ipairs(targets) do
        if tg.tag ~= "Name" then
          self:err(op, "`:=` creates variables, it can't change a field",
            "change fields with `=:`, for example `player.hp =: 50`")
        end
      end
      return { tag = "Local", names = targets, exprs = self:exprlist(), line = start.line, col = start.col, op = op }
    elseif op.t == "op" and op.v == "=:" then
      self:next()
      for _, tg in ipairs(targets) do
        if tg.tag ~= "Name" and tg.tag ~= "Index" then
          self:err(op, "only variables and fields can be changed with `=:`")
        end
      end
      return { tag = "Assign", targets = targets, exprs = self:exprlist(), line = start.line, col = start.col, op = op }
    elseif op.t == "op" and op.v == "=" then
      self:err(op, "`=` compares values in NeL, it doesn't assign",
        "use `:=` to create variables or `=:` to change them")
    else
      self:err(op, "expected `:=` or `=:` after the list of names, found " .. describe(op))
    end
  end
  local nt = self:peek()
  if nt.t == "op" and nt.v == "=" then
    local hint
    if e.tag == "Name" then
      hint = "write `" .. e.name .. " := ...` to create a variable or `" .. e.name .. " =: ...` to change it"
    else
      hint = "change fields with `=:`"
    end
    self:err(nt, "`=` compares values in NeL, it doesn't assign", hint)
  end
  if e.tag == "Call" or e.tag == "MethodCall" or e.tag == "Builtin" then
    return { tag = "CallStat", call = e, line = start.line }
  end
  if (nt.t == "str" or nt.t == "istr") and not nt.nl then
    self:err(nt, "calls need parentheses in NeL", "write `f(\"...\")` instead of `f \"...\"`")
  end
  self:err(start, "this does nothing on its own", "only calls, assignments and declarations can stand alone")
end

function P:gbl_stmt()
  local g = self:next()
  if self:iskw("fnc") then return self:func_decl(g) end
  local names = { self:name_node() }
  while self:isop(",") do
    self:next()
    names[#names + 1] = self:name_node()
  end
  if self:isop(":=") then
    self:next()
    return { tag = "Global", names = names, exprs = self:exprlist(), line = g.line, col = g.col }
  end
  if self:isop("=:") then
    self:err(self:peek(), "`gbl` creates globals with `:=`", "to change a global, just write `name =: value`")
  end
  return { tag = "Global", names = names, line = g.line, col = g.col }
end

function P:func_decl(gtok)
  local ftok = self:next()
  local nt = self:peek()
  if nt.t == "type" then
    self:err(nt, "functions don't declare a return type in NeL", "remove `" .. nt.v .. "?`")
  end
  if nt.t == "op" and nt.v == "(" then
    self:err(nt, "a function without a name does nothing here", "give it a name: `fnc name (...) { }`")
  end
  local path = { self:name_node() }
  local is_method = false
  while self:isop(".") do
    self:next()
    path[#path + 1] = self:field_name()
  end
  if self:isop(":") then
    self:next()
    path[#path + 1] = self:field_name()
    is_method = true
  end
  if gtok and #path > 1 then
    self:err(gtok, "`gbl` only works with plain function names", "a function in a table is already reachable through the table, drop the `gbl`")
  end
  local func = self:func_body(ftok, is_method)
  local kind = (#path > 1) and "field" or (gtok and "global" or "local")
  local first = gtok or ftok
  return { tag = "FuncDecl", kind = kind, path = path, func = func, is_method = is_method, line = first.line, col = first.col }
end

function P:params(allow_vararg)
  local params = {}
  local vararg = false
  local seen = {}
  self:expect_op("(", "to start the parameter list")
  if not self:isop(")") then
    while true do
      local t = self:peek()
      if t.t == "op" and t.v == "..." then
        if not allow_vararg then self:err(t, "`...` is not allowed here") end
        self:next()
        vararg = true
        break
      end
      local ty
      if t.t == "type" then
        self:next()
        ty = t.v
      end
      local n = self:name_node()
      if seen[n.name] then self:err(n.tok, "parameter `" .. n.name .. "` appears twice") end
      seen[n.name] = true
      params[#params + 1] = { name = n.name, type = ty, tok = n.tok }
      if not self:isop(",") then break end
      self:next()
    end
  end
  self:expect_op(")", "to close the parameter list")
  return params, vararg
end

function P:func_body(ftok, is_method)
  local params, vararg = self:params(true)
  local saved_loop, saved_share = self.loop, self.in_share
  self.loop, self.in_share = 0, false
  self.fdepth = self.fdepth + 1
  local body = self:open_block("to start the function body")
  self.fdepth = self.fdepth - 1
  self.loop, self.in_share = saved_loop, saved_share
  return { tag = "Func", params = params, vararg = vararg, body = body, is_method = is_method, line = ftok.line, col = ftok.col }
end

function P:cond_expr()
  local e = self:expr()
  local t = self:peek()
  if t.t == "op" and (t.v == ":=" or t.v == "=:") then
    self:err(t, "`" .. t.v .. "` can't be used in a condition", "to compare, use `=`")
  end
  return e
end

function P:if_stmt()
  local t = self:next()
  local node = { tag = "If", conds = {}, blocks = {}, line = t.line }
  node.conds[1] = self:cond_expr()
  node.blocks[1] = self:open_block("after the `if` condition")
  while self:iskw("else") do
    local et = self:next()
    if self:iskw("if") then
      self:next()
      node.conds[#node.conds + 1] = self:cond_expr()
      local b = self:open_block("after the `else if` condition")
      b.else_line = et.line
      node.blocks[#node.blocks + 1] = b
    else
      node.else_block = self:open_block("after `else`")
      node.else_line = et.line
      break
    end
  end
  return node
end

function P:for_stmt()
  local t = self:next()
  local first = self:name_node()
  if self:isop(":=") then
    self:next()
    local start = self:expr()
    local to = self:peek()
    if not (to.t == "name" and to.v == "to") then
      if to.t == "op" and to.v == "," then
        self:err(to, "NeL counts with `to`, not with commas", "write `for " .. first.name .. " := 1 to 10 { }`")
      end
      self:err(to, "expected `to` in the counting loop, found " .. describe(to))
    end
    self:next()
    local stop = self:expr()
    local step
    local st = self:peek()
    if st.t == "name" and st.v == "step" then
      self:next()
      step = self:expr()
      local lit = step
      if lit.tag == "Unop" and lit.op == "-" then lit = lit.e end
      if lit.tag == "Number" and tonumber(lit.text) == 0 then
        self:err(st, "`step 0` would loop forever")
      end
    end
    local body = self:loop_block("after the loop header")
    return { tag = "ForNum", var = first, start = start, stop = stop, step = step, body = body, line = t.line }
  end
  local names = { first }
  while self:isop(",") do
    self:next()
    names[#names + 1] = self:name_node()
  end
  if not self:iskw("in") then
    local bad = self:peek()
    if bad.t == "op" and bad.v == "=" then
      self:err(bad, "loops in NeL use `:=`", "write `for i := 1 to 10 { }`")
    end
    self:err(bad, "expected `in` or `:=` after the loop variable, found " .. describe(bad))
  end
  self:next()
  local exprs = self:exprlist()
  local body = self:loop_block("after the loop header")
  return { tag = "ForIn", names = names, exprs = exprs, body = body, line = t.line }
end

function P:repeat_stmt()
  local t = self:next()
  if self:isop("{") then
    self:err(self:peek(), "`repeat` needs a count, like `repeat 3 { }`", "NeL has no repeat-until, use `while`")
  end
  local count = self:expr()
  local body = self:loop_block("after the repeat count")
  return { tag = "Repeat", count = count, body = body, line = t.line }
end

function P:retrn_stmt()
  local t = self:next()
  local exprs = {}
  local nt = self:peek()
  local ends = nt.t == "eof" or (nt.t == "op" and (nt.v == "}" or nt.v == ";"))
  if not nt.nl and not ends then exprs = self:exprlist() end
  return { tag = "Return", exprs = exprs, line = t.line, col = t.col }
end

function P:share_stmt()
  local t = self:next()
  if self.bdepth > 0 or self.fdepth > 0 then
    self:err(t, "`share` can only be used at the top level of a file")
  end
  local n = self:name_node()
  local params = {}
  if self:isop("(") then params = self:params(false) end
  local saved = self.in_share
  self.in_share = true
  local body = self:open_block("to start the shared code")
  self.in_share = saved
  return { tag = "Share", name = n.name, params = params, body = body, line = t.line, col = t.col, tok = n.tok }
end

function P:borrow_stmt()
  local t = self:next()
  local a = self:name_node()
  local file, name = nil, a
  if self:isop(".") then
    self:next()
    file = a
    name = self:name_node()
  end
  local args = {}
  if self:isop("(") and not self:peek().nl then args = self:call_args() end
  return {
    tag = "Borrow", file = file and file.name, file_tok = file and file.tok,
    name = name.name, tok = name.tok, args = args, line = t.line, col = t.col,
  }
end

---------------------------------------------------------------- expressions

function P:exprlist()
  local list = { self:expr() }
  while self:isop(",") do
    self:next()
    list[#list + 1] = self:expr()
  end
  return list
end

function P:binop_of(t)
  if t.t == "op" and BINPRI[t.v] then return t.v end
  if t.t == "kw" and (t.v == "and" or t.v == "or") then return t.v end
end

function P:subexpr(limit)
  local t = self:peek()
  local left
  if (t.t == "kw" and t.v == "not") or (t.t == "op" and (t.v == "-" or t.v == "#")) then
    self:next()
    left = { tag = "Unop", op = t.v, e = self:subexpr(UNARY_PRI), line = t.line, col = t.col }
  else
    left = self:simpleexp()
  end
  while true do
    local ot = self:peek()
    local op = self:binop_of(ot)
    if not op or BINPRI[op][1] <= limit then break end
    self:next()
    local right = self:subexpr(BINPRI[op][2])
    left = { tag = "Binop", op = op, l = left, r = right, line = ot.line, col = ot.col, tok = ot }
  end
  return left
end

function P:expr() return self:subexpr(0) end

function P:interp(t)
  local parts = {}
  for _, part in ipairs(t.v) do
    if part.kind == "str" then
      parts[#parts + 1] = part
    else
      local sub = new_parser(part.tokens, self.file)
      local e = sub:expr()
      local rest = sub:peek()
      if rest.t ~= "eof" then
        sub:err(rest, "unexpected " .. describe(rest) .. " inside `{...}` in a string",
          "only one expression fits between the braces; write `\\{` for a literal brace")
      end
      parts[#parts + 1] = { kind = "expr", expr = e }
    end
  end
  return { tag = "Interp", parts = parts, line = t.line, col = t.col }
end

function P:simpleexp()
  local t = self:peek()
  if t.t == "num" then
    self:next()
    return { tag = "Number", text = t.v, line = t.line, col = t.col }
  elseif t.t == "str" then
    self:next()
    return { tag = "String", value = t.v, line = t.line, col = t.col }
  elseif t.t == "istr" then
    self:next()
    return self:interp(t)
  elseif t.t == "kw" then
    if t.v == "nil" then self:next() return { tag = "Nil", line = t.line, col = t.col } end
    if t.v == "true" then self:next() return { tag = "True", line = t.line, col = t.col } end
    if t.v == "false" then self:next() return { tag = "False", line = t.line, col = t.col } end
    if t.v == "fnc" then
      self:next()
      if self:peek().t == "type" then
        self:err(self:peek(), "functions don't declare a return type in NeL")
      end
      if self:peek().t == "name" then
        self:err(self:peek(), "a function used as a value can't have a name", "write `fnc (...) { }`, or declare it with `fnc name (...) { }` on its own line")
      end
      return self:func_body(t, false)
    end
  elseif t.t == "op" then
    if t.v == "..." then self:next() return { tag = "Vararg", line = t.line, col = t.col } end
    if t.v == "{" then return self:table_cons() end
  end
  return self:suffixedexp()
end

function P:primaryexp()
  local t = self:peek()
  if t.t == "name" then
    local n = self:name_node()
    if self:isop("::") then
      self:next()
      if not M.BUILTINS[n.name] then
        self:err(t, "unknown built-in `" .. n.name .. "::`", "the built-ins are println:: and read::", #n.name + 2)
      end
      if not self:isop("(") then
        self:err(self:peek(), "expected `(` after `" .. n.name .. "::`")
      end
      return { tag = "Builtin", name = n.name, args = self:call_args(), line = t.line, col = t.col }
    end
    return n
  end
  if t.t == "op" and t.v == "(" then
    self:next()
    local e = self:expr()
    self:expect_op(")", "to close the parenthesis")
    return { tag = "Paren", e = e, line = t.line, col = t.col }
  end
  if t.t == "type" then
    self:err(t, "unexpected type " .. describe(t), "types are only written before function parameters")
  end
  self:err(t, "expected an expression, found " .. describe(t))
end

local LUA_KEYWORDS = {}
for w in ([[and break do else elseif end false for function goto if in local
            nil not or repeat return then true until while]]):gmatch("%S+") do
  LUA_KEYWORDS[w] = true
end
M.LUA_KEYWORDS = LUA_KEYWORDS

function P:suffixedexp()
  local e = self:primaryexp()
  while true do
    local t = self:peek()
    if t.t ~= "op" then break end
    if t.v == "." then
      self:next()
      local f = self:field_name()
      e = { tag = "Index", obj = e, key = { tag = "String", value = f.name, line = f.tok.line, col = f.tok.col }, dot = true, line = t.line, col = t.col }
    elseif t.v == "[" then
      self:next()
      local k = self:expr()
      self:expect_op("]", "to close the index")
      e = { tag = "Index", obj = e, key = k, line = t.line, col = t.col }
    elseif t.v == ":" then
      self:next()
      local nt = self:peek()
      if nt.t ~= "name" and nt.t ~= "kw" then
        self:err(t, "expected a method name after `:`", "fields in tables are set with `:=`, for example `{ hp := 100 }`")
      end
      local m = self:field_name()
      if LUA_KEYWORDS[m.name] then
        self:err(m.tok, "a method can't be named `" .. m.name .. "`, it's a Lua keyword")
      end
      if not self:isop("(") then
        self:err(self:peek(), "expected `(` to call the method `" .. m.name .. "`")
      end
      e = { tag = "MethodCall", obj = e, name = m.name, args = self:call_args(), line = t.line, col = t.col }
    elseif t.v == "(" then
      if t.nl then break end -- `(` at the start of a line begins a new statement
      e = { tag = "Call", fn = e, args = self:call_args(), line = t.line, col = t.col }
    else
      break
    end
  end
  return e
end

function P:call_args()
  local open = self:next()
  local args = {}
  if not self:isop(")") then
    args = self:exprlist()
  end
  if not self:isop(")") then
    self:err(self:peek(), "expected `,` or `)` in the call, found " .. describe(self:peek()))
  end
  self:next()
  args.line = open.line
  return args
end

function P:table_cons()
  local open = self:next()
  local fields = {}
  while not self:isop("}") do
    local t = self:peek()
    if t.t == "eof" then self:err(open, "this table is never closed", "add a `}`") end
    if t.t == "op" and t.v == "[" then
      self:next()
      local k = self:expr()
      self:expect_op("]", "to close the key")
      if self:isop("=") then
        self:err(self:peek(), "fields are set with `:=` in NeL", "write `[key] := value`")
      end
      self:expect_op(":=", "after the key")
      fields[#fields + 1] = { kind = "keyed", key = k, value = self:expr(), line = t.line }
    elseif (t.t == "name" or t.t == "kw") and self:peek(1).t == "op" and self:peek(1).v == ":=" then
      self:next()
      self:next()
      fields[#fields + 1] = { kind = "named", name = t.v, value = self:expr(), line = t.line }
    else
      local v = self:expr()
      if v.tag == "Binop" and v.op == "=" and v.l.tag == "Name" then
        self:err(v.tok, "`=` compares values, it doesn't set a field",
          "write `" .. v.l.name .. " := ...` to set a field, or put the comparison in parentheses to store its result")
      end
      fields[#fields + 1] = { kind = "pos", value = v, line = t.line }
    end
    if self:isop(",") or self:isop(";") then
      self:next()
    elseif not self:isop("}") then
      self:err(self:peek(), "expected `,` or `}` in the table, found " .. describe(self:peek()))
    end
  end
  local close = self:next()
  return { tag = "Table", fields = fields, line = open.line, col = open.col, end_line = close.line }
end

function M.parse(tokens, file)
  local p = new_parser(tokens, file)
  return { tag = "Chunk", body = p:chunk(), file = file }
end

return M
