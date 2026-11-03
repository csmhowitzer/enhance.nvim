-- enhance.nvim - Connection Explorer
-- Tree-based database connection browser with drawer UI

local M = {}

---@type number? Window ID for explorer drawer
local explorer_win = nil

---@type number? Buffer ID for explorer
local explorer_buf = nil

---@type number? Existing tab where enhance workspace is active
local explorer_tab = nil

---@type number? Original editor buffer replaced by the welcome page
local initial_editor_buf = nil

---@type integer? Autocmd group for the active workspace
local workspace_autocmd_group = nil

---@type number? Window ID for query editor
local query_editor_win = nil

---@type number? Window ID for results display
local results_win = nil

---@type table? Currently active database connection
local active_connection = nil
local probe_revision, probe_process = 0, nil
local script_revision, script_jobs = 0, {}

---@type boolean Whether enhance workspace has been initialized
local workspace_initialized = false

---@type table<string, boolean> Expanded state for tree nodes
local expanded = {}

---@type table<string, string[]> Cached table lists per connection
local table_cache = {}

---@type table<string, string[]> Cached object lists (views/procedures/functions/temp_tables) per connection
local object_cache = {}

---Database capabilities per normalized db type
---@type table<string, table>
local db_capabilities = {
	sqlite     = { views = true,  procedures = false, functions = false, global_temp_tables = false },
	sqlserver  = { views = true,  procedures = true,  functions = true,  global_temp_tables = true  },
	mssql      = { views = true,  procedures = true,  functions = true,  global_temp_tables = true  },
	mysql      = { views = true,  procedures = true,  functions = true,  global_temp_tables = false },
	mariadb    = { views = true,  procedures = true,  functions = true,  global_temp_tables = false },
	postgres   = { views = true,  procedures = true,  functions = true,  global_temp_tables = false },
	postgresql = { views = true,  procedures = true,  functions = true,  global_temp_tables = false },
}

---@type table<string, table[]> Tracked buffers per connection
-- Format: { ["example.db"] = { {bufnr=5, filepath="/path/to/file.sql"}, ... } }
local connection_buffers = {}

---@type table<string, integer> Hidden dashboard buffers, keyed by connection name
local dashboard_buffers = {}
local table_dashboard_buffers = {}
local table_dashboard_versions = {}
local dashboard_rows = {}
local dashboard_database_size = {}
local dashboard_pinned_rows = {}
local dashboard_pinned_details = {}
local dashboard_needs_update = {}
local dashboard_revision = {}
local table_dashboard_revision = 0
local tmp_sequence = 0

---@type integer? Last results buffer number
local last_results_buf = nil

---The node shown on each explorer line (line number -> node), built together with the lines by
---build_explorer_content(), so actions never have to guess a node from its text
---@type table<integer, table>
local explorer_rows = {}

local line_spans -- defined with the explorer highlights below
local activate, step_sibling, back_to_parent -- explorer keys, defined before M.start

---The explorer node on a line: { type, conn_name, table_name / view_name / proc_name / func_name /
---buffer_name / query_name, ... }
---@param line_num integer
---@return table?
local function node_at(line_num)
	return explorer_rows[line_num]
end

---Identity of a node across redraws (its type, connection and object)
---@param node table?
---@return string?
local function node_key(node)
	if not node then return nil end
	return table.concat({ node.type, node.conn_name or "", node.table_name or node.view_name or node.proc_name
		or node.func_name or node.buffer_name or node.query_name or "" }, "\0")
end

---Get connection-specific tmp directory
---@param connection table
---@param kind string
---@return string? directory
---Storage directories already created this session
---@type table<string, true>
local ensured_dirs = {}

local function storage_dir(connection, kind)
  local valid, err = require('enhance.config').validate_storage_name(connection.name)
  if not valid then
    vim.notify(err, vim.log.levels.ERROR)
    return nil
  end
  local dir = vim.fn.stdpath('data') .. '/enhance.nvim/' .. connection.name .. '/' .. kind
  -- The explorer asks on every redraw: once created, one stat confirms it's still there (mkdir -p stats
  -- each path component)
  if ensured_dirs[dir] and vim.uv.fs_stat(dir) then return dir end
  local ok, result = pcall(vim.fn.mkdir, dir, 'p')
  if not ok or (result ~= 0 and result ~= 1) or vim.fn.isdirectory(dir) ~= 1 then
    vim.notify('Failed to create Enhance ' .. kind .. ' directory: ' .. dir, vim.log.levels.ERROR)
    return nil
  end
  ensured_dirs[dir] = true
  return dir
end

---Allocate a unique tmp filename without overwriting disk files or reusing open buffers.
---@param connection table
---@param context string
---@return string? filepath
local function next_tmp_filename(connection, context)
  local dir = storage_dir(connection, 'tmp')
  if not dir then return nil end
  context = context:gsub('[^%w._-]', '_'):sub(1, 100)
  local timestamp = os.date('%m%d%H%M%S')
  for _ = 1, 1000 do
    tmp_sequence = tmp_sequence + 1
    local path = string.format('%s/%s-%06d-%s.sql', dir, timestamp, tmp_sequence, context)
    if not vim.uv.fs_stat(path) and vim.fn.bufnr(path) == -1 then return path end
  end
  vim.notify('Could not allocate a unique Enhance tmp filename', vim.log.levels.ERROR)
  return nil
end

---Get connection-specific tmp directory
---@param connection table Database connection
---@return string? tmp_dir Path to tmp directory, or nil on error
local function get_connection_tmp_dir(connection)
	return storage_dir(connection, 'tmp')
end

---Get connection-specific queries directory
---@param connection table Database connection
---@return string? queries_dir Path to queries directory, or nil on error
local function get_connection_queries_dir(connection)
	return storage_dir(connection, 'queries')
end

