:setvar DBNAME "BenchDB02"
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
        WHEN 0 THEN N'North' WHEN 1 THEN N'South' WHEN 2 THEN N'East'
        WHEN 3 THEN N'West' ELSE N'Central' END
FROM n;
GO
;WITH n AS (
    SELECT TOP (60000) ROW_NUMBER() OVER (ORDER BY (SELECT NULL)) r
    FROM sys.all_objects a CROSS JOIN sys.all_objects b CROSS JOIN sys.all_objects c)
INSERT dbo.Orders(CustomerId,OrderDate,Status,Total)
SELECT
    CASE WHEN r%100=0 THEN 1 ELSE 1+ABS(CHECKSUM(NEWID()))%2000 END,
    DATEADD(MINUTE,-ABS(CHECKSUM(NEWID()))%525600,SYSUTCDATETIME()),
    ABS(CHECKSUM(NEWID()))%3,
    CAST(ABS(CHECKSUM(NEWID()))%100000/100.0 AS DECIMAL(12,2))
FROM n;
GO
-- HEALTHY CONTROL: properly-keyed indexes, no sort, no scan.
-- The Status query is served by a (Status, OrderDate DESC) key so the
-- ORDER BY needs no sort and the optimizer emits no missing-index hint.
CREATE INDEX IX_Orders_Customer_Date ON dbo.Orders(CustomerId,OrderDate) INCLUDE(Total);
GO
CREATE INDEX IX_Orders_Status_OrderDate ON dbo.Orders(Status, OrderDate DESC) INCLUDE(Total);
GO
DECLARE @i INT=0;
WHILE @i<700
BEGIN
    DECLARE @c INT=1+ABS(CHECKSUM(NEWID()))%2000;
    DECLARE @sql1 NVARCHAR(400) =
        N'SELECT COUNT(*) c,SUM(Total) s FROM dbo.Orders '
      + N'WHERE CustomerId=@c AND OrderDate>=DATEADD(DAY,-90,SYSUTCDATETIME())';
    EXEC sp_executesql @sql1, N'@c INT', @c=@c;

    DECLARE @st TINYINT=CAST(ABS(CHECKSUM(NEWID()))%3 AS TINYINT);
    DECLARE @sql2 NVARCHAR(400) =
        N'SELECT TOP(50) OrderId,Total FROM dbo.Orders '
      + N'WHERE Status=@st ORDER BY OrderDate DESC';
    EXEC sp_executesql @sql2, N'@st TINYINT', @st=@st;

    IF @i%100=0 WAITFOR DELAY '00:00:07';
    SET @i+=1;
END
GO
WAITFOR DELAY '00:01:15';
GO
-- VERIFY 1 (runtime): flat avg_cpu_time/avg_duration across intervals = healthy.
SELECT q.query_id, rsi.start_time, rs.avg_cpu_time, rs.avg_duration, rs.count_executions
FROM sys.query_store_query q
JOIN sys.query_store_plan p ON q.query_id=p.query_id
JOIN sys.query_store_runtime_stats rs ON p.plan_id=rs.plan_id
JOIN sys.query_store_runtime_stats_interval rsi ON rs.runtime_stats_interval_id=rsi.runtime_stats_interval_id
ORDER BY q.query_id, rsi.start_time;
GO
-- VERIFY 2 (cleanliness): must return NO rows = no missing-index recommendation.
SELECT d.statement, d.equality_columns, s.avg_user_impact
FROM sys.dm_db_missing_index_details d
JOIN sys.dm_db_missing_index_groups g ON d.index_handle=g.index_handle
JOIN sys.dm_db_missing_index_group_stats s ON g.index_group_handle=s.group_handle
WHERE d.database_id = DB_ID();
GO
