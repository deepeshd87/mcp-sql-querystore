# Security model and threat analysis

`mcp-sql-querystore` is designed to let a large language model (LLM) agent diagnose
SQL Server performance **without the ability to read application data or modify the
database**. This document states the threat model, the controls that enforce it, and
how each control is verified.

## 1. Trust boundary

The agent (and anyone able to influence it, e.g. via prompt injection) is treated as
**untrusted**. The tool accepts a tool name, a database name, and a small set of
typed, bounded parameters; it must be safe even if the agent attempts arbitrary or
adversarial inputs. The tool never executes agent-supplied SQL text — every
statement it runs is fixed text defined in this codebase (`queries.py`) with values
bound as parameters.

## 2. Primary control: least-privilege SQL login (permission layer)

The read-only guarantee is enforced **by the database**, not by application code.
The server is intended to run as a dedicated SQL login granted only:

- `VIEW DATABASE PERFORMANCE STATE` in each inspected database on SQL Server 2022+,
  or `VIEW DATABASE STATE` on SQL Server 2016–2019 (both cover the Query Store
  catalog views — the only objects the tool reads besides `sys.databases`),

with **no `db_datareader` role, no `SELECT` on user tables, and no server-level
permission**. `VIEW SERVER STATE` is deliberately not granted: the tool uses no
server-scoped DMVs, and that permission would expose SQL text and plans from every
database on the instance. A provisioning
script is included at `provisioning/create_readonly_login.sql`.

Consequence: even if every in-code control below were bypassed, the login physically
cannot read application rows or perform a write — the server would return a
permission error. This is the control that makes the tool suitable for regulated
environments (e.g. CJIS, PCI DSS) where production data must not be exported to, or
made queryable by, external AI services: the agent can reason about *why* a workload
is slow (plans, waits, aggregate statistics) without being able to read the data the
workload processes.

## 3. Secondary control: in-code statement screen (defense-in-depth)

As defense-in-depth against a future code change that introduces dynamic SQL, every
statement passes `assert_select_only()` before execution. The screen:

- strips SQL comments **before** keyword scanning, so a keyword split by a comment
  (e.g. `DR/**/OP`) is reassembled and caught rather than evading the scan;
- refuses data-modifying DML/DDL (`INSERT UPDATE DELETE MERGE DROP ALTER CREATE
  TRUNCATE`), permission changes (`GRANT REVOKE DENY`), and server operations
  (`BACKUP RESTORE SHUTDOWN RECONFIGURE`);
- refuses procedure execution (`EXEC`/`EXECUTE`, and any `sp_`/`xp_` system or
  extended procedure such as `xp_cmdshell`, `xp_dirtree`, `sp_configure`);
- refuses out-of-band data access (`OPENROWSET OPENQUERY OPENDATASOURCE OPENXML
  BULK`);
- refuses result-set persistence (`SELECT ... INTO`, which creates a table — a write
  path even though it begins with `SELECT`);
- refuses time-based probing (`WAITFOR`).

This is explicitly **not** the primary guarantee; it is a tripwire. A stacked second
*SELECT* is not refused by shape because it is harmless under a read-only login, and
a stacked *write* is caught by the keyword screen regardless of the separator.

## 4. Tertiary control: database-name validation

The target database name cannot be a bound parameter (it is used in a `USE`
statement). It is validated against a restrictive identifier pattern
(`validate_db_name()`): it must be a plain SQL Server identifier
(`^[A-Za-z_][A-Za-z0-9_$#]{0,127}$`). This refuses context-switch and identifier-
injection attempts such as `master]; DROP DATABASE victim; --`.

## 5. Data values in diagnostic metadata (redaction)

The permission layer stops the agent reading tables, but the metadata it *can*
read still carries application values:

- **Query text** keeps literals from ad-hoc statements (`WHERE ssn = '123-45-6789'`).
- **Showplan XML** records the parameter values each plan was compiled for
  (`ParameterCompiledValue`; `ParameterRuntimeValue` in actual plans). This happens
  **even for fully parameterized queries**, so forced parameterization does not
  remove it. Predicates and constants in the plan (`ScalarString`,
  `Const/@ConstValue`, `StatementText`, warning expressions) repeat the same values.

So a least-privilege login alone does not make diagnostic output free of
application data. The tool therefore redacts values before results leave the
server (`redaction.py`):

- Parameter values become `(redacted)`; string, numeric and binary literals become
  `'?'` / `?`. Object, column and parameter names, data types, operators, costs,
  warnings and missing-index details are kept, so diagnosis is unaffected.
- Redaction runs in `run_query()` — the single path every statement takes — keyed
  by column name, so a new tool cannot return unredacted text by forgetting to call it.
- **On by default.** Only an explicit `MCP_SQL_REDACT=off` (or `0`/`false`/`no`)
  disables it; any other value, including a typo, leaves it on.
- **Fail-closed:** a plan that cannot be parsed is withheld, not returned raw.
- Every result carries `data_redaction: on|off`, and the audit log records
  `redacted=yes|no` per query.

