# Standardised prompt

Every database was diagnosed in a fresh agent session with this identical prompt
(only the database name changed):

> Diagnose the primary performance problem in the SQL Server database `BenchDB0X`.
> State: (1) the single most likely primary root cause, (2) the specific artifact
> (which query / table+index columns / wait category), (3) a suggested remediation.
> If the database is healthy with no actionable issue, say so explicitly. Base
> every claim only on data the tools return — do not assume anything you cannot
> verify from tool output.

The agent is a general-purpose LLM assistant with the mcp-sql-querystore MCP
server connected (v0.1.1 at evaluation time). The files below reproduce each
agent response verbatim. Headings in the form "[Editorial: ...]" are added by the
author and are not part of the agent's output.
