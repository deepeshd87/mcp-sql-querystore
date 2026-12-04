:setvar DBNAME "BenchDB05"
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
-- SCENARIO: duration regression via blocking (FRAGILE, TWO SESSIONS)
-- STEP 1 of 3: this file builds the DB and records a fast baseline.
-- After it finishes, use the two blocker/reader files (SESSION A + SESSION B).
DECLARE @i INT=0;
WHILE @i<300
BEGIN
    EXEC sp_executesql
        N'SELECT TOP(50) OrderId,Total FROM dbo.Orders WHERE Status=1 ORDER BY OrderDate DESC';
    SET @i+=1;
END
GO
WAITFOR DELAY '00:01:15';
GO
PRINT 'Baseline done. Now run BenchDB05_SESSION_A (blocker) and BenchDB05_SESSION_B (reader) together.';
GO