---Check if filepath is in tmp directory
---@param filepath string Full path to file
---@return boolean is_tmp True if file is in tmp directory
local function is_tmp_file(filepath)
	local root = vim.fn.stdpath('data') .. '/enhance.nvim/'
	return filepath:sub(1, #root) == root
		and filepath:sub(#root + 1):match('^[^/]+/tmp/[^/]+%.sql$') ~= nil
end

---Is this an enhance query file (tmp or saved) inside enhance's own storage? Delete and rename only ever
---touch these, never a file elsewhere on disk.
---@param filepath string
---@return boolean
local function is_query_file(filepath)
	if type(filepath) ~= 'string' or filepath == '' then return false end
	local root = vim.fn.resolve(vim.fn.fnamemodify(vim.fn.stdpath('data') .. '/enhance.nvim', ':p'))
	local path = vim.fn.resolve(vim.fn.fnamemodify(filepath, ':p'))
	root = root:gsub('/$', '') .. '/'
	if path:sub(1, #root) ~= root then return false end
	-- <connection>/<tmp|queries>/<name>.sql
	local kind = path:sub(#root + 1):match('^[^/]+/([^/]+)/[^/]+%.sql$')
	return kind == 'tmp' or kind == 'queries'
end

---A query file name typed by the user: one plain name, no path parts or control characters
---@param input string
---@return boolean
local function valid_query_name(input)
	return input ~= '.' and input ~= '..' and not input:find('/', 1, true)
		and not input:find('\\', 1, true) and not input:find('%c')
end

---Delete temporary query files older than `days` that no buffer has open, for every connection
---(enhance's own tmp folders only; saved queries are never touched)
---@param days integer
---@param now integer? seconds since the epoch (tests)
---@return integer removed
local function prune_tmp_files(days, now)
	local root = vim.fn.stdpath("data") .. "/enhance.nvim"
	local cutoff = (now or os.time()) - days * 86400
	local removed = 0
	local conns = vim.uv.fs_scandir(root)
	while conns do
		local conn_dir, kind = vim.uv.fs_scandir_next(conns)
		if not conn_dir then break end
		local tmp = root .. "/" .. conn_dir .. "/tmp"
		local files = kind == "directory" and vim.uv.fs_scandir(tmp)
		while files do
			local name = vim.uv.fs_scandir_next(files)
			if not name then break end
			local path = tmp .. "/" .. name
			local stat = vim.uv.fs_stat(path)
			if stat and stat.type == "file" and stat.mtime.sec < cutoff and is_tmp_file(path)
				and is_query_file(path) and vim.fn.bufnr(path) == -1 then
				if os.remove(path) then removed = removed + 1 end
			end
		end
	end
	return removed
end

---Extract connection name from tmp filepath
---@param filepath string Full path to tmp file
---@return string? conn_name Connection name or nil
local function get_connection_from_tmp_path(filepath)
	if not is_tmp_file(filepath) then return nil end
	local root = vim.fn.stdpath('data') .. '/enhance.nvim/'
	return filepath:sub(#root + 1):match('^([^/]+)/tmp/')
end

---Add buffer to tracking for a connection
---@param conn_name string Connection name
---@param bufnr number Buffer number
---@param filepath string Full path to buffer file
local function add_buffer_to_tracking(conn_name, bufnr, filepath)
	if not connection_buffers[conn_name] then
		connection_buffers[conn_name] = {}
	end

	-- Check if already tracked
	for _, buf_info in ipairs(connection_buffers[conn_name]) do
		if buf_info.bufnr == bufnr then
			return -- Already tracked
		end
	end

	table.insert(connection_buffers[conn_name], {
		bufnr = bufnr,
		filepath = filepath,
		result_bufnr = nil, -- Associated result buffer (if any)
		result_timestamp = nil, -- Timestamp of last execution (for display)
	})
end

---Associate result buffer with query buffer
---@param query_bufnr number Query buffer number
---@param result_bufnr number Result buffer number
---@param timestamp string Timestamp of execution (HH:MM:SS)
local function associate_result_buffer(query_bufnr, result_bufnr, timestamp)
	-- First try to find existing tracking entry
	for _, buffers in pairs(connection_buffers) do
		for _, buf_info in ipairs(buffers) do
			if buf_info.bufnr == query_bufnr then
				buf_info.result_bufnr = result_bufnr
				buf_info.result_timestamp = timestamp
				return
			end
		end
	end

	-- If not found, add to tracking (buffer might have been opened before tracking was added)
	-- Get buffer's connection and filepath
	local buf_conn = vim.b[query_bufnr].enhance_connection
	if buf_conn then
		local filepath = vim.api.nvim_buf_get_name(query_bufnr)
		if filepath and filepath ~= "" then
			add_buffer_to_tracking(buf_conn.name, query_bufnr, filepath)
			-- Now associate the result
			if connection_buffers[buf_conn.name] then
				for _, buf_info in ipairs(connection_buffers[buf_conn.name]) do
					if buf_info.bufnr == query_bufnr then
						buf_info.result_bufnr = result_bufnr
						buf_info.result_timestamp = timestamp
						return
					end
				end
			end
		end
	end
end

---Get result buffer info for a query buffer
---@param query_bufnr number Query buffer number
---@return number?, string? result_bufnr, timestamp
local function get_result_buffer_info(query_bufnr)
	for _, buffers in pairs(connection_buffers) do
		for _, buf_info in ipairs(buffers) do
			if buf_info.bufnr == query_bufnr then
				return require("enhance.pairing").results_for(query_bufnr) or buf_info.result_bufnr,
					buf_info.result_timestamp
			end
		end
	end
	return require("enhance.pairing").results_for(query_bufnr), nil -- a query the explorer doesn't list
end

---Get query buffer for a result buffer (reverse lookup)
---@param result_bufnr number Result buffer number
---@return number? query_bufnr Query buffer number
local function get_query_buffer_for_result(result_bufnr)
	for _, buffers in pairs(connection_buffers) do
		for _, buf_info in ipairs(buffers) do
			if buf_info.result_bufnr == result_bufnr then
				return buf_info.bufnr
			end
		end
	end
	return nil
end

---Remove buffer from tracking (also deletes associated result buffer)
---@param bufnr number Buffer number to remove
local function remove_buffer_from_tracking(bufnr)
	for conn_name, buffers in pairs(connection_buffers) do
		for i, buf_info in ipairs(buffers) do
			if buf_info.bufnr == bufnr then
				-- Delete associated result buffer if it exists
				if buf_info.result_bufnr and vim.api.nvim_buf_is_valid(buf_info.result_bufnr) then
					vim.api.nvim_buf_delete(buf_info.result_bufnr, { force = true })
				end
				table.remove(buffers, i)
				return
			end
		end
	end
end

---Clean up invalid buffers from tracking table
---Removes entries for buffers that are no longer valid
local function cleanup_invalid_buffers()
	for conn_name, buffers in pairs(connection_buffers) do
		local i = 1
		while i <= #buffers do
			local buf_info = buffers[i]
			if not vim.api.nvim_buf_is_valid(buf_info.bufnr) then
				-- Clean up associated result buffer if it exists
				if buf_info.result_bufnr and vim.api.nvim_buf_is_valid(buf_info.result_bufnr) then
					vim.api.nvim_buf_delete(buf_info.result_bufnr, { force = true })
				end
				table.remove(buffers, i)
			-- Don't increment i, check same index again
			else
				i = i + 1
			end
		end
	end
end

---Get all buffers for a connection (sorted by timestamp, newest first)
---Shows both files on disk AND tracked buffers not yet saved
---Merges with tracking data to include result buffer info
---@param conn_name string Connection name
---@return table[] buffers List of file info tables with result tracking data
local function get_buffers_for_connection(conn_name)
	local connections = require("enhance.connections")
	local conn = connections.get_connection(conn_name)
	if not conn then
		return {}
	end

	local tmp_dir = get_connection_tmp_dir(conn)
	if not tmp_dir then return {} end
	local files = vim.fn.glob(tmp_dir .. "/*.sql", false, true)

	-- Start with files on disk
	local buffers = {}
	local seen_paths = {}

	for _, filepath in ipairs(files) do
		seen_paths[filepath] = true
		local bufnr = vim.fn.bufnr(filepath)

		-- Look up tracking data
		local result_bufnr, result_timestamp
		if bufnr ~= -1 then
			result_bufnr, result_timestamp = get_result_buffer_info(bufnr)
		else
			if connection_buffers[conn_name] then
				for _, tracked_buf in ipairs(connection_buffers[conn_name]) do
					if tracked_buf.filepath == filepath then
						result_bufnr = tracked_buf.result_bufnr
						result_timestamp = tracked_buf.result_timestamp
						break
					end
				end
			end
		end

		table.insert(buffers, {
			bufnr = bufnr,
			filepath = filepath,
			result_bufnr = result_bufnr,
			result_timestamp = result_timestamp,
		})
	end

	-- Add tracked buffers that aren't on disk yet (new unsaved queries)
	if connection_buffers[conn_name] then
		for _, tracked_buf in ipairs(connection_buffers[conn_name]) do
			if not seen_paths[tracked_buf.filepath] and vim.api.nvim_buf_is_valid(tracked_buf.bufnr) then
				table.insert(buffers, {
					bufnr = tracked_buf.bufnr,
					filepath = tracked_buf.filepath,
					result_bufnr = tracked_buf.result_bufnr,
					result_timestamp = tracked_buf.result_timestamp,
				})
			end
		end
	end

	-- Sort by file modification time (newest first), with unsaved buffers at top; each file is stat'ed
	-- once, not on every comparison
	local mtime = {}
	for _, buffer in ipairs(buffers) do
		mtime[buffer.filepath] = vim.fn.getftime(buffer.filepath)
	end
	table.sort(buffers, function(a, b)
		local time_a = mtime[a.filepath]
		local time_b = mtime[b.filepath]
		-- Files that don't exist yet (time = -1) should appear first
		if time_a == -1 and time_b ~= -1 then
			return true
		end
		if time_a ~= -1 and time_b == -1 then
			return false
		end
		return time_a > time_b
	end)

	return buffers
end

---Extract display name from filepath
---@param filepath string Full path to file
---@return string display_name Filename without path and extension
local function get_buffer_display_name(filepath)
	local filename = vim.fn.fnamemodify(filepath, ":t") -- Get filename only
	return filename:gsub("%.sql$", "") -- Remove .sql extension
end

---Get all saved queries for a connection (sorted alphabetically)
---Scans queries directory to show ALL saved query files
---@param conn_name string Connection name
---@return table[] queries List of file info tables
local function get_saved_queries_for_connection(conn_name)
	local connections = require("enhance.connections")
	local conn = connections.get_connection(conn_name)
	if not conn then
		return {}
	end

	local queries_dir = get_connection_queries_dir(conn)
	if not queries_dir then return {} end
	local files = vim.fn.glob(queries_dir .. "/*.sql", false, true)

	local queries = {}
	for _, filepath in ipairs(files) do
		-- Get buffer number if file is open, otherwise use -1
		local bufnr = vim.fn.bufnr(filepath)
		table.insert(queries, {
			bufnr = bufnr,
			filepath = filepath,
		})
	end

	-- Sort alphabetically by filename (glob returns full paths in one directory)
	table.sort(queries, function(a, b)
		return vim.fs.basename(a.filepath) < vim.fs.basename(b.filepath)
	end)

	return queries
end

---Detect Nerd Font support
---@return boolean
local function has_nerd_font()
	if vim.g.have_nerd_font ~= nil then
		return vim.g.have_nerd_font
	end

	-- Test if Nerd Font characters render as single-width
	local test_chars = { "󰆼", "󰘦", "󰢱" }
	for _, char in ipairs(test_chars) do
		if vim.fn.strdisplaywidth(char) == 1 then
			vim.g.have_nerd_font = true
			return true
		end
	end

	vim.g.have_nerd_font = false
	return false
end

local refresh_explorer
local refresh_pending = false

---Redraw the explorer once on the next tick, however many async results arrive in the meantime
local function schedule_refresh()
	if refresh_pending then return end
	refresh_pending = true
	vim.schedule(function()
		refresh_pending = false
		if M.is_open() then refresh_explorer() end
	end)
end
local catalog_jobs = {}
local catalog_listeners = {}
local catalog_revision = 0

-- Explorer rendering reads cached metadata immediately and refreshes each category
-- when its independent CLI lookup completes. Explicit compatibility lookups stay sync.
local function catalog_lookup(cache, key, cmd, connection, db_type, parse, async, on_complete)
	if not async then
		local output, code = require('enhance.db.cli_credentials').system(cmd, connection, db_type)
		local values = code == 0 and parse(output) or {}
		cache[key] = values
		return values
	end
	if cache[key] then return cache[key] end
	if on_complete then
		catalog_listeners[key] = catalog_listeners[key] or {}
		table.insert(catalog_listeners[key], on_complete)
	end
	if catalog_jobs[key] then return {} end
	local revision = catalog_revision
	local ok, process = pcall(vim.system, cmd, {
		env = require('enhance.db.cli_credentials').env(connection, db_type),
		text = true, timeout = 30000,
	}, function(result)
		vim.schedule(function()
			if revision ~= catalog_revision then return end
			catalog_jobs[key] = nil
			cache[key] = result.code == 0 and parse(result.stdout or '') or {}
			schedule_refresh() -- catalog lookups finish in bursts: one rebuild for all of them
			for _, listener in ipairs(catalog_listeners[key] or {}) do listener() end
			catalog_listeners[key] = nil
		end)
	end)
	if not ok or not process then
		cache[key] = {}
		catalog_listeners[key] = nil
		vim.notify('Failed to start database catalog CLI', vim.log.levels.WARN)
	else
		catalog_jobs[key] = process
	end
	return {}
end

---Where the tree's lists come from: "catalog" (enhance.catalog through the helper; default) or "cli"
---@return string
local function explorer_source()
	local ok, enhance = pcall(require, "enhance")
	local config = ok and type(enhance.get_config) == "function" and enhance.get_config() or nil
	return type(config) == "table" and config.explorer_source or "catalog"
end

local catalog_waiters = {} -- callbacks waiting for a connection's catalog
local catalog_failures = {} -- connections whose catalog failure was already reported
vim.api.nvim_create_autocmd("User", {
	group = vim.api.nvim_create_augroup("EnhanceExplorerCatalog", { clear = true }),
	pattern = "EnhanceCatalogReady",
	callback = function(args)
		-- a (re)loaded catalog replaces this connection's lists
		local name = args.data and args.data.connection
		if name then
			table_cache["tables:" .. name] = nil
			for _, kind in ipairs({ "views", "procedures", "functions" }) do object_cache[kind .. ":" .. name] = nil end
		end
		local waiting = catalog_waiters
		catalog_waiters = {}
		for _, callback in ipairs(waiting) do pcall(callback) end
		schedule_refresh()
	end,
})

---A tree list from enhance.catalog: nil when this connection's lists don't come from the catalog (SQLite, or
---explorer_source = "cli"); {} while it loads (the tree redraws when it's ready)
---@param connection table
---@param kind "tables"|"views"|"procedures"|"functions"
---@param on_complete function?
---@return string[]?
local function from_catalog(connection, kind, on_complete)
	local catalog = require("enhance.catalog")
	if explorer_source() ~= "catalog" or not catalog.supports(connection) then return nil end
	local cat = catalog.get(connection)
	if not cat then
		local err = catalog.error(connection)
		if err then
			if not catalog_failures[connection.name] then
				catalog_failures[connection.name] = true
				vim.notify("Enhance: couldn't load " .. connection.name .. "'s tables: " .. err, vim.log.levels.WARN)
			end
		elseif on_complete then
			table.insert(catalog_waiters, on_complete)
		end
		return {}
	end
	catalog_failures[connection.name] = nil
	local db_type = connection.type:lower():gsub("[%s%-_]", "")
	local identity = require("enhance.db.object_identity")
	-- MySQL lists one database, so its names carry no schema (as SHOW TABLES did)
	local function label(schema, name)
		return identity.label((db_type ~= "mysql" and db_type ~= "mariadb") and schema or nil, name, db_type)
	end
	local out = {}
	if kind == "tables" or kind == "views" then
		local want = kind == "tables" and "table" or "view"
		for _, t in ipairs(cat.tables) do
			if t.kind == want then out[#out + 1] = label(t.schema, t.name) end
		end
	else
		local want = kind == "procedures" and "procedure" or "function"
		for _, r in ipairs(cat.routines) do
			if r.kind == want then out[#out + 1] = label(r.schema, r.name) end
		end
	end
	return out
end

---A small list straight from the helper (not cached in the catalog: SQL Server's global temp tables come and
---go). Same contract as catalog_lookup: cached rows now, {} while it runs, then the tree redraws.
---@param cache table
---@param key string
---@param connection table
---@param query string One column of names
---@return string[]
local function helper_lookup(cache, key, connection, query)
	if cache[key] then return cache[key] end
	if catalog_jobs[key] then return {} end
	local revision = catalog_revision
	local runner = require("enhance.helper_runner").new()
	catalog_jobs[key] = { kill = function() runner:cancel() end }
	runner:run(connection, query, function(response)
		if revision ~= catalog_revision then return end
		catalog_jobs[key] = nil
		local names = {}
		local parsed = response and response.ok and response.parsed_result
		for _, row in ipairs(parsed and parsed.rows or {}) do
			if row[1] ~= vim.NIL then names[#names + 1] = row[1] end
		end
		cache[key] = names
		schedule_refresh()
	end)
	return {}
end

---Fetch table names from database
---@param connection table Database connection
---@param force_refresh boolean? Force refresh (skip cache)
---@return string[] tables List of table names
local function fetch_tables(connection, force_refresh, async, on_complete)
	local cache_key = "tables:" .. connection.name

	-- Return cached if available (unless force_refresh is true)
	if not force_refresh and table_cache[cache_key] then
		return table_cache[cache_key]
	end

	local tables = {}
	local listed = from_catalog(connection, "tables", on_complete)
	if listed then
		table_cache[cache_key] = #listed > 0 and listed or nil -- not cached while loading
		return listed
	end
	local db_type = connection.type:lower():gsub("[%s%-_]", "")

	if db_type == "sqlite" then
		-- SQLite: Query sqlite_master
		local db_path = vim.fn.expand(connection.path)
		local cmd = {
			"sqlite3",
			db_path,
			"SELECT name FROM sqlite_master WHERE type='table' ORDER BY name;",
		}
		return catalog_lookup(table_cache, cache_key, cmd, connection, db_type, function(output)
			local items = {}
			for line in output:gmatch("[^\r\n]+") do
				if line ~= "" then table.insert(items, line) end
			end
			return items
		end, async, on_complete)
	elseif db_type == "sqlserver" or db_type == "mssql" then
		-- SQL Server: Query INFORMATION_SCHEMA
		local cmd = {
			"sqlcmd",
			"-S",
			connection.server or connection.host,
			"-d",
			connection.database,
			"-h",
			"-1", -- Remove headers
			"-W", -- Remove trailing spaces
		}

		if connection.user or connection.username then
			table.insert(cmd, "-U")
			table.insert(cmd, connection.user or connection.username)
		else
			table.insert(cmd, "-E") -- Windows authentication
		end

		-- Trust server certificate (for self-signed certs)
		if connection.trust_server_certificate == true then -- one rule everywhere: check certificates unless told not to
			table.insert(cmd, "-C")
		end

		table.insert(cmd, "-Q")
		table.insert(
			cmd,
			"SELECT QUOTENAME(TABLE_SCHEMA) + '.' + QUOTENAME(TABLE_NAME) FROM INFORMATION_SCHEMA.TABLES WHERE TABLE_TYPE = 'BASE TABLE' ORDER BY TABLE_SCHEMA, TABLE_NAME;"
		)

		return catalog_lookup(table_cache, cache_key, cmd, connection, db_type, function(output)
			local items = {}
			for line in output:gmatch("[^\r\n]+") do
				local trimmed = line:match("^%s*(.-)%s*$")
				if trimmed ~= "" and not trimmed:match("^%(") then
					table.insert(items, trimmed)
				end
			end
			return items
		end, async, on_complete)
	elseif db_type == "mysql" or db_type == "mariadb" then
		-- MySQL: SHOW TABLES
		local cmd = require('enhance.db.mysql').build_cmd(connection,
			{ query = "SHOW TABLES;", flags = { "-N", "-s" } })

		return catalog_lookup(table_cache, cache_key, cmd, connection, db_type, function(output)
			local items = {}
			for line in output:gmatch("[^\r\n]+") do
				if line ~= "" then
					table.insert(items, require('enhance.db.object_identity').label(nil, line, db_type))
				end
			end
			return items
		end, async, on_complete)
	elseif db_type == "postgres" or db_type == "postgresql" then
		-- PostgreSQL: Query pg_tables
		local cmd = require('enhance.db.postgres').build_cmd(connection,
			{ query = [[SELECT '"' || replace(schemaname, '"', '""') || '"."' || replace(tablename, '"', '""') || '"' FROM pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema') AND schemaname NOT LIKE 'pg_toast%' ORDER BY schemaname, tablename;]],
				flags = { "-t", "-A" } })

		return catalog_lookup(table_cache, cache_key, cmd, connection, db_type, function(output)
			local items = {}
			for line in output:gmatch("[^\r\n]+") do
				if line ~= "" then
					table.insert(items, line)
				end
			end
			return items
		end, async, on_complete)
	end

	-- Cache the result
	table_cache[cache_key] = tables
	return tables
end

---Get capability flags for a connection's database type
---@param connection table Database connection
---@return table caps Capability flags {views, procedures, functions, global_temp_tables}
local function get_db_capabilities(connection)
	local db_type = connection.type:lower():gsub("[%s%-_]", "")
	return db_capabilities[db_type]
		or { views = false, procedures = false, functions = false, global_temp_tables = false }
end

---Fetch views for a connection (SQL Server only for now)
---@param connection table Database connection
---@param force_refresh boolean? Force cache refresh
---@return string[] views List of view names
local function fetch_views(connection, force_refresh, async, on_complete)
	local cache_key = "views:" .. connection.name
	if not force_refresh and object_cache[cache_key] then
		return object_cache[cache_key]
	end

	local views = {}
	local listed = from_catalog(connection, "views", on_complete)
	if listed then
		object_cache[cache_key] = #listed > 0 and listed or nil -- not cached while loading
		return listed
	end
	local db_type = connection.type:lower():gsub("[%s%-_]", "")

	if db_type == "sqlserver" or db_type == "mssql" then
		local cmd = {
			"sqlcmd",
			"-S", connection.server or connection.host,
			"-d", connection.database,
			"-h", "-1",
			"-W",
		}
		if connection.user or connection.username then
			table.insert(cmd, "-U")
			table.insert(cmd, connection.user or connection.username)
		else
			table.insert(cmd, "-E")
		end
		if connection.trust_server_certificate == true then -- one rule everywhere: check certificates unless told not to
			table.insert(cmd, "-C")
		end
		table.insert(cmd, "-Q")
		table.insert(cmd, "SELECT QUOTENAME(TABLE_SCHEMA) + '.' + QUOTENAME(TABLE_NAME) FROM INFORMATION_SCHEMA.VIEWS ORDER BY TABLE_SCHEMA, TABLE_NAME;")
		return catalog_lookup(object_cache, cache_key, cmd, connection, db_type, function(output)
			local items = {}
			for line in output:gmatch("[^\r\n]+") do
				local trimmed = line:match("^%s*(.-)%s*$")
				if trimmed ~= "" and not trimmed:match("^%(") then
					table.insert(items, trimmed)
				end
			end
			return items
		end, async, on_complete)
	end

	object_cache[cache_key] = views
	return views
end

---Fetch stored procedures for a connection (SQL Server only for now)
---@param connection table Database connection
---@param force_refresh boolean? Force cache refresh
---@return string[] procs List of procedure names
local function fetch_procedures(connection, force_refresh, async)
	local cache_key = "procedures:" .. connection.name
	if not force_refresh and object_cache[cache_key] then
		return object_cache[cache_key]
	end

	local procs = {}
	local listed = from_catalog(connection, "procedures")
	if listed then
		object_cache[cache_key] = #listed > 0 and listed or nil -- not cached while loading
		return listed
	end
	local db_type = connection.type:lower():gsub("[%s%-_]", "")

	if db_type == "sqlserver" or db_type == "mssql" then
		local cmd = {
			"sqlcmd",
			"-S", connection.server or connection.host,
			"-d", connection.database,
			"-h", "-1",
			"-W",
		}
		if connection.user or connection.username then
			table.insert(cmd, "-U")
			table.insert(cmd, connection.user or connection.username)
		else
			table.insert(cmd, "-E")
		end
		if connection.trust_server_certificate == true then -- one rule everywhere: check certificates unless told not to
			table.insert(cmd, "-C")
		end
		table.insert(cmd, "-Q")
		table.insert(
			cmd,
			"SELECT QUOTENAME(ROUTINE_SCHEMA) + '.' + QUOTENAME(ROUTINE_NAME) FROM INFORMATION_SCHEMA.ROUTINES WHERE ROUTINE_TYPE = 'PROCEDURE' ORDER BY ROUTINE_SCHEMA, ROUTINE_NAME;"
		)
		return catalog_lookup(object_cache, cache_key, cmd, connection, db_type, function(output)
			local items = {}
			for line in output:gmatch("[^\r\n]+") do
				local trimmed = line:match("^%s*(.-)%s*$")
				if trimmed ~= "" and not trimmed:match("^%(") then
					table.insert(items, trimmed)
				end
			end
			return items
		end, async)
	end

	object_cache[cache_key] = procs
	return procs
end

---Fetch user-defined functions for a connection (SQL Server only for now)
---@param connection table Database connection
---@param force_refresh boolean? Force cache refresh
---@return string[] funcs List of function names
local function fetch_functions(connection, force_refresh, async)
	local cache_key = "functions:" .. connection.name
	if not force_refresh and object_cache[cache_key] then
		return object_cache[cache_key]
	end

	local funcs = {}
	local listed = from_catalog(connection, "functions")
	if listed then
		object_cache[cache_key] = #listed > 0 and listed or nil -- not cached while loading
		return listed
	end
	local db_type = connection.type:lower():gsub("[%s%-_]", "")

	if db_type == "sqlserver" or db_type == "mssql" then
		local cmd = {
			"sqlcmd",
			"-S", connection.server or connection.host,
			"-d", connection.database,
			"-h", "-1",
			"-W",
		}
		if connection.user or connection.username then
			table.insert(cmd, "-U")
			table.insert(cmd, connection.user or connection.username)
		else
			table.insert(cmd, "-E")
		end
		if connection.trust_server_certificate == true then -- one rule everywhere: check certificates unless told not to
			table.insert(cmd, "-C")
		end
		table.insert(cmd, "-Q")
		table.insert(
			cmd,
			"SELECT QUOTENAME(ROUTINE_SCHEMA) + '.' + QUOTENAME(ROUTINE_NAME) FROM INFORMATION_SCHEMA.ROUTINES WHERE ROUTINE_TYPE = 'FUNCTION' ORDER BY ROUTINE_SCHEMA, ROUTINE_NAME;"
		)
		return catalog_lookup(object_cache, cache_key, cmd, connection, db_type, function(output)
			local items = {}
			for line in output:gmatch("[^\r\n]+") do
				local trimmed = line:match("^%s*(.-)%s*$")
				if trimmed ~= "" and not trimmed:match("^%(") then
					table.insert(items, trimmed)
				end
			end
			return items
		end, async)
	end

	object_cache[cache_key] = funcs
	return funcs
end

---Fetch global temp tables (##) for a connection (SQL Server only)
---@param connection table Database connection
---@param force_refresh boolean? Force cache refresh
---@return string[] temp_tables List of global temp table names
local function fetch_temp_tables(connection, force_refresh, async)
	local cache_key = "temp_tables:" .. connection.name
	if not force_refresh and object_cache[cache_key] then
		return object_cache[cache_key]
	end

	local temp_tables = {}
	local db_type = connection.type:lower():gsub("[%s%-_]", "")

	if (db_type == "sqlserver" or db_type == "mssql") and explorer_source() == "catalog" then
		return helper_lookup(object_cache, cache_key, connection,
			"SET NOCOUNT ON; SELECT name FROM tempdb.sys.tables WHERE name LIKE '##%' ORDER BY name;")
	elseif db_type == "sqlserver" or db_type == "mssql" then
		local cmd = {
			"sqlcmd",
			"-S", connection.server or connection.host,
			"-d", connection.database,
			"-h", "-1",
			"-W",
		}
		if connection.user or connection.username then
			table.insert(cmd, "-U")
			table.insert(cmd, connection.user or connection.username)
		else
			table.insert(cmd, "-E")
		end
		if connection.trust_server_certificate == true then -- one rule everywhere: check certificates unless told not to
			table.insert(cmd, "-C")
		end
		table.insert(cmd, "-Q")
		table.insert(cmd, "SELECT name FROM tempdb.sys.tables WHERE name LIKE '##%' ORDER BY name;")
		return catalog_lookup(object_cache, cache_key, cmd, connection, db_type, function(output)
			local items = {}
			for line in output:gmatch("[^\r\n]+") do
				local trimmed = line:match("^%s*(.-)%s*$")
				if trimmed ~= "" and not trimmed:match("^%(") then
					table.insert(items, trimmed)
				end
			end
			return items
		end, async)
	end

	object_cache[cache_key] = temp_tables
	return temp_tables
end

---Get icon for database type
---@param db_type string Database type (sqlite, sqlserver, mysql, postgres)
---@return string icon Icon character
local function get_db_icon(db_type)
	if has_nerd_font() then
		-- Normalize type names
		local normalized = db_type:lower():gsub("[%s%-_]", "")

		if normalized == "sqlite" then
			return "" -- nf-md-database (SQLite)
		elseif normalized == "sqlserver" or normalized == "mssql" or normalized == "tsql" then
			return "󰘐" -- nf-md-microsoft (SQL Server)
		elseif normalized == "mysql" or normalized == "mariadb" then
			return "" -- nf-dev-mysql
		elseif normalized == "postgres" or normalized == "postgresql" then
			return "" -- nf-dev-postgresql
		else
			return "󰆼" -- default database icon
		end
	else
		-- Unicode fallbacks
		if db_type:lower():match("sqlite") then
			return "🗄️"
		elseif db_type:lower():match("sql") or db_type:lower():match("mssql") then
			return "🔷" -- SQL Server
		elseif db_type:lower():match("mysql") then
			return "🐬" -- MySQL (dolphin)
		elseif db_type:lower():match("postgres") then
			return "🐘" -- PostgreSQL (elephant)
		else
			return "🗄️"
		end
	end
end

---Get expand/collapse arrow icon
---@param is_expanded boolean Whether node is expanded
---@return string arrow Arrow character
local function get_arrow_icon(is_expanded)
	return is_expanded and "▼" or "▶"
end

---Get icon for tree node type
---@param node_type string Node type (connection, tables, saved, table, new_query, table_subitem, buffer, saved_query, result, views, view, procedures, procedure, functions, function, temp_tables, temp_table)
---@return string icon Icon character
local function get_node_icon(node_type)
	if node_type == "tables" then
		return "󰓱" -- vim-dadbod-ui tables folder icon
	elseif node_type == "saved" then
		return "" -- vim-dadbod-ui saved queries folder icon (folder, not disk)
	elseif node_type == "table" then
		return "󰓫" -- vim-dadbod-ui table icon
	elseif node_type == "new_query" then
		return "󰓰" -- vim-dadbod-ui new query icon
	elseif node_type == "dashboard" then
		return "󰕮" -- connection dashboard
	elseif node_type == "table_subitem" then
		return "󰓫" -- reuse table icon for sub-items
	elseif node_type == "buffer" then
		return "" -- vim-dadbod-ui buffers folder icon
	elseif node_type == "buffer_item" then
		return "" -- vim-dadbod-ui individual buffer icon
	elseif node_type == "saved_query" then
		return "" -- vim-dadbod-ui saved query icon
	elseif node_type == "result" then
		return "󰙮" -- result/chart icon for query results
	elseif node_type == "views" or node_type == "view" then
		return "󰒉" -- nf-md-database_search (view icon)
	elseif node_type == "procedures" or node_type == "procedure" then
		return "󰊢" -- nf-md-function (procedure icon)
	elseif node_type == "functions" or node_type == "function" then
		return "󰡱" -- nf-md-lambda (function icon)
	elseif node_type == "temp_tables" then
		return "󰓱" -- reuse tables folder icon for temp tables subfolder
	elseif node_type == "temp_table" then
		return "󰓫" -- reuse table icon for temp table items
	end
	return ""
end

---Build explorer content lines
---@return string[] lines Content lines for explorer buffer
local function build_explorer_content()
	local lines, rows, spans = {}, {}, {}
	---Add a line, the node it shows (nil for headers, blanks and hints) and its colours
	local function add(line, node)
		table.insert(lines, line)
		rows[#lines] = node
		for _, span in ipairs(line_spans(line, node)) do
			table.insert(spans, { #lines, span[1], span[2], span[3] })
		end
	end
	local connections = require("enhance.connections").get_connections()
	local current = require("enhance.connections").get_current()

	-- Header
	add("Database Explorer")
	table.insert(spans, { 1, 0, #lines[1], "EnhanceExplorerTitle" })
	add("")

	-- Connections tree
	for _, conn in ipairs(connections) do
		local is_current = current and current.name == conn.name
		-- Show connection status with checkmark/X
		local status_icon = is_current and "✓" or "✗"
		local icon = get_db_icon(conn.type)
		local conn_key = "conn:" .. conn.name
		local is_expanded = expanded[conn_key]

		-- Use arrow icons for expand/collapse (consistent with folders)
		local expand_icon = is_expanded and "▼" or "▶"

		-- Connection line: status, expand arrow, db icon, name (normalized - spaces to underscores)
		add(string.format("%s %s %s %s", status_icon, expand_icon, icon, conn.name),
			{ type = "connection", conn_name = conn.name, db_type = conn.type })

		-- Expanded content
		if is_expanded then
			-- New Query option
			local new_query_icon = get_node_icon("new_query")
			add(string.format("    %s  New Query", new_query_icon), { type = "new_query", conn_name = conn.name })
			add(string.format("    %s  Dashboard", get_node_icon("dashboard")), { type = "dashboard", conn_name = conn.name })

			-- Buffers section with count
			local buffers = get_buffers_for_connection(conn.name)
			local buffers_key = conn_key .. ":buffers"
			local buffers_expanded = expanded[buffers_key]
			local buffers_arrow = get_arrow_icon(buffers_expanded)
			local buffer_icon = get_node_icon("buffer")
			add(string.format("    %s %s Buffers (%d)", buffers_arrow, buffer_icon, #buffers),
				{ type = "buffers", conn_name = conn.name })

			-- Show buffer list if expanded
			if buffers_expanded then
				for _, buf_info in ipairs(buffers) do
					local display_name = get_buffer_display_name(buf_info.filepath)
					local item_buffer_icon = get_node_icon("buffer_item")

					-- Check if this buffer has associated results (data already merged from get_buffers_for_connection)
					local has_results = buf_info.result_bufnr and vim.api.nvim_buf_is_valid(buf_info.result_bufnr)

					-- Make buffer expandable if it has results
					if has_results then
						local buffer_key = conn_key .. ":buffer:" .. display_name
						local buffer_expanded = expanded[buffer_key]
						local buffer_arrow = get_arrow_icon(buffer_expanded)
						add(string.format("        %s %s  %s", buffer_arrow, item_buffer_icon, display_name),
							{ type = "buffer_item", conn_name = conn.name, buffer_name = display_name, has_results = true })

						-- Show results child item if buffer is expanded
						if buffer_expanded then
							local result_icon = get_node_icon("result")
							add(string.format("          %s  Results (%s)", result_icon, buf_info.result_timestamp),
								{ type = "result_item", conn_name = conn.name, buffer_name = display_name, line_num = #lines + 1 })
						end
					else
						-- No results - just show buffer without arrow
						add(string.format("        %s  %s", item_buffer_icon, display_name),
							{ type = "buffer_item", conn_name = conn.name, buffer_name = display_name })
					end
				end
			end

			-- Saved queries folder with count (BEFORE Tables - vim-dadbod-ui order)
			local saved_key = conn_key .. ":saved"
			local saved_expanded = expanded[saved_key]
			local saved_arrow = get_arrow_icon(saved_expanded)
			local saved_icon = get_node_icon("saved")
			local saved_queries = get_saved_queries_for_connection(conn.name)
			add(string.format("    %s %s  Saved Queries (%d)", saved_arrow, saved_icon, #saved_queries),
				{ type = "saved", conn_name = conn.name })

			-- Show saved query list if expanded
			if saved_expanded then
				for _, query_info in ipairs(saved_queries) do
					local display_name = get_buffer_display_name(query_info.filepath)
					local saved_query_icon = get_node_icon("saved_query")
					add(string.format("        %s  %s", saved_query_icon, display_name),
						{ type = "saved_query_item", conn_name = conn.name, query_name = display_name })
				end
			end

			-- Tables folder with count
			local caps = get_db_capabilities(conn)
			local tables_key = conn_key .. ":tables"
			local tables_expanded = expanded[tables_key]
			local tables_arrow = get_arrow_icon(tables_expanded)
			local tables_icon = get_node_icon("tables")
			local tables = fetch_tables(conn, nil, true)
			local tables_count = #tables
			add(string.format("    %s %s  Tables (%d)", tables_arrow, tables_icon, tables_count),
				{ type = "tables", conn_name = conn.name })

			-- Show table list if expanded
			if tables_expanded then
				local table_icon = get_node_icon("table")
				local pins = require('enhance.dashboard_pins').list(conn)
				local pinned = {}
				for _, name in ipairs(pins) do pinned[name] = true end
				for _, table_name in ipairs(tables) do
					-- Table name with expand/collapse icon
					local table_key = conn_key .. ":table:" .. table_name
					local table_expanded = expanded[table_key]
					local table_arrow = get_arrow_icon(table_expanded)

					add(string.format("      %s %s  %s%s", table_arrow, table_icon, table_name,
						pinned[table_name] and ' 󰐃' or ''), { type = "table", conn_name = conn.name, table_name = table_name })

					-- Show table sub-items if expanded
					if table_expanded then
						local subitem_icon = get_node_icon("table_subitem")
						local function sub_item(icon, label, kind)
							add(string.format("          %s  %s", icon, label),
								{ type = kind, conn_name = conn.name, table_name = table_name })
						end
						if conn.type:lower():gsub('[%s%-_]', '') == 'sqlserver'
							or conn.type:lower():gsub('[%s%-_]', '') == 'mssql' then
							sub_item(subitem_icon, 'Dashboard', 'table_dashboard')
						end
						sub_item(pinned[table_name] and '󰐃' or '󰐄',
							pinned[table_name] and 'Unpin from dashboard' or 'Pin to dashboard', 'table_pin')
						sub_item(subitem_icon, "Columns", "table_columns")
						sub_item(subitem_icon, "List (200 rows)", "table_list")
						sub_item(subitem_icon, "Primary Keys", "table_pks")
						sub_item(subitem_icon, "Foreign Keys", "table_fks")
						sub_item(subitem_icon, "Indexes", "table_indexes")
						sub_item(subitem_icon, "CREATE Table", "table_create")
						sub_item(subitem_icon, "UPDATE Template", "table_update")
						sub_item(subitem_icon, "DROP Table", "table_drop")
						sub_item(subitem_icon, "DELETE Records", "table_delete_records")
					end
				end

				-- Global Temp Tables subfolder (SQL Server only, nested inside Tables)
				if caps.global_temp_tables then
					local temp_tables_list = fetch_temp_tables(conn, nil, true)
					local temp_key = conn_key .. ":temp_tables"
					local temp_expanded = expanded[temp_key]
					local temp_arrow = get_arrow_icon(temp_expanded)
					local temp_folder_icon = get_node_icon("temp_tables")
					add(string.format("      %s %s  Temp Tables (%d)", temp_arrow, temp_folder_icon, #temp_tables_list),
						{ type = "temp_tables", conn_name = conn.name })

					if temp_expanded then
						local temp_table_icon = get_node_icon("temp_table")
						for _, tt_name in ipairs(temp_tables_list) do
							local tt_key = conn_key .. ":temp_table:" .. tt_name
							local tt_expanded = expanded[tt_key]
							local tt_arrow = get_arrow_icon(tt_expanded)
							add(string.format("        %s %s  %s", tt_arrow, temp_table_icon, tt_name),
								{ type = "temp_table", conn_name = conn.name, table_name = tt_name })

							if tt_expanded then
								local subitem_icon = get_node_icon("table_subitem")
								for _, item in ipairs({ { "Columns", "temp_columns" }, { "List (200 rows)", "temp_list" },
									{ "CREATE Table", "temp_create" }, { "DROP Table", "temp_drop" } }) do
									add(string.format("              %s  %s", subitem_icon, item[1]),
										{ type = item[2], conn_name = conn.name, table_name = tt_name })
								end
							end
						end
					end
				end
			end

			-- Views section (all databases with view support)
			if caps.views then
				local views_list = fetch_views(conn, nil, true)
				local views_key = conn_key .. ":views"
				local views_expanded = expanded[views_key]
				local views_arrow = get_arrow_icon(views_expanded)
				local views_icon = get_node_icon("views")
				add(string.format("    %s %s  Views (%d)", views_arrow, views_icon, #views_list),
					{ type = "views", conn_name = conn.name })

				if views_expanded then
					local view_icon = get_node_icon("view")
					for _, view_name in ipairs(views_list) do
						local vkey = conn_key .. ":view:" .. view_name
						local vexpanded = expanded[vkey]
						local varrow = get_arrow_icon(vexpanded)
						add(string.format("      %s %s  %s", varrow, view_icon, view_name),
							{ type = "view", conn_name = conn.name, view_name = view_name })

						if vexpanded then
							local subitem_icon = get_node_icon("table_subitem")
							for _, item in ipairs({ { "ALTER", "view_alter" }, { "CREATE", "view_create" },
								{ "DROP View", "view_drop" }, { "List (200 rows)", "view_list" } }) do
								add(string.format("          %s  %s", subitem_icon, item[1]),
									{ type = item[2], conn_name = conn.name, view_name = view_name })
							end
						end
					end
				end
			end

			-- Stored Procedures section
			if caps.procedures then
				local procs_list = fetch_procedures(conn, nil, true)
				local procs_key = conn_key .. ":procedures"
				local procs_expanded = expanded[procs_key]
				local procs_arrow = get_arrow_icon(procs_expanded)
				local procs_icon = get_node_icon("procedures")
				add(string.format("    %s %s  Stored Procedures (%d)", procs_arrow, procs_icon, #procs_list),
					{ type = "procedures", conn_name = conn.name })

				if procs_expanded then
					local proc_icon = get_node_icon("procedure")
					for _, proc_name in ipairs(procs_list) do
						local pkey = conn_key .. ":procedure:" .. proc_name
						local pexpanded = expanded[pkey]
						local parrow = get_arrow_icon(pexpanded)
						add(string.format("      %s %s  %s", parrow, proc_icon, proc_name),
							{ type = "procedure", conn_name = conn.name, proc_name = proc_name })

						if pexpanded then
							local subitem_icon = get_node_icon("table_subitem")
							for _, item in ipairs({ { "Parameters", "proc_params" }, { "EXECUTE", "proc_execute" },
								{ "ALTER", "proc_alter" }, { "DROP Procedure", "proc_drop" } }) do
								add(string.format("          %s  %s", subitem_icon, item[1]),
									{ type = item[2], conn_name = conn.name, proc_name = proc_name })
							end
						end
					end
				end
			end

			-- Functions section
			if caps.functions then
				local funcs_list = fetch_functions(conn, nil, true)
				local funcs_key = conn_key .. ":functions"
				local funcs_expanded = expanded[funcs_key]
				local funcs_arrow = get_arrow_icon(funcs_expanded)
				local funcs_icon = get_node_icon("functions")
				add(string.format("    %s %s  Functions (%d)", funcs_arrow, funcs_icon, #funcs_list),
					{ type = "functions", conn_name = conn.name })

				if funcs_expanded then
					local func_icon = get_node_icon("function")
					for _, func_name in ipairs(funcs_list) do
						local fkey = conn_key .. ":function:" .. func_name
						local fexpanded = expanded[fkey]
						local farrow = get_arrow_icon(fexpanded)
						add(string.format("      %s %s  %s", farrow, func_icon, func_name),
							{ type = "function", conn_name = conn.name, func_name = func_name })

						if fexpanded then
							local subitem_icon = get_node_icon("table_subitem")
							for _, item in ipairs({ { "Parameters", "func_params" }, { "EXECUTE", "func_execute" },
								{ "ALTER", "func_alter" }, { "DROP Function", "func_drop" } }) do
								add(string.format("          %s  %s", subitem_icon, item[1]),
									{ type = item[2], conn_name = conn.name, func_name = func_name })
							end
						end
					end
				end
			end
		end
	end

	add("")
	add("<CR> expand · o open · q close")
	table.insert(spans, { #lines, 0, #lines[#lines], "EnhanceExplorerHint" })

	return lines, rows, spans
end

---Icon colour per node type: top-level folders blue; from the second level down by object type, and
---actions by what they do (inspect / generate a script / destructive)
local ICON_GROUP = {
	new_query = "EnhanceExplorerFolder", dashboard = "EnhanceExplorerFolder", buffers = "EnhanceExplorerFolder",
	saved = "EnhanceExplorerFolder", tables = "EnhanceExplorerFolder", temp_tables = "EnhanceExplorerFolder",
	views = "EnhanceExplorerFolder", procedures = "EnhanceExplorerFolder", functions = "EnhanceExplorerFolder",
	table = "EnhanceTypeTable", temp_table = "EnhanceTypeTempTable", view = "EnhanceTypeView",
	procedure = "EnhanceTypeProcedure", ["function"] = "EnhanceTypeFunction",
	buffer_item = "EnhanceTypeQuery", saved_query_item = "EnhanceTypeSavedQuery", result_item = "EnhanceTypeResult",
	-- inspect
	table_dashboard = "EnhanceActionInspect", table_columns = "EnhanceActionInspect", table_list = "EnhanceActionInspect",
	table_pks = "EnhanceActionInspect", table_fks = "EnhanceActionInspect", table_indexes = "EnhanceActionInspect",
	temp_columns = "EnhanceActionInspect", temp_list = "EnhanceActionInspect", view_list = "EnhanceActionInspect",
	proc_params = "EnhanceActionInspect", func_params = "EnhanceActionInspect",
	-- generate a script
	table_create = "EnhanceActionScript", table_update = "EnhanceActionScript", temp_create = "EnhanceActionScript",
	view_alter = "EnhanceActionScript", view_create = "EnhanceActionScript", proc_execute = "EnhanceActionScript",
	proc_alter = "EnhanceActionScript", func_execute = "EnhanceActionScript", func_alter = "EnhanceActionScript",
	-- destructive
	table_drop = "EnhanceActionDestructive", table_delete_records = "EnhanceActionDestructive",
	temp_drop = "EnhanceActionDestructive", view_drop = "EnhanceActionDestructive",
	proc_drop = "EnhanceActionDestructive", func_drop = "EnhanceActionDestructive",
}

---Database icon colour per engine
local ENGINE_GROUP = {
	sqlserver = "EnhanceEngineSqlServer", mssql = "EnhanceEngineSqlServer", tsql = "EnhanceEngineSqlServer",
	postgres = "EnhanceEnginePostgres", postgresql = "EnhanceEnginePostgres",
	mysql = "EnhanceEngineMySQL", mariadb = "EnhanceEngineMySQL", sqlite = "EnhanceEngineSQLite",
}

---Colour spans of one explorer line, from the node it shows: { start_col, end_col, group } (0-based)
---@param line string
---@param node table?
---@return table[]
line_spans = function(line, node)
	local out = {}
	if not node then return out end
	-- layout: [indent] [✓|✗ ] [▶|▼ ] icon  name [(count)] [pin]
	local col = #line:match("^%s*")
	---The multi-byte mark at `col` followed by a space, if it is one of `marks` (Lua character classes
	---match single bytes, so [✓✗] can't be used)
	local function mark_at(marks)
		for _, mark in ipairs(marks) do
			if line:sub(col + 1, col + #mark + 1) == mark .. " " then return mark end
		end
	end
	local status = mark_at({ "✓", "✗" })
	if status then
		table.insert(out, { col, col + #status, status == "✓" and "EnhanceConnected" or "EnhanceDisconnected" })
		col = col + #status + 1
	end
	local arrow = mark_at({ "▶", "▼" })
	if arrow then col = col + #arrow + 1 end
	local icon = line:sub(col + 1):match("^(%S+)")
	local group = ICON_GROUP[node.type]
	if node.type == "connection" then
		group = ENGINE_GROUP[(node.db_type or ""):lower():gsub("[%s%-_]", "")] or "EnhanceEngineOther"
	end
	if icon and group then table.insert(out, { col, col + #icon, group }) end
	local count_start, count_end = line:find("%(%d+%)$")
	if count_start then table.insert(out, { count_start - 1, count_end, "EnhanceCount" }) end
	local pin = line:find("󰐃", 1, true)
	if pin then table.insert(out, { pin - 1, pin - 1 + #"󰐃", "EnhanceExplorerPin" }) end
	return out
end

---Draw a rounded frame around the explorer lines (review.nvim's panel look), sized to the window.
---Rows and spans shift down one line and right past the left edge; long lines end in "…".
---@param lines string[]
---@param rows table<integer, table>
---@param spans table[] { line, start_col, end_col, group }
---@param width integer
---@param height integer
---@return string[] lines
---@return table<integer, table> rows
---@return table[] spans
local function frame(lines, rows, spans, width, height)
	local inner = math.max(width - 2, 10)
	local edge = string.rep("─", inner)
	local side = "│"
	local out, out_rows, out_spans = { "╭" .. edge .. "╮" }, {}, {}
	local cut = {} -- line -> byte length kept, for lines shortened with "…"
	for i, line in ipairs(lines) do
		local w = vim.fn.strdisplaywidth(line)
		if w > inner then
			line = vim.fn.strcharpart(line, 0, inner - 1)
			while vim.fn.strdisplaywidth(line) > inner - 1 do
				line = vim.fn.strcharpart(line, 0, vim.fn.strchars(line) - 1)
			end
			cut[i] = #line
			line = line .. "…"
			w = vim.fn.strdisplaywidth(line)
		end
		table.insert(out, side .. line .. string.rep(" ", inner - w) .. side)
		out_rows[#out] = rows[i]
	end
	while #out < height - 1 do
		table.insert(out, side .. string.rep(" ", inner) .. side)
	end
	table.insert(out, "╰" .. edge .. "╯")
	for _, span in ipairs(spans) do
		local keep = cut[span[1]]
		if not keep or span[2] < keep then
			local finish = keep and math.min(span[3], keep) or span[3]
			table.insert(out_spans, { span[1] + 1, span[2] + #side, finish + #side, span[4] })
		end
	end
	for r = 1, #out do -- the border itself
		local line = out[r]
		if line:sub(1, #side) == side then
			table.insert(out_spans, { r, 0, #side, "EnhanceExplorerBorder" })
			table.insert(out_spans, { r, #line - #side, #line, "EnhanceExplorerBorder" })
		else
			table.insert(out_spans, { r, 0, #line, "EnhanceExplorerBorder" })
		end
	end
	return out, out_rows, out_spans
end

---The explorer as shown: the tree inside its frame
---@return string[] lines
---@return table<integer, table> rows
---@return table[] spans
local function render()
	local width = explorer_win and vim.api.nvim_win_is_valid(explorer_win) and vim.api.nvim_win_get_width(explorer_win) or 35
	local lines, rows, spans = build_explorer_content()
	local height = explorer_win and vim.api.nvim_win_is_valid(explorer_win) and vim.api.nvim_win_get_height(explorer_win)
		or #lines + 2
	return frame(lines, rows, spans, width, height)
end

---Refresh explorer buffer content
refresh_explorer = function()
	if not explorer_buf or not vim.api.nvim_buf_is_valid(explorer_buf) then
		return
	end

	-- Clean up invalid buffers from tracking table
	cleanup_invalid_buffers()

	-- Remember the node under the cursor, so the cursor stays on it when lines are added above
	local cursor_pos, cursor_key = nil, nil
	if explorer_win and vim.api.nvim_win_is_valid(explorer_win) then
		cursor_pos = vim.api.nvim_win_get_cursor(explorer_win)
		cursor_key = node_key(node_at(cursor_pos[1]))
	end

	local lines, rows, spans = render()
	explorer_rows = rows

	vim.bo[explorer_buf].modifiable = true
	vim.api.nvim_buf_set_lines(explorer_buf, 0, -1, false, lines)
	vim.bo[explorer_buf].modifiable = false

	local ns = vim.api.nvim_create_namespace("enhance-connection-status")
	vim.api.nvim_buf_clear_namespace(explorer_buf, ns, 0, -1)
	for _, span in ipairs(spans) do
		vim.api.nvim_buf_set_extmark(explorer_buf, ns, span[1] - 1, span[2], { end_col = span[3], hl_group = span[4] })
	end

	-- Restore the cursor: on the same node if it's still shown, else the same line (Neovim redraws the
	-- changed buffer itself; no forced redraw)
	if cursor_pos and cursor_key then
		for line, node in pairs(rows) do
			if node_key(node) == cursor_key then
				cursor_pos[1] = line
				break
			end
		end
	end
	if cursor_pos and explorer_win and vim.api.nvim_win_is_valid(explorer_win) then
		-- Ensure cursor is within bounds
		local max_line = #lines
		if cursor_pos[1] > max_line then
			cursor_pos[1] = max_line
		end
		vim.api.nvim_win_set_cursor(explorer_win, cursor_pos)
	end
end

---Simple confirmation dialog for file deletion
---@param message string Message to display
---@param callback function Callback with boolean result
local function confirm_delete(message, callback)
	local footer = " y yes · n no · q cancel "
	local width = math.max(vim.fn.strdisplaywidth(message) + 4, vim.fn.strdisplaywidth(footer) + 4)
	local height = 1
	local bufnr = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "  " .. message })
	vim.bo[bufnr].bufhidden = "wipe"
	vim.bo[bufnr].modifiable = false
	vim.bo[bufnr].buftype = "nofile"

	-- key hints in the bottom border, as in the user's other plugins
	local winnr = vim.api.nvim_open_win(bufnr, true, {
		relative = "editor",
		row = math.floor((vim.o.lines - height) / 2),
		col = math.floor((vim.o.columns - width) / 2),
		width = width,
		height = height,
		style = "minimal",
		border = "rounded",
		title = " Confirm Delete ",
		title_pos = "center",
		footer = { { footer, "EnhanceExplorerHint" } },
		footer_pos = "center",
	})
	vim.wo[winnr].winhighlight = "FloatBorder:EnhanceDeleteBorder,FloatTitle:EnhanceDeleteTitle"

	-- answer once: a key, or leaving the window (clicking away), which cancels
	local answered = false
	local function answer(confirmed)
		if answered then return end
		answered = true
		if vim.api.nvim_win_is_valid(winnr) then vim.api.nvim_win_close(winnr, true) end
		callback(confirmed)
	end
	vim.keymap.set("n", "y", function() answer(true) end, { buffer = bufnr, nowait = true, desc = "Delete" })
	for _, key in ipairs({ "n", "q", "<Esc>" }) do
		vim.keymap.set("n", key, function() answer(false) end, { buffer = bufnr, nowait = true, desc = "Cancel" })
	end
	vim.api.nvim_create_autocmd({ "WinLeave", "BufLeave" }, {
		buffer = bufnr,
		once = true,
		callback = function() vim.schedule(function() answer(false) end) end,
	})
end

---Find file by name in tmp and queries directories
---@param filename string Filename to search for (without extension)
---@param conn_name string Connection name
---@return string? filepath Full path to file if found
local function find_file_by_name(filename, conn_name)
	local connections = require("enhance.connections")
	local conn = connections.get_connection(conn_name)
	if not conn then
		return nil
	end

	-- Add .sql extension if not present
	if not filename:match("%.sql$") then
		filename = filename .. ".sql"
	end

	-- Search in tmp directory
	local tmp_dir = get_connection_tmp_dir(conn)
	if not tmp_dir then return nil end
	local tmp_files = vim.fn.glob(tmp_dir .. "/*.sql", false, true)
	for _, filepath in ipairs(tmp_files) do
		local name = vim.fn.fnamemodify(filepath, ":t")
		if name == filename then
			return filepath
		end
	end

	-- Search in queries directory
	local queries_dir = get_connection_queries_dir(conn)
	if not queries_dir then return nil end
	local query_files = vim.fn.glob(queries_dir .. "/*.sql", false, true)
	for _, filepath in ipairs(query_files) do
		local name = vim.fn.fnamemodify(filepath, ":t")
		if name == filename then
			return filepath
		end
	end

	return nil
end

---Delete a file and close its buffer if open
---@param filepath string Full path to file
---@param confirmed boolean? the user already confirmed (no second prompt)
local function delete_file_impl(filepath, confirmed)
	if not filepath or filepath == "" then
		vim.notify("No file to delete", vim.log.levels.ERROR)
		return
	end
	if not is_query_file(filepath) then
		vim.notify("Not an Enhance query file, not deleted: " .. filepath, vim.log.levels.ERROR)
		return
	end

	-- Check if file exists
	if vim.fn.filereadable(filepath) ~= 1 then
		vim.notify("File not found: " .. filepath, vim.log.levels.ERROR)
		return
	end

	-- Determine if it's a tmp file or saved query
	local is_tmp = is_tmp_file(filepath)
	local filename = vim.fn.fnamemodify(filepath, ":t:r")

	-- Get buffer number if file is open
	local bufnr = vim.fn.bufnr(filepath)
	local is_current_buffer = false
	if bufnr ~= -1 and vim.api.nvim_buf_is_valid(bufnr) then
		-- Check if it's the current buffer in query editor
		if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
			local current_buf = vim.api.nvim_win_get_buf(query_editor_win)
			is_current_buffer = (bufnr == current_buf)
		end
	end

	local do_delete = function()
		-- Save explorer visibility state
		local explorer_was_visible = explorer_win and vim.api.nvim_win_is_valid(explorer_win)

		-- Delete the file with error handling
		local ok, result = pcall(vim.fn.delete, filepath)
		if not ok then
			vim.notify(string.format("Failed to delete file: %s\nError: %s", filepath, result), vim.log.levels.ERROR)
			return
		end

		if result ~= 0 then
			vim.notify(
				string.format("Failed to delete file: %s\nReturn code: %d", filepath, result),
				vim.log.levels.ERROR
			)
			return
		end

		-- If it was the current buffer, create new query BEFORE deleting buffer
		-- This prevents the query editor window from closing
		if is_current_buffer then
			-- Ensure query editor window is valid and focused
			if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
				vim.api.nvim_set_current_win(query_editor_win)
			end

			-- Create new query buffer first (this will switch to it)
			M.new_query()

			-- Now delete the old buffer (it's no longer active in the window)
			if bufnr ~= -1 and vim.api.nvim_buf_is_valid(bufnr) then
				vim.api.nvim_buf_delete(bufnr, { force = true })
			end

			-- Ensure focus stays on query editor, not explorer
			if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
				vim.api.nvim_set_current_win(query_editor_win)
			end
		else
			-- Not the current buffer, just delete it
			if bufnr ~= -1 and vim.api.nvim_buf_is_valid(bufnr) then
				vim.api.nvim_buf_delete(bufnr, { force = true })
			end
		end

		-- Refresh explorer (preserves visibility state)
		refresh_explorer()
	end

	-- Tmp files: delete immediately
	-- Saved queries: show confirmation
	if is_tmp or confirmed then
		do_delete()
	else
		confirm_delete("Delete saved query '" .. filename .. "'?", function(confirmed)
			if confirmed then
				do_delete()
			end
		end)
	end
end

---Handle saving a tmp buffer to queries directory
---@param bufnr number Buffer number
local function handle_tmp_buffer_save(bufnr)
	local filepath = vim.api.nvim_buf_get_name(bufnr)

	if not is_tmp_file(filepath) then
		-- Not a tmp file, let normal save happen
		return false
	end

	-- Get connection name from path
	local conn_name = get_connection_from_tmp_path(filepath)
	if not conn_name then
		vim.notify("Could not determine connection from tmp file path", vim.log.levels.ERROR)
		return true -- Prevent save
	end

	-- Get connection object
	local connections = require("enhance.connections")
	local conn = connections.get_connection(conn_name)
	if not conn then
		vim.notify("Connection not found: " .. conn_name, vim.log.levels.ERROR)
		return true -- Prevent save
	end

	-- Extract default filename from tmp filename
	local tmp_filename = vim.fn.fnamemodify(filepath, ":t:r") -- Remove path and extension
	-- Remove the timestamp and sequence prefix from new tmp filenames.
	local default_name = tmp_filename:gsub('^%d%d%d%d%d%d%d%d%d%d%-%d+%-', '')

	-- Defer the prompt to avoid focus issues
	vim.schedule(function()
		-- Prompt user for filename
		vim.ui.input({
			prompt = "Save query as: ",
			default = default_name,
		}, function(input)
			if not input or input == "" then
				return
			end
			if not valid_query_name(input) then
				vim.notify('Query filename must be a single file name', vim.log.levels.ERROR)
				return
			end

			-- Ensure .sql extension
			local filename = input
			if not filename:match("%.sql$") then
				filename = filename .. ".sql"
			end

			-- Get queries directory
			local queries_dir = get_connection_queries_dir(conn)
			if not queries_dir then return end
			local new_filepath = queries_dir .. "/" .. filename

			-- Check if file already exists
			if vim.fn.filereadable(new_filepath) == 1 then
				vim.notify("File already exists: " .. filename, vim.log.levels.ERROR)
				return
			end

			-- Get buffer content
			local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

			-- Write to new location
			local write_ok, write_err = pcall(vim.fn.writefile, lines, new_filepath)
			if not write_ok or write_err ~= 0 then
				vim.notify(
					string.format("Failed to write file: %s\nError: %s", new_filepath, write_err),
					vim.log.levels.ERROR
				)
				return
			end

			-- Delete old tmp file
			local delete_ok, delete_err = pcall(vim.fn.delete, filepath)
			if not delete_ok or delete_err ~= 0 then
				vim.notify(
					string.format("Warning: Failed to delete tmp file: %s\nError: %s", filepath, delete_err),
					vim.log.levels.WARN
				)
				-- Continue anyway since the new file was saved successfully
			end

			-- Update buffer name to new location
			pcall(vim.api.nvim_buf_set_name, bufnr, new_filepath)

			-- Mark buffer as unmodified
			vim.bo[bufnr].modified = false

			-- Refresh explorer (file is deleted, so it will disappear from list)
			refresh_explorer()
		end)
	end)

	return true -- Prevent default save behavior
end


---Generate metadata query based on type
---@param connection table Database connection
---@param table_name string Table name
---@param query_type string Query type (table_columns, table_list, etc.)
---@return string? query SQL query or nil
local function generate_metadata_query(connection, table_name, query_type)
	local db_type = connection.type:lower():gsub("[%s%-_]", "")
	local identity = require('enhance.db.object_identity')
	local qualified, schema, bare = identity.sql(table_name, db_type)
	local name_literal = identity.literal(bare, db_type)
	local schema_literal = identity.literal(schema or
		(db_type == 'postgres' or db_type == 'postgresql') and 'public' or connection.database or '', db_type)
	local object_literal = identity.literal(qualified, db_type)

	if query_type == "table_list" then
		-- Simple SELECT with database-specific row limiting
		if db_type == "sqlserver" or db_type == "mssql" then
			-- SQL Server uses TOP
			return string.format("SELECT TOP 200 * FROM %s;", qualified)
		else
			-- SQLite, MySQL, PostgreSQL use LIMIT
			return string.format("SELECT * FROM %s LIMIT 200;", qualified)
		end
	elseif query_type == "table_columns" then
		-- Column information query
		if db_type == "sqlite" then
			return string.format("PRAGMA table_info(%s);", qualified)
		elseif db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
SELECT COLUMN_NAME, DATA_TYPE, CHARACTER_MAXIMUM_LENGTH, IS_NULLABLE
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_SCHEMA = %s AND TABLE_NAME = %s
ORDER BY ORDINAL_POSITION;
]],
				schema_literal, name_literal
			)
		elseif db_type == "mysql" or db_type == "mariadb" then
			return string.format("DESCRIBE %s;", qualified)
		elseif db_type == "postgres" or db_type == "postgresql" then
			return string.format(
				[[
SELECT column_name, data_type, character_maximum_length, is_nullable
FROM information_schema.columns
WHERE table_schema = %s AND table_name = %s
ORDER BY ordinal_position;
]],
				schema_literal, name_literal
			)
		end
	elseif query_type == "table_pks" then
		-- Primary key information
		if db_type == "sqlite" then
			return string.format("PRAGMA table_info(%s);", qualified) -- pk column shows 1 for PKs
		elseif db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
SELECT COLUMN_NAME
FROM INFORMATION_SCHEMA.KEY_COLUMN_USAGE
WHERE TABLE_SCHEMA = %s AND TABLE_NAME = %s AND CONSTRAINT_NAME LIKE 'PK%%'
ORDER BY ORDINAL_POSITION;
]],
				schema_literal, name_literal
			)
		elseif db_type == "mysql" or db_type == "mariadb" then
			return string.format("SHOW KEYS FROM %s WHERE Key_name = 'PRIMARY';", qualified)
		elseif db_type == "postgres" or db_type == "postgresql" then
			return string.format(
				[[
SELECT a.attname
FROM pg_index i
JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY(i.indkey)
WHERE i.indrelid = %s::regclass AND i.indisprimary;
]],
				object_literal
			)
		end
	elseif query_type == "table_fks" then
		-- Foreign key information
		if db_type == "sqlite" then
			return string.format("PRAGMA foreign_key_list(%s);", qualified)
		elseif db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
SELECT
    fk.name AS FK_NAME,
    OBJECT_NAME(fk.parent_object_id) AS TABLE_NAME,
    COL_NAME(fc.parent_object_id, fc.parent_column_id) AS COLUMN_NAME,
    OBJECT_NAME(fk.referenced_object_id) AS REFERENCED_TABLE,
    COL_NAME(fc.referenced_object_id, fc.referenced_column_id) AS REFERENCED_COLUMN
FROM sys.foreign_keys AS fk
INNER JOIN sys.foreign_key_columns AS fc ON fk.object_id = fc.constraint_object_id
WHERE fk.parent_object_id = OBJECT_ID(%s);
]],
				object_literal
			)
		elseif db_type == "mysql" or db_type == "mariadb" then
			return string.format(
				[[
SELECT
    CONSTRAINT_NAME,
    COLUMN_NAME,
    REFERENCED_TABLE_NAME,
    REFERENCED_COLUMN_NAME
FROM INFORMATION_SCHEMA.KEY_COLUMN_USAGE
WHERE TABLE_SCHEMA = %s AND TABLE_NAME = %s AND REFERENCED_TABLE_NAME IS NOT NULL;
]],
				schema_literal, name_literal
			)
		elseif db_type == "postgres" or db_type == "postgresql" then
			return string.format(
				[[
SELECT
    tc.constraint_name,
    kcu.column_name,
    ccu.table_name AS foreign_table_name,
    ccu.column_name AS foreign_column_name
FROM information_schema.table_constraints AS tc
JOIN information_schema.key_column_usage AS kcu ON tc.constraint_catalog = kcu.constraint_catalog AND tc.constraint_schema = kcu.constraint_schema AND tc.constraint_name = kcu.constraint_name
JOIN information_schema.constraint_column_usage AS ccu ON tc.constraint_catalog = ccu.constraint_catalog AND tc.constraint_schema = ccu.constraint_schema AND tc.constraint_name = ccu.constraint_name
WHERE tc.constraint_type = 'FOREIGN KEY' AND tc.table_schema = %s AND tc.table_name = %s;
]],
				schema_literal, name_literal
			)
		end
	elseif query_type == "table_indexes" then
		-- Index information
		if db_type == "sqlite" then
			return string.format("PRAGMA index_list(%s);", qualified)
		elseif db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
SELECT
    i.name AS INDEX_NAME,
    i.type_desc AS INDEX_TYPE,
    COL_NAME(ic.object_id, ic.column_id) AS COLUMN_NAME
FROM sys.indexes AS i
INNER JOIN sys.index_columns AS ic ON i.object_id = ic.object_id AND i.index_id = ic.index_id
WHERE i.object_id = OBJECT_ID(%s);
]],
				object_literal
			)
		elseif db_type == "mysql" or db_type == "mariadb" then
			return string.format("SHOW INDEX FROM %s;", qualified)
		elseif db_type == "postgres" or db_type == "postgresql" then
			return string.format(
				[[
SELECT
    indexname,
    indexdef
FROM pg_indexes
WHERE schemaname = %s AND tablename = %s;
]],
				schema_literal, name_literal
			)
		end
	elseif query_type == "table_create" then
		-- Generate CREATE TABLE script
		if db_type == "sqlite" then
			-- SQLite: Get schema from sqlite_master
			return string.format("SELECT sql FROM sqlite_master WHERE type='table' AND name=%s;", name_literal)
		elseif db_type == "sqlserver" or db_type == "mssql" then
			-- SQL Server: Generate CREATE TABLE from INFORMATION_SCHEMA
			return string.format(
				[[
-- CREATE TABLE script for %s
SELECT
    'CREATE TABLE ' + QUOTENAME(TABLE_SCHEMA) + '.' + QUOTENAME(TABLE_NAME) + ' (' + CHAR(13) + CHAR(10) +
    STUFF((
        SELECT ',' + CHAR(13) + CHAR(10) + '    ' + QUOTENAME(COLUMN_NAME) + ' ' +
               DATA_TYPE +
               CASE
                   WHEN CHARACTER_MAXIMUM_LENGTH IS NOT NULL
                   THEN '(' + CAST(CHARACTER_MAXIMUM_LENGTH AS VARCHAR) + ')'
                   ELSE ''
               END +
               CASE WHEN IS_NULLABLE = 'NO' THEN ' NOT NULL' ELSE '' END
        FROM INFORMATION_SCHEMA.COLUMNS c2
        WHERE c2.TABLE_NAME = c.TABLE_NAME AND c2.TABLE_SCHEMA = c.TABLE_SCHEMA
        ORDER BY ORDINAL_POSITION
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 1, '') +
    CHAR(13) + CHAR(10) + ');' AS CreateScript
FROM INFORMATION_SCHEMA.COLUMNS c
WHERE TABLE_SCHEMA = %s AND TABLE_NAME = %s
GROUP BY TABLE_SCHEMA, TABLE_NAME;
]],
				table_name,
				schema_literal, name_literal
			)
		elseif db_type == "mysql" or db_type == "mariadb" then
			-- MySQL: Use SHOW CREATE TABLE
			return string.format("SHOW CREATE TABLE %s;", qualified)
		elseif db_type == "postgres" or db_type == "postgresql" then
			-- PostgreSQL: Generate CREATE TABLE from information_schema
			return string.format(
				[[
-- CREATE TABLE script for %s
SELECT
    'CREATE TABLE ' || format('%%I.%%I', table_schema, table_name) || ' (' || E'\n' ||
    string_agg(
        '    ' || quote_ident(column_name) || ' ' ||
        data_type ||
        CASE
            WHEN character_maximum_length IS NOT NULL
            THEN '(' || character_maximum_length || ')'
            ELSE ''
        END ||
        CASE WHEN is_nullable = 'NO' THEN ' NOT NULL' ELSE '' END,
        ',' || E'\n'
        ORDER BY ordinal_position
    ) || E'\n' || ');' AS create_script
FROM information_schema.columns
WHERE table_schema = %s AND table_name = %s
GROUP BY table_schema, table_name;
]],
				table_name,
				schema_literal, name_literal
			)
		end
	elseif query_type == "table_update" then
		-- Generate UPDATE template with all columns
		if db_type == "sqlite" then
			return string.format(
				[[
-- UPDATE template for %s
-- Get column names first, then build UPDATE statement
SELECT 'UPDATE %s SET ' ||
       group_concat('"' || replace(name, '"', '""') || '" = ''value''', ', ') ||
        ' WHERE rowid = 1;' AS update_template
FROM pragma_table_info(%s);
]],
				table_name,
				qualified:gsub("'", "''"),
				name_literal
			)
		elseif db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- UPDATE template for %s
SELECT
    'UPDATE ' + QUOTENAME(TABLE_SCHEMA) + '.' + QUOTENAME(TABLE_NAME) + CHAR(13) + CHAR(10) +
    'SET ' + CHAR(13) + CHAR(10) +
    STUFF((
        SELECT ',' + CHAR(13) + CHAR(10) + '    ' + QUOTENAME(COLUMN_NAME) + ' = ' +
               CASE
                   WHEN DATA_TYPE IN ('int', 'bigint', 'smallint', 'tinyint', 'decimal', 'numeric', 'float', 'real')
                   THEN '0'
                   WHEN DATA_TYPE IN ('bit')
                   THEN '0'
                   WHEN DATA_TYPE IN ('date', 'datetime', 'datetime2', 'smalldatetime')
                   THEN '''YYYY-MM-DD'''
                   ELSE '''value'''
               END
        FROM INFORMATION_SCHEMA.COLUMNS c2
        WHERE c2.TABLE_NAME = c.TABLE_NAME AND c2.TABLE_SCHEMA = c.TABLE_SCHEMA
        ORDER BY ORDINAL_POSITION
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 1, '') +
    CHAR(13) + CHAR(10) + 'WHERE /* condition */;' AS UpdateTemplate
FROM INFORMATION_SCHEMA.COLUMNS c
WHERE TABLE_SCHEMA = %s AND TABLE_NAME = %s
GROUP BY TABLE_SCHEMA, TABLE_NAME;
]],
				table_name,
				schema_literal, name_literal
			)
		elseif db_type == "mysql" or db_type == "mariadb" then
			return string.format(
				[[
-- UPDATE template for %s
SELECT CONCAT(
    'UPDATE %s SET ', CHAR(10),
    GROUP_CONCAT(
        CONCAT('    ', '`', REPLACE(COLUMN_NAME, '`', '``'), '`', ' = ',
            CASE
                WHEN DATA_TYPE IN ('int', 'bigint', 'smallint', 'tinyint', 'decimal', 'numeric', 'float', 'double')
                THEN '0'
                WHEN DATA_TYPE IN ('date', 'datetime', 'timestamp')
                THEN '''YYYY-MM-DD'''
                ELSE '''value'''
            END
        )
        SEPARATOR CONCAT(',', CHAR(10))
    ),
    CHAR(10), 'WHERE /* condition */;'
) AS update_template
FROM INFORMATION_SCHEMA.COLUMNS
WHERE TABLE_SCHEMA = %s AND TABLE_NAME = %s;
]],
				table_name,
				qualified:gsub("'", "''"),
				schema_literal, name_literal
			)
		elseif db_type == "postgres" or db_type == "postgresql" then
			return string.format(
				[[
-- UPDATE template for %s
SELECT
    'UPDATE ' || format('%%I.%%I', table_schema, table_name) || E'\nSET ' || E'\n' ||
    string_agg(
        '    ' || quote_ident(column_name) || ' = ' ||
        CASE
            WHEN data_type IN ('integer', 'bigint', 'smallint', 'numeric', 'decimal', 'real', 'double precision')
            THEN '0'
            WHEN data_type IN ('boolean')
            THEN 'false'
            WHEN data_type IN ('date', 'timestamp', 'timestamp without time zone', 'timestamp with time zone')
            THEN '''YYYY-MM-DD'''
            ELSE '''value'''
        END,
        ',' || E'\n'
        ORDER BY ordinal_position
    ) || E'\nWHERE /* condition */;' AS update_template
FROM information_schema.columns
WHERE table_schema = %s AND table_name = %s
GROUP BY table_schema, table_name;
]],
				table_name,
				schema_literal, name_literal
			)
		end
	elseif query_type == "table_drop" then
		return string.format("DROP TABLE %s;", qualified)
	elseif query_type == "table_delete_records" then
		-- Generate DELETE FROM script with WHERE template (safer)
		if db_type == "sqlite" then
			return string.format(
				[[
-- DELETE records from %s
-- WARNING: This will delete records. Uncomment and modify WHERE clause before executing.
DELETE FROM %s
WHERE rowid = ?;
]],
				table_name,
				qualified
			)
		elseif db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- DELETE records from %s
-- WARNING: This will delete records. Modify WHERE clause before executing.
DELETE FROM %s
WHERE /* Add your condition here, e.g., [Id] = 1 */;
]],
				table_name,
				qualified
			)
		elseif db_type == "mysql" or db_type == "mariadb" then
			return string.format(
				[[
-- DELETE records from %s
-- WARNING: This will delete records. Modify WHERE clause before executing.
DELETE FROM %s
WHERE /* Add your condition here, e.g., id = 1 */;
]],
				table_name,
				qualified
			)
		elseif db_type == "postgres" or db_type == "postgresql" then
			return string.format(
				[[
-- DELETE records from %s
-- WARNING: This will delete records. Modify WHERE clause before executing.
DELETE FROM %s
WHERE /* Add your condition here, e.g., id = 1 */;
]],
				table_name,
				qualified
			)
		end
	end

	return nil
end

---Generate SQL script for views, stored procedures, functions, and global temp tables
---@param connection table Database connection
---@param object_name string Object name (view/proc/function/temp table name)
---@param query_type string Type of script to generate
---@return string? script Generated SQL or nil
local function generate_object_script(connection, object_name, query_type)
	local db_type = connection.type:lower():gsub("[%s%-_]", "")
	local identity = require('enhance.db.object_identity')
	local qualified, schema, bare = identity.sql(object_name, db_type)
	local qualified_literal = identity.literal(qualified, db_type)
	local schema_literal = identity.literal(schema or 'dbo', db_type)
	local name_literal = identity.literal(bare, db_type)
	local temp_sql = identity.quote(object_name, 'sqlserver')
	local temp_literal = identity.literal('tempdb..' .. temp_sql, 'sqlserver')

	-- ── Views ─────────────────────────────────────────────────────────────────
	if query_type == "view_alter" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- ALTER VIEW script for [%s]
-- The current definition is shown by sp_helptext below.
-- Copy the CREATE VIEW ... AS ... block, change CREATE to ALTER, and run it.
EXEC sp_helptext %s;
]],
				object_name,
				qualified_literal
			)
		end

	elseif query_type == "view_create" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- CREATE VIEW script for [%s]
SELECT definition AS CreateScript
FROM sys.sql_modules
WHERE object_id = OBJECT_ID(%s);
]],
				object_name,
				qualified_literal
			)
		end

	elseif query_type == "view_drop" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- DROP VIEW script for [%s]
-- WARNING: This will permanently remove the view.
DROP VIEW %s;
]],
				object_name,
				qualified
			)
		end

	elseif query_type == "view_list" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format("SELECT TOP 200 * FROM %s;", qualified)
		end

	-- ── Stored Procedures ─────────────────────────────────────────────────────
	elseif query_type == "proc_params" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- Parameters for stored procedure [%s]
SELECT
    PARAMETER_NAME,
    DATA_TYPE,
    PARAMETER_MODE,
    CHARACTER_MAXIMUM_LENGTH,
    NUMERIC_PRECISION,
    NUMERIC_SCALE
FROM INFORMATION_SCHEMA.PARAMETERS
WHERE SPECIFIC_SCHEMA = %s AND SPECIFIC_NAME = %s
  AND PARAMETER_NAME != ''
ORDER BY ORDINAL_POSITION;
]],
				object_name,
				schema_literal, name_literal
			)
		end

	elseif query_type == "proc_execute" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- EXECUTE template for [%s]
-- Step 1: Run the query below to see parameter names and types
SELECT PARAMETER_NAME, DATA_TYPE, PARAMETER_MODE
FROM INFORMATION_SCHEMA.PARAMETERS
WHERE SPECIFIC_SCHEMA = %s AND SPECIFIC_NAME = %s
  AND PARAMETER_NAME != ''
ORDER BY ORDINAL_POSITION;

-- Step 2: Fill in values and run the EXEC statement
EXEC %s
    -- @ParamName = <value>
;
]],
				object_name,
				schema_literal, name_literal,
				qualified
			)
		end

	elseif query_type == "proc_alter" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- ALTER PROCEDURE script for [%s]
-- The current definition is shown by sp_helptext below.
-- Copy the CREATE PROCEDURE ... block, change CREATE to ALTER, and run it.
EXEC sp_helptext %s;
]],
				object_name,
				qualified_literal
			)
		end

	elseif query_type == "proc_drop" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- DROP PROCEDURE script for [%s]
-- WARNING: This will permanently remove the stored procedure.
DROP PROCEDURE %s;
]],
				object_name,
				qualified
			)
		end

	-- ── Functions ─────────────────────────────────────────────────────────────
	elseif query_type == "func_params" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- Parameters for function [%s]
SELECT
    PARAMETER_NAME,
    DATA_TYPE,
    PARAMETER_MODE,
    CHARACTER_MAXIMUM_LENGTH,
    NUMERIC_PRECISION,
    NUMERIC_SCALE
FROM INFORMATION_SCHEMA.PARAMETERS
WHERE SPECIFIC_SCHEMA = %s AND SPECIFIC_NAME = %s
  AND PARAMETER_NAME != ''
ORDER BY ORDINAL_POSITION;
]],
				object_name,
				schema_literal, name_literal
			)
		end

	elseif query_type == "func_execute" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- EXECUTE template for function [%s]
-- Step 1: Run the query below to see parameter names and types
SELECT PARAMETER_NAME, DATA_TYPE, DATA_TYPE AS ReturnType
FROM INFORMATION_SCHEMA.PARAMETERS
WHERE SPECIFIC_SCHEMA = %s AND SPECIFIC_NAME = %s
ORDER BY ORDINAL_POSITION;

-- Step 2: Call the function (scalar or table-valued):
-- Scalar:       SELECT %s(<param1>, <param2>);
-- Table-valued: SELECT * FROM %s(<param1>, <param2>);
]],
				object_name,
				schema_literal, name_literal,
				qualified, qualified
			)
		end

	elseif query_type == "func_alter" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- ALTER FUNCTION script for [%s]
-- The current definition is shown by sp_helptext below.
-- Copy the CREATE FUNCTION ... block, change CREATE to ALTER, and run it.
EXEC sp_helptext %s;
]],
				object_name,
				qualified_literal
			)
		end

	elseif query_type == "func_drop" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- DROP FUNCTION script for [%s]
