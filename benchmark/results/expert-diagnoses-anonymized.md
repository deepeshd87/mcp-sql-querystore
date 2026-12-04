# Independent expert diagnoses (anonymized)

An independent database administrator with nine years of SQL Server experience,
blind to the injected conditions, diagnosed each of the seven databases using
their own tools and methods (SSMS, Query Store reports, own T-SQL). The tool
under study was NOT used by the expert. Diagnoses are reproduced below in
condensed form; the expert's identity is withheld by choice.

| Database | Injected condition          | Expert's primary diagnosis (condensed)                                  | Scored |
|----------|-----------------------------|--------------------------------------------------------------------------|--------|
| BenchDB01| CPU regression              | Plan regression: covering-index seek → clustered scan; IX_Orders_Customer_Date likely dropped | correct |
| BenchDB03| missing index (Sku)         | Missing index on dbo.OrderLines(Sku); Sku-filter query scans            | correct |
| BenchDB04| parameter sniffing          | "No significant DB-side bottleneck; only Network I/O"                    | missed |
| BenchDB05| blocking / duration         | Lock blocking dominant (~80% Lock waits); investigate blocker           | correct |
| BenchDB07| missing index (Status,Total)| Missing index (Status,Total) INCLUDE(OrderDate)                         | correct |

**Fault scenarios (01,03,04,05,07): 4/5 correct** — the expert missed parameter
sniffing (BenchDB04), the same scenario the tool-assisted agent missed.

Note on the two healthy controls: in an earlier build, the two control databases
(02, 06) contained a latent index inefficiency that both the expert and the agent
correctly flagged. Those controls were corrected to be genuinely clean and
re-validated (see build-scripts/BenchDB02_RUNNABLE.sql and BenchDB06_RUNNABLE.sql);
the agent then correctly classified both as healthy. Because the expert diagnosed
the earlier (contaminated) controls, their control responses are excluded from the
fault-scenario comparison above, consistent with the study protocol.
