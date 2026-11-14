-- Lexer: cuts NeL source text into tokens.
--
-- Token fields:
--   t    kind: "name" "kw" "type" "num" "str" "istr" "op" "eof"
--   v    value (text, or a list of parts for "istr")
--   line, col, len   position in the file (col and len in bytes)
--   nl   true when a line break comes right before this token

local diag = require("nel.diag")

local M = {}

local KEYWORDS = {}
for w in ([[fnc gbl retrn if else for in while repeat continue break
            and or not true false nil share borrow]]):gmatch("%S+") do
  KEYWORDS[w] = true
end
M.KEYWORDS = KEYWORDS

local TYPES = { string = true, num = true, bool = true, table = true, fnc = true, any = true }
M.TYPES = TYPES

local OPS2 = {
  [".."] = true, ["::"] = true, [":="] = true, ["=:"] = true,
  ["!="] = true, ["<="] = true, [">="] = true,
}
local OPS1 = {}
for c in ("+-*/%^#=<>(){}[];:,."):gmatch(".") do OPS1[c] = true end

-- characters and pairs that people type out of habit from other languages
local BAD2 = {
  ["=="] = { "`==` is not an operator in NeL", "compare with a single `=`" },
  ["~="] = { "`~=` is not an operator in NeL", "write `!=`" },
  ["&&"] = { "`&&` is not an operator in NeL", "write `and`" },
  ["||"] = { "`||` is not an operator in NeL", "write `or`" },
  ["+="] = { "`+=` is not an operator in NeL", "write `x =: x + 1`" },
  ["-="] = { "`-=` is not an operator in NeL", "write `x =: x - 1`" },
  ["*="] = { "`*=` is not an operator in NeL", "write `x =: x * 2`" },
  ["/="] = { "`/=` is not an operator in NeL", "write `x =: x / 2`" },
}
local BAD1 = {
  ["!"] = { "`!` on its own is not an operator in NeL", "write `not`" },
  ["?"] = { "unexpected `?`", "types are written like `num?`, with no space before the `?`" },
  ["$"] = { "unexpected `$`", "NeL has no `$`; put variables in strings like this: \"hp: {hp}\"" },
  ["~"] = { "unexpected `~`", nil },
  ["&"] = { "unexpected `&`", nil },
  ["|"] = { "unexpected `|`", nil },
}

