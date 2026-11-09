-- SQL formatter, no dependencies. The "nested" style: each clause keyword on its own line with its contents
-- indented under it, one column / condition per line, commas at the end of a line (never the start), ON nested
-- under its JOIN, CASE and subqueries nested, keywords in capitals.
--
-- Safe by construction:
--   * only whitespace and keyword case change: every formatted statement is re-tokenized and compared with the
--     original, and kept as it was if anything else differs
--   * comments are never moved: blank and comment-only lines stay exactly as written, and a block of code lines
--     containing a comment (e.g. "x = 1 -- note") is left untouched
--   * statements it doesn't format (DECLARE, IF, EXEC, CREATE, MERGE, ...) are left exactly as written

local M = {}

-------------------------------------------------------------------------------------------------------------------
-- Tokens
-------------------------------------------------------------------------------------------------------------------

local MULTI_OPS = {
  ["<="] = true, [">="] = true, ["<>"] = true, ["!="] = true, ["!<"] = true, ["!>"] = true, ["||"] = true,
  ["::"] = true, ["+="] = true, ["-="] = true, ["*="] = true, ["/="] = true, ["%="] = true, ["&="] = true,
  ["|="] = true, ["^="] = true, ["=>"] = true, ["->"] = true,
}

---Split SQL text into tokens: { t = type, s = text, sline = first line, eline = last line, sp = space before }.
---Types: ws, comment, string, ident (quoted), number, word, op (punctuation and operators).
---@param text string
---@return table[]
function M.tokenize(text)
  local tokens = {}
  local i, n, line = 1, #text, 1
  local function push(t, s)
    local sline = line
    local _, newlines = s:gsub("\n", "")
    line = line + newlines
    tokens[#tokens + 1] = { t = t, s = s, sline = sline, eline = line }
  end
  -- a quoted run that doubles its closing character to escape it ('it''s', [a]]b], "a""b")
  local function quoted(start, close)
    local j = start + 1
    while j <= n do
      local c = text:sub(j, j)
      if c == close then
        if text:sub(j + 1, j + 1) == close then
          j = j + 2
        else
          return j
        end
      else
        j = j + 1
      end
    end
    return n
  end
  while i <= n do
    local c = text:sub(i, i)
    local two = text:sub(i, i + 1)
    if c:match("%s") then
      local j = text:find("[^%s]", i) or n + 1
      push("ws", text:sub(i, j - 1))
      i = j
    elseif two == "--" then
      local j = text:find("\n", i, true) or n + 1
      push("comment", text:sub(i, j - 1))
      i = j
    elseif two == "/*" then
      local _, j = text:find("*/", i + 2, true)
      j = j or n
      push("comment", text:sub(i, j))
      i = j + 1
    elseif c == "'" or ((c == "N" or c == "n") and text:sub(i + 1, i + 1) == "'") then
      local start = c == "'" and i or i + 1
      local j = quoted(start, "'")
      push("string", text:sub(i, j))
      i = j + 1
    elseif c == "[" then
      local j = quoted(i, "]")
      push("ident", text:sub(i, j))
      i = j + 1
    elseif c == '"' or c == "`" then
      local j = quoted(i, c)
      push("ident", text:sub(i, j))
      i = j + 1
    elseif c:match("%d") or (c == "." and text:sub(i + 1, i + 1):match("%d")) then
      local s = text:match("^0[xX]%x*", i) or text:match("^%d*%.?%d*[eE][%+%-]?%d+", i) or text:match("^%d*%.?%d*", i)
      push("number", s)
      i = i + #s
    elseif c:match("[%a_#@$]") or c:byte() > 127 then
      local j = i
      while j <= n do
        local d = text:sub(j, j)
        if d:match("[%w_#@$]") or d:byte() > 127 then j = j + 1 else break end
      end
      push("word", text:sub(i, j - 1))
      i = j
    else
      local op = MULTI_OPS[two] and two or c
      push("op", op)
      i = i + #op
    end
  end
  -- remember whether whitespace came before each token (a function call "COUNT(" keeps its parenthesis attached)
  local out = {}
  local space = false
  for _, tok in ipairs(tokens) do
    if tok.t == "ws" then
      space = true
    else
      tok.sp = space
      space = false
      out[#out + 1] = tok
    end
  end
  return out
end

-------------------------------------------------------------------------------------------------------------------
-- Words
-------------------------------------------------------------------------------------------------------------------

local function set(list)
  local s = {}
  for word in list:gmatch("%S+") do s[word] = true end
  return s
end

-- Written in capitals. Kept to reserved words, so a column named Status, Date, Path or Value is never touched.
local KEYWORDS = set([[
  SELECT DISTINCT TOP PERCENT TIES FROM WHERE AND OR NOT IN IS NULL LIKE BETWEEN EXISTS AS ON JOIN INNER LEFT RIGHT
  FULL OUTER CROSS APPLY GROUP BY ORDER HAVING UNION ALL EXCEPT INTERSECT INSERT INTO VALUES UPDATE SET DELETE
  OUTPUT INSERTED DELETED CASE WHEN THEN ELSE END ASC DESC OVER PARTITION OFFSET FETCH ROWS OPTION WITH NOLOCK
  COLLATE ANY SOME DEFAULT ESCAPE WITHIN NEXT ONLY
]])

-- Built-in functions, written in capitals when called ("count(" -> "COUNT(")
local FUNCTIONS = set([[
  COUNT COUNT_BIG SUM MIN MAX AVG CAST CONVERT TRY_CAST TRY_CONVERT PARSE TRY_PARSE COALESCE ISNULL NULLIF IIF
  CHOOSE GETDATE GETUTCDATE SYSDATETIME SYSUTCDATETIME SYSDATETIMEOFFSET DATEADD DATEDIFF DATEDIFF_BIG DATEPART
  DATENAME DATEFROMPARTS EOMONTH YEAR MONTH DAY LEN DATALENGTH SUBSTRING LEFT RIGHT LTRIM RTRIM TRIM UPPER LOWER
  REPLACE REPLICATE REVERSE CHARINDEX PATINDEX CONCAT CONCAT_WS STRING_AGG STRING_SPLIT STUFF FORMAT ROUND ABS
  FLOOR CEILING POWER SQRT SIGN ROW_NUMBER RANK DENSE_RANK NTILE LAG LEAD FIRST_VALUE LAST_VALUE NEWID
  SCOPE_IDENTITY OBJECT_ID OBJECT_NAME DB_NAME SCHEMA_NAME JSON_VALUE JSON_QUERY JSON_MODIFY ISJSON OPENJSON
  QUOTENAME CHAR NCHAR ASCII UNICODE SPACE STR NOW
]])

local function upper(tok)
  return tok.t == "word" and tok.s:upper() or nil
end

local function is_word(tok, ...)
  if not tok or tok.t ~= "word" then return false end
  local u = tok.s:upper()
  for i = 1, select("#", ...) do
    if u == select(i, ...) then return true end
  end
  return false
end

local function is_op(tok, s)
  return tok and tok.t == "op" and tok.s == s
end

-------------------------------------------------------------------------------------------------------------------
-- Rendering an expression
-------------------------------------------------------------------------------------------------------------------

---The text of a token as written out: keywords and built-in function calls in capitals, nothing else touched
local function text_of(toks, i)
  local tok = toks[i]
  if tok.t ~= "word" then return tok.s end
  local prev, nxt = toks[i - 1], toks[i + 1]
  -- a name: after or before a dot (t.Date, dbo.Order), or an alias after AS
  if is_op(prev, ".") or is_op(nxt, ".") or is_word(prev, "AS") then return tok.s end
  local u = tok.s:upper()
  if KEYWORDS[u] then return u end
  if FUNCTIONS[u] and is_op(nxt, "(") then return u end
  return tok.s
end

local BINARY_BEFORE = set("= <> != < > <= >= + - * / % || :: AND OR NOT , ( IN IS LIKE BETWEEN THEN WHEN ELSE CASE RETURN SELECT")

---Is a + or - here a sign (-1, -@x) rather than a subtraction?
local function is_sign(toks, i)
  local tok = toks[i]
  if not (is_op(tok, "-") or is_op(tok, "+")) then return false end
  local prev = toks[i - 1]
  if not prev then return true end
  if prev.t == "op" then return prev.s ~= ")" end
  return prev.t == "word" and BINARY_BEFORE[prev.s:upper()] == true
end

---Whether a space goes between toks[i - 1] and toks[i]
local function space_before(toks, i)
  local tok, prev = toks[i], toks[i - 1]
  if not prev then return false end
  if tok.t == "op" and (tok.s == "," or tok.s == ";" or tok.s == ")" or tok.s == "." or tok.s == "::") then
    return false
  end
  if prev.t == "op" and (prev.s == "(" or prev.s == "." or prev.s == "::") then return false end
  if is_sign(toks, i - 1) then return false end
  if tok.t == "op" and tok.s == "(" and (prev.t == "word" or prev.t == "ident") then
    -- a call keeps its parenthesis attached as written: COUNT(*), dbo.fn(x); IN (...) keeps its space
    return tok.sp == true
  end
  return true
end

---Find the token closing the parenthesis at toks[i]
local function closing(toks, i, last)
  local depth = 0
  for j = i, last do
    if is_op(toks[j], "(") then
      depth = depth + 1
    elseif is_op(toks[j], ")") then
      depth = depth - 1
      if depth == 0 then return j end
    end
  end
  return nil
end

---Find the END closing the CASE at toks[i]
local function case_end(toks, i, last)
  local depth, parens = 0, 0
  for j = i, last do
    local tok = toks[j]
    if is_op(tok, "(") then
      parens = parens + 1
    elseif is_op(tok, ")") then
      parens = parens - 1
    elseif parens == 0 and is_word(tok, "CASE") then
      depth = depth + 1
    elseif parens == 0 and is_word(tok, "END") then
      depth = depth - 1
      if depth == 0 then return j end
    end
  end
  return nil
end

local format_statement -- defined below (subqueries are statements)

---Write out toks[first..last] as lines. Subqueries and CASE at the top level of the expression get their own
---nested lines; everything else stays on the line.
---@param toks table[]
---@param first integer
---@param last integer
---@param indent string where the expression's first line starts
---@param opts table
---@return string[]
local function render(toks, first, last, indent, opts)
  local lines = {}
  local cur = indent
  local fresh = true -- nothing written on the current line yet
  local unit = string.rep(" ", opts.indent)
  local i = first
  local function put(j)
    -- the token before is always toks[j - 1] (a fresh line has no space to decide)
    local sp = not fresh and space_before(toks, j)
    cur = cur .. (sp and " " or "") .. text_of(toks, j)
    fresh = false
  end
  while i <= last do
    local tok = toks[i]
    if is_op(tok, "(") and (is_word(toks[i + 1], "SELECT") or is_word(toks[i + 1], "WITH")) then
      local close = closing(toks, i, last)
      local inner = close and format_statement(toks, i + 1, close - 1, indent .. unit, opts)
      if not inner then return nil end
      put(i)
      lines[#lines + 1] = cur
      vim.list_extend(lines, inner)
      cur, fresh = indent .. ")", false
      i = close + 1
    elseif is_word(tok, "CASE") then
      local stop = case_end(toks, i, last)
      if not stop then return nil end
      put(i)
      -- CASE x WHEN ...: the part before the first WHEN stays on the CASE line
      local j = i + 1
      local parens, depth = 0, 0
      local parts = {} -- { first, last } of each WHEN / ELSE part
      local start
      while j < stop do
        local t = toks[j]
        if is_op(t, "(") then parens = parens + 1
        elseif is_op(t, ")") then parens = parens - 1
        elseif parens == 0 and is_word(t, "CASE") then depth = depth + 1
        elseif parens == 0 and is_word(t, "END") then depth = depth - 1
        elseif parens == 0 and depth == 0 and (is_word(t, "WHEN") or is_word(t, "ELSE")) then
          if start then parts[#parts + 1] = { start, j - 1 } end
          start = j
        end
        if not start then put(j) end
        j = j + 1
      end
      if start then parts[#parts + 1] = { start, stop - 1 } end
      lines[#lines + 1] = cur
      for _, part in ipairs(parts) do
        local sub = render(toks, part[1], part[2], indent .. unit, opts)
        if not sub then return nil end
        vim.list_extend(lines, sub)
      end
      cur, fresh = indent, true
      put(stop)
      i = stop + 1
    elseif is_op(tok, "(") then
      -- anything else in parentheses stays on the line as it is (function calls, IN lists, groups)
      local close = closing(toks, i, last) or last
      for j = i, close do put(j) end
      i = close + 1
    else
      put(i)
      i = i + 1
    end
  end
  if not fresh then lines[#lines + 1] = cur end
  return lines
end

-------------------------------------------------------------------------------------------------------------------
-- Splitting
-------------------------------------------------------------------------------------------------------------------

---Positions in toks[first..last] where `test(j)` is true at the top level (outside parentheses and CASE)
local function top_level(toks, first, last, test)
  local found = {}
  local parens, cases = 0, 0
  for j = first, last do
    local tok = toks[j]
    if is_op(tok, "(") then
      parens = parens + 1
    elseif is_op(tok, ")") then
      parens = parens - 1
    elseif parens == 0 and is_word(tok, "CASE") then
      cases = cases + 1
    elseif parens == 0 and cases > 0 and is_word(tok, "END") then
      cases = cases - 1
    elseif parens == 0 and cases == 0 and test(j) then
      found[#found + 1] = j
    end
  end
  return found
end

---Items separated by top-level commas: one per line, the comma at the end of the line
local function render_list(toks, first, last, indent, opts)
  local lines = {}
  local commas = top_level(toks, first, last, function(j) return is_op(toks[j], ",") end)
  local start = first
  commas[#commas + 1] = last + 1
  for _, comma in ipairs(commas) do
    if comma > start then
      local item = render(toks, start, comma - 1, indent, opts)
      if not item then return nil end
      if comma <= last then item[#item] = item[#item] .. "," end
      vim.list_extend(lines, item)
    end
    start = comma + 1
  end
  return lines
end

---Conditions split at top-level AND / OR (not the AND of BETWEEN): one per line, AND / OR leading
local function render_conditions(toks, first, last, indent, opts)
  local between = false
  local splits = top_level(toks, first, last, function(j)
    if is_word(toks[j], "BETWEEN") then between = true return false end
    if is_word(toks[j], "AND") and between then between = false return false end
    return is_word(toks[j], "AND", "OR")
  end)
  local lines = {}
  local start = first
  splits[#splits + 1] = last + 1
  for _, split in ipairs(splits) do
    if split > start then
      local part = render(toks, start, split - 1, indent, opts)
      if not part then return nil end
      vim.list_extend(lines, part)
    end
    start = split
  end
  return lines
end

local JOIN_LEAD = set("INNER LEFT RIGHT FULL OUTER CROSS")

---FROM contents: each table source on its own line, each JOIN on its own line with its ON nested under it
local function render_from(toks, first, last, indent, opts)
  local unit = string.rep(" ", opts.indent)
  -- where each source starts: after a top-level comma, or at a JOIN / APPLY (with the words leading into it)
  local starts = { first }
  local ends_with_comma = {}
  top_level(toks, first, last, function(j)
    local tok = toks[j]
    if is_op(tok, ",") then
      ends_with_comma[#starts] = j
      starts[#starts + 1] = j + 1
    elseif is_word(tok, "JOIN", "APPLY") then
      local s = j
      while s > first and toks[s - 1].t == "word" and JOIN_LEAD[toks[s - 1].s:upper()] do s = s - 1 end
      if s > starts[#starts] then starts[#starts + 1] = s end
    end
    return false
  end)
  local lines = {}
  for k, s in ipairs(starts) do
    local e = (ends_with_comma[k] and ends_with_comma[k] - 1) or ((starts[k + 1] or last + 1) - 1)
    if s <= e then
      local on = top_level(toks, s, e, function(j) return is_word(toks[j], "ON") end)[1]
      local source = render(toks, s, (on or e + 1) - 1, indent, opts)
      if not source then return nil end
      vim.list_extend(lines, source)
      if on then
        local cond = render_conditions(toks, on, e, indent .. unit, opts)
        if not cond then return nil end
        vim.list_extend(lines, cond)
      end
      if ends_with_comma[k] then lines[#lines] = lines[#lines] .. "," end
    end
  end
  return lines
end

-------------------------------------------------------------------------------------------------------------------
-- Statements
-------------------------------------------------------------------------------------------------------------------

-- clause keywords (one or two words) and how their contents are laid out
local CLAUSES = {
  SELECT = { { "SELECT" }, "list" },
  INTO = { { "INTO" }, "inline" },
  FROM = { { "FROM" }, "from" },
  WHERE = { { "WHERE" }, "conditions" },
  GROUP = { { "GROUP", "BY" }, "list" },
  HAVING = { { "HAVING" }, "conditions" },
  ORDER = { { "ORDER", "BY" }, "list" },
  UNION = { { "UNION" }, "alone" },
  EXCEPT = { { "EXCEPT" }, "alone" },
  INTERSECT = { { "INTERSECT" }, "alone" },
  OPTION = { { "OPTION" }, "same_line" },
  FOR = { { "FOR" }, "same_line" },
  OFFSET = { { "OFFSET" }, "same_line" },
  FETCH = { { "FETCH" }, "same_line" },
  SET = { { "SET" }, "list" },
  OUTPUT = { { "OUTPUT" }, "list" },
  VALUES = { { "VALUES" }, "list" },
}

-- which clauses each statement has (the first is how the statement starts)
local STATEMENT_CLAUSES = {
  SELECT = set("SELECT INTO FROM WHERE GROUP HAVING ORDER UNION EXCEPT INTERSECT OPTION FOR OFFSET FETCH"),
  UPDATE = set("SET OUTPUT FROM WHERE OPTION"),
  DELETE = set("OUTPUT FROM WHERE OPTION"),
}

---Does a clause start at toks[j]? Returns its name and how many words its keyword has.
local function clause_at(toks, j, allowed)
  local tok = toks[j]
  if tok.t ~= "word" then return nil end
  local u = tok.s:upper()
  local clause = CLAUSES[u]
  if not clause or not allowed[u] then return nil end
  local words = clause[1]
  for k = 2, #words do
    if not is_word(toks[j + k - 1], words[k]) then return nil end
  end
  return u, #words
end

---Write out clauses: the keyword line, then its contents indented under it
local function render_clauses(toks, first, last, indent, opts, allowed)
  local unit = string.rep(" ", opts.indent)
  local starts = top_level(toks, first, last, function(j) return clause_at(toks, j, allowed) ~= nil end)
  if starts[1] ~= first then return nil end
  local lines = {}
  for k, s in ipairs(starts) do
    local e = (starts[k + 1] or last + 1) - 1
    local name, words = clause_at(toks, s, allowed)
    local layout = CLAUSES[name][2]
    local head = {}
    for w = s, s + words - 1 do head[#head + 1] = text_of(toks, w) end
    local body = s + words
    if name == "SELECT" then
      -- SELECT DISTINCT / TOP 100 / TOP (10) PERCENT WITH TIES stay on the keyword line
      if is_word(toks[body], "DISTINCT", "ALL") then
        head[#head + 1] = text_of(toks, body)
        body = body + 1
      end
      if is_word(toks[body], "TOP") then
        local stop = body + 1
        if is_op(toks[stop], "(") then stop = closing(toks, stop, e) or stop end
        if is_word(toks[stop + 1], "PERCENT") then stop = stop + 1 end
        if is_word(toks[stop + 1], "WITH") and is_word(toks[stop + 2], "TIES") then stop = stop + 2 end
        local top = render(toks, body, stop, "", opts)
        if not top or #top ~= 1 then return nil end
        head[#head + 1] = top[1]
        body = stop + 1
      end
    elseif name == "UNION" and is_word(toks[body], "ALL") then
      head[#head + 1] = "ALL"
      body = body + 1
    end
    local keyword_line = indent .. table.concat(head, " ")
    if body > e then
      lines[#lines + 1] = keyword_line
    elseif layout == "same_line" or layout == "alone" then
      local rest = render(toks, body, e, "", opts)
      if not rest then return nil end
      lines[#lines + 1] = keyword_line .. " " .. rest[1]
      for r = 2, #rest do lines[#lines + 1] = rest[r] end
    else
      lines[#lines + 1] = keyword_line
      local inner
      if layout == "list" then
        inner = render_list(toks, body, e, indent .. unit, opts)
      elseif layout == "from" then
        inner = render_from(toks, body, e, indent .. unit, opts)
      elseif layout == "conditions" then
        inner = render_conditions(toks, body, e, indent .. unit, opts)
      else
        inner = render(toks, body, e, indent .. unit, opts)
      end
      if not inner then return nil end
      vim.list_extend(lines, inner)
    end
  end
  return lines
end

---WITH cte AS (...), other AS (...) followed by the statement using them
local function render_with(toks, first, last, indent, opts)
  local unit = string.rep(" ", opts.indent)
  local lines = {}
  local j = first + 1
  if is_word(toks[j], "RECURSIVE") then j = j + 1 end
  local head = indent .. "WITH"
  while true do
    -- name [(columns)] AS (
    local name_start = j
    while j <= last and not is_word(toks[j], "AS") do j = j + 1 end
    if j > last or not is_op(toks[j + 1], "(") then return nil end
    local name = render(toks, name_start, j, "", opts)
    if not name or #name ~= 1 then return nil end
    local open = j + 1
    local close = closing(toks, open, last)
    if not close then return nil end
    local inner = format_statement(toks, open + 1, close - 1, indent .. unit, opts)
    if not inner then return nil end
    lines[#lines + 1] = (head and (head .. " ") or indent) .. name[1] .. " ("
    head = nil
    vim.list_extend(lines, inner)
    j = close + 1
    if is_op(toks[j], ",") then
      lines[#lines + 1] = indent .. "),"
      j = j + 1
    else
      lines[#lines + 1] = indent .. ")"
      break
    end
  end
  if j > last then return nil end
  local main = format_statement(toks, j, last, indent, opts)
  if not main then return nil end
  return vim.list_extend(lines, main)
end

---INSERT [INTO] target [(columns)] VALUES ... / SELECT ...
local function render_insert(toks, first, last, indent, opts)
  local unit = string.rep(" ", opts.indent)
  local j = first + 1
  if is_word(toks[j], "INTO") then j = j + 1 end
  local target_start = j
  while j <= last and not is_op(toks[j], "(") and not is_word(toks[j], "VALUES", "SELECT", "WITH", "OUTPUT", "DEFAULT", "EXEC", "EXECUTE") do
    j = j + 1
  end
  local target = target_start < j and render(toks, target_start, j - 1, "", opts)
  if not target or #target ~= 1 then return nil end
  local head = indent .. "INSERT " .. (target_start > first + 1 and "INTO " or "") .. target[1]
  local lines = {}
  if is_op(toks[j], "(") then
    local close = closing(toks, j, last)
    if not close then return nil end
    local cols = render_list(toks, j + 1, close - 1, indent .. unit, opts)
    if not cols then return nil end
    lines[#lines + 1] = head .. " ("
    vim.list_extend(lines, cols)
    lines[#lines + 1] = indent .. ")"
    j = close + 1
  else
    lines[#lines + 1] = head
  end
  if j > last then return lines end
  local rest
  if is_word(toks[j], "VALUES") then
    rest = render_clauses(toks, j, last, indent, opts, set("VALUES"))
  elseif is_word(toks[j], "SELECT", "WITH") then
    rest = format_statement(toks, j, last, indent, opts)
  elseif is_word(toks[j], "OUTPUT") then
    local sel = top_level(toks, j, last, function(k) return is_word(toks[k], "SELECT", "VALUES") end)[1]
    if not sel then return nil end
    local output = render_clauses(toks, j, sel - 1, indent, opts, set("OUTPUT"))
    local tail = is_word(toks[sel], "VALUES") and render_clauses(toks, sel, last, indent, opts, set("VALUES"))
      or format_statement(toks, sel, last, indent, opts)
    if not output or not tail then return nil end
    rest = vim.list_extend(output, tail)
  end
  if not rest then return nil end
  return vim.list_extend(lines, rest)
end

---UPDATE target SET ... / DELETE [FROM] target ...: the target stays on the statement's first line
local function render_target_statement(toks, first, last, indent, opts, kind)
  local allowed = STATEMENT_CLAUSES[kind]
  local j = first + 1
  if is_word(toks[j], "TOP") and is_op(toks[j + 1], "(") then j = (closing(toks, j + 1, last) or last) + 1 end
  if kind == "DELETE" and is_word(toks[j], "FROM") then j = j + 1 end -- DELETE FROM t: that FROM is the target's
  local clauses = top_level(toks, j, last, function(k) return clause_at(toks, k, allowed) ~= nil end)
  local stop = (clauses[1] or last + 1) - 1
  local head = render(toks, first, stop, indent, opts)
  if not head or #head ~= 1 then return nil end
  if not clauses[1] then return head end
  local rest = render_clauses(toks, clauses[1], last, indent, opts, allowed)
  if not rest then return nil end
  return vim.list_extend(head, rest)
end

---Format toks[first..last], one statement (no trailing semicolon). nil when it isn't one this formats.
---@return string[]?
format_statement = function(toks, first, last, indent, opts)
  if first > last then return nil end
  local kind = upper(toks[first])
  if kind == "SELECT" then
    return render_clauses(toks, first, last, indent, opts, STATEMENT_CLAUSES.SELECT)
  elseif kind == "WITH" then
    return render_with(toks, first, last, indent, opts)
  elseif kind == "INSERT" then
    return render_insert(toks, first, last, indent, opts)
  elseif kind == "UPDATE" or kind == "DELETE" then
    return render_target_statement(toks, first, last, indent, opts, kind)
  end
  return nil
end

-------------------------------------------------------------------------------------------------------------------
-- Statements in a block of code lines
-------------------------------------------------------------------------------------------------------------------

local STARTERS = set([[
  SELECT WITH INSERT UPDATE DELETE MERGE DECLARE SET EXEC EXECUTE IF ELSE BEGIN END WHILE RETURN PRINT CREATE
  ALTER DROP TRUNCATE USE GO GRANT REVOKE DENY RAISERROR THROW BREAK CONTINUE WAITFOR OPEN CLOSE DEALLOCATE
  COMMIT ROLLBACK SAVE
]])

---Split a block's tokens into statements: at semicolons, and where a new statement visibly starts
---@return table[] { first, last } token ranges (a trailing semicolon included)
local function statements(toks)
  local out = {}
  local start = 1
  local parens, cases = 0, 0
  local kind, seen = nil, {}
  local function close(at)
    if at >= start then out[#out + 1] = { start, at } end
    start, kind, seen = at + 1, nil, {}
  end
  for j, tok in ipairs(toks) do
    local u = upper(tok)
    if is_op(tok, "(") then
      parens = parens + 1
    elseif is_op(tok, ")") then
      parens = math.max(parens - 1, 0)
    elseif parens == 0 and u == "CASE" then
      cases = cases + 1
    elseif parens == 0 and cases > 0 and u == "END" then
      cases = cases - 1
    elseif parens == 0 and cases == 0 and is_op(tok, ";") then
      close(j)
    elseif parens == 0 and cases == 0 and u and STARTERS[u] and j > start then
      local prev = upper(toks[j - 1])
      local continues = prev == "UNION" or prev == "ALL" or prev == "EXCEPT" or prev == "INTERSECT"
        or kind == "MERGE" or kind == "CREATE" or kind == "ALTER" -- these run to their semicolon / GO
        or (u == "SELECT" and kind == "INSERT" and not seen.SELECT)
        or (u == "SET" and kind == "UPDATE" and not seen.SET)
        or (kind == "WITH" and not seen.main and (u == "SELECT" or u == "INSERT" or u == "UPDATE" or u == "DELETE" or u == "MERGE"))
        or (u == "WITH" and (is_op(toks[j + 1], "(") or is_word(toks[j + 1], "TIES")))
      if kind == "CREATE" or kind == "ALTER" then continues = u ~= "GO" end
      if continues then
        seen[u] = true
        if kind == "WITH" then seen.main = true end
      else
        close(j - 1)
      end
    end
    if j == start then kind = u end
  end
  close(#toks)
  return out
end

---Significant tokens compared case-insensitively for words (formatting only changes whitespace and word case)
local function same_tokens(a, b)
  if #a ~= #b then return false end
  for k = 1, #a do
    local x, y = a[k], b[k]
    if x.t ~= y.t then return false end
    if x.t == "word" then
      if x.s:lower() ~= y.s:lower() then return false end
    elseif x.s ~= y.s then
      return false
    end
  end
  return true
end

-------------------------------------------------------------------------------------------------------------------
-- Public
-------------------------------------------------------------------------------------------------------------------

M.defaults = { style = "nested", indent = 4 }

---Format SQL lines
---@param lines string[]
---@param opts { style: string?, indent: integer? }?
---@return string[]
function M.lines(lines, opts)
  opts = vim.tbl_extend("force", M.defaults, opts or {})
  local toks = M.tokenize(table.concat(lines, "\n"))
  -- what's on each line: code, comment
  local code, comment, joined = {}, {}, {}
  for _, tok in ipairs(toks) do
    for l = tok.sline, tok.eline do
      if tok.t == "comment" then comment[l] = true else code[l] = true end
      if l < tok.eline then joined[l] = true end
    end
  end
  local by_line = {}
  for _, tok in ipairs(toks) do
    by_line[tok.sline] = by_line[tok.sline] or {}
    table.insert(by_line[tok.sline], tok)
  end
  local out = {}
  local l = 1
  while l <= #lines do
    if not code[l] then
      out[#out + 1] = lines[l] -- blank or comment-only: as written
      l = l + 1
    else
      -- a block: consecutive code lines (and lines a token runs across)
      local first = l
      while l < #lines and (code[l + 1] or joined[l]) do l = l + 1 end
      local last = l
      l = l + 1
      local block = vim.list_slice(lines, first, last)
      local has_comment = false
      local btoks = {}
      for k = first, last do
        if comment[k] then has_comment = true end
        for _, tok in ipairs(by_line[k] or {}) do
          if tok.t ~= "comment" then btoks[#btoks + 1] = tok end
        end
      end
      local formatted = (not has_comment) and M._block(btoks, lines, first, opts) or nil
      vim.list_extend(out, formatted or block)
    end
  end
  return out
end

---Format one block of code lines; nil leaves it as written
function M._block(toks, lines, first_line, opts)
  local out = {}
  local prev_last_line
  for _, range in ipairs(statements(toks)) do
    local s, e = range[1], range[2]
    local sline, eline = toks[s].sline, toks[e].eline
    -- a statement starting on the line another one ends on: leave the whole block as written
    if prev_last_line and sline <= prev_last_line then return nil end
    prev_last_line = eline
    local semicolon = is_op(toks[e], ";")
    local stop = semicolon and e - 1 or e
    local indent = lines[sline]:match("^%s*")
    local ok, formatted = pcall(format_statement, toks, s, stop, indent, opts)
    if ok and formatted and #formatted > 0 then
      if semicolon then formatted[#formatted] = formatted[#formatted] .. ";" end
      -- only whitespace and keyword case may change
      local check = M.tokenize(table.concat(formatted, "\n"))
      if not same_tokens(check, vim.list_slice(toks, s, e)) then formatted = nil end
    else
      formatted = nil
    end
    vim.list_extend(out, formatted or vim.list_slice(lines, sline, eline))
  end
  return out
end

---Is this a temporary (throwaway) query file? Automatic formatting leaves those alone.
---@param path string
---@return boolean
function M.is_throwaway(path)
  local root = vim.fn.stdpath("data") .. "/enhance.nvim/"
  return path:sub(1, #root) == root and path:sub(#root + 1):match("^[^/]+/tmp/[^/]+%.sql$") ~= nil
end

---Format a buffer, or lines first..last of it (1-based). Only changed lines are replaced; the cursor stays put.
---@param bufnr integer
---@param first integer?
---@param last integer?
---@return boolean changed
function M.buffer(bufnr, first, last)
  local config = require("enhance").get_config()
  local opts = vim.tbl_extend("force", M.defaults, (config and config.format) or {})
  first = first or 1
  local old = vim.api.nvim_buf_get_lines(bufnr, first - 1, last or -1, false)
  local new = M.lines(old, opts)
  if vim.deep_equal(old, new) then return false end
  local view = vim.api.nvim_get_current_buf() == bufnr and vim.fn.winsaveview() or nil
  -- replace hunk by hunk from the bottom, so marks and folds elsewhere stay where they are
  local hunks = vim.diff(table.concat(old, "\n") .. "\n", table.concat(new, "\n") .. "\n", { result_type = "indices" })
  for h = #hunks, 1, -1 do
    local a_start, a_count, b_start, b_count = unpack(hunks[h])
    local from = a_count == 0 and a_start or a_start - 1
    vim.api.nvim_buf_set_lines(bufnr, first - 1 + from, first - 1 + from + a_count, false,
      vim.list_slice(new, b_start, b_start + b_count - 1))
  end
  if view then
    view.lnum = math.min(view.lnum, vim.api.nvim_buf_line_count(bufnr))
    vim.fn.winrestview(view)
  end
  return true
end

return M
