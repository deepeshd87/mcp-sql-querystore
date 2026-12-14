"""Tests for review-only remediation DDL generation.

build_create_index_ddl produces a CREATE INDEX *string* for a human to review and
run — the tool never executes it. We verify the string is well-formed, orders
columns correctly (equality, then inequality, then INCLUDE), brackets identifiers
safely, and degrades gracefully when there is nothing to build.

The DB layer is mocked for the end-to-end tool test; no SQL Server is needed.
"""

from unittest.mock import patch

from mcp_sql_querystore import server
from mcp_sql_querystore.plan_parser import build_create_index_ddl


def test_ddl_basic_equality_and_include():
    mi = {
        "table": "[Orders]",
        "schema": "[dbo]",
        "columns": {
            "equality": ["[Status]"],
            "inequality": [],
            "included": ["[Total]", "[OrderDate]"],
        },
    }
    ddl = build_create_index_ddl(mi)
    assert ddl is not None
    assert "CREATE NONCLUSTERED INDEX" in ddl
    assert "[dbo].[Orders]" in ddl
    assert "([Status])" in ddl
    assert "INCLUDE ([Total], [OrderDate])" in ddl
    assert ddl.rstrip().endswith(";")


def test_ddl_key_order_equality_then_inequality():
    mi = {
        "table": "Orders",
        "schema": "dbo",
        "columns": {
            "equality": ["Status"],
            "inequality": ["OrderDate"],
            "included": [],
        },
    }
    ddl = build_create_index_ddl(mi)
    # equality column must appear before inequality column in the key list
    assert ddl.index("[Status]") < ddl.index("[OrderDate]")
    assert "INCLUDE" not in ddl  # no included columns


def test_ddl_brackets_unbracketed_identifiers():
    mi = {
        "table": "OrderLines",
        "schema": "sales",
        "columns": {"equality": ["Sku"], "inequality": [], "included": ["Qty"]},
    }
    ddl = build_create_index_ddl(mi)
    assert "[sales].[OrderLines]" in ddl
    assert "([Sku])" in ddl


def test_ddl_escapes_embedded_bracket():
    mi = {
        "table": "wei]rd",
        "schema": "dbo",
        "columns": {"equality": ["col"], "inequality": [], "included": []},
    }
    ddl = build_create_index_ddl(mi)
    # a "]" inside an identifier must be doubled per T-SQL quoting
    assert "[wei]]rd]" in ddl


def test_ddl_none_when_no_key_columns():
    mi = {"table": "Orders", "schema": "dbo",
          "columns": {"equality": [], "inequality": [], "included": ["X"]}}
    assert build_create_index_ddl(mi) is None


def test_ddl_none_when_no_table():
    mi = {"table": None, "schema": "dbo",
          "columns": {"equality": ["a"], "inequality": [], "included": []}}
    assert build_create_index_ddl(mi) is None


def test_missing_index_tool_attaches_suggested_ddl():
    # A single plan whose XML yields one missing-index recommendation.
    plan_xml = """<?xml version="1.0"?>
<ShowPlanXML xmlns="http://schemas.microsoft.com/sqlserver/2004/07/showplan">
 <BatchSequence><Batch><Statements><StmtSimple StatementSubTreeCost="1.0">
  <QueryPlan>
   <MissingIndexes>
    <MissingIndexGroup Impact="95.0">
     <MissingIndex Database="[AppDB]" Schema="[dbo]" Table="[Orders]">
      <ColumnGroup Usage="EQUALITY"><Column Name="[Status]"/></ColumnGroup>
      <ColumnGroup Usage="INCLUDE"><Column Name="[Total]"/></ColumnGroup>
     </MissingIndex>
    </MissingIndexGroup>
   </MissingIndexes>
  </QueryPlan>
 </StmtSimple></Statements></Batch></BatchSequence>
</ShowPlanXML>"""

    fake_rows = [{"plan_id": 1, "query_id": 3, "query_plan": plan_xml,
                  "query_text_sample": "SELECT ..."}]

    with patch.object(server, "run_query", return_value=fake_rows):
        out = server._get_missing_index_impact({"database_name": "AppDB"})

    assert out["distinct_recommendations"] == 1
    assert "remediation_note" in out and "read-only" in out["remediation_note"]
    rec = out["recommendations"][0]
    assert rec["suggested_ddl"] is not None
    assert "CREATE NONCLUSTERED INDEX" in rec["suggested_ddl"]
    assert "[dbo].[Orders]" in rec["suggested_ddl"]
    assert "([Status])" in rec["suggested_ddl"]
    assert "INCLUDE ([Total])" in rec["suggested_ddl"]