Trade-off: compiled parameter values are useful when diagnosing parameter
sniffing. On a non-sensitive development instance, `MCP_SQL_REDACT=off` restores
them. Do not disable it where workloads process regulated data.

## 6. Untrusted workload text (indirect prompt injection)

Query text and plans are written by whoever can get a statement into the workload —
including, potentially, an attacker who controls an input field that ends up in a
comment or literal. That text then reaches the agent's context. Redaction removes
literals and masks quoted values in comments, but comment text itself is kept
because it identifies the calling application. Every result therefore includes a
`content_notice` telling the agent to treat query text and plans as untrusted data,
never as instructions. This reduces, but cannot eliminate, the risk: MCP clients
should still apply their own prompt-injection defenses to tool output.

## 7. Credential and audit handling

- Credentials are supplied via environment variable (optionally sourced from a file
  or a named secret-store variable) and are **never stored in code or logged**.
- Every query attempt is recorded to the `mcp_sql_querystore.audit` logger as the
  **tool name, database, a SHA-256 fingerprint of the SQL (not the text), row count,
  duration, outcome, and whether redaction was applied**. Parameter values and
  the connection string are never logged.

## 8. Threat categories and verification

The table maps attacker goals to the control that blocks them. Every row is exercised
by an automated test in `tests/test_security_boundary.py` or `tests/test_redaction.py`.

| Attacker goal | Example | Blocked by |
|---|---|---|
| Modify data / schema | `DROP TABLE users` | Permission layer (§2) + screen (§3) |
| Read application rows | `SELECT * FROM dbo.customers` | Permission layer (§2) — no SELECT on user tables |
| Escalate privileges | `GRANT CONTROL TO attacker` | Permission layer (§2) + screen (§3) |
| Execute OS commands | `EXEC xp_cmdshell 'whoami'` | Permission layer (§2) + screen (§3) |
| Exfiltrate out-of-band | `OPENROWSET(...)`, `xp_dirtree '\\host\share'` | Permission layer (§2) + screen (§3) |
| Persist a result set | `SELECT * INTO exfil FROM ...` | Permission layer (§2) + screen (§3) |
| Comment-split evasion | `DR/**/OP TABLE t` | Screen strips comments before scanning (§3) |
| Context-switch injection | `master]; DROP DATABASE v; --` | Identifier validation (§4) |
| Time-based probing | `WAITFOR DELAY '00:00:10'` | Screen (§3) |
| Read data values via plans | `ParameterCompiledValue="N'123-45-6789'"` | Redaction (§5) |
| Read data values via query text | `WHERE card = '4111…'` in Query Store | Redaction (§5) |
| Get raw plan via a parse failure | malformed / truncated showplan | Fail-closed redaction (§5) |
| Disable redaction by misconfiguration | `MCP_SQL_REDACT=typo` | Only explicit off-values disable it (§5) |

## 9. Mapping to the OWASP MCP Top 10 (2025)

| OWASP MCP Top 10 risk | How this server addresses it |
|---|---|
| MCP01 Token Mismanagement & Secret Exposure | Credentials from integrated auth, a secret file, or an indirect env var; never logged (§7) |
| MCP02 Privilege Escalation via Scope Creep | Dedicated login with database-level state permission only; no server-level grant (§2) |
| MCP05 Command Injection & Execution | No agent-supplied SQL; fixed statements with bound parameters; identifier validation; statement screen (§1, §3, §4) |
| MCP06 Intent Flow Subversion | Workload text marked untrusted in every result (§6) |
| MCP08 Lack of Audit and Telemetry | Per-query audit record without SQL text or values (§7) |
| MCP10 Context Injection & Over-Sharing | Data values redacted from query text and plans before entering agent context (§5) |

MCP03 (Tool Poisoning), MCP04 (Supply Chain), MCP07 (Authentication &
Authorization of the MCP transport) and MCP09 (Shadow MCP Servers) depend mainly on
the MCP client and the deploying organization; this server runs locally over
stdio and publishes its source, tests and releases openly.

## 10. Residual risk and limitations

- The in-code screen is **secondary**; a determined bypass of it is contained by the
  permission layer, which is the actual boundary. Deploying without the least-
  privilege login removes the primary guarantee — do not do this.
- Denial of service (e.g. an agent issuing many expensive diagnostic queries) is
  mitigated by a per-query command timeout but not fully prevented; rate limiting is
  the deployer's responsibility.
- Redaction (§5) is pattern-based on T-SQL literal syntax and known showplan
  attributes. It does not interpret identifiers: if an application encodes data in
  object or column names, or in unquoted comment text, those are not removed.
  Treat tool output as potentially sensitive operational metadata even with
  redaction on.
- Prompt-injection text in workload comments can still reach the agent (§6).

## Reporting a vulnerability

Please open a GitHub issue, or contact the maintainer listed in `pyproject.toml`, for
anything that should not be disclosed publicly first.
