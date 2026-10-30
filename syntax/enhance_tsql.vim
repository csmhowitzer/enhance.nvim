" T-SQL (SQL Server) syntax for enhance.nvim query buffers.
" Treesitter's generic sql parser can't parse T-SQL (DECLARE @var, TOP (n), [names], WITH (NOLOCK), GO,
" #temp tables, OUTPUT, EXEC...), so its colours break; this file covers them with standard groups.

if exists('b:current_syntax')
  finish
endif

syntax case ignore

" Comments and strings first: nothing inside them is a keyword
syntax region enhanceTsqlComment start=+/\*+ end=+\*/+ contains=enhanceTsqlTodo,enhanceTsqlComment
syntax match enhanceTsqlComment +--.*$+ contains=enhanceTsqlTodo
syntax keyword enhanceTsqlTodo contained TODO FIXME XXX NOTE
syntax region enhanceTsqlString start=+N\='+ skip=+''+ end=+'+

" Names
syntax match enhanceTsqlVariable +@@\=\w\++
syntax match enhanceTsqlTemp +##\=\w\++
syntax region enhanceTsqlQuoted start=+\[+ end=+\]+ oneline
syntax region enhanceTsqlQuoted start=+"+ skip=+""+ end=+"+ oneline

" Numbers
syntax match enhanceTsqlNumber +\<\d\+\(\.\d*\)\=\([eE][-+]\=\d\+\)\=\>+
syntax match enhanceTsqlNumber +\<0x\x\++

" Batch separator on its own line
syntax match enhanceTsqlBatch +^\s*GO\s*\(\d\+\)\=\s*$+

syntax keyword enhanceTsqlStatement SELECT INSERT UPDATE DELETE MERGE INTO VALUES FROM WHERE GROUP BY HAVING ORDER
syntax keyword enhanceTsqlStatement UNION ALL EXCEPT INTERSECT TOP PERCENT DISTINCT WITH TIES OUTPUT INSERTED DELETED
syntax keyword enhanceTsqlStatement CREATE ALTER DROP TRUNCATE TABLE VIEW INDEX PROCEDURE PROC FUNCTION TRIGGER SCHEMA
syntax keyword enhanceTsqlStatement DATABASE SEQUENCE TYPE SYNONYM CONSTRAINT PRIMARY FOREIGN KEY REFERENCES UNIQUE
syntax keyword enhanceTsqlStatement CLUSTERED NONCLUSTERED DEFAULT IDENTITY CHECK ADD COLUMN RENAME
syntax keyword enhanceTsqlStatement DECLARE SET EXEC EXECUTE RETURN RETURNS AS BEGIN END IF ELSE WHILE BREAK CONTINUE
syntax keyword enhanceTsqlStatement GOTO WAITFOR TRY CATCH THROW RAISERROR PRINT TRANSACTION TRAN COMMIT ROLLBACK
syntax keyword enhanceTsqlStatement SAVE USE GRANT REVOKE DENY OPEN CLOSE FETCH NEXT DEALLOCATE CURSOR FOR OPTION
syntax keyword enhanceTsqlStatement MATCHED THEN USING OFFSET ROWS ONLY OVER PARTITION APPLY PIVOT UNPIVOT

syntax keyword enhanceTsqlKeyword JOIN INNER LEFT RIGHT FULL OUTER CROSS ON AND OR NOT IN IS NULL LIKE BETWEEN EXISTS
syntax keyword enhanceTsqlKeyword CASE WHEN ASC DESC ANY SOME ESCAPE COLLATE NOLOCK READPAST UPDLOCK HOLDLOCK ROWLOCK
syntax keyword enhanceTsqlKeyword TABLOCK NOWAIT READUNCOMMITTED RECOMPILE NOCOUNT XACT_ABORT ANSI_NULLS QUOTED_IDENTIFIER

syntax keyword enhanceTsqlBoolean TRUE FALSE

syntax keyword enhanceTsqlType INT INTEGER BIGINT SMALLINT TINYINT BIT DECIMAL NUMERIC MONEY SMALLMONEY FLOAT REAL
syntax keyword enhanceTsqlType CHAR VARCHAR NCHAR NVARCHAR TEXT NTEXT BINARY VARBINARY IMAGE MAX
syntax keyword enhanceTsqlType DATE TIME DATETIME DATETIME2 SMALLDATETIME DATETIMEOFFSET TIMESTAMP ROWVERSION
syntax keyword enhanceTsqlType UNIQUEIDENTIFIER XML SQL_VARIANT HIERARCHYID GEOGRAPHY GEOMETRY SYSNAME

syntax keyword enhanceTsqlFunction COUNT COUNT_BIG SUM AVG MIN STRING_AGG ROW_NUMBER RANK DENSE_RANK NTILE LAG LEAD
syntax keyword enhanceTsqlFunction FIRST_VALUE LAST_VALUE CAST CONVERT TRY_CAST TRY_CONVERT PARSE TRY_PARSE FORMAT
syntax keyword enhanceTsqlFunction ISNULL COALESCE NULLIF IIF CHOOSE GETDATE GETUTCDATE SYSDATETIME SYSUTCDATETIME
syntax keyword enhanceTsqlFunction SYSDATETIMEOFFSET DATEADD DATEDIFF DATEDIFF_BIG DATEPART DATENAME EOMONTH DATEFROMPARTS
syntax keyword enhanceTsqlFunction YEAR MONTH DAY LEN DATALENGTH SUBSTRING CHARINDEX PATINDEX REPLACE
syntax keyword enhanceTsqlFunction LTRIM RTRIM TRIM UPPER LOWER CONCAT CONCAT_WS STUFF REPLICATE REVERSE STRING_SPLIT
syntax keyword enhanceTsqlFunction QUOTENAME NEWID NEWSEQUENTIALID SCOPE_IDENTITY OBJECT_ID OBJECT_NAME DB_NAME
syntax keyword enhanceTsqlFunction JSON_VALUE JSON_QUERY JSON_MODIFY ISJSON OPENJSON ABS ROUND CEILING FLOOR POWER

highlight default link enhanceTsqlComment Comment
highlight default link enhanceTsqlTodo Todo
highlight default link enhanceTsqlString String
highlight default link enhanceTsqlVariable Identifier
highlight default link enhanceTsqlTemp Special
highlight default link enhanceTsqlQuoted Identifier
highlight default link enhanceTsqlNumber Number
highlight default link enhanceTsqlBatch PreProc
highlight default link enhanceTsqlStatement Statement
highlight default link enhanceTsqlKeyword Keyword
highlight default link enhanceTsqlBoolean Boolean
highlight default link enhanceTsqlType Type
highlight default link enhanceTsqlFunction Function

let b:current_syntax = 'enhance_tsql'
