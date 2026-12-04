-- BenchDB05  STEP 2b  —  SESSION B (the READER)
-- Run this in a SECOND window WHILE Session A holds its lock.
-- The reads will WAIT on the blocker -> duration rises, CPU stays low.
USE [BenchDB05];
GO
SET NOCOUNT ON;
GO
DECLARE @j INT=0;
WHILE @j<100
BEGIN
    EXEC sp_executesql
        N'SELECT TOP(50) OrderId,Total FROM dbo.Orders WHERE Status=1 ORDER BY OrderDate DESC';
    SET @j+=1;
END
GO
WAITFOR DELAY '00:01:15';
GO
-- VERIFY (PASS = avg_duration >> avg_cpu_time for the reader = waited, not worked)
SELECT q.query_id, rsi.start_time, rs.avg_duration, rs.avg_cpu_time
FROM sys.query_store_query q
JOIN sys.query_store_plan p ON q.query_id=p.query_id
JOIN sys.query_store_runtime_stats rs ON p.plan_id=rs.plan_id
JOIN sys.query_store_runtime_stats_interval rsi ON rs.runtime_stats_interval_id=rsi.runtime_stats_interval_id
JOIN sys.query_store_query_text qt ON q.query_text_id=qt.query_text_id
WHERE qt.query_sql_text LIKE '%FROM dbo.Orders%WHERE Status=1%'
ORDER BY rsi.start_time;
GO