-- UTF-8 encoding of a code point (no utf8 library in Lua 5.1)
local function utf8_char(cp)
  if cp < 0x80 then return string.char(cp) end
  if cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
  end
  if cp < 0x10000 then
    return string.char(0xE0 + math.floor(cp / 0x1000),
      0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
  end
  return string.char(0xF0 + math.floor(cp / 0x40000),
    0x80 + math.floor(cp / 0x1000) % 0x40,
    0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

local SIMPLE_ESC = {
  n = "\n", t = "\t", r = "\r", a = "\a", b = "\b", f = "\f", v = "\v",
  ["\\"] = "\\", ['"'] = '"', ["'"] = "'", ["{"] = "{", ["}"] = "}",
}

-- Scanners used to find where an interpolation `{...}` ends. They only
-- skip over text; real tokenizing happens later on the inner piece.
local skip_dq, skip_sq, skip_expr

skip_sq = function(src, p) -- p at opening ', returns position of closing '
  p = p + 1
  while p <= #src do
    local c = src:sub(p, p)
    if c == "\\" then p = p + 2
    elseif c == "'" then return p
    else p = p + 1 end
  end
  return nil
end

skip_dq = function(src, p) -- p at opening ", returns position of closing "
  p = p + 1
  while p <= #src do
    local c = src:sub(p, p)
    if c == "\\" then p = p + 2
    elseif c == '"' then return p
    elseif c == "{" then
      local q = skip_expr(src, p + 1)
      if not q then return nil end
      p = q + 1
    else p = p + 1 end
  end
  return nil
end

skip_expr = function(src, p) -- p right after {, returns position of matching }
  local depth = 1
  while p <= #src do
    local c = src:sub(p, p)
    if c == "{" then depth = depth + 1
    elseif c == "}" then
      depth = depth - 1
      if depth == 0 then return p end
    elseif c == '"' then
      p = skip_dq(src, p)
      if not p then return nil end
    elseif c == "'" then
      p = skip_sq(src, p)
      if not p then return nil end
    end
    p = p + 1
  end
  return nil
end

-- opts (used for the inside of `{...}` in strings):
--   line        line number of the first character
--   line_start  value that makes `pos - line_start + 1` the real column
function M.lex(src, file, opts)
  opts = opts or {}
  local pos = 1
  local line = opts.line or 1
  local line_start = opts.line_start or 1
  local tokens = {}
  local nl = false

  local function col_of(p) return p - line_start + 1 end

  local function fail(l, c, len, msg, hint)
    diag.raise({ msg = msg, file = file, line = l, col = c, len = len, hint = hint })
  end

  local function push(t, v, p, len)
    tokens[#tokens + 1] = { t = t, v = v, line = line, col = col_of(p), len = len, nl = nl }
    nl = false
  end

  local function count_lines(a, b)
    for p = a, b do
      if src:byte(p) == 10 then
        line = line + 1
        line_start = p + 1
        nl = true
      end
    end
  end

  local function read_escape(p, sl, sc)
    -- p at the backslash; returns decoded text and the next position
    local n = src:sub(p + 1, p + 1)
    if SIMPLE_ESC[n] then return SIMPLE_ESC[n], p + 2 end
    if n:match("%d") then
      local digits = src:match("^%d%d?%d?", p + 1)
      local v = tonumber(digits)
      if v > 255 then fail(line, col_of(p), #digits + 1, "escape `\\" .. digits .. "` is too large", "byte escapes go from \\0 to \\255") end
      return string.char(v), p + 1 + #digits
    end
    if n == "x" then
      local hex = src:match("^%x%x", p + 2)
      if not hex then fail(line, col_of(p), 2, "`\\x` needs exactly two hex digits", "for example \\x41") end
      return string.char(tonumber(hex, 16)), p + 4
    end
    if n == "u" then
      local hex = src:match("^{(%x+)}", p + 2)
      if not hex then fail(line, col_of(p), 2, "malformed `\\u` escape", "write it like \\u{1F600}") end
      local cp = tonumber(hex, 16)
      if cp > 0x10FFFF then fail(line, col_of(p), #hex + 4, "code point in `\\u` is too large") end
      return utf8_char(cp), p + 4 + #hex
    end
    if n == "" then fail(sl, sc, 1, "unclosed string", "add a closing `\"`") end
    fail(line, col_of(p), 2, "unknown escape `\\" .. n .. "`",
      "known escapes: \\n \\t \\r \\\\ \\\" \\' \\{ \\} \\xXX \\u{XXXX}")
  end

  local function lex_dq(p)
    local sl, sc = line, col_of(p)
    local start_nl = nl
    local parts, buf = {}, {}
    local q = p + 1
    local function flush()
      if #buf > 0 then
        parts[#parts + 1] = { kind = "str", value = table.concat(buf) }
        buf = {}
      end
    end
    while true do
      if q > #src then fail(sl, sc, 1, "unclosed string", "add a closing `\"`") end
      local c = src:sub(q, q)
      if c == '"' then break
      elseif c == "\n" then
        buf[#buf + 1] = "\n"
        line = line + 1
        line_start = q + 1
        q = q + 1
      elseif c == "\\" then
        local text, nq = read_escape(q, sl, sc)
        buf[#buf + 1] = text
        q = nq
      elseif c == "{" then
        local close = skip_expr(src, q + 1)
        if not close then
          fail(line, col_of(q), 1, "unclosed `{` in a string",
            "close it with `}`, or write `\\{` for a literal brace")
        end
        local inner = src:sub(q + 1, close - 1)
        if inner:match("^%s*$") then
          fail(line, col_of(q), close - q + 1, "empty `{}` in a string",
            "put an expression inside, or write `\\{` for a literal brace")
        end
        flush()
        local el, ec = line, col_of(q + 1)
        local toks = M.lex(inner, file, { line = el, line_start = 2 - ec })
        parts[#parts + 1] = { kind = "expr", tokens = toks, line = el, col = ec }
        count_lines(q + 1, close - 1)
        q = close + 1
      else
        buf[#buf + 1] = c
        q = q + 1
      end
    end
    flush()
    nl = start_nl
    local tok
    local is_plain = true
    for _, part in ipairs(parts) do
      if part.kind == "expr" then is_plain = false end
    end
    if is_plain then
      local s = parts[1] and parts[1].value or ""
      tok = { t = "str", v = s }
    else
      tok = { t = "istr", v = parts }
    end
    tok.line, tok.col, tok.len, tok.nl = sl, sc, 1, nl
    tokens[#tokens + 1] = tok
    nl = false
    return q + 1
  end

  local function lex_sq(p)
    local sl, sc = line, col_of(p)
    local buf = {}
    local q = p + 1
    while true do
      if q > #src then fail(sl, sc, 1, "unclosed string", "add a closing `'`") end
      local c = src:sub(q, q)
      if c == "'" then break
      elseif c == "\\" and (src:sub(q + 1, q + 1) == "'" or src:sub(q + 1, q + 1) == "\\") then
        buf[#buf + 1] = src:sub(q + 1, q + 1)
        q = q + 2
      else
        if c == "\n" then
          line = line + 1
          line_start = q + 1
        end
        buf[#buf + 1] = c
        q = q + 1
      end
    end
    tokens[#tokens + 1] = { t = "str", v = table.concat(buf), line = sl, col = sc, len = 1, nl = nl }
    nl = false
    return q + 1
  end

  while pos <= #src do
    local c = src:sub(pos, pos)
    local c2 = src:sub(pos, pos + 1)
    if c == "\n" then
      line = line + 1
      pos = pos + 1
      line_start = pos
      nl = true
    elseif c == " " or c == "\t" or c == "\r" then
      pos = pos + 1
    elseif c2 == "//" then
      local e = src:find("\n", pos, true)
      pos = e or (#src + 1)
    elseif c2 == "/*" then
      local e = src:find("*/", pos + 2, true)
      if not e then fail(line, col_of(pos), 2, "unclosed comment", "close it with `*/`") end
      count_lines(pos, e)
      pos = e + 2
    elseif c:match("[%a_]") then
      local word = src:match("^[%w_]+", pos)
      local after = src:sub(pos + #word, pos + #word)
      if after == "?" then
        if not TYPES[word] then
          fail(line, col_of(pos), #word + 1, "unknown type `" .. word .. "?`",
            "the types are string? num? bool? table? fnc? any?")
        end
        push("type", word, pos, #word + 1)
        pos = pos + #word + 1
      else
        push(KEYWORDS[word] and "kw" or "name", word, pos, #word)
        pos = pos + #word
      end
    elseif c:match("%d") or (c == "." and src:sub(pos + 1, pos + 1):match("%d")) then
      local text
      if c2 == "0x" or c2 == "0X" then
        text = src:match("^0[xX]%x+", pos)
        if not text then fail(line, col_of(pos), 2, "malformed number", "hex numbers look like 0xFF") end
      else
        text = src:match("^%d*%.?%d*", pos)
        if text:sub(-1) == "." and src:sub(pos + #text, pos + #text) == "." then
          text = text:sub(1, -2) -- `1..x` is a number followed by `..`
        end
        local exp = src:match("^[eE][%+%-]?%d+", pos + #text)
        if exp then text = text .. exp end
      end
      if src:sub(pos + #text, pos + #text):match("[%w_]") then
        local bad = src:match("^[%w_%.]+", pos)
        fail(line, col_of(pos), #bad, "malformed number `" .. bad .. "`")
      end
      push("num", text, pos, #text)
      pos = pos + #text
    elseif c == '"' then
      pos = lex_dq(pos)
    elseif c == "'" then
      pos = lex_sq(pos)
    elseif src:sub(pos, pos + 2) == "..." then
      push("op", "...", pos, 3)
      pos = pos + 3
    elseif BAD2[c2] then
      fail(line, col_of(pos), 2, BAD2[c2][1], BAD2[c2][2])
    elseif OPS2[c2] then
      push("op", c2, pos, 2)
      pos = pos + 2
    elseif OPS1[c] then
      push("op", c, pos, 1)
      pos = pos + 1
    elseif BAD1[c] then
      fail(line, col_of(pos), 1, BAD1[c][1], BAD1[c][2])
    else
      local ch = src:match("^[\1-\127\194-\244][\128-\191]*", pos) or c
      fail(line, col_of(pos), #ch, "unexpected character `" .. ch .. "`")
    end
  end
  tokens[#tokens + 1] = { t = "eof", v = "", line = line, col = col_of(pos), len = 1, nl = nl }
  return tokens
end

return M