-- WARNING: This will permanently remove the function.
DROP FUNCTION %s;
]],
				object_name,
				qualified
			)
		end

	-- ── Global Temp Tables ────────────────────────────────────────────────────
	elseif query_type == "temp_columns" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- Columns of global temp table [%s]
SELECT
    c.name          AS ColumnName,
    t.name          AS DataType,
    CASE
        WHEN c.max_length = -1 THEN 'MAX'
        WHEN t.name IN ('nvarchar','nchar','ntext') THEN CAST(c.max_length / 2 AS VARCHAR)
        ELSE CAST(c.max_length AS VARCHAR)
    END             AS MaxLength,
    c.is_nullable   AS IsNullable
FROM tempdb.sys.columns c
JOIN tempdb.sys.types t ON c.user_type_id = t.user_type_id
WHERE c.object_id = OBJECT_ID(%s)
ORDER BY c.column_id;
]],
				object_name,
				temp_literal
			)
		end

	elseif query_type == "temp_list" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format("SELECT TOP 200 * FROM %s;", temp_sql)
		end

	elseif query_type == "temp_create" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- CREATE TABLE script for global temp table [%s]
SELECT
    'CREATE TABLE ' + %s + ' (' + CHAR(13) + CHAR(10) +
    STUFF((
        SELECT ',' + CHAR(13) + CHAR(10) + '    ' + QUOTENAME(c2.name) + ' ' +
               t.name +
               CASE
                   WHEN t.name IN ('nvarchar','nchar','ntext') AND c.max_length > 0
                   THEN '(' + CAST(c.max_length / 2 AS VARCHAR) + ')'
                   WHEN t.name IN ('varchar','char','binary','varbinary') AND c.max_length > 0
                   THEN '(' + CAST(c.max_length AS VARCHAR) + ')'
                   WHEN c.max_length = -1 THEN '(MAX)'
                   ELSE ''
               END +
               CASE WHEN c.is_nullable = 0 THEN ' NOT NULL' ELSE '' END
        FROM tempdb.sys.columns c2
        JOIN tempdb.sys.types t ON c2.user_type_id = t.user_type_id
        WHERE c2.object_id = OBJECT_ID(%s)
        ORDER BY c2.column_id
        FOR XML PATH(''), TYPE
    ).value('.', 'NVARCHAR(MAX)'), 1, 1, '') +
    CHAR(13) + CHAR(10) + ');' AS CreateScript
