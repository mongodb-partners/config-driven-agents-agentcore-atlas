#!/usr/bin/env python3
"""Self-check for the filter guard on the agents' Atlas read tools.

`mongodb_find` and `vector_search` take a filter the model writes as JSON. It
goes to MongoDB unchanged, so this checks that server-side JavaScript and
expression operators are refused before the MCP server is called.

    python agent/test_filter_guard.py
"""

import json
import os
import sys
import types
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO / "agent"))
os.environ.setdefault("CONFIG_DIR", str(REPO / "config"))

CALLS = []

# tools imports the Strands SDK, the memory layer and the MCP client at module
# scope. None of them are involved in validating a filter. The stubs (and this
# copy of tools) are removed again after the import, so other self-checks that
# share a pytest process still get the real modules.
STUBS = {
    "strands": {"tool": lambda *a, **k: (a[0] if a and callable(a[0]) else (lambda fn: fn))},
    "memory": {},
    "mongo_mcp": {
        "find": lambda collection, flt, limit=10: CALLS.append(("find", collection, flt)) or [{"ok": 1}],
        "vector_search": lambda collection, q, limit=5, filter=None: CALLS.append(("vs", collection, filter)) or [{"ok": 1}],
    },
}
_saved = {name: sys.modules.get(name) for name in [*STUBS, "tools"]}
for name, attrs in STUBS.items():
    mod = types.ModuleType(name)
    for k, v in attrs.items():
        setattr(mod, k, v)
    sys.modules[name] = mod
sys.modules.pop("tools", None)

import tools  # noqa: E402

for name, mod in _saved.items():
    if mod is None:
        sys.modules.pop(name, None)
    else:
        sys.modules[name] = mod


def _tools():
    agent = types.SimpleNamespace(collections=["jobs"], skills=[])
    return {t.__name__: t for t in tools.build_tools(agent)}


def test_plain_and_comparison_filters_pass():
    for flt in (
        {},
        {"jobId": "job-0001"},
        {"seniority": {"$in": ["senior", "staff"]}},
        {"$or": [{"location": "Berlin"}, {"remote": True}], "salary": {"$gte": 100000}},
    ):
        assert tools.check_filter(flt) is None, flt


def test_code_and_expression_operators_are_refused():
    for flt in (
        {"$where": "sleep(10000)"},
        {"$expr": {"$gt": ["$salary", 0]}},
        {"title": {"$regex": ".*"}},
        {"$or": [{"x": {"$function": {"body": "return true", "args": [], "lang": "js"}}}]},
    ):
        reason = tools.check_filter(flt)
        assert reason and "not allowed" in reason, (flt, reason)


def test_refused_filters_never_reach_mcp():
    t = _tools()
    CALLS.clear()
    out = t["mongodb_find"]("jobs", json.dumps({"$where": "true"}))
    assert out.startswith("Error:"), out
    out = t["vector_search"]("jobs", "backend roles", filter=json.dumps({"$expr": {}}))
    assert out.startswith("Error:"), out
    out = t["mongodb_find"]("jobs", json.dumps(["not", "an", "object"]))
    assert out.startswith("Error:"), out
    assert CALLS == [], CALLS


def test_valid_filters_still_reach_mcp():
    t = _tools()
    CALLS.clear()
    t["mongodb_find"]("jobs", json.dumps({"jobId": "job-0001"}))
    t["vector_search"]("jobs", "backend roles", filter=json.dumps({"seniority": "senior"}))
    assert [c[0] for c in CALLS] == ["find", "vs"], CALLS


if __name__ == "__main__":
    tests = [v for k, v in sorted(globals().items()) if k.startswith("test_")]
    for test in tests:
        test()
        print(f"  ✓ {test.__name__}")
    print(f"\n✅ {len(tests)} checks passed.")
