-- Provision a dedicated least-privilege login for mcp-sql-querystore.
-- This login's permissions ARE the read-only guarantee. Run section 1 once per
-- instance, then run section 2 in each database you want to inspect.
--
-- Adjust names, and prefer a strong password from your secret store or use a
-- Windows / Microsoft Entra login (no stored password) where possible.
--
-- What the tool reads, and the minimum permission for each:
--   sys.query_store_* catalog views  -> VIEW DATABASE PERFORMANCE STATE (SQL 2022+)
--                                       VIEW DATABASE STATE             (SQL 2016-2019)
--   sys.databases (sweep enumeration) -> VIEW ANY DATABASE, held by [public] by default
--
-- No server-level permission is needed. In particular, VIEW SERVER STATE is NOT
-- granted: the tool uses no server-scoped DMVs, and that permission would expose
-- SQL text and plans from every database on the instance.

-------------------------------------------------------------------------------
-- 1. Server-level login (SQL auth shown; swap for Windows/Entra as appropriate)
-------------------------------------------------------------------------------
USE [master];
GO
IF NOT EXISTS (SELECT 1 FROM sys.server_principals WHERE name = N'mcp_readonly')
BEGIN
    CREATE LOGIN [mcp_readonly] WITH PASSWORD = N'<set-from-secret-store>',
        CHECK_POLICY = ON;
END
GO

-- If your instance has revoked VIEW ANY DATABASE from [public], sweep_regressions
-- cannot enumerate databases on its own. Either pass database_names explicitly,
-- or grant just that one permission:
-- GRANT VIEW ANY DATABASE TO [mcp_readonly];
-- GO

-------------------------------------------------------------------------------
-- 2. Per-database: run this block in EACH database to be inspected
-------------------------------------------------------------------------------
-- USE [YourDatabase];     -- <- uncomment and set, or select the database first
-- GO
-- Guard: refuse to run in a system database, so running this whole file without
-- switching databases does not silently create the user in master.
IF DB_NAME() IN (N'master', N'model', N'msdb', N'tempdb')
    THROW 50000, N'Section 2 must run in the database to inspect: USE [YourDatabase] first.', 1;
ELSE
BEGIN
    IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'mcp_readonly')
        CREATE USER [mcp_readonly] FOR LOGIN [mcp_readonly];

    -- Grant the narrowest permission this engine supports. VIEW DATABASE
    -- PERFORMANCE STATE (SQL Server 2022+, Azure SQL Managed Instance) covers
    -- Query Store without the security-related DMVs that VIEW DATABASE STATE
    -- also includes. Dynamic SQL keeps older versions from failing to parse it.
    IF CAST(SERVERPROPERTY('ProductMajorVersion') AS int) >= 16
       OR CAST(SERVERPROPERTY('EngineEdition') AS int) = 8   -- Managed Instance
        EXEC (N'GRANT VIEW DATABASE PERFORMANCE STATE TO [mcp_readonly];');
    ELSE
        EXEC (N'GRANT VIEW DATABASE STATE TO [mcp_readonly];');
END
GO

-- Deliberately NOT granted: db_datareader, SELECT on any user table, any write
-- role, VIEW SERVER STATE. Even if every in-code control failed, this login can
-- only read Query Store metadata — never application rows.

-------------------------------------------------------------------------------
-- 3. Verify (optional): run as the new login, in an inspected database
-------------------------------------------------------------------------------
-- EXECUTE AS LOGIN = N'mcp_readonly';
--   SELECT TOP (1) * FROM dbo.<any_user_table>;      -- expect: permission denied
--   SELECT * FROM sys.dm_exec_sessions;              -- expect: only own session
-- REVERT;
