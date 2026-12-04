# BenchDB05 — agent response (verbatim)

Injected condition: duration regression caused by blocking (lock waits dominate).
Built via two concurrent sessions (blocker + reader). Prompt: see _PROMPT.md.

---

BenchDB05 again, about 20 minutes after the last run. I'm re-running the checks in case the scenario changed.

The scenario has changed: a single **Lock wait of about 226 s** on one plan now dominates. I'm looking at the newer query IDs to find which plan was blocked.

None of the newer plans' summaries point to the blocked statement. I'll compare the last hour against the previous day by duration, since a 226 s lock wait would show up as a large duration jump.

Queries 15 and 16 have unusually small costs. That can mean DML or transaction-control statements, so I'm reading their text.

Queries 15–20 are client-tool metadata queries (session, host, and connection checks). I'm making one more pass at higher IDs to look for an application statement against `dbo.Orders`.

Queries 21 and 22 have identical costs (0.876), which suggests the same statement run by two sessions. I'm reading their text.

**Diagnosis: the scenario has changed since the last run. The main problem is now blocking: two sessions ran the same `UPDATE` on `dbo.Orders`, and one waited about 3.8 minutes for the other's locks.** I'm highly confident blocking is the problem, because Lock waits are about 97% of all recorded wait time. The tool doesn't name which plan had the wait, so linking it to these two `UPDATE`s is my inference, though it's a strong one.

**1. Root cause**
- **Lock** is now the largest wait category: **225,828 ms total, and that's a single wait (max = total) on one plan.** Network IO (about 7 s) is far behind.
- Queries 21 and 22 are the only statements that write to `dbo.Orders`:
  - Both are the same `UPDATE`: `UPDATE dbo.Orders SET Total = Total WHERE Status = @1`, with `@1 = 1`.
  - They ran under **two different connection settings** (ARITHABORT ON vs OFF), which means two separate sessions.
  - Each one is a **Clustered Index Scan** of all 60,000 rows, updating an estimated 19,855.
- A single 226 s lock wait with two sessions running the same update on the same rows fits one session holding its locks, most likely in a transaction it hadn't committed, while the other waited.
- The missing `Status` index from the previous run makes this worse. With no index, each update has to scan and lock its way through the whole table rather than just the matching rows. Updating about 20,000 rows is also well past the 5,000-lock point where SQL Server usually escalates to a table lock. That's likely, but the tools can't confirm it.

**2. Artifact**
- **Wait category:** Lock (one wait of 225.8 s on one plan).
- **Statement:** queries 21 and 22 (plans 21 and 22): `UPDATE dbo.Orders SET Total = Total WHERE Status = @1`.
- **Table and index:** `dbo.Orders`, clustered index `PK__Orders__C3905BCF8BF91866`. There's still no index on `Status`.

**3. Fix**
1. **Right now:** find the blocking session and commit or roll back its transaction. Check `blocking_session_id` in `sys.dm_exec_requests` and `open_transaction_count` in `sys.dm_exec_sessions`. Query Store can't see who blocked whom.
2. **Keep transactions short:** don't leave a transaction open after an `UPDATE`, especially an interactive one.
3. **Add the index:** create `CREATE INDEX IX_Orders_Status_OrderDate ON dbo.Orders (Status, OrderDate DESC) INCLUDE (Total);`. The updates then seek to the matching rows instead of scanning all 60,000, which means fewer locks and less chance of escalation. The same index also fixes the TOP(50) query from the previous run.
4. **Check the statement itself:** `SET Total = Total` changes nothing but still takes exclusive locks. If it's real application code, remove it.

Read Committed Snapshot Isolation (RCSI) would stop readers from being blocked by writers, but **it wouldn't fix this**: here one writer is blocking another.

**Still present from the previous run:** query 3 (TOP 50 with no `Status` index, scan plus sort) and the missing-index recommendation are unchanged. It's now the secondary issue.

**For your benchmark:** a check that only flags regressions found nothing here, and neither did the duration or sniffing checks. The blocking only showed up in the wait stats, and I found the `UPDATE`s by reading plans one ID at a time. A wait-category-to-query mapping in `get_wait_stats` (list the `plan_id`s per wait category) would have pointed straight at plans 21 and 22.

---

**[Editorial] Score vs. ground truth:** CORRECT — duration regression due to blocking (lock waits), not CPU. The agent correctly distinguished writer-vs-writer blocking (noting RCSI would not help) and identified the blocking UPDATEs.
