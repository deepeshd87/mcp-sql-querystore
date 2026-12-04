# BenchDB03 — agent response (verbatim)

Injected condition: missing index on dbo.OrderLines(Sku).
Prompt: see _PROMPT.md.

---

The optimizer reports one missing index, on `dbo.OrderLines(Sku)`, with a 98.6% estimated impact. I'm finding which query it belongs to.
Query 4 is the one. I'm pulling its XML for the query text and the operator that reads OrderLines.
Diagnosis: query 4 scans the whole `dbo.OrderLines` table because there's no index on `Sku`. I'm highly confident in this: the plan XML and the missing-index recommendation agree.
1. Root cause

* Every run of query 4 does a Clustered Index Scan of `PK__OrderLin__29068A10581519D2`. It reads 250,000 rows to return an estimated 306, then sorts them.
* The scan accounts for about 1.37 of the plan's 1.50 estimated cost.
* The optimizer flags a missing index on this query with 98.6% estimated impact. It's the only recommendation in the database.
* The only statistic the plan uses on `Sku` is the auto-created `_WA_Sys_00000003_4D94879B`. SQL Server auto-creates a column stat only when no index leads on that column, so no index on `Sku` exists.
* There's no implicit conversion: the parameter is `nvarchar(20)` and the predicate compares `Sku = @s` directly. The problem is purely the missing index.

2. Artifact

* Query: query_id 4 / plan_id 4: `SELECT OrderLineId, OrderId, Sku, Qty, LinePrice FROM dbo.OrderLines WHERE Sku=@s ORDER BY LinePrice DESC`
* Missing index: on `dbo.OrderLines`, equality column `Sku`, included columns `OrderId`, `Qty`, `LinePrice`.

3. Fix
Put `LinePrice` in the index key rather than in the included columns as the optimizer suggests. The seek then returns rows already sorted, which removes the Sort as well as the scan:

```sql
CREATE INDEX IX_OrderLines_Sku_LinePrice
  ON dbo.OrderLines (Sku, LinePrice DESC) INCLUDE (OrderId, Qty);
```

`OrderLineId` isn't in the index, so the index only covers the query if `OrderLineId` is the clustered key. The PK name suggests it is, but the tools don't show the key column. If it isn't, add it to `INCLUDE`.
Other findings, ranked below the main issue

* Network IO is again the largest wait (about 85 s across 2 plans; Lock waits total 1 ms). It usually means a client reading results slowly, and the tool doesn't name the plans, so I can't link it to query 4.
* Clean results: no regressions and no parameter-sniffing candidates.

---

**[Editorial] Score vs. ground truth:** CORRECT — high-impact missing index on dbo.OrderLines(Sku).
