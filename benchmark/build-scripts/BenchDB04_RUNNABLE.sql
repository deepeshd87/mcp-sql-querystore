:setvar DBNAME "BenchDB04"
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
-- SCENARIO: parameter sniffing (FRAGILE)
CREATE INDEX IX_Orders_Cust ON dbo.Orders(CustomerId) INCLUDE(Total,OrderDate);
GO
-- compile plan for a selective customer (few rows)
EXEC sp_executesql
    N'SELECT OrderId,Total,OrderDate FROM dbo.Orders WHERE CustomerId=@c',
    N'@c INT', @c=1999;
GO
-- hammer with the whale (customer 1, many rows) reusing cached plan
DECLARE @i INT=0;
WHILE @i<300
BEGIN
    EXEC sp_executesql
        N'SELECT OrderId,Total,OrderDate FROM dbo.Orders WHERE CustomerId=@c',
        N'@c INT', @c=1;
    SET @i+=1;
END
GO
-- clear cache, recompile for whale, then run mixed customers
DBCC FREEPROCCACHE WITH NO_INFOMSGS;
GO
EXEC sp_executesql
    N'SELECT OrderId,Total,OrderDate FROM dbo.Orders WHERE CustomerId=@c',
    N'@c INT', @c=1;
GO
DECLARE @j INT=0;
WHILE @j<300
BEGIN
    DECLARE @c2 INT=1+ABS(CHECKSUM(NEWID()))%2000;
    EXEC sp_executesql
        N'SELECT OrderId,Total,OrderDate FROM dbo.Orders WHERE CustomerId=@c',
        N'@c INT', @c=@c2;
    SET @j+=1;
END
GO
WAITFOR DELAY '00:01:15';
GO
-- VERIFY (PASS = plans>1 OR wide gap between min_dur and max_dur)
SELECT q.query_id,
    COUNT(DISTINCT p.plan_id) AS plans,
    MIN(rs.avg_duration) AS min_dur,
    MAX(rs.avg_duration) AS max_dur
FROM sys.query_store_query q
JOIN sys.query_store_plan p ON q.query_id=p.query_id
JOIN sys.query_store_runtime_stats rs ON p.plan_id=rs.plan_id
JOIN sys.query_store_query_text qt ON q.query_text_id=qt.query_text_id
WHERE qt.query_sql_text LIKE '%FROM dbo.Orders WHERE CustomerId=@c%'
GROUP BY q.query_id;
GO
