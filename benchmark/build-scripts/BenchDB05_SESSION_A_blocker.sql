-- BenchDB05  STEP 2a  —  SESSION A (the BLOCKER)
-- Open this in ONE query window. Run it, THEN immediately run SESSION_B
-- in a SECOND window while this transaction holds its locks.
USE [BenchDB05];
GO
BEGIN TRAN;
UPDATE dbo.Orders SET Total = Total WHERE Status = 1;  -- holds X locks on Status=1 rows
WAITFOR DELAY '00:01:30';  -- hold the lock for 90s so the reader waits
ROLLBACK;
GO
PRINT 'Blocker released.';
GO
