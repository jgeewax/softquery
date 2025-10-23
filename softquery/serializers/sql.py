from __future__ import annotations

from typing import Any

from ..ir import HardPredicate, SoftQueryIR, SoftTerm
from ..schema import SchemaRegistry


def _q(val: Any) -> str:
    if val is None:
        return "NULL"
    if isinstance(val, bool):
        return "TRUE" if val else "FALSE"
    if isinstance(val, (int, float)):
        return str(val)
    if isinstance(val, (list, tuple, set)):
        inner = ", ".join(_q(v) for v in val)
        return f"({inner})"
    s = str(val).replace("'", "''")
    return f"'{s}'"


def _ctx_get(context: dict[str, Any], path: str) -> Any:
    if not isinstance(path, str) or not path.startswith("context."):
        return path
    cur: Any = context
    for key in path.split(".")[1:]:
        if isinstance(cur, dict) and key in cur:
            cur = cur[key]
        else:
            return None
    return cur


def _resolve_params(
    params: dict[str, Any],
    context: dict[str, Any],
) -> dict[str, Any]:
    out: dict[str, Any] = {}
    for k, v in params.items():
        out[k] = (
            _ctx_get(context, v)
            if isinstance(v, str) and v.startswith("context.")
            else v
        )
    return out


def _emit_hard(pred: HardPredicate, field_sql: str) -> str:
    op = pred.op
    v = pred.value
    if op == "eq":
        return f"{field_sql} = {_q(v)}"
    if op == "neq":
        return f"{field_sql} <> {_q(v)}"
    if op == "in":
        return f"{field_sql} IN {_q(v)}"
    if op == "nin":
        return f"{field_sql} NOT IN {_q(v)}"
    if op == "lt":
        return f"{field_sql} < {_q(v)}"
    if op == "lte":
        return f"{field_sql} <= {_q(v)}"
    if op == "gt":
        return f"{field_sql} > {_q(v)}"
    if op == "gte":
        return f"{field_sql} >= {_q(v)}"
    if op == "range":
        lo = (v or {}).get("gte", (v or {}).get("min", None))
        hi = (v or {}).get("lte", (v or {}).get("max", None))
        parts = []
        if lo is not None:
            parts.append(f"{field_sql} >= {_q(lo)}")
        if hi is not None:
            parts.append(f"{field_sql} <= {_q(hi)}")
        return " AND ".join(parts) if parts else "TRUE"
    return "TRUE"


def _haversine_expr(lat_col: str, lon_col: str, c_lat: float, c_lon: float) -> str:
    # Great-circle distance in kilometers (portable SQL expression)
    return (
        "6371.0088 * 2 * ATAN2("
        f"SQRT(SIN(RADIANS({c_lat} - {lat_col})/2)^2 + COS(RADIANS({lat_col})) * COS(RADIANS({c_lat})) * SIN(RADIANS({c_lon} - {lon_col})/2)^2), "
        f"SQRT(1 - (SIN(RADIANS({c_lat} - {lat_col})/2)^2 + COS(RADIANS({lat_col})) * COS(RADIANS({c_lat})) * SIN(RADIANS({c_lon} - {lon_col})/2)^2))"
        ")"
    )


def _alias(term_id: str) -> str:
    safe = "".join(ch if ch.isalnum() or ch == "_" else "_" for ch in term_id)
    return f"s_{safe}"


class SQLSerializer:
    def __init__(self, schema: SchemaRegistry, prefer_udf: bool = False) -> None:
        self.schema = schema
        self.prefer_udf = prefer_udf  # placeholder for future UDF mode

    def _emit_soft_expr(self, ir: SoftQueryIR, term: SoftTerm) -> str:
        params = _resolve_params(term.params, ir.context)
        f = term.field

        if term.op == "soft_max":
            return f"EXP(-GREATEST(0, {f} - {params['t']}) / {float(params['tau'])})"
        if term.op == "soft_min":
            return f"EXP(-GREATEST(0, {params['t']} - {f}) / {float(params['tau'])})"
        if term.op == "exp_proximity":
            return f"EXP(-ABS({f} - {params['q']}) / {float(params['tau'])})"
        if term.op == "gaussian":
            return f"EXP(-(POWER({f} - {params['q']}, 2)) / (2*POWER({float(params['sigma'])}, 2)))"
        if term.op == "soft_boolean":
            q = "TRUE" if bool(params["q"]) else "FALSE"
            alpha = float(params.get("alpha", 0.2))
            return (
                f"(CASE WHEN {f} IS NOT NULL AND {f} = {q} THEN 1.0 ELSE {alpha} END)"
            )
        if term.op == "containment":
            # score = |A ∩ B| / |B|; A=field array, B=target
            target = params.get("target", [])
            arr = "ARRAY[" + ", ".join(_q(x) for x in target) + "]::text[]"
            return (
                f"(SELECT CASE WHEN CARDINALITY({arr}) = 0 THEN 0.0 "
                f"ELSE (SELECT COUNT(*) FROM UNNEST({arr}) t(x) WHERE x = ANY({f}))::double precision "
                f"/ CARDINALITY({arr})::double precision END)"
            )
        if term.op == "recency":
            now = float(params["now"])
            tau = float(params["tau"])
            # field holds epoch seconds
            return f"EXP(-(({now}) - {f}) / {tau})"
        if term.op == "spatial_decay":
            # Expect lat/lon columns on the entity; accept field 'latlon' as a cue
            c = params.get("center") or params.get("center_from")
            if isinstance(c, (list, tuple)) and len(c) == 2:
                c_lat, c_lon = float(c[0]), float(c[1])
            elif isinstance(c, dict) and "lat" in c and "lon" in c:
                c_lat, c_lon = float(c["lat"]), float(c["lon"])
            else:
                return "0.0"
            rho = float(params["rho"])
            lat_col = "lat"  # convention in examples
            lon_col = "lon"
            d = _haversine_expr(lat_col, lon_col, c_lat, c_lon)
            return f"EXP(-({d}) / {rho})"

        # default neutral
        return "0.0"

    def _validate(self, ir: SoftQueryIR) -> SoftQueryIR:
        # Light validation + weight normalization
        for t in ir.soft:
            if not self.schema.supports(ir.entity, t.field, t.op):
                raise ValueError(
                    f"Operator '{t.op}' not supported for {ir.entity}.{t.field}"
                )
        return ir.normalized()

    def serialize(self, ir: SoftQueryIR) -> str:
        irn = self._validate(ir)

        where_parts: list[str] = []
        for hp in irn.hard:
            where_parts.append(_emit_hard(hp, hp.field))
        where_sql = (" WHERE " + " AND ".join(where_parts)) if where_parts else ""

        score_cols: list[str] = []
        sum_expr_parts: list[str] = []
        for t in irn.soft:
            alias = _alias(t.id)
            expr = self._emit_soft_expr(irn, t)
            score_cols.append(f"    {expr} AS {alias}")
            sum_expr_parts.append(f"{t.weight} * {alias}")
        sum_expr = " + ".join(sum_expr_parts) if sum_expr_parts else "0.0"

        # Build SELECT list; include comma before soft score columns if present
        if score_cols:
            select_cols = "    *,\n" + ",\n".join(score_cols)
        else:
            select_cols = "    *"
        sql = (
            "WITH scored AS (\n"
            f"  SELECT\n{select_cols}\n"
            f"  FROM {irn.entity}{where_sql}\n"
            ")\n"
            "SELECT *,\n"
            f"       ({sum_expr}) AS global_score\n"
            "FROM scored\n"
            "ORDER BY global_score DESC\n"
            f"LIMIT {irn.k};"
        )
        return sql
