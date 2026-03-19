from __future__ import annotations

from typing import Any

from .ir import HardPredicate, SoftQueryIR, SoftTerm
from .scorers import ScorerLibrary


def _ctx_get(context: dict[str, Any], path: str) -> Any:
    # path like "context.user_geo" or "context.now"
    if not path.startswith("context."):
        return path
    current_context: Any = context
    for key in path.split(".")[1:]:
        if isinstance(current_context, dict) and key in current_context:
            current_context = current_context[key]
        else:
            return None
    return current_context


def _resolve_params(
    params: dict[str, Any],
    context: dict[str, Any],
) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for k, v in params.items():
        if isinstance(v, str) and v.startswith("context."):
            out[k] = _ctx_get(context, v)
        else:
            out[k] = v
    return out


def _get_field_value(record: dict[str, Any], field: str) -> Any:
    # Special convenience: "latlon" can be composed from {lat, lon}
    if field == "latlon":
        lat = record.get("lat")
        lon = record.get("lon")
        if lat is not None and lon is not None:
            return (float(lat), float(lon))
        val = record.get("latlon")
        return val
    return record.get(field)


def _pass_hard(pred: HardPredicate, value: Any) -> bool:
    op = pred.op
    v = pred.value
    if op == "eq":
        return value == v
    if op == "neq":
        return value != v
    if op == "in":
        return value in (v or [])
    if op == "nin":
        return value not in (v or [])
    if op == "lt":
        return value is not None and float(value) < float(v)
    if op == "lte":
        return value is not None and float(value) <= float(v)
    if op == "gt":
        return value is not None and float(value) > float(v)
    if op == "gte":
        return value is not None and float(value) >= float(v)
    if op == "range":
        # v expected as {"gte": a, "lte": b} but be permissive
        lo = (v or {}).get("gte", (v or {}).get("min", None))
        hi = (v or {}).get("lte", (v or {}).get("max", None))
        if value is None:
            return False
        x = float(value)
        if lo is not None and x < float(lo):
            return False
        if hi is not None and x > float(hi):
            return False
        return True
    return True


def _eval_soft_term(
    term: SoftTerm,
    record: dict[str, Any],
    context: dict[str, Any],
    S: ScorerLibrary,
) -> float:
    params = _resolve_params(term.params, context)
    x = _get_field_value(record, term.field)

    op = term.op
    try:
        if op == "soft_max":
            return S.soft_max(float(x), float(params["t"]), float(params["tau"]))
        if op == "soft_min":
            return S.soft_min(float(x), float(params["t"]), float(params["tau"]))
        if op == "exp_proximity":
            return S.exp_proximity(float(x), float(params["q"]), float(params["tau"]))
        if op == "gaussian":
            return S.gaussian(float(x), float(params["q"]), float(params["sigma"]))
        if op == "recency":
            return S.recency(float(x), float(params["now"]), float(params["tau"]))
        if op == "spatial_decay":
            center_val = params.get("center") or params.get("center_from")
            if isinstance(center_val, str) and center_val.startswith("context."):
                center_val = _ctx_get(context, center_val)
            # Enforce expected shapes for safety
            if not isinstance(center_val, (list, dict)):
                return 0.0
            if not isinstance(x, (list, dict)):
                return 0.0
            return S.spatial_decay(  # type: ignore[arg-type]
                x,  # type: ignore[arg-type]
                center_val,  # type: ignore[arg-type]
                float(params["rho"]),
            )
        if op == "jaccard":
            return S.jaccard(x or [], params.get("target", []))
        if op == "containment":
            return S.containment(x or [], params.get("target", []))
        if op == "soft_boolean":
            return S.soft_boolean(
                bool(x) if x is not None else None,
                bool(params["q"]),
                float(params.get("alpha", 0.2)),
            )
    except Exception:
        # Be conservative on bad/missing data
        return 0.0

    # Unknown op → neutral low score
    return 0.0


def evaluate(ir: SoftQueryIR, record: dict[str, Any]) -> dict[str, Any]:
    """
    Evaluate a single record: returns {hard_pass, term_scores{id:score}, global_score}
    """
    # Hard predicates
    for pred in ir.hard:
        if not _pass_hard(pred, _get_field_value(record, pred.field)):
            return {"hard_pass": False, "term_scores": {}, "global_score": 0.0}

    # Soft terms
    ir_norm = ir.normalized()
    S = ScorerLibrary()
    term_scores: dict[str, float] = {}
    for t in ir_norm.soft:
        term_scores[t.id] = _eval_soft_term(t, record, ir_norm.context, S)

    # Weighted sum
    global_score = sum(t.weight * term_scores.get(t.id, 0.0) for t in ir_norm.soft)
    return {
        "hard_pass": True,
        "term_scores": term_scores,
        "global_score": float(global_score),
    }


def evaluate_batch(
    ir: SoftQueryIR, records: list[dict[str, Any]]
) -> list[dict[str, Any]]:
    results = []
    for rec in records:
        res = evaluate(ir, rec)
        if res["hard_pass"]:
            r = dict(rec)
            r["_softquery"] = {
                "score": res["global_score"],
                "terms": res["term_scores"],
            }
            results.append(r)
    results.sort(key=lambda r: r["_softquery"]["score"], reverse=True)
    return results[: ir.k]
