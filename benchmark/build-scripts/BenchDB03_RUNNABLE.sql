:setvar DBNAME "BenchDB03"
GO
IF DB_ID(N'$(DBNAME)') IS NOT NULL
BEGIN
    ALTER DATABASE [$(DBNAME)] SET SINGLE_USER WITH ROLLBACK IMMEDIATE;
    DROP DATABASE [$(DBNAME)];
END
GO
CREATE DATABASE [$(DBNAME)];
GO
ALTER DATABASE [$(DBNAME)] SET QUERY_STORE = ON (OPERATION_MODE = READ_WRITE);
GO
ALTER DATABASE [$(DBNAME)] SET QUERY_STORE (
    INTERVAL_LENGTH_MINUTES = 1,
    DATA_FLUSH_INTERVAL_SECONDS = 60,
    MAX_STORAGE_SIZE_MB = 500,
    QUERY_CAPTURE_MODE = ALL);
GO
USE [$(DBNAME)];
GO
SET NOCOUNT ON;
GO
CREATE TABLE dbo.Customers (
    CustomerId INT IDENTITY PRIMARY KEY,
    Name NVARCHAR(100) NOT NULL,
    Region NVARCHAR(40) NOT NULL);
CREATE TABLE dbo.Orders (
    OrderId INT IDENTITY PRIMARY KEY,
    CustomerId INT NOT NULL REFERENCES dbo.Customers(CustomerId),
    OrderDate DATETIME2 NOT NULL,
    Status TINYINT NOT NULL,
    Total DECIMAL(12,2) NOT NULL);
CREATE TABLE dbo.OrderLines (
    OrderLineId INT IDENTITY PRIMARY KEY,
    OrderId INT NOT NULL REFERENCES dbo.Orders(OrderId),
    Sku NVARCHAR(20) NOT NULL,
    Qty INT NOT NULL,
    LinePrice DECIMAL(12,2) NOT NULL);
GO
;WITH n AS (
    SELECT TOP (2000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) r
    FROM sys.all_objects a CROSS JOIN sys.all_objects b)
INSERT dbo.Customers(Name,Region)
SELECT
    CONCAT(N'Cust',r),
    CASE r%5
        WHEN 0 THEN N'North'
        WHEN 1 THEN N'South'
        WHEN 2 THEN N'East'
        WHEN 3 THEN N'West'
        ELSE N'Central'
    END
FROM n;
GO
;WITH n AS (
    SELECT TOP (60000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) r
    FROM sys.all_objects a
    CROSS JOIN sys.all_objects b
    CROSS JOIN sys.all_objects c)
INSERT dbo.Orders(CustomerId,OrderDate,Status,Total)
SELECT
    CASE WHEN r%100=0 THEN 1
         ELSE 1+ABS(CHECKSUM(NEWID()))%2000 END,
    DATEADD(MINUTE,-ABS(CHECKSUM(NEWID()))%525600,SYSUTCDATETIME()),
    ABS(CHECKSUM(NEWID()))%3,
    CAST(ABS(CHECKSUM(NEWID()))%100000/100.0 AS DECIMAL(12,2))
FROM n;
GO
-- SCENARIO: missing index on OrderLines(Sku)
-- Key design points that make the missing-index hint fire reliably:
--  * Sku spread across 5000 values -> each filter returns ~50 of 250k rows
--    (highly selective, so a nonclustered seek clearly beats a scan).
--  * The diagnostic query adds ORDER BY LinePrice DESC -> the Sort tips the
--    optimizer into recommending a covering index (Impact ~99%).
;WITH n AS (
    SELECT TOP (250000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) r
    FROM sys.all_objects a
    CROSS JOIN sys.all_objects b
    CROSS JOIN sys.all_objects c)
INSERT dbo.OrderLines(OrderId,Sku,Qty,LinePrice)
SELECT
    1+ABS(CHECKSUM(NEWID()))%60000,
    CONCAT(N'SKU',1+ABS(CHECKSUM(NEWID()))%5000),
    1+ABS(CHECKSUM(NEWID()))%10,
    CAST(ABS(CHECKSUM(NEWID()))%50000/100.0 AS DECIMAL(12,2))
FROM n;
GO
DECLARE @i INT=0;
WHILE @i<400
BEGIN
    DECLARE @s NVARCHAR(20)=CONCAT(N'SKU',1+ABS(CHECKSUM(NEWID()))%5000);
    EXEC sp_executesql
        N'SELECT OrderLineId,OrderId,Sku,Qty,LinePrice FROM dbo.OrderLines WHERE Sku=@s ORDER BY LinePrice DESC',
        N'@s NVARCHAR(20)', @s=@s;
    SET @i+=1;
END
GO
WAITFOR DELAY '00:01:15';
GO
-- VERIFY (PASS = mi column shows HAS)
SELECT q.query_id, p.plan_id,
    CASE WHEN CAST(p.query_plan AS NVARCHAR(MAX)) LIKE '%<MissingIndexes>%'
         THEN 'HAS' ELSE 'none' END AS mi
FROM sys.query_store_query q
JOIN sys.query_store_plan p ON q.query_id=p.query_id
JOIN sys.query_store_query_text qt ON q.query_text_id=qt.query_text_id
WHERE qt.query_sql_text LIKE '%FROM dbo.OrderLines WHERE Sku%';
GO
-- Backup check: also confirm via the optimizer's own recommendation DMV.
SELECT d.statement, d.equality_columns, s.avg_user_impact
FROM sys.dm_db_missing_index_details d
JOIN sys.dm_db_missing_index_groups g ON d.index_handle=g.index_handle
JOIN sys.dm_db_missing_index_group_stats s ON g.index_group_handle=s.group_handle
WHERE d.database_id = DB_ID();
GO
