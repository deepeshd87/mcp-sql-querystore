"""Tests for the two-path parameter-sniffing detector.

The DB layer is mocked, so no SQL Server is needed. We verify:
  - multi-plan and single-plan results are both returned and tagged
  - the single-plan path uses the SINGLE_PLAN_VARIANCE_SQL statement
  - per-path counts are reported
  - the single-plan variance SQL is well-formed (SELECT-only, right placeholders)
"""

from unittest.mock import patch

from mcp_sql_querystore import queries, server
from mcp_sql_querystore.db import assert_select_only


def test_both_detection_paths_are_tagged_and_merged():
    def fake_run_query(sql, params=(), database=None, tool=None):
        if sql is queries.PARAMETER_SNIFFING_SQL:
            return [{"query_id": 1, "plan_count": 3, "duration_ratio": 5.0}]
        if sql is queries.SINGLE_PLAN_VARIANCE_SQL:
            return [
                {"query_id": 7, "plan_count": 1, "coefficient_of_variation": 2.1},
                {"query_id": 9, "plan_count": 1, "coefficient_of_variation": 1.4},
            ]
        raise AssertionError(f"unexpected SQL passed to run_query: {sql[:40]!r}")

    with patch.object(server, "run_query", side_effect=fake_run_query):
        out = server._analyze_parameter_sniffing({"database_name": "AppDB"})

    assert out["count"] == 3
    assert out["multi_plan_count"] == 1
    assert out["single_plan_variance_count"] == 2

    tags = {r["query_id"]: r["detection"] for r in out["suspected_sniffing"]}
    assert tags[1] == "multi_plan"
    assert tags[7] == "single_plan_variance"
    assert tags[9] == "single_plan_variance"


def test_single_plan_path_receives_cv_and_executions_params():
    captured = {}

    def fake_run_query(sql, params=(), database=None, tool=None):
        if sql is queries.SINGLE_PLAN_VARIANCE_SQL:
            captured["params"] = params
        return []

    with patch.object(server, "run_query", side_effect=fake_run_query):
        server._analyze_parameter_sniffing(
            {"database_name": "AppDB", "cv_threshold": 1.5,
             "min_executions": 25, "top_n": 4}
        )

    # SINGLE_PLAN_VARIANCE_SQL binds in text order: top_n, min_executions, cv_threshold
    assert captured["params"] == (4, 25, 1.5)


def test_single_plan_variance_sql_is_select_only():
    # The new statement must pass the defense-in-depth screen like every other.
    assert_select_only(queries.SINGLE_PLAN_VARIANCE_SQL)


def test_single_plan_variance_sql_has_three_placeholders():
    assert queries.SINGLE_PLAN_VARIANCE_SQL.count("?") == 3


def test_empty_results_report_zero_counts():
    with patch.object(server, "run_query", return_value=[]):
        out = server._analyze_parameter_sniffing({"database_name": "AppDB"})
    assert out["count"] == 0
    assert out["multi_plan_count"] == 0
    assert out["single_plan_variance_count"] == 0
    assert out["suspected_sniffing"] == []