FROM tempdb.sys.columns c
WHERE c.object_id = OBJECT_ID(%s)
GROUP BY c.object_id;
]],
				object_name,
				identity.literal(temp_sql, 'sqlserver'),
				temp_literal,
				temp_literal
			)
		end

	elseif query_type == "temp_drop" then
		if db_type == "sqlserver" or db_type == "mssql" then
			return string.format(
				[[
-- DROP global temp table [%s]
-- WARNING: This will permanently remove the temp table for all sessions.
DROP TABLE %s;
]],
				object_name,
				temp_sql
			)
		end
	end

	return nil
end

---Execute a query and return raw output (for script generation)
---@param connection table Database connection
---@param query string SQL query
---@param callback fun(output: string?)? Use nonblocking CLI for menu actions
---@return string|table? Raw output in synchronous mode, or process handle in async mode
local function execute_query_for_script(connection, query, callback)
	local db_type = connection.type:lower():gsub("[%s%-_]", "")
	local helper_rows = require("enhance.db.helper_rows")
	if db_type ~= "sqlite" and require("enhance.catalog").supports(connection) and helper_rows.enabled() then
		return helper_rows.text(connection, query, callback) -- through the helper: no sqlcmd/mysql/psql
	end

	-- Remove SQL comments (-- style) to avoid issues with command-line parsing
	local clean_query = query:gsub("%-%-[^\n]*\n", "\n")
	clean_query = vim.trim(clean_query)

	local cmd
	if db_type == "sqlite" then
		local db_path = vim.fn.expand(connection.path)
		cmd = {
			"sqlite3",
			db_path,
			clean_query,
		}
	elseif db_type == "sqlserver" or db_type == "mssql" then
		cmd = {
			"sqlcmd",
			"-S",
			connection.server or connection.host,
			"-d",
			connection.database,
		}

		if connection.user or connection.username then
			table.insert(cmd, "-U")
			table.insert(cmd, connection.user or connection.username)
		else
			table.insert(cmd, "-E")
		end

		-- Trust server certificate (for self-signed certs)
		if connection.trust_server_certificate == true then -- one rule everywhere: check certificates unless told not to
			table.insert(cmd, "-C")
		end

		-- -y 0: remove column width limit for varchar/nvarchar(max) (prevents truncation of object definitions)
		table.insert(cmd, "-y")
		table.insert(cmd, "0")
		table.insert(cmd, "-Q")
		table.insert(cmd, query)
		table.insert(cmd, "-h")
		table.insert(cmd, "-1")

	elseif db_type == "mysql" or db_type == "mariadb" then
		cmd = require('enhance.db.mysql').build_cmd(connection,
			{ query = query, flags = { "-N", "-B" } })
	elseif db_type == "postgres" or db_type == "postgresql" then
		cmd = require('enhance.db.postgres').build_cmd(connection,
			{ query = query, flags = { "-t", "-A" } })
	end
	if not cmd then
		if callback then vim.schedule(function() callback(nil) end) end
		return nil
	end
	local cli = require('enhance.db.cli_credentials')
	if callback then
		return cli.system_async(cmd, connection, db_type, function(output, code)
			callback(code == 0 and output ~= '' and output or nil)
		end)
	end
	local output, code = cli.system(cmd, connection, db_type)
	return code == 0 and output ~= '' and output or nil
