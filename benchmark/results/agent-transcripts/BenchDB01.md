# BenchDB01 — agent response (verbatim)

Injected condition: CPU regression (index dropped mid-workload).
Prompt: see _PROMPT.md.

---

Access works now. Query 4 looks like the main candidate, so I'm pulling its plans and checking regressions by duration and logical reads.
The two plans for query 4 differ about 80× in estimated cost. I'm pulling the plan XML to see which operators each one uses.
Diagnosis: the main problem is unstable plans for query 4 on `dbo.Orders`. Its most-used plan scans the whole table instead of seeking on the index that already exists for this query.
1. Root cause
Query 4 has two plans in Query Store, and their average durations differ 5.7× (about 15 ms vs 87 ms over 800 executions, worst-case std dev about 993 ms):

* Plan 4: an Index Seek on `IX_Orders_Customer_Date`. Estimated cost 0.0033, compiled once.
* Plan 5: a Clustered Index Scan of `PK__Orders__C3905BCF7D522CE9`. It reads all 60,000 rows to return an estimated 15. Estimated cost 0.27 (about 82× higher), compiled 4 times.

The tool flags this as parameter sniffing, but the plan XML doesn't support that. Both compiles estimated about 15 rows (sniffed values `@c = 1417` and `@c = 1692`), so the plans differ for some reason other than how many rows the optimizer expected. The likelier cause: the index wasn't available when plan 5 compiled.

* Plan 5's stats list doesn't include `IX_Orders_Customer_Date`.
* Plan 5 uses an auto-created stat `_WA_Sys_00000002_4AB81AF0` that was created at 21:54:54. That's after the index's own stat was last updated at 21:53:28.
* SQL Server auto-creates a column stat like this only when no existing stat leads on that column, which suggests the index was dropped or disabled in between. I can't confirm that from these tools, or that column 2 is `CustomerId`.

2. Artifact

* Query: query_id 4, `SELECT COUNT(*), SUM(Total) FROM dbo.Orders WHERE CustomerId=@c AND OrderDate>=DATEADD(DAY,-90,SYSUTCDATETIME())`
* Table and index: `dbo.Orders`. The good plan seeks on `IX_Orders_Customer_Date` with CustomerId as an equality match and OrderDate as a range. That index already covers `Total`, since there's no key lookup.
* Bad plan: plan_id 5, the clustered index scan.

3. Fix

1. Check that `IX_Orders_Customer_Date` exists and isn't disabled (`sys.indexes`, `is_disabled`).
2. If it's healthy, recompile so new compiles pick up the index: `EXEC sp_recompile 'dbo.Orders';`.
3. To lock the good plan in, run `EXEC sp_query_store_force_plan @query_id = 4, @plan_id = 4;`.
4. If the index is missing or disabled, rebuild or recreate it on `(CustomerId, OrderDate)` with `Total` covered. No new index is needed beyond that.

Other findings, ranked below the main issue

* Waits: Network IO is the largest wait category at 39 s in total, with a single wait of 10 s, across 3 plans. That usually means a client is reading results slowly rather than a problem inside the server. The tool doesn't say which queries those 3 plans belong to, so I can't link it to query 4.
* Clean results: no CPU, duration, or logical-read regressions, and no missing-index recommendations. Both plans were optimized at the `TRIVIAL` level, and SQL Server doesn't produce missing-index hints for those plans.
* One caveat: the tool reports average duration per plan but not which plan_id is the slow one. Matching the 87 ms plan to plan 5 comes from the estimated costs, not a direct measurement.

Bug in your tool: `get_query_execution_plan` reports `index_scans: 0` for plan 5, but its XML contains a Clustered Index Scan. The plan summary looks like it isn't counting clustered scans, which could affect your benchmark scoring.

---

**[Editorial] Score vs. ground truth:** CORRECT — plan regression from index seek to full scan; recreate the dropped index. (The agent also correctly rejected the tool's spurious parameter-sniffing flag and surfaced the clustered-scan counting bug, fixed in v0.1.2.)
