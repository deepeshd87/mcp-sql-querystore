# Agent (tool-assisted) diagnosis results

Each of the seven databases was diagnosed in a fresh agent session with the same
standardised prompt (see _PROMPT.md). The agent is a general-purpose LLM assistant
with the mcp-sql-querystore MCP server connected (v0.1.1 at evaluation time; v0.1.2
fixes two defects the agent surfaced — see the paper). The per-database files in
this folder reproduce each agent response verbatim; lines marked "[Editorial]" are
the author's scoring notes, not part of the agent output.

| Database | Injected condition          | Agent result      | Score |
|----------|-----------------------------|-------------------|-------|
| BenchDB01| CPU regression              | correct           | 1     |
| BenchDB02| healthy control (corrected) | healthy           | 1     |
| BenchDB03| missing index (Sku)         | correct           | 1     |
| BenchDB04| parameter sniffing          | missed (healthy)  | 0     |
| BenchDB05| blocking / duration         | correct           | 1     |
| BenchDB06| healthy control (corrected) | healthy           | 1     |
| BenchDB07| missing index (Status,Total)| correct           | 1     |

Fault scenarios (01, 03, 04, 05, 07): **4/5 correct** (missed parameter sniffing).
Healthy controls (02, 06): **both correctly cleared**.
