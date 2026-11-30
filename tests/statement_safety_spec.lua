describe('statement execution safety', function()
  local detector = require('enhance.statement_detector')

  for _, sql in ipairs({
    'INSERT INTO t VALUES (1)\nSELECT * FROM t',
    'INSERT INTO target SELECT id FROM source',
    'SELECT 1 UNION SELECT 2',
    'SELECT 1\nSELECT 2',
    'CREATE VIEW example AS SELECT 1',
  }) do
    it('keeps undelimited SQL intact: ' .. sql, function()
      local statements = detector.detect_statements(sql)
      assert.equals(1, #statements)
      assert.equals(sql, statements[1].text)
    end)
  end

  it('ignores nested block comments and preserves original SQL', function()
    local sql = "/* outer /* SELECT; */ UPDATE; */ INSERT INTO t VALUES ('a--b'); SELECT 2;"
    local statements = detector.detect_statements(sql)
    assert.equals(2, #statements)
    assert.equals('INSERT', statements[1].type)
    assert.equals("/* outer /* SELECT; */ UPDATE; */ INSERT INTO t VALUES ('a--b')", statements[1].text)
  end)

  it('does not let CASE END close a BEGIN block', function()
    local statements = detector.detect_statements('BEGIN SELECT CASE WHEN 1=1 THEN 1 END; SELECT 2; END; SELECT 3;')
    assert.equals(2, #statements)
    assert.matches('SELECT 2;', statements[1].text)
  end)

  it('does not treat a comment marker inside a string as a real comment', function()
    local statements = detector.detect_statements("SELECT 'a--b'; INSERT INTO t VALUES (1);")
    assert.equals(2, #statements)
  end)
end)
