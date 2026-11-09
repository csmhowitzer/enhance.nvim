-- enhance.nvim - Configuration management
-- Handles configuration validation and defaults

local M = {}

---@class ConnectionConfig
---@field name string Connection display name
---@field type string Database type (sqlite, sqlserver, mysql, postgres)
---@field path string? Path to database file (for sqlite)
---@field host string? Database host (mysql, postgres, sqlserver)
---@field server string? Database server (sqlserver - preferred over host)
---@field port number? Database port
---@field database string? Database name
---@field user string? Username
---@field username string? Username (alternative)
---@field password string? Password
---@field trust_server_certificate boolean? Skip SQL Server certificate validation (TrustServerCertificate=yes; default: validate)

---@class StatusLineHighlights
---@field label string Highlight group for labels (default: 'EnhanceStatusLabel')
---@field value string Highlight group for values (default: 'EnhanceStatusValue')
---@field connection string Highlight group for connection name (default: 'EnhanceStatusConnection')
---@field db_type string Highlight group for database type (default: 'EnhanceStatusDBType')
---@field timestamp string Highlight group for timestamp (default: 'EnhanceStatusTimestamp')
---@field separator string Highlight group for separator line (default: 'EnhanceStatusSeparator')
---@field line_number string Highlight group for line numbers (default: 'EnhanceLineNumber')
---@field line_number_accent string Highlight group for every 5th line number (default: 'EnhanceLineNumberAccent')

---@class StatusLineConfig
---@field enabled boolean Enable status line display (default: true)
---@field position string Position of status line: 'top' | 'bottom' | 'winbar' | 'none' (default: 'top')
---@field highlights StatusLineHighlights Highlight groups for different parts of status line

