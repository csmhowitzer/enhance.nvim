<img width="576" height="384" alt="image" src="https://github.com/user-attachments/assets/c9771bd0-8f83-4533-8d29-104db5b8ddce" />


# enhance.nvim

A pure Lua database interface for Neovim with intelligent result formatting and modern UI. Compatible with vim-dadbod-ui connection format.

## Features

- **Multi-database Support**: SQL Server, SQLite, MySQL, PostgreSQL
- **URL connection strings**: Uses standard database URL format for connections
- **Fast Execution**: Lightweight CLI-based query execution
- **Explorer UI**: Tree-based database browser with drawer layout
- **Syntax Highlighting**: Customize and make your SQL syntax colors come to life!
- **Temp Buffers**: Query buffers stored without needing to save 
- **Secure**: Credentials stored in external JSON file (outside version control)

<img width="2559" height="1326" alt="image" src="https://github.com/user-attachments/assets/067fdef2-ce2e-4487-b31c-6b43b5580595" />


## Requirements

### Neovim Version

- **Required**: Neovim 0.10+ (for floating window features)
- **Optional**: [vim-dadbod](https://github.com/tpope/vim-dadbod), only as vim-dadbod-completion's dependency (`completion = "dadbod"`)
- **Optional**: [vim-dadbod-completion](https://github.com/kristijanhusak/vim-dadbod-completion), only with `completion = "dadbod"` (Enhance completes SQL itself by default)

### CLI Tools

Only SQLite uses a CLI (`sqlite3`). SQL Server, MySQL and PostgreSQL need none: connecting, queries,
completion (enhance.bod), the explorer tree, dashboards and object scripts all go through Enhance's helpers.

**SQLite** — macOS:

```sh
brew install sqlite3
```

Linux:

```sh
apt install sqlite3
```

### Docker Connections

When connecting to databases running in Docker containers, note the following:

**MySQL:** Use `127.0.0.1` instead of `localhost` to avoid socket errors:

```json
{
  "name": "Docker MySQL",
  "url": "mysql://root:root@127.0.0.1:3306/example_mysql"
}
```

**Why:** The MySQL client uses Unix sockets when connecting to `localhost`, but Docker containers don't expose socket files on the host system. Using `127.0.0.1` forces a TCP connection.

**All databases:** Ensure CLI tools are installed on your host system (see table above). enhance.nvim runs database commands from the host, not inside containers, so the CLI tools must be available in your system PATH.

## Installation

### With lazy.nvim

```lua
-- In your lua/plugins/enhance.lua or similar
return {
  {
    "csmhowitzer/enhance.nvim",
    -- no dependencies: completion is built in (enhance.bod). For completion = "dadbod" add
    -- dependencies = { "tpope/vim-dadbod", "kristijanhusak/vim-dadbod-completion" }
    config = function()
      require("enhance").setup({
        enabled = true,
        -- connections_file is optional - defaults to ~/.local/share/enhance/connections.json
        -- connections_file = "~/my-custom-path/connections.json",
      })
    end,
  },
}
```

### Structured Query Helpers

- SQL Server and MySQL/MariaDB queries use a self-contained .NET helper; PostgreSQL uses a self-contained Go companion. There is no CLI-table/text fallback. **The pinned `helper-v1.1.1` public release currently supports Ubuntu 24.04 Linux x64/ARM64 only; public macOS and Windows helper assets are not available yet.** The CLIs (`sqlcmd`/`mysql`/`psql`) are not needed. SQLite execution is unchanged.
- On supported Linux hosts, lazy.nvim automatically runs the plugin's `build.lua` during installation/update (including `:Lazy update`) to download and verify both helpers. No .NET/Go SDK or runtime installation, compilation, PATH change, or helper-path configuration is needed.
- MySQL/PostgreSQL accept `ssl_mode`: `disable`, `prefer` (default, matching typical CLI behavior), `require`, `verify-ca`, or `verify-full`. `prefer` may connect without TLS and does not guarantee certificate validation; choose `verify-full` for authenticated TLS. PostgreSQL requires an explicit user/username; helper execution does not inherit PG environment/service/password files. Custom TLS certificate files and GSS authentication are not currently exposed by this helper configuration.
- Helpers execute server SQL, not client scripting: SQLCMD GO/directives, mysql DELIMITER/source commands, psql backslash commands, and PostgreSQL COPY STDIN/STDOUT/replication streams are unsupported. Unsupported COPY responses fail explicitly rather than discarding data. A connection lasts for one execution; cross-execution transactions/session state are not supported.
- Installation uses HTTPS downloads and the SHA-256 hashes pinned in the plugin checkout. Verified binaries are cached under Neovim's data directory; health checks and path lookup never download anything.
- Uses standard OS utilities: `curl` plus `shasum` on macOS, `sha256sum` on Linux, or PowerShell's `Get-FileHash` on Windows. Minimal Linux installations may need these utilities and the runtime's OS libraries.
- Maintainer release instructions: `docs/HELPER_PACKAGING.md`.

### Ubuntu 24.04 / WSL2 Prerequisites

- WSL2 runs the Linux helpers; the installer detects x64 or ARM64 automatically.
- On a minimal Ubuntu 24.04 installation, install standard OS libraries and download utilities with apt:

```sh
sudo apt update
sudo apt install curl ca-certificates libicu74 libssl3t64 libgssapi-krb5-2
```

- These are Ubuntu packages, not .NET/Go SDKs or runtimes. ICU is required: without it, the .NET helper can abort even when its version handshake succeeds. The plugin never runs apt or sudo itself.
- Install the database CLI tools listed above for the databases you use. The exact packages differ on older Ubuntu releases; Ubuntu 24.04 is the initial Linux validation target, not a claim of support for every distribution.
- The pinned Linux helpers download during lazy.nvim installation/update. These prerequisites do not require the development resolver or a separate helper install command.

### Connections File

Create `~/.local/share/enhance/connections.json` with your database connections (vim-dadbod-ui format):

```json
[
  {
    "name": "Local SQLite",
    "url": "sqlite:/Users/yourusername/example.db"
  },
  {
    "name": "Production SQL Server",
    "url": "sqlserver://server.example.com/ProductionDB;user=admin;password=secret;TrustServerCertificate=yes;"
  }
]
```

See [Connection Format](#connection-format) for detailed examples.

## Configuration

### Basic Setup

```lua
require("enhance").setup({
  enabled = true,
  connections_file = "~/.local/share/enhance/connections.json",  -- Optional, this is the default
})
```

### Configuration Options

| Option | Type | Default | Description |
|--------|------|---------|-------------|
| `enabled` | boolean | `true` | Enable/disable the plugin |
| `connections_file` | string | `~/.local/share/enhance/connections.json` | Path to connections JSON file |
| `connections` | table[] | `{}` | Connections listed inline (`{ { name = "Local", type = "sqlite", path = "~/app.db" } }`); when set, used instead of `connections_file` |
| `keymaps.execute_query` | string | `<F5>` | Keymap to execute query |
| `keymaps.toggle` | string \| false | `false` | One key that starts the workspace or shows/hides the explorer, like `<prefix>e` (e.g. `"<leader>a"`) |
| `syntax.tsql` | boolean | `true` | T-SQL colours for SQL Server query buffers and buffers attached through the API (DB pads), instead of treesitter's `sql` parser, which can't parse T-SQL |
| `tmp_retention_days` | number \| false | `14` | Temporary query files (New Query, auto-saved on quit) untouched for this many days and not open are deleted when the workspace starts; saved queries are never touched. `false` keeps them all |
| `completion` | `"bod"` \| `"dadbod"` \| false | `"bod"` | SQL completion in query buffers and attached buffers: enhance.bod (`[EB]`, see SQL completion), vim-dadbod-completion, or none |
| `max_rows` | number \| false | `10000` | Rows kept per result set (every engine). A bigger result shows the first rows and says `Rows: 10,000 of 1,234,567 \| capped at 10,000 · R: all rows` in its status line; `R` in results re-runs it with every row. The helper still reads the rest (so later statements in a script run) but only counts them: memory, the transfer to Neovim and the display stay small. `false`: no cap |
| `cancel_grace_seconds` | number | `5` | When you cancel a query (or it times out), the helper is asked to stop it on the server and gets this long to do so before it's killed. A killed helper only drops the connection, so a statement that returns nothing (a long `UPDATE`) may still finish; you're warned when that happens. `0` kills straight away |
| `format.on` | list | `{}` | Format query buffers automatically: any of `"save"` (before `:w` writes), `"run"` (`F5` on the whole buffer), `"leave"` (leaving the buffer). Never for temporary query files. `<prefix>f` formats any time (see Formatting queries) |
| `format.style` | string | `"nested"` | The layout (see Formatting queries) |
| `format.indent` | number | `4` | Spaces per level |
| `highlights` | table | `{}` | Replace any `Enhance*` highlight group (see Highlight groups) |
| `syntax.all_sql_files` | boolean | `false` | Also use the T-SQL colours for every other `.sql` file, except buffers tied to another engine |
| `ui.results_position` | string | `"split"` | Results window position |
| `ui.show_query_time` | boolean | `true` | Show query execution time |
| `ui.dashboard.card_border` | string | `"EnhanceDashboardBorder"` | Highlight group for database dashboard card borders (defaults to scratch-manager's DB green `#a6d189`) |
| `status_line.enabled` | boolean | `true` | Enable status line in results |
| `status_line.position` | string | `"top"` | Where the results status (rows, time, connection) goes: `"top"` / `"bottom"` (lines in the results buffer), `"winbar"` (the results window's bar: never scrolls away or gets copied with the data), `"none"` |

### Connection Format

enhance.nvim uses a standard database URL connection string and a name property for the displayed name; which ends up as an array of objects with `name` and `url` fields.

**Default File Location:** `~/.local/share/enhance/connections.json` (configurable)

**Format:** Standard database connection URLs

#### SQLite

```json
{
  "name": "Local SQLite",
  "url": "sqlite:/Users/yourusername/example.db"
}
```

**URL Format:** `sqlite:/path/to/database.db`

#### SQL Server

```json
{
  "name": "Production SQL Server",
  "url": "sqlserver://server.example.com/ProductionDB;user=admin;password=secret;TrustServerCertificate=yes;"
}
```

**URL Format:** `sqlserver://host/database;param=value;param=value;`

**Parameters:**
- `user` - Username
- `password` - Password
- `TrustServerCertificate` - `yes` to skip certificate validation (needed for servers with a self-signed certificate); default: validated

**Note:** Omit `user` and `password` for integrated authentication (the helper uses the host's authentication prerequisites). Connecting, queries, completion and the explorer all follow one rule: the server's certificate is validated unless `TrustServerCertificate=yes` (or `trust_server_certificate = true`) is set. Connecting tests the connection through the helper, so no `sqlcmd`/`mysql`/`psql` is needed for it.

#### MySQL

```json
{
  "name": "Dev MySQL",
  "url": "mysql://user:password@localhost:3306/mydb"
}
```

**URL Format:** `mysql://user:password@host:port/database`

**Defaults:** Port `3306` if omitted

#### PostgreSQL

```json
{
  "name": "Staging PostgreSQL",
  "url": "postgresql://user:password@host:5432/mydb"
}
```

**URL Format:** `postgresql://user:password@host:port/database` (or `postgres://...`)

**Defaults:** Port `5432` if omitted

### Complete Example

`~/.local/share/enhance/connections.json`:

```json
[
  {
    "name": "Local SQLite",
    "url": "sqlite:/Users/yourusername/example.db"
  },
  {
    "name": "Production SQL Server",
    "url": "sqlserver://prod-server.example.com/ProductionDB;user=admin;password=secret;TrustServerCertificate=yes;"
  },
  {
    "name": "Dev MySQL",
    "url": "mysql://dev_user:dev_password@localhost:3306/dev_db"
  },
  {
    "name": "Staging PostgreSQL",
    "url": "postgresql://staging_user:staging_password@staging-db.example.com:5432/staging_db"
  }
]
```

### Security Best Practices

1. **Keep connections.json outside version control:**
   ```bash
   echo "connections.json" >> .gitignore
   ```

2. **Set proper file permissions:**
   ```bash
   chmod 600 ~/.local/share/enhance/connections.json
   ```

3. **Use environment-specific files:**
   ```lua
   require("enhance").setup({
     connections_file = vim.fn.expand("~/.config/enhance/connections-" .. vim.env.ENV .. ".json"),
   })
   ```

4. **vim-dadbod-ui compatibility:** You can share the same connections file with vim-dadbod-ui by pointing both plugins to the same file, or vise-versa!

## Usage

### Commands

| Command | Description |
|---------|-------------|
| `:EnhanceStart` | Open the explorer and welcome page (preserves an existing file) |
| `:EnhanceStop` | Stop enhance workspace and close all windows |
| `:EnhanceExplorer` | Toggle database explorer drawer |
| `:EnhanceResults` | Toggle results window |
| `:EnhanceQuery` | Create new query buffer |
| `:EnhanceCancel` | Cancel the running query (from the query buffer or its results) |
| `:EnhanceRefresh` | Refresh explorer (clear cache and redraw) |
| `:EnhanceDeleteFile [filename]` | Delete file (current buffer or specified) |
| `:EnhanceToggle` | Start the workspace, or stop it if it's running |

### Workflow

1. **Start**: Press `<leader>oe` or run `:EnhanceStart` to open the explorer and welcome page in an empty window
2. **Connect**: Press `<CR>` on a connection in explorer to test and expand it; the welcome page is removed and a database overview appears
3. **New Query**: Press `o` on "New Query" or run `:EnhanceQuery`
4. **Write**: Write your SQL query in the editor
5. **Execute**: Press `<F5>` to execute (normal mode: entire buffer, visual mode: selection)
6. **View**: While the query runs, its window's bar shows `Running on <connection> … 1.2s`; results then
   appear in the bottom window, with rows, time and connection above them
7. **Save**: Use `:w` to save query (prompts for filename)
8. **Manage**: Use explorer to view buffers, saved queries, and tables

The welcome page offers `e` to focus the explorer, `n` for a new query after connecting,
and `?` for help. The connected dashboard spells the database name in the
same six-row font as the ENHANCE splash logo, wrapping long names between
letters. Actions appear beneath the banner. It shows table/view counts, saved
query files, persisted temp query files, table names,
and connection details. Unsaved in-memory temp buffers are not included in the
on-disk count. **DATABASE METADATA** groups the overview cards. Database card
borders and section headings are purple, card titles and labels are blue, and
chart descriptions use the subtitle's muted italic style. Views are shown as
unavailable without explorer view support. For SQL Server, a seventh overview
card shows **Database Data Size**:
space used across all database data files (excluding transaction logs), in kB,
MB, or GB. It loads in the background and shows `Unavailable` if the lookup
fails. The welcome page is temporary; the dashboard stays hidden when
you open a query and can be reopened from **Dashboard** under its connection
in the explorer (`<CR>` or `o`). It returns in the editor pane, not a separate
Neovim tab.

For SQL Server, a rows-per-table chart loads the eight largest user tables in
the background. Counts are **catalog estimates**, not exact `COUNT(*)` results;
the chart reports unavailable metadata if the catalog query cannot run. Press
`r` on the dashboard to refresh that connection's object counts, data size, and chart.
Chart rows have breathing room between bars. The **Pinned Tables** card sits
beside Top 8 when the editor pane is wide enough, stacking below it when narrow.
It holds up to eight tables per connection in alphabetical order. Pin a table in the
explorer with `m` on its row or choose **Pin to dashboard** under the
expanded table; the action becomes **Unpin from dashboard** once pinned. A yellow
pin appears beside pinned tables. Pins persist in
`stdpath('data')/enhance.nvim/<connection name>/pins.json`. SQL Server shows
catalog row estimates as bars scaled to the largest pinned table, with a blank
line between pins; other engines show table names.
When SQL Server tables are pinned, three more cards appear below the charts:
**Columns**, **Indexes**, and **Data Size**. Each lists every pinned table in
alphabetical order. Index counts include primary-key indexes but exclude the
heap; data size uses allocated heap/clustered and LOB pages (excluding
nonclustered index pages), displayed in kB, MB, or GB. Metadata loads in the
background; missing tables show `N/A`. All three cards disappear when there
are no pins. Scroll the dashboard normally to see cards below the window.

### SQL Server table dashboards

Expand any SQL Server table in the explorer and select **Dashboard** to see its
own overview in the editor pane. Its table name uses the same splash font and
wraps at letter boundaries in narrow panes. Under **TABLE METADATA**, four cards show its
estimated row count, non-heap index count, column count, and allocated table
data size; their descriptions use the same muted italic styling as the dashboard
subtitle. A full-width **CREATE TABLE** card displays a syntax-highlighted
generated script from the catalog (columns, identity, defaults, and primary
key); it is a convenient schema preview, not a complete migration script for
every SQL Server table feature. Its centered,
italic `yc copy` action copies the complete generated script to the system
clipboard. The **REFERENCES** section lists views, stored procedures, and
functions found in SQL Server's static dependency catalog, plus saved `.sql`
queries whose text mentions the table.
Dynamic SQL dependencies may not be recorded by the catalog. The references
card uses the same type icons as the explorer, with one name per row and a
centered selection hint. Move through the list with `j`/`k` and press `<CR>` to
open a saved query or the
object's definition in the editor. The selected reference highlights when the
cursor reaches it. Press `r` to refresh the table's data. The table dashboard
remains available after opening a reference; select its explorer Dashboard
action to return. Table cards have green borders, blue labels, and purple
section headings. Cards stack when the editor pane is narrow.

To customize the database dashboard card border, set a highlight group in setup:

```lua
require('enhance').setup({ ui = { dashboard = { card_border = 'MyDashboardBorder' } } })
vim.api.nvim_set_hl(0, 'MyDashboardBorder', { fg = '#cba6f7' })
```

### Formatting queries

`<leader>of` formats the query buffer (in visual mode, the selected lines). Set `format.on = { "save" }` to
format saved queries every time you write them; temporary query files are left alone. Nothing to install.

The `"nested"` style puts each clause keyword on its own line with its contents indented under it, one column
or condition per line, commas at the end of a line (never the start), `ON` nested under its `JOIN`, `CASE` and
subqueries nested, and keywords in capitals:

```sql
SELECT TOP 100
    prdct.Name AS ProductName,
    cat.Name AS CategoryName
FROM
    Production.Product AS prdct
    LEFT JOIN Production.ProductCategory AS cat
        ON prdct.CategoryID = cat.CategoryID
WHERE
    prdct.ListPrice <= 1000.00
    AND prdct.Color IN ('Black', 'Red', 'Silver')
ORDER BY
    prdct.ListPrice DESC,
    prdct.Name
```

It formats `SELECT` (with `WITH`, `UNION`), `INSERT`, `UPDATE` and `DELETE`. Only whitespace and keyword case
change: each formatted statement is checked against the original and kept as it was if anything else differs.
Comments, commented-out statements and blank lines stay exactly where they are; a run of lines with a comment
inside it, and statements like `DECLARE`, `IF`, `EXEC`, `CREATE` or `MERGE`, are left as written. Names keep
their case (`t.Date`, `AS Percent`, `[Order]`); only reserved words and built-in function calls are capitalised.

### SQL completion (enhance.bod)

Query buffers and attached buffers (DB pads) complete from the connected database's catalog. Suggestions are
labelled `[EB]` and fit where the cursor is:

| Where | Suggested first |
|---|---|
| after `FROM`, `JOIN`, `UPDATE`, `INTO` | tables and views (outside the default schema as `schema.table`) |
| after `EXEC`, `CALL` | stored procedures |
| `SELECT`, `WHERE`, `ON`, `GROUP BY`, `SET` … | the columns of this statement's tables, with type, nullability and keys (`int · not null · FK → dbo.Customers.Id`), then its aliases |
| after `alias.`, `table.`, `schema.` | only that table's columns or that schema's tables |

SQL keywords come after everything from the database, never after a dot. Names that need it are quoted
(`[Order]`, `"user"`, `` `order` ``). Works for SQL Server, MySQL and PostgreSQL; the statement is read
between `;` / `GO`, ignoring comments and strings.

The catalog (tables, columns, keys, routines) is fetched once per connection in the background through the
helper, so the password is never put in a buffer variable or on a command line. With
[blink.cmp](https://github.com/Saghen/blink.cmp) the `[EB]` source registers itself for SQL buffers; nothing
to configure. Without blink, use `Ctrl-x Ctrl-o`.

`completion = "dadbod"` goes back to vim-dadbod-completion (SQL Server only; it needs the password in `b:db`
and passes it to `sqlcmd -P`). `completion = false` turns completion off.

### Keymaps

> **Changed in 2026-10:** the global keys moved from `<leader>d…` to `<leader>o…` (LazyVim uses
> `<leader>d` for debugging and profiling). `<leader>od` (delete query file) now asks first.
> Inside results and the JSON viewer, `n`/`p` (next/previous) and `gh`/`gl` (column left/right)
> replace `Alt-hjkl` and `Ctrl-n/p/h/l`, which stay free for window navigation and other plugins.
> To keep the old global keys: `require("enhance").setup({ keymaps = { prefix = "<leader>d" } })`.
> `keymaps.prefix = false` turns the prefixed keys off.

**Global** (prefix `keymaps.prefix`, default `<leader>o`):
- `<leader>oe` - Start the workspace / toggle the explorer
- `<leader>oq` - New query
- `<leader>or` - Toggle results
- `<leader>ox` - Disconnect
- `<leader>od` - Delete the current query file (asks first)

**Explorer:**
- `<CR>` or `o` (the same) - Expand/collapse a folder (connections, tables, procedures, ...); open anything else
  (New Query, saved queries, results, Columns / CREATE / DROP and the other actions). A buffer that has results
  opens and shows its result sets under it
- `n` / `p` - Next / previous item at the same level
- `b` - Back to the parent, collapsing it
- `m` - Pin/unpin the table under the cursor on the dashboard (maximum eight per connection)
- `x` - Disconnect the connection under the cursor
- `d` - Delete the buffer or saved query under the cursor (visual: the selected ones)
- `r` - Rename saved query (prompts for new name)
- `R` - Refresh explorer (clear cache and redraw)
- `q` - Close explorer

The cursor stays on its node when the tree redraws (new results, catalog lookups finishing).

**Query Buffer:**
- `<F5>` - Execute query (normal mode: entire buffer, visual mode: selection)
- `<leader>of` - Format the query (visual mode: the selected lines; see Formatting queries)
- `:w` - Save query (prompts for filename if new)

**Results Buffer:**
- `q` - Close results window
- `r` - Re-run the query that produced these results
- `R` - Re-run it with every row (no `max_rows` cap)
- `<C-c>` - Cancel the running query (also in the query buffer, and `:EnhanceCancel`)
- `:w` - Save associated query buffer (smart redirect)
- `yc` - Copy full cell under cursor (even if its display is truncated)
- `yr` - Copy full row as tab-separated values (without display truncation)
- `ys` - Copy the current result set as tab-separated text, including `#` row numbers and headers
- `<CR>` (or `gk`) - Show any data cell, truncated or not, in a scrollable popup; detected JSON opens the JSON viewer (`q` or `Esc` closes either)
- `<leader>oj` - Open the JSON field under the cursor
- `<leader>oh` - Toggle SQL Server datatype labels below result headers
- `p` / `n` - Previous / next result set (wraps at either end); with a single result set `n` is search-next as usual
- `gh` / `gl` - Previous / next column within the current data row (wraps within the row)
- `h` / `j` / `k` / `l` - Native cursor movement
- `Ctrl-d` / `Ctrl-u` - Scroll the results window

**JSON Viewer** (open a JSON result cell with `gk` or `<leader>oj`):
- `n` / `p` - Next / previous JSON row
- `gh` / `gl` - Previous / next JSON column
- `q` / `Esc` - Close the viewer

The JSON viewer title includes the column name and SQL datatype when known,
and updates as you navigate rows or JSON columns.

These normal-mode mappings are local to results buffers. Copy mappings write to
Neovim's unnamed register and the system clipboard for Cmd-V. Place the
cursor on a data row for `yc` or `yr` (`yc` requires a cell); `ys` works anywhere
inside a result set, including its header or an empty table. `n`/`p` wrap
between the last and first result sets. `gh`/`gl` wrap from the first/last
column to the other end of the same row; `gl` enters the first data row
from the status line. `gk` shows the full value even if its table display is
truncated. Its title is the column header and, when known, SQL data type;
its border matches the cell's result color when one is assigned. On a JSON
cell, `gk` opens the syntax-highlighted JSON viewer instead.
The non-JSON cell popup has padding around short values. `<leader>oh` adds a
color-matched datatype row between each SQL Server table's column names and
separator, including empty tables when type metadata is available. It starts
hidden and toggles across open results without changing copied data.
SQL Server queries receive complete structured values from the driver, without
sqlcmd's output-width limit or delimiter ambiguity. Visual truncation does not
change the values retained for copying or popups. Empty text is not SQL NULL.

SQL Server result cells with numeric types use `EnhanceNumberCell` (peach);
date/time types use `EnhanceDateCell` (mauve). Colors follow the SQL result
column's actual type, so numeric- or date-looking text in `varchar`/`nvarchar`
columns stays plain. NULL and detected JSON cells retain their separate
highlights. Column types come from the executing reader, including empty result
sets; no separate describe query or speculative result-to-statement matching is used.

### Features

#### Visual Selection Execution

Select specific SQL statements and execute only the selection:

```sql
-- Select just the DROP statement and press <F5>
CREATE TABLE TestTable (id INTEGER PRIMARY KEY);

DROP TABLE TestTable;  -- Highlight this line in visual mode
```

#### Auto-Refresh on DDL

Explorer automatically refreshes when you execute DDL statements:
- `CREATE TABLE` - New table appears in explorer
- `DROP TABLE` - Table disappears from explorer
- `ALTER TABLE` - Changes reflected immediately

#### Smart Result Messages

**DML Statements** show clear success messages with row counts:

*INSERT:*
```
✓ Inserted 5 rows
```

*UPDATE:*
```
✓ Updated 3 rows
```

*DELETE:*
```
✓ Deleted 2 rows
```

**DDL Statements** show operation-specific success messages:

*CREATE TABLE:*
```
✓ Table created successfully
```

*DROP TABLE:*
```
✓ Table dropped successfully
```

*ALTER TABLE:*
```
✓ Table altered successfully
```

**SELECT Statements:**
```
Rows: 5 | 10.02ms | example.db | sqlite | 2025-12-17 22:04:38
─────────────────────────────────────────────────────────────
id  name       email
--  ---------  ------------------
1   John Doe   john@example.com
2   Jane Doe   jane@example.com
```

**Multiple SELECT Statements** (batched execution with result set headers):
```
Statements: 2 | Rows: 7 | 15.43ms | example.db | sqlite | 2025-12-17 22:04:38
─────────────────────────────────────────────────────────────────────────────
Result Set 1/2 | Rows: 5

id  name       email
--  ---------  ------------------
1   John Doe   john@example.com
2   Jane Doe   jane@example.com

Result Set 2/2 | Rows: 2

count
-----
5
```

## Database-Specific Features

### SQL Server

SQL Server query execution uses a structured driver-backed transport:

- **Unchanged SQL**: One submitted query uses one command/connection, preserving literals, comments, variables, temporary tables, and transaction context within the request. There is no separate-connection debatching, SQL replay, or implicit transaction.
- **Native Results**: Positional columns/rows preserve arbitrary text, NULLs, empty values, multiple results, and empty-result metadata. Driver type labels need no extra metadata query.
- **Structured Errors**: Earlier captured results and database errors can appear together; errors are never inferred from cell text. Native SQL Server error/transaction semantics apply, not client-imposed stop-on-error semantics.
- **Asynchronous Execution**: Re-execution supersedes older work; wiping the query buffer cancels its process. Total timing and aggregate affected counts are shown, not invented per-statement attribution. Process cancellation does not prove rollback.
- **Server SQL Only**: `GO`, SQLCMD variables/directives, and script includes are not supported by this helper. They are not silently rewritten or routed through a text fallback; SQL Server reports unsupported syntax as an error.
- **Data-Driven Highlighting**: Error messages highlighted in red automatically
- **Row Counts**: Returned table-row counts and aggregate affected-row counts are kept separate. SQL Server results always use structured table rendering, including when the legacy `format_results` option is false.

**Example - Multiple DML Statements:**
```sql
UPDATE Users SET status = 'active' WHERE id = 1;
DELETE FROM Sessions WHERE expired = 1;
INSERT INTO AuditLog (action, timestamp) VALUES ('cleanup', GETDATE());
```

**Output:**
```
No results
Rows affected: 12
```

### SQLite, MySQL, PostgreSQL

All databases support:
- Multiple SELECT statement batching with result set headers
- DML/DDL success messages with row counts
- Error detection and highlighting
- Auto-refresh on DDL operations
- A default four-minute command deadline. Structured SQL Server/MySQL/PostgreSQL helpers allow up to 15 additional seconds to connect and five seconds of process grace; SQLite runs the whole script in one `sqlite3` process with the same four-minute deadline.

## Lua API

`require("enhance.api")` is the stable interface for user scripts and other plugins
(such as scratch-manager.nvim's DB pads). Other `enhance.*` modules are internal and may
change. `api.version` is bumped only for breaking changes.

| Function | Description |
|----------|-------------|
| `connections()` | All configured connections |
| `get_connection(name)` | A connection by name, or `nil` |
| `pick_connection(on_choice, opts?)` | Ask for a connection with `vim.ui.select` (`nil` when cancelled) |
| `execute(query, { connection, bufnr?, title? })` | Run a query (connection name or table) and show results in the results window; returns `ok, err` (`false, reason` when it can't start, e.g. a missing SQLite file; `EnhanceQueryDone` still fires). A run from a buffer that isn't an enhance query buffer (e.g. a scratch pad) is also copied into a temp query buffer named `title` (default: from the buffer's file name), which shows with its results under the connection's Buffers; that source's later runs update the same buffer |
| `attach(bufnr, connection)` | Make any SQL buffer connection-aware without adding it to the explorer: table/column completion (enhance.bod, or vim-dadbod-completion with `completion = "dadbod"`) |
| `detach(bufnr)` / `attached(bufnr)` | Undo `attach` / the attached connection name |

Every run ends with exactly one `User EnhanceQueryDone`, however it ends, with
`data = { bufnr, result_bufnr, connection, row_count, execution_time, is_error, status, message }`.
`status` is `"ok"` or `"error"` (results or an error shown), `"cancelled"`, `"superseded"` (another run from the
same buffer replaced it), or `"closed"` (its buffer was closed while it ran); `is_error` is true for all but
`"ok"`. Runs without a buffer each have their own slot, so two of them don't stop each other.

```lua
vim.api.nvim_create_autocmd("User", {
  pattern = "EnhanceQueryDone",
  callback = function(ev)
    vim.notify(("%s: %s rows in %.0fms"):format(ev.data.connection, ev.data.row_count or "?", ev.data.execution_time or 0))
  end,
})
```

## Customization

### Query buffer colours (T-SQL)

Treesitter's `sql` parser doesn't understand T-SQL (`DECLARE @var`, `TOP (n)`, `[names]`, `WITH (NOLOCK)`,
`GO`, `#temp` tables, `OUTPUT`, `EXEC`), so much of a SQL Server query ends up uncoloured. Query buffers on
SQL Server connections, and buffers attached to one with `require('enhance.api').attach()`, use enhance's
own `enhance_tsql` syntax instead. Its groups (`enhanceTsqlStatement`, `enhanceTsqlKeyword`,
`enhanceTsqlType`, `enhanceTsqlFunction`, `enhanceTsqlVariable`, `enhanceTsqlTemp`, `enhanceTsqlQuoted`,
`enhanceTsqlString`, `enhanceTsqlBatch`, …) link to the standard ones, so your colour scheme applies; link
them elsewhere to change a colour. Other engines keep treesitter. If your `.sql` files are mostly T-SQL:

```lua
require('enhance').setup({ syntax = { all_sql_files = true } })
```

### Highlight groups

Every colour enhance.nvim draws is an `Enhance*` highlight group. The interface (frames, headers,
titles, hints, separators, explorer icons) uses [scratch-manager.nvim](https://github.com/csmhowitzer/scratch-manager.nvim)'s
palette, so database UI looks the same in both: green borders and headers, sky titles and hints, blue
separators and folders. Data colours (cell types, NULL, line numbers, errors, muted text) follow your colour
scheme. Explorer rows are never italic; NULL and JSON cells, counts and footer-style hints are.

Replace any group with the `highlights` option (or a `:highlight` command in your own config, which wins
over the defaults):

```lua
require("enhance").setup({
  highlights = {
    EnhanceNull = { fg = "#f9e2af", italic = false },
    EnhanceConnected = { fg = "#a6e3a1", bold = true },
  },
})
```

| Group | Used for | Default |
|---|---|---|
| `EnhanceStatusLabel` / `Value` / `Connection` / `DBType` / `Timestamp` / `Separator` | results status bar | `Comment` / `Normal` bold / sky `#74c7ec` bold / `Comment` / `Comment` / blue `#89b4fa` bold |
| `EnhanceLineNumber`, `EnhanceLineNumberAccent` | result row numbers, every 5th row | `LineNr`, sky `#74c7ec` |
| `EnhanceCursorLine`, `EnhanceCursorLineAccent` | current result row | `#45475a` (accent tinted green) |
| `EnhanceNull`, `EnhanceJsonCell` (italic), `EnhanceNumberCell`, `EnhanceDateCell` | result cells | `Comment`, `Operator`, `Number`, `Type` |
| `EnhanceError` | query errors | `DiagnosticError` |
| `EnhanceJsonBorder` / `Title` / `Footer` | JSON viewer | green `#a6d189` bold / sky bold / sky bold italic |
| `EnhanceExplorerBorder`, `EnhanceExplorerTitle`, `EnhanceExplorerHint` | explorer frame, header, key hint | green `#a6d189` bold, green bold, sky bold italic |
| `EnhanceExplorerFolder`, `EnhanceExplorerPin` | explorer top-level folders, pins | blue `#89b4fa`, gold `#F7DC6F` |
| `EnhanceEngineSqlServer` / `Postgres` / `MySQL` / `SQLite` / `Other` | database icons per engine | peach / sapphire / yellow / sky / gold |
| `EnhanceTypeTable` / `TempTable` / `View` / `Procedure` / `Function` / `Query` / `SavedQuery` / `Result` | object icons (explorer from the second level, table-dashboard references) | yellow / rosewater / flamingo / peach / sapphire / sky / teal / gold |
| `EnhanceActionInspect` / `Script` / `Destructive` | explorer actions: Columns, List, Keys…; CREATE, ALTER, EXECUTE…; DROP, DELETE Records | sky / peach / maroon `#eba0ac` |
| `EnhanceConnected`, `EnhanceDisconnected`, `EnhanceCount` | explorer status and counts | `DiagnosticOk`, `Comment`, `Comment` italic |
| `EnhanceDeleteBorder`, `EnhanceDeleteTitle` | delete confirmation | `DiagnosticWarn`, `DiagnosticError` |
| `EnhanceLandingTitle` / `Subtitle` / `Bar` / `Icon` | welcome page | sky bold / `Comment` / green / sky |
| `EnhanceDashboard*` (`Border`, `TableBorder`, `Category`, `Label`, `Hint`, `MetaDescription`, `ReferenceSelected`) | dashboards | green bold, green bold, peach bold (section headers), gold (card titles), sky italic, `Comment`, `#45475a` |

**Configure highlight groups in setup:**

```lua
require("enhance").setup({
  status_line = {
    enabled = true,
    position = "top",  -- "top", "bottom", "winbar", or "none"
    highlights = {
      label = "EnhanceStatusLabel",
      value = "EnhanceStatusValue",
      connection = "EnhanceStatusConnection",
      db_type = "EnhanceStatusDBType",
      timestamp = "EnhanceStatusTimestamp",
      query = "EnhanceStatusQuery",       -- the query the results belong to
      separator = "EnhanceStatusSeparator",
      line_number = "EnhanceLineNumber",
      line_number_accent = "EnhanceLineNumberAccent",
    },
  },
})
```

## Examples

### Basic SQLite Workflow

Create the connections file:

```sh
mkdir -p ~/.local/share/enhance
cat > ~/.local/share/enhance/connections.json << 'EOF'
[
  {
    "name": "My App DB",
    "url": "sqlite:/Users/yourusername/myapp.db"
  }
]
EOF
```

Configure the plugin in your Neovim config:

```lua
require("enhance").setup({
  enabled = true,
})
```

Run `:EnhanceStart`, expand the connection with `<CR>`, then press `o` on
"New Query". Enter a query such as:

```sql
SELECT * FROM users WHERE active = 1;
```

Press `<F5>` to execute, then `:w` to save it as `active_users`.

### Multiple Database Connections

```json
[
  {
    "name": "Local Development",
    "url": "sqlite:/Users/yourusername/dev.db"
  },
  {
    "name": "Production SQL Server",
    "url": "sqlserver://prod-server.example.com/ProductionDB;user=admin;password=secret;TrustServerCertificate=yes;"
  },
  {
    "name": "Staging MySQL",
    "url": "mysql://staging_user:staging_password@staging-db.example.com:3306/staging_db"
  }
]
```

### Bulk File Deletion

1. Open explorer (`:EnhanceExplorer`)
2. Navigate to Buffers or Saved Queries section
3. Enter visual mode (`V`)
4. Select multiple files
5. Press `d` to delete all selected files

## Troubleshooting

### Database CLI tools not found

**Problem**: `:checkhealth enhance` shows CLI tools missing

**Solution**: Install required tools (see [Requirements](#requirements))

### Connections file not found

**Problem**: "Connections file not found" error on startup

**Solution**:
```bash
# Create the directory
mkdir -p ~/.local/share/enhance

# Create connections file
cat > ~/.local/share/enhance/connections.json << 'EOF'
[
  {
    "name": "example",
    "url": "sqlite:/path/to/your/database.db"
  }
]
EOF
```

### No connections in explorer

**Problem**: Explorer shows empty connection list

**Solution**:
1. Verify the connections file exists:

   ```sh
   cat ~/.local/share/enhance/connections.json
   ```

2. Check JSON syntax is valid (use `jq` or online validator)
3. Run `:messages` to see error details
4. Verify file path in config matches actual file location

### Query execution fails

**Problem**: Query executes but shows no results or errors

**Solution**:
1. Check `:checkhealth enhance` for connection issues
2. Verify the database file exists (for SQLite):

   ```sh
   ls -la /path/to/db.db
   ```

3. Test the connection manually using the appropriate CLI tool:

   **SQLite:**

   ```sh
   sqlite3 /path/to/db.db "SELECT 1;"
   ```

   **SQL Server:**

   ```sh
   sqlcmd -S server -d database -U user -P password -Q "SELECT 1;"
   ```

   **MySQL:**

   ```sh
   mysql -h host -u user -ppassword database -e "SELECT 1;"
   ```

   **PostgreSQL:**

   ```sh
   psql "host=host dbname=database user=user password=password" -c "SELECT 1;"
   ```
4. Check query syntax in database-specific tool first

### SQL Server certificate errors

**Problem**: "SSL Provider: The certificate chain was issued by an authority that is not trusted"

**Solution**: Add `TrustServerCertificate=yes` to your connection URL:
```json
{
  "url": "sqlserver://server/database;user=admin;password=secret;TrustServerCertificate=yes;"
}
```

### Explorer not showing buffers

**Problem**: Buffers section shows (0) even with open query buffers

**Solution**: Buffers are only tracked after executing a query. Execute a query first, then the buffer will appear in the explorer.

### Tables not refreshing after DDL

**Problem**: Created table doesn't appear in explorer

**Solution**:
- Auto-refresh should work for CREATE/DROP/ALTER TABLE statements
- If not working, manually refresh: Press `R` in explorer or run `:EnhanceRefresh`
- Check `:messages` for errors

## vim-dadbod-ui Migration

If you're migrating from vim-dadbod-ui, enhance.nvim uses the same connection format!

### Shared Connections File

Point both plugins to the same file:

**vim-dadbod-ui:**
```lua
vim.g.db_ui_save_location = '~/.local/share/nvim/dadbod_ui'
-- Connections stored in: ~/.local/share/nvim/dadbod_ui/connections.json
```

**enhance.nvim:**
```lua
require("enhance").setup({
  connections_file = "~/.local/share/nvim/dadbod_ui/connections.json",
})
```

Now both plugins share the same connections! 🎉

## Contributing

We welcome contributions! Please see [CONTRIBUTING.md](CONTRIBUTING.md) for:
- Running tests
- Code formatting standards
- Linting guidelines
- PR submission process
- Bug report template

## License

Apache 2.0 License

## Acknowledgments

- **vim-dadbod** and **vim-dadbod-ui** by @kristijanhusak for inspiration and connection format
- **Neovim community** for excellent plugin development resources
