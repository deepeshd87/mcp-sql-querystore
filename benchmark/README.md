# Validation benchmark for mcp-sql-querystore

This folder contains everything needed to regenerate and re-run the validation
benchmark reported in the accompanying paper. The benchmark is a set of seven
synthetic SQL Server databases built on a common schema (Customers, Orders,
OrderLines), five carrying a single injected performance fault and two healthy
negative controls.

## Contents

- `build-scripts/` — one script per database (BenchDB01–BenchDB07). Run each in
  SSMS with **SQLCMD Mode ON**. BenchDB05 (blocking) requires three files run
  across two concurrent sessions; see the comments in those files. Each script
  ends with a VERIFY block that confirms its injected signal (or, for the healthy
  controls, confirms the database is clean).
- `answer-key.json` — the injected condition and correct diagnosis for each
  database. **Publishing this retires the benchmark's blind-use value**; it is
  included here for reproducibility of the reported results.
- `participant-instructions.docx` — instructions given to the independent expert.
- `expert-response-form-template.docx` — the blank response form.
- `scoring-rubric.docx` — the rubric used to score diagnoses against ground truth.
- `results/`
  - `agent-transcripts/` — the tool-assisted agent's verbatim diagnosis for each
    of the seven databases (BenchDB01–BenchDB07), plus `_SUMMARY.md` tabulating all
    seven. BenchDB04 is a diagnosis the agent got wrong and is published unedited.
  - `expert-diagnoses-anonymized.md` — the independent expert's diagnoses,
    condensed and anonymized.

## Scenario map

| Database  | Injected condition                         |
|-----------|--------------------------------------------|
| BenchDB01 | CPU regression (index dropped mid-workload)|
| BenchDB02 | healthy control                            |
| BenchDB03 | missing index on OrderLines(Sku)           |
| BenchDB04 | parameter sniffing                         |
| BenchDB05 | duration regression via blocking           |
| BenchDB06 | healthy control                            |
| BenchDB07 | missing index on Orders(Status,Total)      |

## Headline result

On the five fault scenarios, the tool-assisted LLM agent and the independent
expert each diagnosed 4/5 correctly, both missing only parameter sniffing. On the
two (corrected) healthy controls, the agent correctly reported no actionable issue.

## Environment

Built and validated on SQL Server 2022 with Query Store enabled
(INTERVAL_LENGTH_MINUTES=1 for fast capture). Query Store is available on SQL
Server 2016+ and Azure SQL Managed Instance.