---Get default configuration
---@return table Default configuration
function M.defaults()
  return {
    enabled = true,
    connections = {},  -- connections listed inline; when non-empty, used instead of connections_file
    connections_file = vim.fn.expand("~/.local/share/enhance/connections.json"),
    format_results = true,  -- Enable consistent result formatting (parser + formatter)
    keymaps = {
      -- Prefix for the global keys (<prefix>e explorer, q new query, r results, j JSON, h type headers,
      -- x disconnect, d delete query file, asks first) and the explorer's pin (<prefix>p). false = no prefixed keys.
      -- Was <leader>d before 2026-10 (LazyVim's debug group); set prefix = "<leader>d" to keep the old keys.
      prefix = "<leader>o",
      execute_query = "<F5>",
      -- one key that starts the workspace or shows/hides the explorer (like <prefix>e), e.g. "<leader>a"; false = none
      toggle = false,
    },
    -- T-SQL colours (treesitter's sql parser can't parse T-SQL): SQL Server query buffers and attached
    -- buffers get syntax/enhance_tsql.vim. all_sql_files = true also uses it for every other .sql file
    -- not tied to another engine. tsql = false keeps treesitter everywhere.
    syntax = {
      tsql = true,
      all_sql_files = false,
    },
    -- Temporary query files (New Query, auto-saved on quit) not modified for this many days and not open in a
    -- buffer are deleted when the workspace starts; saved queries are never touched. false = keep them all.
    tmp_retention_days = 14,
    -- Query formatting (no dependencies): <prefix>f formats the query buffer, or the selection in visual mode.
    -- Style "nested": each clause keyword on its own line with its contents indented under it, one column or
    -- condition per line, commas at line ends, ON nested under its JOIN, CASE and subqueries nested, keywords in
    -- capitals. Comments and statements it doesn't format (DECLARE, IF, EXEC, ...) stay exactly as written.
    format = {
      on = {},        -- also format automatically: any of "save", "run" (F5 on the whole buffer), "leave" (leaving
                      -- the buffer). Never for temporary (throwaway) query files; the key works everywhere.
      style = "nested",
      indent = 4,     -- spaces per level
    },
    completion = "bod", -- "bod": enhance.bod ([EB], from the catalog via the helper); "dadbod": vim-dadbod-completion; false: none
    max_rows = 10000, -- rows kept per result set (the rest are counted, not shown; R in results shows all); false: no cap
    cancel_grace_seconds = 5, -- a cancelled query's helper gets this long to stop it on the server before it's killed
    -- Replace any Enhance* highlight group, e.g. { EnhanceNull = { fg = '#f9e2af' } }. The defaults borrow
    -- the colour scheme's colours and follow it when it changes (README: Highlight groups).
    highlights = {},
    ui = {
      results_position = "split",
      show_query_time = true,
      dashboard = { card_border = 'EnhanceDashboardBorder' },
    },
    status_line = {
      enabled = true,
      position = "top",  -- 'top' | 'bottom' (lines in the results buffer) | 'winbar' (the results window's bar) | 'none'
      highlights = {
        label = "EnhanceStatusLabel",
        value = "EnhanceStatusValue",
        connection = "EnhanceStatusConnection",
        db_type = "EnhanceStatusDBType",
        timestamp = "EnhanceStatusTimestamp",
        query = "EnhanceStatusQuery",
        separator = "EnhanceStatusSeparator",
        line_number = "EnhanceLineNumber",
        line_number_accent = "EnhanceLineNumberAccent",
      },
    },
  }
end

---Validate connection configuration
---@param name any
---@return boolean valid
---@return string? error
function M.validate_storage_name(name)
  if type(name) ~= 'string' or name == '' then return false, 'Connection name is required' end
  if name == '.' or name == '..' or name:find('%c') or name:match('^%s') or name:match('%s$')
    or name:find('/', 1, true) or name:find('\\', 1, true)
    or name:find('[*?%[%]{}]') then
    return false, 'Connection name cannot contain path separators, glob characters, control characters, or surrounding whitespace'
  end
  return true
end

---@param items table[]
---@return boolean valid
---@return string? error
function M.validate_storage_names(items)
  local seen = {}
  for i, conn in ipairs(items) do
    local valid, err = M.validate_storage_name(conn.name)
    if not valid then return false, string.format('Connection #%d: %s', i, err) end
    local key = conn.name:lower():gsub(' ', '_')
    if seen[key] then return false, string.format('Connection #%d: duplicate connection name', i) end
    seen[key] = true
  end
  return true
end

---Validate connection configuration
---@param conn ConnectionConfig Connection to validate
---@return boolean valid True if valid
---@return string? error Error message if invalid
function M.validate_connection(conn)
  local valid_name, name_err = M.validate_storage_name(conn.name)
  if not valid_name then return false, name_err end
  
  if not conn.type or conn.type == "" then
    return false, "Connection type is required"
  end
  
  -- Type-specific validation
  local db_type = conn.type:lower():gsub("[%s%-_]", "")

  if db_type == "sqlite" then
    if not conn.path or conn.path == "" then
      return false, "SQLite connection requires 'path'"
    end
  elseif db_type == "sqlserver" or db_type == "mssql" then
    if not conn.server and not conn.host then
      return false, "SQL Server connection requires 'server' or 'host'"
    end
    if not conn.database then
      return false, "SQL Server connection requires 'database'"
    end
  elseif db_type == "mysql" or db_type == "mariadb" then
    if not conn.host then
      return false, "MySQL connection requires 'host'"
    end
    if not conn.database then
      return false, "MySQL connection requires 'database'"
    end
  elseif db_type == "postgres" or db_type == "postgresql" then
    if not conn.host then
      return false, "PostgreSQL connection requires 'host'"
    end
    if not conn.database then
      return false, "PostgreSQL connection requires 'database'"
    end
  end
  
  return true, nil
end

---Parse SQLite URL
---@param url string SQLite URL (e.g., "sqlite:/path/to/db" or "sqlite:///path/to/db")
---@return table? connection Parsed connection or nil
---@return string? error Error message if failed
local function parse_sqlite_url(url)
  -- SQLite format: sqlite:/path or sqlite:///path
  local path = url:match("^sqlite:(.+)$")
  if not path then
    return nil, "Invalid SQLite URL format"
  end

  -- Remove leading slashes if present (sqlite:/// -> /path)
  path = path:gsub("^//", "")

  return {
    type = "sqlite",
    path = path,
  }, nil
end

local warn_if_readable -- defined with load_connections

---Percent-decode a URL part ("p%40ss" -> "p@ss")
---@param text string
---@return string
local function decode(text)
  return (text:gsub('%%(%x%x)', function(hex) return string.char(tonumber(hex, 16)) end))
end

---MySQL's ssl-mode values, as the helpers' modes
local MYSQL_SSL_MODES = {
  disabled = 'disable', preferred = 'prefer', required = 'require', verify_ca = 'verify-ca',
  verify_identity = 'verify-full',
}

---Parse a network database URL: scheme://[user[:password]@]host[:port][/database][?key=value&…] and SQL
---Server's scheme://host[:port]/database;key=value;… (both forms may be combined). Every part is
---percent-decoded, so a password can hold "@", ":", "/" or ";" (as %40, %3A, %2F, %3B); an unencoded "@"
---in the password also works (the last "@" before the host ends the credentials).
---@param url string
---@param kind 'sqlserver'|'mysql'|'postgres'
---@param label string For errors (never includes the URL: it may hold a password)
---@return table? connection
---@return string? error
local function parse_network_url(url, kind, label)
  local rest = url:match('^[%w+]+://(.*)$')
  if not rest then return nil, 'Invalid ' .. label .. ' URL format' end

  -- credentials: up to the last "@" that is followed by host[:port]/
  local userinfo
  for at = #rest, 1, -1 do
    if rest:sub(at, at) == '@' and rest:sub(at + 1):match('^[^@/;?]+/') then
      userinfo, rest = rest:sub(1, at - 1), rest:sub(at + 1)
      break
    end
  end

  local hostport, path = rest:match('^([^/;?]*)(.*)$')
  local database, params = path:match('^/([^;?]*)(.*)$')
  if not database then database, params = '', path end

  local conn = { type = kind }
  if userinfo then
    local user, password = userinfo:match('^([^:]*):(.*)$')
    conn.user = decode(user or userinfo)
    if password then conn.password = decode(password) end
  end

  -- host, [IPv6], host:port, SQL Server's host,port and host\instance
  local host, port = hostport:match('^%[(.-)%]:?(%d*)$')
  if not host then host, port = hostport:match('^([^:,]*)[:,]?(%d*)$') end
  if not host or host == '' then return nil, 'Invalid ' .. label .. ' URL: missing or bad host' end
  if port ~= '' then
    port = tonumber(port)
    if not port or port < 1 or port > 65535 then return nil, 'Invalid ' .. label .. ' URL: bad port' end
    conn.port = port
  end
  conn[kind == 'sqlserver' and 'server' or 'host'] = decode(host)

  -- parameters: ?a=b&c=d and ;a=b;c=d
  for key, value in (params or ''):gmatch('[;?&]%s*([^=;&]+)=([^;&]*)') do
    key, value = decode(key):lower():gsub('[%s_-]', ''), decode(value)
    if key == 'user' or key == 'uid' or key == 'userid' then
      conn.user = value
    elseif key == 'password' or key == 'pwd' then
      conn.password = value
    elseif key == 'database' or key == 'initialcatalog' then
      database = value
    elseif key == 'trustservercertificate' then
      conn.trust_server_certificate = value:lower() == 'yes' or value:lower() == 'true'
    elseif key == 'sslmode' then
      conn.ssl_mode = MYSQL_SSL_MODES[value:lower():gsub('-', '_')] or value:lower()
    end
  end

  database = decode(database)
  if database == '' then return nil, 'Invalid ' .. label .. ' URL: missing database' end
  conn.database = database
  if kind ~= 'sqlserver' then
    if not conn.user then return nil, 'Invalid ' .. label .. ' URL: missing user' end
    conn.port = conn.port or (kind == 'mysql' and 3306 or 5432)
  end
  return conn, nil
end

---Parse SQL Server URL
---@param url string e.g. "sqlserver://host:1433/db;user=x;password=y;TrustServerCertificate=yes" or
---"sqlserver://user:password@host:1433/db"
---@return table? connection
---@return string? error
local function parse_sqlserver_url(url)
  return parse_network_url(url, 'sqlserver', 'SQL Server')
end

---Parse MySQL URL
---@param url string e.g. "mysql://user:password@host:3306/database?ssl-mode=REQUIRED"
---@return table? connection
---@return string? error
local function parse_mysql_url(url)
  return parse_network_url(url, 'mysql', 'MySQL')
end

---Parse PostgreSQL URL
---@param url string e.g. "postgresql://user:password@host:5432/database?sslmode=require"
---@return table? connection
---@return string? error
local function parse_postgres_url(url)
  return parse_network_url(url, 'postgres', 'PostgreSQL')
end

---Parse database connection URL
---@param url string Database connection URL
---@return table? connection Parsed connection or nil
---@return string? error Error message if failed
local function parse_connection_url(url)
  if url:match("^sqlite:") then
    return parse_sqlite_url(url)
  elseif url:match("^sqlserver:") then
    return parse_sqlserver_url(url)
  elseif url:match("^mysql:") then
    return parse_mysql_url(url)
  elseif url:match("^postgres") then
    return parse_postgres_url(url)
  else
    return nil, "Unknown database URL protocol"
  end
end

---Connections files already warned about this session
---@type table<string, true>
local warned_readable = {}

---Warn (once a session) when other users can read the connections file: it holds passwords in plain text.
---Skipped on Windows and Windows drives under WSL (/mnt/c…), where every file shows as readable.
---@param path string
warn_if_readable = function(path)
  if warned_readable[path] or vim.fn.has("win32") == 1 or path:match("^/mnt/%a/") then return end
  local stat = vim.uv.fs_stat(path)
  if not stat or bit.band(stat.mode, tonumber("044", 8)) == 0 then return end
  warned_readable[path] = true
  vim.notify(("Enhance: %s holds passwords and other users can read it. Run: chmod 600 %s")
    :format(path, vim.fn.shellescape(path)), vim.log.levels.WARN)
end

---Load connections from JSON file (vim-dadbod-ui format)
---@param filepath string Path to connections JSON file
---@return table[] connections List of connections
---@return string? error Error message if failed
function M.load_connections(filepath)
  -- Expand path
  local expanded_path = vim.fn.expand(filepath)

  -- Check if file exists
  if vim.fn.filereadable(expanded_path) ~= 1 then
    return {}, "Connections file not found: " .. expanded_path
  end

  -- Read file
  local file = io.open(expanded_path, "r")
  if not file then
    return {}, "Failed to open connections file: " .. expanded_path
  end

  local content = file:read("*all")
  file:close()
  warn_if_readable(expanded_path)

  -- Parse JSON
  local ok, data = pcall(vim.json.decode, content)
  if not ok then
    return {}, "Failed to parse connections JSON: " .. tostring(data)
  end

  -- Validate structure - expect array of {name, url}
  if type(data) ~= "table" then
    return {}, "Invalid connections file format: expected JSON array"
  end

  -- Parse each connection URL; a bad entry is skipped (and reported), the others still load
  local connections, skipped = {}, {}
  for i, entry in ipairs(data) do
    local problem
    if type(entry) ~= 'table' or not entry.name or not entry.url then
      problem = string.format("Connection #%d: missing 'name' or 'url' field", i)
    else
      local conn, err = parse_connection_url(entry.url)
      if err then
        problem = string.format("Connection #%d (%s): %s", i, entry.name, err)
      else
        conn.name = entry.name
        local valid, validate_err = M.validate_connection(conn)
        local safe, name_err = M.validate_storage_name(conn.name)
        if not valid then
          problem = string.format("Connection #%d (%s): %s", i, entry.name, validate_err)
        elseif not safe then
          problem = string.format("Connection #%d: %s", i, name_err)
        else
          -- two names sharing one storage folder ("Example DB", "Example_DB"): the later one is skipped
          local with = vim.list_extend(vim.list_slice(connections), { conn })
          local distinct, dup_err = M.validate_storage_names(with)
          if not distinct then
            problem = string.format("Connection #%d (%s): %s", i, entry.name, dup_err)
          else
            table.insert(connections, conn)
          end
        end
      end
    end
    if problem then skipped[#skipped + 1] = problem end
  end
  return connections, nil, #skipped > 0 and skipped or nil
end

---Validate full configuration
---@param config table Configuration to validate
---@return boolean valid True if valid
---@return string? error Error message if invalid
function M.validate_config(config)
  if type(config) ~= 'table' then return false, 'configuration must be a table' end
  config = M.merge(config)
  if type(config.enabled) ~= 'boolean' then return false, 'enabled must be a boolean' end
  if type(config.format_results) ~= 'boolean' then return false, 'format_results must be a boolean' end
  if type(config.connections) ~= 'table' or not vim.islist(config.connections) then
    return false, 'connections must be a list'
  end
  if type(config.connections_file) ~= 'string' and type(config.connections_file) ~= 'table' then
    return false, 'connections_file must be a path or a list of connections'
  end
  if config.connections_file == '' then return false, 'connections_file must not be empty' end
  if type(config.connections_file) == 'table' and not vim.islist(config.connections_file) then
    return false, 'connections_file must be a list of connections'
  end
  if type(config.keymaps) ~= 'table' or type(config.keymaps.execute_query) ~= 'string' then
    return false, 'keymaps.execute_query must be a string'
  end
  local toggle = config.keymaps.toggle
  if toggle ~= nil and toggle ~= false and type(toggle) ~= 'string' then
    return false, 'keymaps.toggle must be a key (string) or false'
  end
  local prefix = config.keymaps.prefix
  if prefix ~= nil and prefix ~= false and type(prefix) ~= 'string' then
    return false, 'keymaps.prefix must be a string or false'
  end
  if config.completion ~= nil and config.completion ~= 'bod' and config.completion ~= 'dadbod'
    and config.completion ~= false then
    return false, 'completion must be "bod", "dadbod" or false'
  end
  local max_rows = config.max_rows
  if max_rows ~= nil and max_rows ~= false
    and (type(max_rows) ~= 'number' or max_rows ~= math.floor(max_rows) or max_rows < 1 or max_rows > 10000000) then
    return false, 'max_rows must be a whole number from 1 to 10,000,000, or false'
  end
  local grace = config.cancel_grace_seconds
  if grace ~= nil and (type(grace) ~= 'number' or grace < 0 or grace > 60) then
    return false, 'cancel_grace_seconds must be a number of seconds from 0 to 60'
  end
  local retention = config.tmp_retention_days
  if retention ~= false and (type(retention) ~= 'number' or retention < 1) then
    return false, 'tmp_retention_days must be a number of days (at least 1) or false'
  end
  local format = config.format
  if type(format) ~= 'table' then return false, 'format must be a table' end
  if type(format.on) ~= 'table' or not vim.islist(format.on) then
    return false, 'format.on must be a list of "save", "run", "leave"'
  end
  for _, when in ipairs(format.on) do
    if when ~= 'save' and when ~= 'run' and when ~= 'leave' then
      return false, 'format.on: unknown trigger "' .. tostring(when) .. '" (use "save", "run", "leave")'
    end
  end
  if format.style ~= 'nested' then return false, 'format.style must be "nested"' end
  if type(format.indent) ~= 'number' or format.indent ~= math.floor(format.indent) or format.indent < 1
    or format.indent > 8 then
    return false, 'format.indent must be a whole number of spaces from 1 to 8'
  end
  if type(config.highlights) ~= 'table' then return false, 'highlights must be a table of groups' end
  for name, spec in pairs(config.highlights) do
    if type(name) ~= 'string' or type(spec) ~= 'table' then
      return false, 'highlights entries must be { GroupName = { highlight spec } }'
    end
  end
  if type(config.syntax) ~= 'table' or type(config.syntax.tsql) ~= 'boolean'
      or type(config.syntax.all_sql_files) ~= 'boolean' then
    return false, 'syntax.tsql and syntax.all_sql_files must be booleans'
  end
  if type(config.ui) ~= 'table' or not vim.tbl_contains({ 'split', 'vsplit', 'tab' }, config.ui.results_position) then
    return false, 'ui.results_position must be split, vsplit or tab'
  end
  if type(config.status_line) ~= 'table' or type(config.status_line.enabled) ~= 'boolean'
      or not vim.tbl_contains({ 'winbar', 'top', 'bottom', 'none' }, config.status_line.position) then
    return false, 'status_line requires an enabled boolean and winbar, top, bottom or none position'
  end
  -- Allow connections = {} for testing, but validate each connection
  if #config.connections > 0 then
    local valid_names, names_err = M.validate_storage_names(config.connections)
    if not valid_names then return false, names_err end
    for i, conn in ipairs(config.connections) do
      local valid, err = M.validate_connection(conn)
      if not valid then
        return false, string.format("Connection #%d: %s", i, err)
      end
    end
  end

  -- Validate connections_file if provided
  if type(config.connections_file) == 'string' and config.connections_file ~= '' then
    local filepath = vim.fn.expand(config.connections_file)
    if vim.fn.filereadable(filepath) ~= 1 then
      -- File doesn't exist yet - that's okay, we'll create it
      -- But warn the user
      vim.notify(
        string.format("Connections file not found: %s\nCreate this file with your database connections in vim-dadbod-ui format.", filepath),
        vim.log.levels.WARN
      )
    end
  end

  return true, nil
end

---Merge user configuration with defaults
---@param user_config table? User configuration
---@return table Merged configuration
function M.merge(user_config)
  local defaults = M.defaults()
  return vim.tbl_deep_extend("force", defaults, user_config or {})
end

-- options whose tables hold the user's own keys (group names, connections)
local FREE_FORM = { highlights = true, connections = true, connections_file = true }
-- options that were removed, and why
local RETIRED = {
  ['keymaps.save_query'] = 'no longer used (:w in a query buffer always saves it)',
  ['explorer_source'] = 'removed: the explorer, dashboards and scripts always go through the helper',
}

---Option keys setup() doesn't know (typos, removed options), as "a.b" paths with a reason
---@param user_config table?
---@return string[] problems
function M.unknown_keys(user_config)
  local problems = {}
  local function walk(user, defaults, prefix)
    for key, value in pairs(user) do
      local path = prefix .. tostring(key)
      if RETIRED[path] then
        problems[#problems + 1] = path .. ': ' .. RETIRED[path]
      elseif type(defaults) ~= 'table' or defaults[key] == nil then
        problems[#problems + 1] = path .. ': unknown option'
      elseif type(value) == 'table' and type(defaults[key]) == 'table' and not (prefix == '' and FREE_FORM[key])
        and not vim.islist(value) then
        walk(value, defaults[key], path .. '.')
      end
    end
  end
  if type(user_config) == 'table' then walk(user_config, M.defaults(), '') end
  table.sort(problems)
  return problems
end

---Get a configuration value
---@param key string Configuration key
---@return any Configuration value
function M.get(key)
  local config = require("enhance").config or M.defaults()
  return config[key]
end

---Toggle result formatting on/off
---@return boolean New state
function M.toggle_formatting()
  local enhance = require("enhance")
  local current = enhance.config.format_results
  enhance.config.format_results = not current

  local state = enhance.config.format_results and "enabled" or "disabled"
  vim.notify(string.format("Result formatting %s", state), vim.log.levels.INFO)

  return enhance.config.format_results
end

-- Expose for testing
M._validate_connection = M.validate_connection
M._validate_config = M.validate_config
M._load_connections = M.load_connections
M._parse_sqlite_url = parse_sqlite_url
M._parse_sqlserver_url = parse_sqlserver_url
M._parse_mysql_url = parse_mysql_url
M._parse_postgres_url = parse_postgres_url
M._parse_connection_url = parse_connection_url
M._warn_if_readable = function(path) return warn_if_readable(path) end
M._reset_readable_warnings = function() warned_readable = {} end

return M