end

---Fetch object definition from sys.sql_modules and build a ready-to-run ALTER or CREATE script
---Calls execute_query_for_script internally, so must be defined after it.
---@param connection table Database connection
---@param object_name string Schema-qualified view/proc/function name
---@param query_type string "view_alter"|"view_create"|"proc_alter"|"func_alter"
---@param callback fun(script: string?)? Asynchronous menu callback
---@return string|table? Script or process handle
local function fetch_definition_script(connection, object_name, query_type, callback)
	local db_type = connection.type:lower():gsub("[%s%-_]", "")

	if db_type ~= "sqlserver" and db_type ~= "mssql" then
		local script = string.format("-- fetch_definition_script: not supported for %s", db_type)
		if callback then callback(script); return end
		return script
	end

	local identity = require('enhance.db.object_identity')
	local qualified = identity.sql(object_name, db_type)
	local query = string.format(
		"SELECT definition FROM sys.sql_modules WHERE object_id = OBJECT_ID(%s)",
		identity.literal(qualified, db_type)
	)

	local function format_definition(raw)
		if not raw then
			return string.format("-- Failed to fetch definition for %s", qualified)
		end

		-- Strip sqlcmd noise: "(N rows affected)" lines and surrounding blank lines.
		local definition = raw:gsub("%(%d+ rows? affected%)\r?\n?", "")
		definition = vim.trim(definition)
		if definition == "" then
			return string.format("-- No definition found for %s", qualified)
		end

		-- For ALTER queries, replace the leading CREATE keyword.
		if query_type == "view_alter" then
			definition = definition:gsub("^%s*CREATE%s+OR%s+ALTER%s+VIEW%s", "ALTER VIEW ", 1)
			definition = definition:gsub("^%s*CREATE%s+VIEW%s", "ALTER VIEW ", 1)
		elseif query_type == "proc_alter" then
			definition = definition:gsub("^%s*CREATE%s+OR%s+ALTER%s+PROCEDURE%s", "ALTER PROCEDURE ", 1)
			definition = definition:gsub("^%s*CREATE%s+PROCEDURE%s", "ALTER PROCEDURE ", 1)
		elseif query_type == "func_alter" then
			definition = definition:gsub("^%s*CREATE%s+OR%s+ALTER%s+FUNCTION%s", "ALTER FUNCTION ", 1)
			definition = definition:gsub("^%s*CREATE%s+FUNCTION%s", "ALTER FUNCTION ", 1)
		end
		-- For view_create, return definition as-is (it's already the CREATE script).

		return definition
	end
	if callback then
		return execute_query_for_script(connection, query, function(raw) callback(format_definition(raw)) end)
	end
	return format_definition(execute_query_for_script(connection, query))
end

---Parse script from query output
---@param output string Raw query output
---@param db_type string Database type
---@param script_type string Script type (table_create or table_update)
---@return string? script Parsed script or nil
local function parse_script_from_output(output, db_type, script_type)
	-- Trim whitespace
	local script = vim.trim(output)

	-- For SQLite CREATE, the output is the CREATE TABLE statement directly
	if db_type == "sqlite" and script_type == "table_create" then
		return script
	end

	-- For MySQL SHOW CREATE TABLE, output is: tablename\tCREATE TABLE ...
	if (db_type == "mysql" or db_type == "mariadb") and script_type == "table_create" then
		-- Split by tab and take the second part
		local parts = vim.split(script, "\t")
		if #parts >= 2 then
			return parts[2]
		end
		return script
	end

	-- For other databases, the output should be the script itself
	-- Just return it cleaned up
	return script
end

---Generate table script (CREATE, UPDATE, DROP, DELETE) by executing metadata query and extracting result
---@param connection table Database connection
---@param table_name string Table name
---@param script_type string Script type (table_create, table_update, table_drop, table_delete_records)
---@param callback fun(script: string?)? Asynchronous menu callback
---@return string|table? Script or process handle
local function generate_table_script(connection, table_name, script_type, callback)
	-- For DROP and DELETE, we can generate directly without executing a query
	local db_type = connection.type:lower():gsub("[%s%-_]", "")

	if script_type == "table_drop" or script_type == "table_delete_records" then
		local script = string.format("-- %s for %s\n%s", script_type, table_name,
			generate_metadata_query(connection, table_name, script_type))
		if callback then callback(script); return end
		return script
	elseif script_type == "table_create" or script_type == "table_update" then
		-- For CREATE and UPDATE, we need to execute a metadata query and extract the result
		local query = generate_metadata_query(connection, table_name, script_type)
		if not query then
			if callback then callback(nil) end
			return nil
		end

		-- Execute the query and get raw output
		local function format_script(output)
			if not output then
				return string.format("-- Failed to generate %s script for %s", script_type, table_name)
			end
			local script = parse_script_from_output(output, db_type, script_type)
			return script or string.format("-- Failed to parse %s script for %s", script_type, table_name)
		end
		if callback then
			return execute_query_for_script(connection, query, function(output) callback(format_script(output)) end)
		end
		return format_script(execute_query_for_script(connection, query))
	end

	return nil
end

---Runs from buffers outside Enhance (scratch pads, other plugins) as temp query buffers: one per source
---@type table<string, integer> connection + source -> temp bufnr
local run_copies = {}

---Copy a query run from another buffer into a titled temp buffer, so it shows (with its results) under the
---connection's Buffers. The source's next runs update the same buffer, this session or the next.
---@param connection table
---@param source_bufnr integer
---@param query string
---@param title string
---@return integer? bufnr
local function copy_run(connection, source_bufnr, query, title)
	local source = vim.api.nvim_buf_get_name(source_bufnr)
	local key = connection.name .. "\0" .. (source ~= "" and source or tostring(source_bufnr))
	local buf = run_copies[key]
	local path = buf and vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf) or nil
	if not path then
		-- the newest temp file of an earlier session's run of this source, else a new one
		local tmp_dir = get_connection_tmp_dir(connection)
		if not tmp_dir then return nil end
		local context = title:gsub("[^%w._-]", "_"):sub(1, 100)
		local existing = vim.fn.glob(tmp_dir .. "/*-" .. vim.fn.escape(context, "[]*?") .. ".sql", false, true)
		table.sort(existing)
		path = existing[#existing] or next_tmp_filename(connection, title)
		if not path then return nil end
		buf = vim.fn.bufadd(path)
	end
	local lines = vim.split(query, "\n", { plain = true })
	vim.fn.writefile(lines, path)
	vim.fn.bufload(buf)
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
	vim.bo[buf].modified = false
	require("enhance.connections").set_buffer(buf, connection)
	require("enhance.query").setup_keymaps(buf)
	add_buffer_to_tracking(connection.name, buf, path)
	run_copies[key] = buf
	return buf
end

---Create new buffer with script (NO auto-execution)
---@param connection table Database connection
---@param script string SQL script content
---@param context string Context for filename (e.g., "users-create", "products-update")
local function create_script_buffer(connection, script, context)
	-- Create tmp file
	local filename = next_tmp_filename(connection, context)
	if not filename then return end

	-- Write script to file
	vim.fn.writefile(vim.split(script, "\n"), filename)

	-- Switch to query editor window
	if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
		vim.api.nvim_set_current_win(query_editor_win)
	end

	-- Open file-backed buffer
	vim.cmd("edit " .. vim.fn.fnameescape(filename))
	local buf = vim.api.nvim_get_current_buf()

	-- Store connection info
	require("enhance.connections").set_buffer(buf, connection)

	-- Set up keymaps
	require("enhance.query").setup_keymaps(buf)

	-- Track this buffer
	add_buffer_to_tracking(connection.name, buf, filename)

	-- Refresh explorer to show new buffer
	refresh_explorer()

	-- NO auto-execution - user must manually run with <F5>
end

---Start a metadata-dependent menu action without blocking the explorer.
---@param connection table
---@param context string
---@param start fun(callback: fun(script: string?)): table? CLI process handle
local function open_metadata_script(connection, context, start)
	local revision = script_revision
	local selected_connection = require('enhance.connections').get_current()
	local token, finished = {}, false
	local process = start(function(script)
		finished = true
		script_jobs[token] = nil
		if revision ~= script_revision or not workspace_initialized
			or require('enhance.connections').get_current() ~= selected_connection then return end
		if script then
			if script:match('^%-%- Failed ') then
				vim.notify('Failed to generate ' .. context .. ' script', vim.log.levels.ERROR)
			end
			create_script_buffer(connection, script, context)
		else
			vim.notify('Failed to generate ' .. context .. ' script', vim.log.levels.ERROR)
		end
	end)
	if process and not finished then script_jobs[token] = process end
end

---Create new buffer with query and auto-execute (switches query editor buffer)
---@param connection table Database connection
---@param query string SQL query
---@param context string Context for filename (e.g., "users-list", "products-columns")
local function create_and_execute_query(connection, query, context)
	-- Create tmp file
	local filename = next_tmp_filename(connection, context)
	if not filename then return end

	-- Write query to file
	vim.fn.writefile(vim.split(query, "\n"), filename)

	-- Switch to query editor window
	if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
		vim.api.nvim_set_current_win(query_editor_win)
	end

	-- Open file-backed buffer
	vim.cmd("edit " .. vim.fn.fnameescape(filename))
	local buf = vim.api.nvim_get_current_buf()

	-- Store connection info
	require("enhance.connections").set_buffer(buf, connection)

	-- Set up keymaps
	require("enhance.query").setup_keymaps(buf)

	-- Track this buffer
	add_buffer_to_tracking(connection.name, buf, filename)

	-- Refresh explorer to show new buffer
	refresh_explorer()

	-- Auto-execute the query
	vim.schedule(function()
		require("enhance.executor").execute(connection, query)
	end)
end

---Handle 'o' key press in explorer (open/create buffer)
---@param line_num number Current line number
local function handle_open(line_num)
	local lines = vim.api.nvim_buf_get_lines(explorer_buf, 0, -1, false)
	local line = lines[line_num]

	if not line or line == "" then
		return
	end

	local info = node_at(line_num)
	if not info then
		return
	end

	local connections = require("enhance.connections")

	if info.type == 'table_pin' then
		M.toggle_pin(info)
	elseif info.type == 'table_dashboard' then
		local conn = connections.get_connection(info.conn_name)
		if conn then M.open_table_dashboard(conn, info.table_name) end
	elseif info.type == "new_query" then
		-- Create new empty query buffer
		M.new_query()
	elseif info.type == "dashboard" then
		local conn = connections.get_connection(info.conn_name)
		if conn then M.open_dashboard(conn) end
	elseif info.type == "buffer_item" then
		-- Open buffer (regardless of whether it has results)
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local buffers = get_buffers_for_connection(conn.name)
			for _, buf_info in ipairs(buffers) do
				local display_name = get_buffer_display_name(buf_info.filepath)
				if display_name == info.buffer_name then
					-- Switch to query editor window
					if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
						vim.api.nvim_set_current_win(query_editor_win)

						-- If buffer exists, switch to it; otherwise open the file
						if buf_info.bufnr ~= -1 and vim.api.nvim_buf_is_valid(buf_info.bufnr) then
							vim.api.nvim_win_set_buf(query_editor_win, buf_info.bufnr)
						else
							-- Open the file
							vim.cmd("edit " .. vim.fn.fnameescape(buf_info.filepath))
							local new_buf = vim.api.nvim_get_current_buf()

							-- Set connection on buffer
							require("enhance.connections").set_buffer(new_buf, conn)

							-- Set up keymaps
							require("enhance.query").setup_keymaps(new_buf)

							-- Track this buffer
							add_buffer_to_tracking(conn.name, new_buf, buf_info.filepath)
						end
					end
					break
				end
			end
		end
	elseif info.type == "result_item" then
		-- Display the result buffer in results window
		-- Find the parent buffer by looking at the line above
		local lines = vim.api.nvim_buf_get_lines(explorer_buf, 0, -1, false)
		local parent_line = lines[info.line_num - 1]
		if parent_line then
			local parent_info = node_at(info.line_num - 1)
			if parent_info and parent_info.type == "buffer_item" then
				-- Get the buffer info
				local conn = connections.get_connection(info.conn_name)
				if conn then
					local buffers = get_buffers_for_connection(conn.name)
					for _, buf_info in ipairs(buffers) do
						local display_name = get_buffer_display_name(buf_info.filepath)
						if display_name == parent_info.buffer_name then
							-- Get the result buffer
							local result_bufnr = get_result_buffer_info(buf_info.bufnr)
							if result_bufnr and vim.api.nvim_buf_is_valid(result_bufnr) then
								-- Open or reuse results window
								M.open_results()

								-- Display the result buffer
								if results_win and vim.api.nvim_win_is_valid(results_win) then
									require("enhance.results_window").show(results_win, result_bufnr)
									-- and its query in the editor window: the pair moves together
									if buf_info.bufnr ~= -1 and vim.api.nvim_buf_is_valid(buf_info.bufnr)
										and query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
										vim.api.nvim_win_set_buf(query_editor_win, buf_info.bufnr)
									end
									-- Move cursor to results window
									vim.api.nvim_set_current_win(results_win)
								end
							end
							break
						end
					end
				end
			end
		end
	elseif info.type == "saved_query_item" then
		-- Open saved query
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local queries = get_saved_queries_for_connection(conn.name)
			for _, query_info in ipairs(queries) do
				local display_name = get_buffer_display_name(query_info.filepath)
				if display_name == info.query_name then
					-- Switch to query editor window
					if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
						vim.api.nvim_set_current_win(query_editor_win)

						-- If buffer exists, switch to it; otherwise open the file
						if query_info.bufnr ~= -1 and vim.api.nvim_buf_is_valid(query_info.bufnr) then
							vim.api.nvim_win_set_buf(query_editor_win, query_info.bufnr)
						else
							-- Open the file
							vim.cmd("edit " .. vim.fn.fnameescape(query_info.filepath))
							local new_buf = vim.api.nvim_get_current_buf()

							-- Set connection on buffer
							require("enhance.connections").set_buffer(new_buf, conn)

							-- Set up keymaps
							require("enhance.query").setup_keymaps(new_buf)
						end
					end
					break
				end
			end
		end
	elseif
		info.type == "table_columns"
		or info.type == "table_list"
		or info.type == "table_pks"
		or info.type == "table_fks"
		or info.type == "table_indexes"
	then
		-- Generate metadata query in new buffer (no auto-execution)
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local query = generate_metadata_query(conn, info.table_name, info.type)
			if query then
				-- Create new buffer with query (user must manually execute with <F5>)
				local context = string.format("%s-%s", info.table_name, info.type:lower())
				create_script_buffer(conn, query, context)
			end
		end
	elseif
		info.type == "table_create"
		or info.type == "table_update"
		or info.type == "table_drop"
		or info.type == "table_delete_records"
	then
		-- Generate script (no auto-execution)
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local context = string.format("%s-%s", info.table_name, info.type:lower())
			if info.type == 'table_create' or info.type == 'table_update' then
				open_metadata_script(conn, context, function(done)
					return generate_table_script(conn, info.table_name, info.type, done)
				end)
			else
				local script = generate_table_script(conn, info.table_name, info.type)
				if script then create_script_buffer(conn, script, context) end
			end
		end
	elseif
		info.type == "view_alter"
		or info.type == "view_create"
		or info.type == "view_drop"
		or info.type == "view_list"
	then
		local conn = connections.get_connection(info.conn_name)
		if conn then
			-- Pre-fetch definition for ALTER and CREATE (opens ready-to-run script)
			if info.type == "view_alter" or info.type == "view_create" then
				local context = string.format("%s-%s", info.view_name, info.type:lower())
				open_metadata_script(conn, context, function(done)
					return fetch_definition_script(conn, info.view_name, info.type, done)
				end)
			else
				local script = generate_object_script(conn, info.view_name, info.type)
				if script then
					local context = string.format("%s-%s", info.view_name, info.type:lower())
					create_script_buffer(conn, script, context)
				end
			end
		end
	elseif
		info.type == "proc_params"
		or info.type == "proc_execute"
		or info.type == "proc_alter"
		or info.type == "proc_drop"
	then
		local conn = connections.get_connection(info.conn_name)
		if conn then
			-- Pre-fetch definition for ALTER (opens ready-to-run script)
			if info.type == "proc_alter" then
				local context = string.format("%s-%s", info.proc_name, info.type:lower())
				open_metadata_script(conn, context, function(done)
					return fetch_definition_script(conn, info.proc_name, info.type, done)
				end)
			else
				local script = generate_object_script(conn, info.proc_name, info.type)
				if script then
					local context = string.format("%s-%s", info.proc_name, info.type:lower())
					create_script_buffer(conn, script, context)
				end
			end
		end
	elseif
		info.type == "func_params"
		or info.type == "func_execute"
		or info.type == "func_alter"
		or info.type == "func_drop"
	then
		local conn = connections.get_connection(info.conn_name)
		if conn then
			-- Pre-fetch definition for ALTER (opens ready-to-run script)
			if info.type == "func_alter" then
				local context = string.format("%s-%s", info.func_name, info.type:lower())
				open_metadata_script(conn, context, function(done)
					return fetch_definition_script(conn, info.func_name, info.type, done)
				end)
			else
				local script = generate_object_script(conn, info.func_name, info.type)
				if script then
					local context = string.format("%s-%s", info.func_name, info.type:lower())
					create_script_buffer(conn, script, context)
				end
			end
		end
	elseif
		info.type == "temp_columns"
		or info.type == "temp_list"
		or info.type == "temp_create"
		or info.type == "temp_drop"
	then
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local script = generate_object_script(conn, info.table_name, info.type)
			if script then
				local context = string.format("%s-%s", info.table_name, info.type:lower())
				create_script_buffer(conn, script, context)
			end
		end
	end
end

---Handle Enter key press in explorer
---@param line_num number Current line number
local function handle_enter(line_num)
	local lines = vim.api.nvim_buf_get_lines(explorer_buf, 0, -1, false)
	local line = lines[line_num]

	if not line or line == "" then
		return
	end

	local info = node_at(line_num)
	if not info then
		return
	end

	local connections = require("enhance.connections")

	if info.type == "connection" then
		local conn = connections.get_connection(info.conn_name)
		if not conn then
			return
		end

		-- Check if this connection is already active
		local current_conn = connections.get_current()
		local is_already_connected = current_conn and current_conn.name == conn.name

		if is_already_connected then
			-- <CR> on the connected database collapses/expands it; x disconnects
			local conn_key = "conn:" .. conn.name
			expanded[conn_key] = not expanded[conn_key]
			refresh_explorer()
			return
		end

		-- Test the new connection
		local executor = require("enhance.executor")
		probe_revision = probe_revision + 1
		if probe_process then probe_process:kill(9); probe_process = nil end
		local revision = probe_revision
		local finished = false
		local process = executor.test_connection_async(conn, function(success, error_msg)
			finished = true
			if revision ~= probe_revision or not workspace_initialized
				or connections.get_current() ~= current_conn then return end
			probe_process = nil

			if not success then
			-- Connection failed - show error, keep X, don't expand
				vim.notify("Connection failed: " .. (error_msg or "Unknown error"), vim.log.levels.ERROR)
				return
			end
			if current_conn then expanded['conn:' .. current_conn.name] = false end

		-- Connection succeeded - set as current, expand tree, show checkmark
		connections.set_current(conn)
		active_connection = conn -- Track active connection for new queries

		-- Only convert the legacy empty Enhance editor, never a user's open file or the landing page.
		if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
			local query_buf = vim.api.nvim_win_get_buf(query_editor_win)
			if query_buf and vim.api.nvim_buf_is_valid(query_buf)
				and vim.api.nvim_buf_get_name(query_buf) == "Enhance: Editor" then
				-- Only convert if buffer doesn't already have a connection
				if not vim.b[query_buf].enhance_connection then
					-- Get current buffer content
					local lines = vim.api.nvim_buf_get_lines(query_buf, 0, -1, false)

					-- Create tmp file
					local filename = next_tmp_filename(conn, 'tmp')
					if not filename then return end

					-- Write content to file
					vim.fn.writefile(lines, filename)

					-- Rename existing buffer to tmp filepath (instead of creating new buffer)
					pcall(vim.api.nvim_buf_set_name, query_buf, filename)

					-- Set connection on buffer
					require("enhance.connections").set_buffer(query_buf, conn)

					-- Set up keymaps on buffer (may already exist, but ensure they're set)
					require("enhance.query").setup_keymaps(query_buf)

					-- Track this buffer
					add_buffer_to_tracking(conn.name, query_buf, filename)
				end
			end
		end

		local conn_key = "conn:" .. conn.name
		expanded[conn_key] = true  -- Always expand when connecting to new database

		-- Refresh to show checkmark and expanded tree
		refresh_explorer()
		end)
		if not finished then probe_process = process end
	elseif info.type == "dashboard" then
		local conn = connections.get_connection(info.conn_name)
		if conn then M.open_dashboard(conn) end
	elseif info.type == 'table_pin' then
		M.toggle_pin(info)
	elseif info.type == 'table_dashboard' then
		local conn = connections.get_connection(info.conn_name)
		if conn then M.open_table_dashboard(conn, info.table_name) end
	elseif info.type == "buffers" then
		-- Toggle buffers folder expansion
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local key = "conn:" .. conn.name .. ":buffers"
			expanded[key] = not expanded[key]
			refresh_explorer()
		end
	elseif info.type == "buffer_item" then
		-- Toggle buffer expansion if it has results
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local buffers = get_buffers_for_connection(conn.name)
			for _, buf_info in ipairs(buffers) do
				local display_name = get_buffer_display_name(buf_info.filepath)
				if display_name == info.buffer_name then
					-- Check if buffer has results
					local result_bufnr = get_result_buffer_info(buf_info.bufnr)
					local has_results = result_bufnr and vim.api.nvim_buf_is_valid(result_bufnr)

					if has_results then
						-- Toggle buffer expansion to show/hide results
						local key = "conn:" .. conn.name .. ":buffer:" .. display_name
						expanded[key] = not expanded[key]
						refresh_explorer()
					end
					break
				end
			end
		end
	elseif
		info.type == "tables"
		or info.type == "saved"
		or info.type == "views"
		or info.type == "procedures"
		or info.type == "functions"
		or info.type == "temp_tables"
	then
		-- Toggle folder expansion (all top-level and nested folders)
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local key = "conn:" .. conn.name .. ":" .. info.type
			expanded[key] = not expanded[key]
			refresh_explorer()
		end
	elseif info.type == "table" then
		-- Toggle table expansion to show sub-items
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local key = "conn:" .. conn.name .. ":table:" .. info.table_name
			expanded[key] = not expanded[key]
			refresh_explorer()
		end
	elseif info.type == "temp_table" then
		-- Toggle global temp table expansion
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local key = "conn:" .. conn.name .. ":temp_table:" .. info.table_name
			expanded[key] = not expanded[key]
			refresh_explorer()
		end
	elseif info.type == "view" then
		-- Toggle view expansion
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local key = "conn:" .. conn.name .. ":view:" .. info.view_name
			expanded[key] = not expanded[key]
			refresh_explorer()
		end
	elseif info.type == "procedure" then
		-- Toggle procedure expansion
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local key = "conn:" .. conn.name .. ":procedure:" .. info.proc_name
			expanded[key] = not expanded[key]
			refresh_explorer()
		end
	elseif info.type == "function" then
		-- Toggle function expansion
		local conn = connections.get_connection(info.conn_name)
		if conn then
			local key = "conn:" .. conn.name .. ":function:" .. info.func_name
			expanded[key] = not expanded[key]
			refresh_explorer()
		end
	end
end

---Start enhance workspace (creates initial layout)
---Types whose <CR> expands/collapses (or acts in place), handled by handle_enter; the rest open
local ENTER_TYPES = {
	connection = true, dashboard = true, table_pin = true, table_dashboard = true,
	buffers = true, saved = true, tables = true, temp_tables = true, views = true, procedures = true, functions = true,
	table = true, temp_table = true, view = true, procedure = true, ["function"] = true,
}

---<CR>: expand/collapse a folder (and a buffer that has results), open anything else
---@param line_num integer
activate = function(line_num)
	local node = node_at(line_num)
	if not node then return end
	if ENTER_TYPES[node.type] or (node.type == "buffer_item" and node.has_results) then
		handle_enter(line_num)
	else
		handle_open(line_num)
	end
end

---Indentation of a framed explorer line (the tree's depth)
---@param line_num integer
---@return integer?
local function depth(line_num)
	local line = vim.api.nvim_buf_get_lines(explorer_buf, line_num - 1, line_num, false)[1]
	return line and #(line:sub(#"│" + 1):match("^%s*")) or nil
end

---n/p: the next/previous item at the same level, staying inside the current parent
---@param dir integer 1 or -1
step_sibling = function(dir)
	local here = vim.fn.line(".")
	local level = node_at(here) and depth(here)
	if not level then return end
	local last = vim.api.nvim_buf_line_count(explorer_buf)
	local line = here + dir
	while line >= 1 and line <= last do
		if node_at(line) then
			local d = depth(line)
			if d < level then return end -- left the parent
			if d == level then
				vim.api.nvim_win_set_cursor(0, { line, 0 })
				return
			end
		end
		line = line + dir
	end
end

---b: back to the parent node and collapse it
back_to_parent = function()
	local here = vim.fn.line(".")
	local level = node_at(here) and depth(here)
	if not level or level == 0 then return end
	for line = here - 1, 1, -1 do
		local node = node_at(line)
		if node and depth(line) < level then
			vim.api.nvim_win_set_cursor(0, { line, 0 })
			if node.type == "connection" then
				expanded["conn:" .. node.conn_name] = false
				refresh_explorer()
			else
				handle_enter(line) -- the parent is open (we were inside it): this collapses it
			end
			return
		end
	end
end

---Open the explorer drawer on the left: fixed width, no wrapping, no split separator (review.nvim's panel look)
local function open_explorer_window()
	local width = 35 -- TODO: Make configurable
	vim.cmd("topleft vsplit")
	explorer_win = vim.api.nvim_get_current_win()
	vim.api.nvim_win_set_buf(explorer_win, explorer_buf)
	vim.api.nvim_win_set_width(explorer_win, width)
	for option, value in pairs({
		number = false,
		relativenumber = false,
		signcolumn = "no",
		foldcolumn = "0",
		cursorline = true,
		wrap = false,
		list = false,
		spell = false,
		winfixwidth = true, -- <C-w>= leaves the drawer alone
		-- no visible split line between the drawer and the editor
		fillchars = "vert: ,vertleft: ,vertright: ,verthoriz: ,eob: ",
		winhighlight = "WinSeparator:Normal",
	}) do
		vim.wo[explorer_win][option] = value
	end
end

function M.start()
	-- If workspace already initialized, do nothing
	if workspace_initialized then
		return
	end
	-- old temporary query files go, just after the workspace is up (tmp_retention_days)
	vim.schedule(function()
		local days = (require("enhance").config or {}).tmp_retention_days
		if type(days) == "number" then
			prune_tmp_files(days)
			refresh_explorer()
		end
	end)
	local initial_buf = vim.api.nvim_get_current_buf()
	local initial_lines = vim.api.nvim_buf_get_lines(initial_buf, 0, -1, false)
	local is_empty_buffer = vim.bo[initial_buf].filetype == "snacks_dashboard"
		or (vim.api.nvim_buf_get_name(initial_buf) == ""
			and vim.bo[initial_buf].buftype == ""
			and not vim.bo[initial_buf].modified
			and #initial_lines == 1 and initial_lines[1] == "")

	-- Use current tab for workspace (no new tab creation)
	explorer_tab = vim.api.nvim_get_current_tabpage()
	workspace_initialized = true
	workspace_autocmd_group = vim.api.nvim_create_augroup("EnhanceExplorerWorkspace", { clear = true })
	local tmp_pattern = vim.fn.stdpath('data') .. '/enhance.nvim/*/tmp/*.sql'
	local saved_pattern = vim.fn.stdpath('data') .. '/enhance.nvim/*/queries/*.sql'

	-- Helper function to auto-save a tmp buffer
	local function auto_save_tmp_buffer(bufnr)
		-- Only save if buffer is modified and valid
		if vim.api.nvim_buf_is_valid(bufnr) and vim.bo[bufnr].modified then
			local filepath = vim.api.nvim_buf_get_name(bufnr)
			if filepath and filepath ~= "" and is_tmp_file(filepath) then
				-- Bypass only our manual-save BufWriteCmd handler. A normal :write here
				-- fires BufWriteCmd and never writes the tmp file.
				local ok, err = pcall(vim.api.nvim_buf_call, bufnr, function()
					vim.cmd('silent noautocmd write!')
				end)
				if not ok then
					vim.notify(string.format('Failed to auto-save tmp buffer: %s (%s)', filepath, err), vim.log.levels.WARN)
				end
				return ok
			end
		end
		return false
	end

	-- Set up autocmd to auto-save tmp buffers when leaving them
	vim.api.nvim_create_autocmd({ "BufLeave", "BufWinLeave" }, {
		group = workspace_autocmd_group,
		pattern = tmp_pattern,
		callback = function(args)
			auto_save_tmp_buffer(args.buf)
		end,
		desc = "Auto-save enhance.nvim tmp buffers when leaving",
	})

	-- Set up autocmd to auto-save tmp buffer before quitting (fires before :q check)
	vim.api.nvim_create_autocmd("QuitPre", {
		group = workspace_autocmd_group,
		callback = function()
			local bufnr = vim.api.nvim_get_current_buf()
			local filepath = vim.api.nvim_buf_get_name(bufnr)
			if filepath and is_tmp_file(filepath) then
				auto_save_tmp_buffer(bufnr)
			end
		end,
		desc = "Auto-save enhance.nvim tmp buffer before quitting",
	})

	-- Helper function to save all tmp buffers (for testing and VimLeavePre)
	local function save_all_tmp_buffers()
		local saved_count = 0
		for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
			if vim.api.nvim_buf_is_valid(bufnr) then
				local filepath = vim.api.nvim_buf_get_name(bufnr)
				if filepath and is_tmp_file(filepath) then
					if auto_save_tmp_buffer(bufnr) then saved_count = saved_count + 1 end
				end
			end
		end
		return saved_count
	end

	-- Set up autocmd to auto-save all tmp buffers before quitting Neovim
	vim.api.nvim_create_autocmd("VimLeavePre", {
		group = workspace_autocmd_group,
		callback = function()
			save_all_tmp_buffers()
		end,
		desc = "Auto-save all enhance.nvim tmp buffers before quitting",
	})

	-- Expose function for testing
	M._save_all_tmp_buffers = save_all_tmp_buffers

	-- Configure tmp buffers to prevent prompts and warnings
	vim.api.nvim_create_autocmd("BufEnter", {
		group = workspace_autocmd_group,
		pattern = tmp_pattern,
		callback = function()
			vim.opt_local.confirm = false  -- Disable overwrite confirmation prompts
			vim.opt_local.autoread = true  -- Auto-reload if file changes (prevents W13 warnings)
		end,
		desc = "Configure enhance.nvim tmp buffers to prevent prompts",
	})

	-- Configure saved query buffers to show save confirmation on :qa
	vim.api.nvim_create_autocmd("BufEnter", {
		group = workspace_autocmd_group,
		pattern = saved_pattern,
		callback = function()
			vim.opt_local.confirm = true  -- Show "Save changes?" dialog on :qa
		end,
		desc = "Configure enhance.nvim saved queries to prompt on quit",
	})

	-- Set up autocmd to handle manual saving tmp buffers (prompts to save to queries/)
	-- Use BufWriteCmd to completely override the write behavior
	vim.api.nvim_create_autocmd("BufWriteCmd", {
		group = workspace_autocmd_group,
		pattern = tmp_pattern,
		callback = function(args)
			-- Manual save: show prompt to save to queries/
			handle_tmp_buffer_save(args.buf)
		end,
		desc = "Handle manual save of enhance.nvim tmp buffers to queries directory",
	})

	-- Set up autocmd to clean up buffer tracking when buffers are deleted
	-- the frame is sized to the window: redraw when it changes size
	vim.api.nvim_create_autocmd("WinResized", {
		group = workspace_autocmd_group,
		callback = function()
			if explorer_win and vim.tbl_contains(vim.v.event.windows or {}, explorer_win) then
				schedule_refresh()
			end
		end,
		desc = "Redraw the enhance.nvim explorer frame at its new size",
	})

	vim.api.nvim_create_autocmd({ "BufDelete", "BufWipeout" }, {
		group = workspace_autocmd_group,
		callback = function(args)
			remove_buffer_from_tracking(args.buf)
		end,
		desc = "Clean up enhance.nvim buffer tracking on buffer deletion",
	})

	-- Create buffer if needed
	if not explorer_buf or not vim.api.nvim_buf_is_valid(explorer_buf) then
		explorer_buf = vim.api.nvim_create_buf(false, true)
		vim.bo[explorer_buf].filetype = "enhance-explorer"
		vim.bo[explorer_buf].bufhidden = "hide"
		vim.bo[explorer_buf].modifiable = false

		-- Highlight groups come from enhance.highlights (setup and ColorScheme), so user overrides survive

		-- Keys (the user's rules: at most 2 keys, n/p next/previous, q closes, Enter opens)
		local function map(mode, lhs, fn, desc, opts)
			vim.keymap.set(mode, lhs, fn, vim.tbl_extend("force",
				{ buffer = explorer_buf, nowait = true, desc = "Enhance explorer: " .. desc }, opts or {}))
		end
		map("n", "<CR>", function() activate(vim.fn.line(".")) end, "expand/collapse a folder, open an item")
		map("n", "o", function() handle_open(vim.fn.line(".")) end, "open the item (a buffer with results too)")
		map("n", "n", function() step_sibling(1) end, "next item at this level")
		map("n", "p", function() step_sibling(-1) end, "previous item at this level")
		map("n", "b", back_to_parent, "back to the parent and collapse it")
		map("n", "q", function() M.close() end, "close")
		map("n", "R", function() M.refresh() end, "refresh")
		map("n", "m", function()
			local info = node_at(vim.fn.line("."))
			if info and (info.type == "table" or info.type == "table_pin") then
				M.toggle_pin(info)
			else
				vim.notify("Place the cursor on a table to pin it", vim.log.levels.WARN)
			end
		end, "pin/unpin the table on the dashboard")
		map("n", "x", function()
			local info = node_at(vim.fn.line("."))
			local current = require("enhance.connections").get_current()
			if info and info.type == "connection" and current and current.name == info.conn_name then
				require("enhance.connections").disconnect()
				active_connection = nil
			end
		end, "disconnect the connection under the cursor")
		map("n", "d", function()
			local info = node_at(vim.fn.line("."))
			if info and (info.type == "buffer_item" or info.type == "saved_query_item") then
				local filename = info.buffer_name or info.query_name
				if filename then M.delete_file(filename) end
			end
		end, "delete the buffer or saved query")
		map("x", "d", ':<C-u>lua require("enhance.explorer")._visual_delete()<CR>', "delete the selected files",
			{ silent = true })
		map("n", "r", function()
			local info = node_at(vim.fn.line("."))
			if info and info.type == "saved_query_item" and info.query_name then
				M.rename_saved_query(info.query_name)
			else
				vim.notify("Rename only works for saved queries", vim.log.levels.WARN)
			end
		end, "rename the saved query")
	end

	open_explorer_window()

	-- Build content AFTER window is created
	refresh_explorer()

	-- Keep the right window for the landing page or the user's existing buffer.
	-- Move to the right window (created by vsplit)
	vim.cmd("wincmd l")

	-- Track the query editor window
	query_editor_win = vim.api.nvim_get_current_win()

	if is_empty_buffer then
		initial_editor_buf = initial_buf
		require("enhance.landing").show_welcome(query_editor_win)
	end

	-- Focus the query editor so user can start typing
	vim.api.nvim_set_current_win(query_editor_win)
end

---Replace the welcome page with the connected database overview.
---Do not replace a query or another user buffer in the editor window.
---@param connection table
---@param force boolean? Reopen the dashboard even when another buffer is visible
---@param row_counts table[]|false? Previously loaded catalog estimates
---@param skip_fetch boolean? Do not repeat an already completed catalog lookup
function M.show_dashboard(connection, force, row_counts, skip_fetch)
	if not workspace_initialized then
		return
	end
	active_connection = connection
	if not query_editor_win or not vim.api.nvim_win_is_valid(query_editor_win) then
		return
	end
	local buf = vim.api.nvim_win_get_buf(query_editor_win)
	if not force and not require("enhance.landing").is_landing(buf) then
		return
	end
	local db_type = connection.type:lower():gsub("[%s%-_]", "")
	local update_dashboard
	local function catalog_ready()
		if update_dashboard then update_dashboard() end
	end
	local view_count = (db_type == "sqlserver" or db_type == "mssql")
		and #fetch_views(connection, nil, true, catalog_ready) or nil
	local landing = require("enhance.landing")
	local tables = fetch_tables(connection, nil, true, catalog_ready)
	local temp_buffers = 0
	for _, buffer in ipairs(get_buffers_for_connection(connection.name)) do
		if vim.fn.filereadable(buffer.filepath) == 1 then
			temp_buffers = temp_buffers + 1
		end
	end
	local local_counts = {
		saved_queries = #get_saved_queries_for_connection(connection.name),
		temp_buffers = temp_buffers,
	}
	local win = query_editor_win
	local pins = require('enhance.dashboard_pins').list(connection)
	local revision = (dashboard_revision[connection.name] or 0) + 1
	dashboard_revision[connection.name] = revision
	local previous_dashboard = dashboard_buffers[connection.name]
	local shown_buf = landing.show_dashboard(win, connection, tables, view_count, row_counts, local_counts,
		pins, dashboard_pinned_rows[connection.name], dashboard_pinned_details[connection.name],
		dashboard_database_size[connection.name])
	dashboard_buffers[connection.name] = shown_buf
	dashboard_needs_update[connection.name] = nil
	if previous_dashboard and previous_dashboard ~= shown_buf and vim.api.nvim_buf_is_valid(previous_dashboard) then
		vim.api.nvim_buf_delete(previous_dashboard, { force = true })
	end
	update_dashboard = function()
		if dashboard_revision[connection.name] ~= revision then return end
		tables = fetch_tables(connection, nil, true)
		if db_type == 'sqlserver' or db_type == 'mssql' then
			view_count = #fetch_views(connection, nil, true)
		end
		local current_buf = dashboard_buffers[connection.name]
		if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == current_buf then
			dashboard_buffers[connection.name] = landing.show_dashboard(win, connection, tables, view_count,
				dashboard_rows[connection.name], local_counts, pins, dashboard_pinned_rows[connection.name],
				dashboard_pinned_details[connection.name], dashboard_database_size[connection.name])
		else
			dashboard_needs_update[connection.name] = true
		end
	end
	if (db_type == "sqlserver" or db_type == "mssql") and not skip_fetch then
		require("enhance.dashboard_data").fetch_sqlserver_rows(connection, function(rows)
			if dashboard_revision[connection.name] ~= revision then return end
			dashboard_rows[connection.name] = rows or false
			update_dashboard()
		end)
	end
	if (db_type == 'sqlserver' or db_type == 'mssql') and dashboard_database_size[connection.name] == nil then
		require('enhance.dashboard_data').fetch_database_size(connection, function(size)
			if dashboard_revision[connection.name] ~= revision then return end
			dashboard_database_size[connection.name] = size or false
			update_dashboard()
		end)
	end
	if (db_type == 'sqlserver' or db_type == 'mssql') and #pins > 0 and dashboard_pinned_rows[connection.name] == nil then
		require('enhance.dashboard_data').fetch_pinned_rows(connection, pins, function(rows)
			if dashboard_revision[connection.name] ~= revision then return end
			dashboard_pinned_rows[connection.name] = rows or false
			update_dashboard()
		end)
	end
	if (db_type == 'sqlserver' or db_type == 'mssql') and #pins > 0
		and dashboard_pinned_details[connection.name] == nil then
		require('enhance.dashboard_data').fetch_pinned_details(connection, pins, function(details)
			if dashboard_revision[connection.name] ~= revision then return end
			dashboard_pinned_details[connection.name] = details or false
			update_dashboard()
		end)
	end
end

---Open the selected SQL Server table's metrics, schema, and dependency dashboard.
---@param connection table
---@param name string
---@param force boolean? Re-fetch metadata when refreshing the visible table dashboard
function M.open_table_dashboard(connection, name, force)
	local current = require('enhance.connections').get_current()
	if not current or current.name ~= connection.name then
		vim.notify('Connect to ' .. connection.name .. ' before opening its table dashboard', vim.log.levels.WARN)
		return
	end
	if not query_editor_win or not vim.api.nvim_win_is_valid(query_editor_win) then return end
	local key = connection.name .. '\0' .. name
	local cached = table_dashboard_buffers[key]
	if not force and cached and vim.api.nvim_buf_is_valid(cached)
		and table_dashboard_versions[key] == table_dashboard_revision then
		vim.api.nvim_set_current_win(query_editor_win)
		if vim.api.nvim_win_get_buf(query_editor_win) ~= cached then
			require('enhance.landing').open_existing(query_editor_win, cached)
		end
		return
	end
	if cached and vim.api.nvim_buf_is_valid(cached)
		and vim.api.nvim_win_get_buf(query_editor_win) ~= cached then
		vim.api.nvim_buf_delete(cached, { force = true })
	end
	local data = require('enhance.table_dashboard_data')
	local win = query_editor_win
	table_dashboard_revision = table_dashboard_revision + 1
	local revision = table_dashboard_revision
	local paths = {}
	for _, query in ipairs(get_saved_queries_for_connection(connection.name)) do
		paths[#paths + 1] = query.filepath
	end
	local state = { saved = data.saved_references(paths, name) }
	local displayed
	local function open_reference(ref)
		if ref.path then
			vim.api.nvim_set_current_win(win)
			vim.cmd('edit ' .. vim.fn.fnameescape(ref.path))
			local buf = vim.api.nvim_get_current_buf()
			require("enhance.connections").set_buffer(buf, connection)
			require('enhance.query').setup_keymaps(buf)
		else
			data.fetch_definition(connection, ref.name, function(definition)
				if revision ~= table_dashboard_revision or not vim.api.nvim_win_is_valid(win)
					or vim.api.nvim_win_get_buf(win) ~= displayed then return end
				if definition and vim.api.nvim_win_is_valid(win) then
					create_script_buffer(connection, definition, ref.name:gsub('[^%w%-]', '-') .. '-definition')
				else
					vim.notify('Definition unavailable for ' .. ref.name, vim.log.levels.WARN)
				end
			end)
		end
	end
	local function redraw()
		if revision ~= table_dashboard_revision then return end
		if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= displayed then
			table_dashboard_versions[key] = nil
			return
		end
		displayed = require('enhance.landing').show_table_dashboard(win, connection, name, state,
			open_reference, function() M.open_table_dashboard(connection, name, true) end)
		table_dashboard_buffers[key] = displayed
		table_dashboard_versions[key] = revision
	end
	vim.api.nvim_set_current_win(win)
	displayed = require('enhance.landing').show_table_dashboard(win, connection, name, state,
		open_reference, function() M.open_table_dashboard(connection, name, true) end)
	table_dashboard_buffers[key] = displayed
	table_dashboard_versions[key] = revision
	local function selected(rows)
		if not rows or #rows == 0 then return false end
		for _, row in ipairs(rows) do
			if row.name == name or row.name == 'dbo.' .. name then return row end
		end
		return rows[1]
	end
	require('enhance.dashboard_data').fetch_pinned_rows(connection, { name }, function(rows)
		state.rows = selected(rows)
		redraw()
	end)
	require('enhance.dashboard_data').fetch_pinned_details(connection, { name }, function(rows)
		state.metrics = selected(rows)
		redraw()
	end)
	data.fetch_create_script(connection, name, function(script)
		state.script = script or false
		redraw()
	end)
	data.fetch_references(connection, name, function(refs)
		state.references = refs or false
		redraw()
	end)
end

---Pin or unpin a table selected in the explorer.
---@param info table Parsed table node
function M.toggle_pin(info)
	local conn = require('enhance.connections').get_connection(info.conn_name)
	if not conn then return end
	local pinned, err = require('enhance.dashboard_pins').toggle(conn, info.table_name)
	if pinned == nil then vim.notify(err, vim.log.levels.WARN); return end
	-- An in-flight lookup for the old pin list must not repopulate the cache,
	-- even when the dashboard is hidden and won't rerender until reopened.
	dashboard_revision[conn.name] = (dashboard_revision[conn.name] or 0) + 1
	dashboard_pinned_rows[conn.name] = nil
	dashboard_pinned_details[conn.name] = nil
	refresh_explorer()
	if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win)
		and dashboard_buffers[conn.name] == vim.api.nvim_win_get_buf(query_editor_win) then
		local rows = dashboard_rows[conn.name]
		M.show_dashboard(conn, true, rows, rows ~= nil)
	else
		dashboard_needs_update[conn.name] = true
	end
end

---Return to the active connection's dashboard from the explorer.
---@param connection table
function M.open_dashboard(connection)
	local current = require("enhance.connections").get_current()
	if not current or current.name ~= connection.name then
		vim.notify("Connect to " .. connection.name .. " before opening its dashboard", vim.log.levels.WARN)
		return
	end
	if not query_editor_win or not vim.api.nvim_win_is_valid(query_editor_win) then return end
	vim.api.nvim_set_current_win(query_editor_win)
	local cached = dashboard_buffers[connection.name]
	if cached and vim.api.nvim_buf_is_valid(cached) and not dashboard_needs_update[connection.name] then
		if vim.api.nvim_win_get_buf(query_editor_win) ~= cached then
			require("enhance.landing").open_existing(query_editor_win, cached)
		end
	else
		local rows = dashboard_rows[connection.name]
		M.show_dashboard(connection, true, rows, rows ~= nil)
	end
end

---Reload this connection's dashboard metadata and catalog chart on demand.
---@param connection table
function M.refresh_dashboard(connection)
	if not query_editor_win or not vim.api.nvim_win_is_valid(query_editor_win)
		or not require("enhance.landing").is_landing(vim.api.nvim_win_get_buf(query_editor_win)) then
		return
	end
	table_cache["tables:" .. connection.name] = nil
	object_cache["views:" .. connection.name] = nil
	dashboard_rows[connection.name] = nil
	dashboard_database_size[connection.name] = nil
	dashboard_pinned_rows[connection.name] = nil
	dashboard_pinned_details[connection.name] = nil
	M.show_dashboard(connection)
	refresh_explorer()
end

---Open explorer drawer (show if hidden)
function M.open()
	if not workspace_initialized then
		vim.notify("Run :EnhanceStart first to initialize workspace", vim.log.levels.WARN)
		return
	end

	if explorer_win and vim.api.nvim_win_is_valid(explorer_win) then
		-- Already open, just focus it
		vim.api.nvim_set_current_win(explorer_win)
		return
	end

	open_explorer_window()

	-- Refresh content
	refresh_explorer()
end

---Close explorer drawer
function M.close()
	if explorer_win and vim.api.nvim_win_is_valid(explorer_win) then
		vim.api.nvim_win_close(explorer_win, false)
		explorer_win = nil
	end
end

---Toggle explorer drawer
function M.toggle()
	if explorer_win and vim.api.nvim_win_is_valid(explorer_win) then
		M.close()
	else
		M.open()
	end
end

---Stop enhance workspace without closing the user's tab or query buffers.
function M.stop()
	if not workspace_initialized then
		vim.notify("Enhance workspace not started", vim.log.levels.WARN)
		return
	end
	script_revision = script_revision + 1
	for _, process in pairs(script_jobs) do process:kill(9) end
	script_jobs = {}
	probe_revision = probe_revision + 1
	if probe_process then probe_process:kill(9); probe_process = nil end

	-- These splits were created by Enhance; the editor window and tab existed beforehand.
	-- Do not switch tabs or discard a modified query just to stop the workspace.
	if results_win and vim.api.nvim_win_is_valid(results_win)
		and vim.api.nvim_win_get_tabpage(results_win) == explorer_tab
		and not vim.bo[vim.api.nvim_win_get_buf(results_win)].modified then
		vim.api.nvim_win_close(results_win, false)
	end
	if explorer_win and vim.api.nvim_win_is_valid(explorer_win)
		and vim.api.nvim_win_get_tabpage(explorer_win) == explorer_tab
		and not vim.bo[vim.api.nvim_win_get_buf(explorer_win)].modified then
		vim.api.nvim_win_close(explorer_win, false)
	end
	if initial_editor_buf and vim.api.nvim_buf_is_valid(initial_editor_buf)
		and query_editor_win and vim.api.nvim_win_is_valid(query_editor_win)
		and require("enhance.landing").is_landing(vim.api.nvim_win_get_buf(query_editor_win)) then
		vim.api.nvim_win_set_buf(query_editor_win, initial_editor_buf)
	end
	if workspace_autocmd_group then
		vim.api.nvim_clear_autocmds({ group = workspace_autocmd_group })
		workspace_autocmd_group = nil
	end
	for _, buf in pairs(dashboard_buffers) do
		if vim.api.nvim_buf_is_valid(buf) and not vim.bo[buf].modified then
			pcall(vim.api.nvim_buf_delete, buf, { force = false })
		end
	end
	for _, buf in pairs(table_dashboard_buffers) do
		if vim.api.nvim_buf_is_valid(buf) and not vim.bo[buf].modified then
			pcall(vim.api.nvim_buf_delete, buf, { force = false })
		end
	end

	-- Reset state
	workspace_initialized = false
	explorer_tab = nil
	initial_editor_buf = nil
	explorer_buf = nil
	query_editor_win = nil
	results_win = nil
	active_connection = nil
	expanded = {}
	table_cache = {}
	object_cache = {}
	catalog_revision = catalog_revision + 1
	for _, process in pairs(catalog_jobs) do process:kill(9) end
	catalog_jobs = {}
	catalog_listeners = {}
	connection_buffers = {}
	dashboard_buffers = {}
	table_dashboard_buffers = {}
	table_dashboard_versions = {}
	table_dashboard_revision = 0
	dashboard_rows = {}
	dashboard_database_size = {}
	dashboard_pinned_rows = {}
	dashboard_pinned_details = {}
	dashboard_needs_update = {}
	dashboard_revision = {}
end

---Check if explorer is open
---@return boolean
function M.is_open()
	return explorer_win ~= nil and vim.api.nvim_win_is_valid(explorer_win)
end

---Check if workspace is initialized
---@return boolean
function M.is_initialized()
	return workspace_initialized
end

---Refresh the explorer (clear cache and redraw)
function M.refresh()
	if not M.is_open() then
		vim.notify("Explorer is not open", vim.log.levels.WARN)
		return
	end

	-- R also reloads enhance.bod's catalog (completion) for the connected database
	if active_connection then pcall(require("enhance.catalog").refresh, active_connection) end

	-- Invalidate pending lookups so their late results cannot repaint a new tree.
	catalog_revision = catalog_revision + 1
	for _, process in pairs(catalog_jobs) do process:kill(9) end
	catalog_jobs = {}
	catalog_listeners = {}
	table_cache = {}
	object_cache = {}

	-- Redraw the explorer
	refresh_explorer()
end

---Get the results window ID (for results module to reuse)
---@return number? Window ID or nil
---The window query buffers open in (the workspace's editor window)
---@return integer?
function M.get_query_editor_window()
	return query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) and query_editor_win or nil
end

---The explorer drawer's window
---@return integer?
function M.get_explorer_window()
	return explorer_win and vim.api.nvim_win_is_valid(explorer_win) and explorer_win or nil
end

function M.get_results_window()
	return results_win
end

---Set the results window ID (called by results module)
---@param win_id number Window ID
function M.set_results_window(win_id)
	results_win = win_id
end

---Set the last results buffer (called by results module)
---@param buf_id number Buffer ID
function M.set_last_results_buffer(buf_id)
	last_results_buf = buf_id
end

---Close results window
function M.close_results()
	if results_win and vim.api.nvim_win_is_valid(results_win) then
		vim.api.nvim_win_close(results_win, false)
		results_win = nil
	end
end

---Open results window (create if needed)
function M.open_results()
	if not workspace_initialized then
		vim.notify("Run :EnhanceStart first to initialize workspace", vim.log.levels.WARN)
		return
	end

	if results_win and vim.api.nvim_win_is_valid(results_win) then
		-- Already open, just focus it
		vim.api.nvim_set_current_win(results_win)
		return
	end

	-- Create results window (bottom split)
	-- Focus query editor first to split from there
	if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
		vim.api.nvim_set_current_win(query_editor_win)
	end

	vim.cmd("split")
	results_win = vim.api.nvim_get_current_win()

	-- The shown query's results, else the last results shown, else (nothing has run yet) the placeholder
	local results_window = require("enhance.results_window")
	local buf
	if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
		buf = get_result_buffer_info(vim.api.nvim_win_get_buf(query_editor_win))
		if buf and not vim.api.nvim_buf_is_valid(buf) then buf = nil end
	end
	buf = buf or results_window.last_results() or results_window.placeholder()
	results_window.show(results_win, buf)
end

---Toggle results window visibility
function M.toggle_results()
	if results_win and vim.api.nvim_win_is_valid(results_win) then
		M.close_results()
	else
		M.open_results()
	end
end

---Create new empty query buffer
function M.new_query()
	if not workspace_initialized then
		vim.notify("Run :EnhanceStart first to initialize workspace", vim.log.levels.WARN)
		return
	end

	if not active_connection then
		vim.notify("Connect to a database first", vim.log.levels.WARN)
		return
	end

	-- Create tmp file
	local filename = next_tmp_filename(active_connection, 'new-query')
	if not filename then return end

	-- Switch to query editor window
	if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
		vim.api.nvim_set_current_win(query_editor_win)
	end

	-- Create file-backed buffer
	vim.cmd("edit " .. vim.fn.fnameescape(filename))
	local buf = vim.api.nvim_get_current_buf()

	-- Set buffer options for tmp files
	vim.bo[buf].swapfile = false  -- No swap files for tmp buffers
	vim.bo[buf].autoread = true   -- Auto-reload if file changes on disk (prevents warnings)
	-- Mark as a tmp buffer so we can identify it later
	vim.b[buf].enhance_is_tmp = true

	-- Associate with active connection
	require("enhance.connections").set_buffer(buf, active_connection)

	-- Set up query execution keymaps
	require("enhance.query").setup_keymaps(buf)

	-- Track this buffer (will appear in buffer list even before saving)
	add_buffer_to_tracking(active_connection.name, buf, filename)

	-- Refresh explorer to show new buffer in list
	refresh_explorer()
end

---The query file <leader>od acts on: the current buffer when it's a query file, else the query editor's
---@return string? filepath
function M.current_query_file()
	local candidates = { vim.api.nvim_get_current_buf() }
	if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
		table.insert(candidates, vim.api.nvim_win_get_buf(query_editor_win))
	end
	for _, bufnr in ipairs(candidates) do
		local path = vim.api.nvim_buf_get_name(bufnr)
		if is_query_file(path) then return path end
	end
	return nil
end

M._is_query_file = is_query_file

---Delete one query file the user already confirmed (no second prompt)
---@param filepath string
function M.delete_confirmed(filepath)
	delete_file_impl(filepath, true)
end

---Delete a file (tmp or saved query)
---@param filename string? Optional filename to delete. If not provided, deletes current buffer
function M.delete_file(filename)
	-- If no filename provided, delete current buffer in query editor
	if not filename or filename == "" then
		if not query_editor_win or not vim.api.nvim_win_is_valid(query_editor_win) then
			vim.notify("No query editor window found", vim.log.levels.ERROR)
			return
		end

		local bufnr = vim.api.nvim_win_get_buf(query_editor_win)
		local filepath = vim.api.nvim_buf_get_name(bufnr)

		if filepath == "" then
			vim.notify("Current buffer has no file", vim.log.levels.ERROR)
			return
		end

		delete_file_impl(filepath)
		return
	end

	-- Filename provided: search for it
	if not active_connection then
		vim.notify("No active connection", vim.log.levels.ERROR)
		return
	end

	local filepath = find_file_by_name(filename, active_connection.name)
	if not filepath then
		vim.notify("File not found: " .. filename, vim.log.levels.ERROR)
		return
	end

	delete_file_impl(filepath)
end

---Rename a saved query
---@param old_filename string Current filename (without path)
function M.rename_saved_query(old_filename)
	if not active_connection then
		vim.notify("No active connection", vim.log.levels.ERROR)
		return
	end

	-- Find the file
	local old_filepath = find_file_by_name(old_filename, active_connection.name)
	if not old_filepath then
		vim.notify("File not found: " .. old_filename, vim.log.levels.ERROR)
		return
	end

	-- Only allow renaming saved queries (not tmp files)
	if is_tmp_file(old_filepath) then
		vim.notify("Cannot rename tmp files. Save the query first with :w", vim.log.levels.WARN)
		return
	end

	-- Extract current filename without extension
	local current_name = vim.fn.fnamemodify(old_filepath, ":t:r")

	-- Prompt for new name
	vim.ui.input({
		prompt = "Rename query to: ",
		default = current_name,
	}, function(input)
		if not input or input == "" then
			return
		end
		if not valid_query_name(input) then
			vim.notify('Query filename must be a single file name', vim.log.levels.ERROR)
			return
		end

		-- Ensure .sql extension
		local new_filename = input
		if not new_filename:match("%.sql$") then
			new_filename = new_filename .. ".sql"
		end

		-- Build new filepath
		local queries_dir = get_connection_queries_dir(active_connection)
		if not queries_dir then return end
		local new_filepath = queries_dir .. "/" .. new_filename

		-- Check if new name already exists
		if vim.fn.filereadable(new_filepath) == 1 then
			vim.notify("File already exists: " .. new_filename, vim.log.levels.ERROR)
			return
		end

		-- Rename the file
		local ok, err = pcall(vim.fn.rename, old_filepath, new_filepath)
		if not ok then
			vim.notify(string.format("Failed to rename file: %s\nError: %s", old_filename, err), vim.log.levels.ERROR)
			return
		end

		-- Update buffer name if file is open
		local bufnr = vim.fn.bufnr(old_filepath)
		if bufnr ~= -1 and vim.api.nvim_buf_is_valid(bufnr) then
			pcall(vim.api.nvim_buf_set_name, bufnr, new_filepath)
		end

		-- Refresh explorer
		refresh_explorer()
	end)
end

---Delete multiple files in bulk (with single confirmation)
---@param filenames string[] List of filenames to delete
function M.delete_files_bulk(filenames)
	if not filenames or #filenames == 0 then
		vim.notify("No files to delete", vim.log.levels.WARN)
		return
	end

	if not active_connection then
		vim.notify("No active connection", vim.log.levels.ERROR)
		return
	end

	-- Resolve all filenames to filepaths
	local filepaths = {}
	for _, filename in ipairs(filenames) do
		local filepath = find_file_by_name(filename, active_connection.name)
		if filepath and is_query_file(filepath) then
			table.insert(filepaths, filepath)
		end
	end

	if #filepaths == 0 then
		vim.notify("No valid files found to delete", vim.log.levels.WARN)
		return
	end

	-- Show confirmation prompt (using same style as single file deletion)
	local count = #filepaths
	local message = string.format("Delete %d file%s?", count, count > 1 and "s" or "")

	confirm_delete(message, function(confirmed)
		if confirmed then
			-- Delete all files
			local failed_files = {}

			for _, filepath in ipairs(filepaths) do
				-- Get buffer number if file is open
				local bufnr = vim.fn.bufnr(filepath)

				-- Delete the file with error handling
				local ok, result = pcall(vim.fn.delete, filepath)
				if ok and result == 0 then
					-- Close buffer if it was open
					if bufnr ~= -1 and vim.api.nvim_buf_is_valid(bufnr) then
						-- Remove from tracking first
						remove_buffer_from_tracking(bufnr)

						-- If it's the current buffer in query editor, switch to a scratch buffer
						if query_editor_win and vim.api.nvim_win_is_valid(query_editor_win) then
							local current_buf = vim.api.nvim_win_get_buf(query_editor_win)
							if bufnr == current_buf then
								local scratch_buf = vim.api.nvim_create_buf(false, true)
								vim.bo[scratch_buf].filetype = "sql"
								pcall(vim.api.nvim_buf_set_name, scratch_buf, "[Enhance] Editor")
								vim.api.nvim_win_set_buf(query_editor_win, scratch_buf)
							end
						end

						-- Delete the buffer
						vim.api.nvim_buf_delete(bufnr, { force = true })
					end
				else
					-- Track failed deletions
					local filename = vim.fn.fnamemodify(filepath, ":t")
					table.insert(failed_files, filename)
				end
			end

			-- Refresh explorer
			refresh_explorer()

			if #failed_files > 0 then
				vim.notify(
					string.format(
						"Failed to delete %d file%s: %s",
						#failed_files,
						#failed_files > 1 and "s" or "",
						table.concat(failed_files, ", ")
					),
					vim.log.levels.ERROR
				)
			end
		end
	end)
end

---Visual mode delete helper (called from visual mode keymap)
function M._visual_delete()
	-- Get visual selection range
	local start_pos = vim.fn.getpos("'<")
	local end_pos = vim.fn.getpos("'>")
	local start_line = start_pos[2]
	local end_line = end_pos[2]

	-- Get all lines in buffer
	local lines = vim.api.nvim_buf_get_lines(explorer_buf, 0, -1, false)

	-- Collect files to delete
	-- Note: We only collect buffer_item and saved_query_item types.
	-- Result items are automatically cleaned up when their parent buffer is deleted.
	local files_to_delete = {}
	for line_num = start_line, end_line do
		if line_num > 0 and line_num <= #lines then
			local line = lines[line_num]
			local info = node_at(line_num)

			if info and (info.type == "buffer_item" or info.type == "saved_query_item") then
				local filename = info.buffer_name or info.query_name
				if filename then
					table.insert(files_to_delete, filename)
				end
			end
		end
	end

	-- Delete collected files
	if #files_to_delete > 0 then
		M.delete_files_bulk(files_to_delete)
	else
		vim.notify("No files selected for deletion", vim.log.levels.WARN)
	end
end

-- Expose for testing
M._build_explorer_content = render -- as shown: framed, so line numbers match the buffer
M._fetch_tables = fetch_tables
M._fetch_views = fetch_views
M._fetch_procedures = fetch_procedures
M._fetch_functions = fetch_functions
M._fetch_temp_tables = fetch_temp_tables
M._execute_query_for_script = execute_query_for_script
M._generate_metadata_query = generate_metadata_query
M._generate_table_script = generate_table_script
M._generate_object_script = generate_object_script
M._fetch_definition_script = fetch_definition_script
M._get_db_icon = get_db_icon
M._get_node_icon = get_node_icon
M._cleanup_invalid_buffers = cleanup_invalid_buffers
M._remove_buffer_from_tracking = remove_buffer_from_tracking
M._get_connection_tmp_dir = get_connection_tmp_dir
M._get_connection_queries_dir = get_connection_queries_dir
M._handle_enter = handle_enter
M._handle_open = handle_open

-- Test helpers
---Test seam: use a buffer as the explorer, with the nodes its lines show
---@param bufnr integer?
---@param rows table<integer, table>?
M._set_explorer_buf = function(bufnr, rows)
	explorer_buf = bufnr
	explorer_rows = rows or {}
end

M._set_active_connection = function(conn)
	active_connection = conn
end

-- Expose for results module
---Get the currently visible buffer in the query editor window
---@return number? bufnr Buffer number or nil
function M.get_current_editor_buffer()
	if not query_editor_win or not vim.api.nvim_win_is_valid(query_editor_win) then
		return nil
	end
	return vim.api.nvim_win_get_buf(query_editor_win)
end

M.associate_result_buffer = associate_result_buffer
M.get_result_buffer_info = get_result_buffer_info
M.get_query_buffer_for_result = get_query_buffer_for_result
M.is_tmp_file = is_tmp_file
M.refresh_explorer = refresh_explorer

---Collapse a connection's tree
---@param conn_name string Connection name
function M.collapse_connection(conn_name)
	local conn_key = "conn:" .. conn_name
	expanded[conn_key] = false
end

M._node_at = node_at
M._prune_tmp_files = function(days, now) return prune_tmp_files(days, now) end
M._get_buffers_for_connection = get_buffers_for_connection
M.copy_run = copy_run
M._get_saved_queries_for_connection = get_saved_queries_for_connection
M._confirm_delete = function(message, callback) return confirm_delete(message, callback) end
M._line_spans = function(line, node) return line_spans(line, node) end
---Test seam: the first line showing a node of this type, as currently rendered
M._line_of_type = function(kind)
	local _, rows = render()
	local best
	for line, node in pairs(rows) do
		if node.type == kind and (not best or line < best) then best = line end
	end
	return best
end

return M
