-- SQLite through one real sqlite3 process (skipped without sqlite3): the review's C-B2, C-B3 and C-B4 cases.
describe('SQLite scripts (real sqlite3)', function()
  if vim.fn.executable('sqlite3') ~= 1 then
    pending('sqlite3 is not installed')
    return
  end
  local executor = require('enhance.executor')
  local path, conn, saved, shown

  before_each(function()
    path = vim.fn.tempname() .. '.db'
    vim.fn.system({ 'sqlite3', path, [[CREATE TABLE p(id INTEGER PRIMARY KEY);
      CREATE TABLE c(id INTEGER, pid INTEGER REFERENCES p(id));
      CREATE TABLE t(id INTEGER, "first name" TEXT, note TEXT, b BLOB);
      INSERT INTO t VALUES (1, 'Ann', 'line1' || char(10) || 'line2', x'00ff'), (2, NULL, '', NULL);]] })
    conn = { name = 'lite', type = 'sqlite', path = path }
    saved = { require('enhance.results').display, vim.notify }
    shown = nil
    require('enhance.results').display = function(lines, _, _, metadata) shown = { lines = lines, metadata = metadata } end
    vim.notify = function() end
  end)
  after_each(function()
    require('enhance.results').display, vim.notify = saved[1], saved[2]
    vim.fn.delete(path)
  end)

  local function run(sql, opts)
    executor.execute_sqlite(conn, sql, nil, opts)
    assert.is_true(vim.wait(5000, function() return shown ~= nil end, 10), 'no result')
    return shown.metadata
  end

  it('C-B4: NULL vs empty text, headers with spaces, multi-line values, duplicate columns, blobs', function()
    local m = run('SELECT id, "first name", note, b, id AS id FROM t ORDER BY id;')
    local r = m.parsed_result
    assert.same({ 'id', 'first name', 'note', 'b', 'id' }, r.headers)
    assert.same({ '1', 'Ann', 'line1\nline2', '0x00FF', '1' }, r.rows[1])
    assert.equals(vim.NIL, r.rows[2][2])
    assert.equals('', r.rows[2][3])
  end)

  it('C-B2: a leading -- comment, an unterminated trailing comment and a script over 128 KiB', function()
    assert.equals('1', run('-- starts with a comment\nSELECT 1 AS one -- no newline after this').parsed_result.rows[1][1])
    shown = nil
    local big = "SELECT length('" .. string.rep('x', 140000) .. "') AS n;"
    assert.is_true(#big > 131072)
    assert.equals('140000', run(big).parsed_result.rows[1][1])
  end)

  it('C-B3: PRAGMA applies to the statements after it (one process)', function()
    local m = run('PRAGMA foreign_keys = ON; INSERT INTO p VALUES (1); INSERT INTO c VALUES (1, 99);')
    assert.is_true(m.is_error)
    local last = m.statement_results[#m.statement_results]
    assert.matches('FOREIGN KEY constraint failed', last.message)
  end)

  it('reports affected rows for writes and stops at the first error', function()
    local m = run("UPDATE t SET note = 'z'; SELECT nope; DELETE FROM t;")
    assert.equals(2, m.statement_results[1].rows)
    assert.matches('no such column: nope', m.statement_results[2].message)
    assert.equals(2, #m.statement_results, 'the DELETE never ran')
  end)

  it('max_rows keeps the first rows and counts the rest', function()
    local m = run('WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 25) SELECT i FROM n;',
      { max_rows = 10 })
    assert.equals(10, #m.parsed_result.rows)
    assert.is_true(m.truncated)
    assert.equals(25, m.total_rows)
  end)
end)
