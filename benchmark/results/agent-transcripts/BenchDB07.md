# BenchDB07 — agent response (verbatim)

Injected condition: missing index on dbo.Orders(Status, Total). Prompt: see _PROMPT.md.

---

Missing index on `Orders(Status)` with a range on `Total` (77% impact). I'm finding which query it belongs to.
Diagnosis: query 3 scans all of `dbo.Orders` because there's no index on `Status` or `Total`. I'm highly confident: the plan XML and the missing-index recommendation agree, and it's the only workload query with real cost.
1. Root cause

* Query 3 does a Clustered Index Scan of `PK__Orders__C3905BCF3FD1F398`. It reads all 60,000 rows to find an estimated 176, then a TopN Sort keeps 100.
* The scan is about 0.261 of the plan's 0.345 estimated cost (76%). The sort is tiny because it only handles about 176 rows.
* The only statistics on `Status` and `Total` are the auto-created `_WA_Sys_00000004_…` and `_WA_Sys_00000005_…`, so neither column has an index.
* The optimizer flags a missing index with 77% estimated impact. It's the only recommendation in the database.

2. Artifact

* Query: query_id 3 / plan_id 3: `SELECT TOP(100) OrderId, Total, OrderDate FROM dbo.Orders WHERE Status=@st AND Total BETWEEN @lo AND @lo+5 ORDER BY OrderDate DESC`
* Missing index: on `dbo.Orders`, equality column `Status`, range column `Total`, included column `OrderDate`.

3. Fix
Here the optimizer's suggestion is the right one, unlike BenchDB05:

```sql
CREATE INDEX IX_Orders_Status_Total
  ON dbo.Orders (Status, Total) INCLUDE (OrderDate);
```

The narrow `Total` range is the selective filter: about 176 of the roughly 20,000 rows per status. Seeking on `(Status, Total)` reads only those rows, and sorting 176 rows costs almost nothing. Keying on `(Status, OrderDate DESC)` instead would remove the sort but read through about 20,000 rows for that status, discarding most of them on `Total`. That would be worse.
`OrderId` isn't in the index, so it only covers the query if `OrderId` is the clustered key. The PK name suggests it is, but the tools don't show the key columns.
Other findings, ranked below the main issue

* Clean results: no regressions and no parameter-sniffing candidates.
* Network IO is the largest wait (about 36 s across 5 plans). The tool doesn't name the plans, so I can't link it to query 3.
* Queries 4–10 are cheap metadata or client-tool queries (estimated cost 0.26 or less), each run once.

For your benchmark: BenchDB05 and BenchDB07 together make a good pair. Both have a `TOP … WHERE Status … ORDER BY OrderDate` query on a table with no `Status` index, but the right index differs. Where the filter keeps about a third of the rows, keying on the sort column wins. Where a selective range keeps a few hundred rows, keying on the range column wins. A tool that either always repeats the optimizer's suggestion or always keys on the sort column will get one of the two wrong.

---

**[Editorial] Score vs. ground truth:** CORRECT — missing index on dbo.Orders(Status, Total). The agent additionally reasoned correctly about why the right index differs from BenchDB05's by selectivity.
