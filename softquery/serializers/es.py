from __future__ import annotations

from typing import Any

from ..ir import HardPredicate, SoftQueryIR, SoftTerm
from ..schema import SchemaRegistry


def _text_field(
    schema_registry: SchemaRegistry,
    entity: str,
    field: str,
) -> str:
    dtype = schema_registry.dtype_of(entity, field)
    if dtype == "text":
        return f"{field}.keyword"
    if dtype == "set":
        # sets typically as keyword arrays; prefer .keyword if mapped
        return f"{field}.keyword"
    return field


def _emit_filter(
    schema_registry: SchemaRegistry,
    entity: str,
    hard_predicate: HardPredicate,
) -> dict[str, Any]:
    f = _text_field(schema_registry, entity, hard_predicate.field)
    v = hard_predicate.value
    op = hard_predicate.op
    if op == "eq":
        return {"term": {f: v}}
    if op == "neq":
        return {"bool": {"must_not": {"term": {f: v}}}}
    if op == "in":
        return {"terms": {f: list(v or [])}}
    if op == "nin":
        return {"bool": {"must_not": {"terms": {f: list(v or [])}}}}
    if op in ("lt", "lte", "gt", "gte"):
        rng: dict[str, Any] = {}
        key = {"lt": "lt", "lte": "lte", "gt": "gt", "gte": "gte"}[op]
        rng[key] = v
        return {"range": {f: rng}}
    if op == "range":
        lo = (v or {}).get("gte", (v or {}).get("min"))
        hi = (v or {}).get("lte", (v or {}).get("max"))
        rng: dict[str, Any] = {}
        if lo is not None:
            rng["gte"] = lo
        if hi is not None:
            rng["lte"] = hi
        return {"range": {f: rng}}
    # default: no-op filter
    return {"match_all": {}}


class ESSerializer:
    """
    Builds an Elasticsearch query body using script_score with painless.
    Assumptions:
      - numeric: doc['price'], doc['bedrooms'] are numeric
      - boolean: doc['open_now'] boolean
      - set/list: doc['tags'] or doc['tags.keyword'] is a keyword array
      - spatial: latitude/longitude in fields 'lat' and 'lon'
    """

    def __init__(self, index_name: str, schema: SchemaRegistry) -> None:
        self.index = index_name
        self.schema = schema

    def _validate(self, ir: SoftQueryIR) -> SoftQueryIR:
        for t in ir.soft:
            if not self.schema.supports(ir.entity, t.field, t.op):
                raise ValueError(
                    f"Operator '{t.op}' not supported for {ir.entity}.{t.field}"
                )
        return ir.normalized()

    @staticmethod
    def _op_funcs(ops: list[str]) -> str:
        pieces: list[str] = []
        need = set(ops)
        if {"soft_max", "soft_min"} & need:
            pieces.append(
                "double soft_max(double x, double t, double tau){return Math.exp(-Math.max(0.0, x - t)/tau);} "
                "double soft_min(double x, double t, double tau){return Math.exp(-Math.max(0.0, t - x)/tau);} "
            )
        if "exp_proximity" in need:
            pieces.append(
                "double exp_prox(double x, double q, double tau){return Math.exp(-Math.abs(x - q)/tau);} "
            )
        if "gaussian" in need:
            pieces.append(
                "double gaussian(double x, double q, double s){double d=x-q;return Math.exp(-(d*d)/(2.0*s*s));} "
            )
        if "spatial_decay" in need:
            pieces.append(
                "double haversine(double lat1,double lon1,double lat2,double lon2){"
                "double R=6371.0088;"
                "double dLat=Math.toRadians(lat2-lat1);"
                "double dLon=Math.toRadians(lon2-lon1);"
                "double a=Math.sin(dLat/2.0)*Math.sin(dLat/2.0)+"
                "Math.cos(Math.toRadians(lat1))*Math.cos(Math.toRadians(lat2))*Math.sin(dLon/2.0)*Math.sin(dLon/2.0);"
                "return R*2.0*Math.atan2(Math.sqrt(a),Math.sqrt(1.0-a));}"
            )
        if "containment" in need:
            pieces.append(
                "double containment(def tags, def target){"
                "if (target==null || target.length==0) return 0.0;"
                "if (tags==null) return 0.0;"
                "int cnt=0; for (t in target){ if (tags.contains(t)) cnt++; }"
                "return ((double)cnt)/((double)target.length);}"
            )
        if "soft_boolean" in need:
            pieces.append(
                "double soft_boolean(boolean x, boolean q, double a){return x==q?1.0:a;} "
            )
        return " ".join(pieces)

    def _doc_get(self, entity: str, field: str) -> str:
        dtype = self.schema.dtype_of(entity, field)
        if dtype in ("numeric", "boolean", "temporal"):
            return f"(doc.containsKey('{field}') ? doc['{field}'].value : null)"
        if dtype == "text":
            k = f"{field}.keyword"
            return f"(doc.containsKey('{k}') ? doc['{k}'].value : (doc.containsKey('{field}') ? doc['{field}'].value : null))"
        if dtype == "set":
            k = f"{field}.keyword"
            return f"(doc.containsKey('{k}') ? doc['{k}'] : (doc.containsKey('{field}') ? doc['{field}'] : null))"
        if dtype == "spatial":
            # composed from lat/lon, so handled per-term
            return "null"
        return f"(doc.containsKey('{field}') ? doc['{field}'].value : null)"

    def _emit_term(
        self,
        ir: SoftQueryIR,
        t: SoftTerm,
        params: dict[str, Any],
        lines: list[str],
    ) -> None:
        f = t.field
        op = t.op
        sid = f"s_{t.id}"
        g = lambda name: params[name]  # noqa: E731

        if op == "soft_max":
            pn_t, pn_tau = f"{t.id}_t", f"{t.id}_tau"
            params[pn_t] = float(t.params["t"])
            params[pn_tau] = float(t.params["tau"])
            x = self._doc_get(ir.entity, f)
            lines.append(
                f"double {sid} = {x} == null ? 0.0 : soft_max(((Number){x}).doubleValue(), params.{pn_t}, params.{pn_tau});"
            )
        elif op == "soft_min":
            pn_t, pn_tau = f"{t.id}_t", f"{t.id}_tau"
            params[pn_t] = float(t.params["t"])
            params[pn_tau] = float(t.params["tau"])
            x = self._doc_get(ir.entity, f)
            lines.append(
                f"double {sid} = {x} == null ? 0.0 : soft_min(((Number){x}).doubleValue(), params.{pn_t}, params.{pn_tau});"
            )
        elif op == "exp_proximity":
            pn_q, pn_tau = f"{t.id}_q", f"{t.id}_tau"
            params[pn_q] = float(t.params["q"])
            params[pn_tau] = float(t.params["tau"])
            x = self._doc_get(ir.entity, f)
            lines.append(
                f"double {sid} = {x} == null ? 0.0 : exp_prox(((Number){x}).doubleValue(), params.{pn_q}, params.{pn_tau});"
            )
        elif op == "gaussian":
            pn_q, pn_s = f"{t.id}_q", f"{t.id}_sigma"
            params[pn_q] = float(t.params["q"])
            params[pn_s] = float(t.params["sigma"])
            x = self._doc_get(ir.entity, f)
            lines.append(
                f"double {sid} = {x} == null ? 0.0 : gaussian(((Number){x}).doubleValue(), params.{pn_q}, params.{pn_s});"
            )
        elif op == "recency":
            pn_now, pn_tau = f"{t.id}_now", f"{t.id}_tau"
            params[pn_now] = float(t.params["now"])
            params[pn_tau] = float(t.params["tau"])
            x = self._doc_get(ir.entity, f)
            # x holds epoch seconds; higher recency -> higher score
            lines.append(
                f"double {sid} = {x} == null ? 0.0 : Math.exp(-((params.{pn_now}) - ((Number){x}).doubleValue())/params.{pn_tau});"
            )
        elif op == "spatial_decay":
            center = t.params.get("center") or t.params.get("center_from")
            if isinstance(center, str) and center.startswith("context."):
                # leave as param to be resolved by serialize()
                pass
            pn_lat, pn_lon, pn_rho = f"{t.id}_lat", f"{t.id}_lon", f"{t.id}_rho"
            # Do not override values resolved earlier in serialize()
            params.setdefault(pn_lat, 0.0)
            params.setdefault(pn_lon, 0.0)
            params[pn_rho] = float(t.params["rho"])
            lines.append(
                f"double {sid} = (doc.containsKey('lat') && doc.containsKey('lon')) ? "
                f"Math.exp(-haversine(doc['lat'].value, doc['lon'].value, params.{pn_lat}, params.{pn_lon})/params.{pn_rho}) : 0.0;"
            )
        elif op == "containment":
            pn_tgt = f"{t.id}_target"
            params[pn_tgt] = list(t.params.get("target", []))
            arr = self._doc_get(ir.entity, f)
            lines.append(f"double {sid} = containment({arr}, params.{pn_tgt});")
        elif op == "soft_boolean":
            pn_q, pn_a = f"{t.id}_q", f"{t.id}_alpha"
            params[pn_q] = bool(t.params["q"])
            params[pn_a] = float(t.params.get("alpha", 0.2))
            x = self._doc_get(ir.entity, f)
            # treat missing as false -> alpha penalty
            lines.append(
                f"double {sid} = soft_boolean({x} == null ? false : (boolean){x}, params.{pn_q}, params.{pn_a});"
            )
        else:
            lines.append(f"double {sid} = 0.0;")

        # weight contribution
        params[f"{t.id}_w"] = float(t.weight)
        lines.append(f"double w_{t.id} = params.{t.id}_w;")

    def serialize(self, ir: SoftQueryIR) -> dict[str, Any]:
        irn = self._validate(ir)

        # Build filters
        filters: list[dict[str, Any]] = []
        for hp in irn.hard:
            filters.append(_emit_filter(self.schema, irn.entity, hp))

        # Build script
        used_ops = [t.op for t in irn.soft]
        func_src = self._op_funcs(used_ops)
        lines: list[str] = []
        params: dict[str, Any] = {}

        # Resolve any context references needed before emission (e.g., spatial center)
        ctx = irn.context or {}
        for t in irn.soft:
            if t.op == "spatial_decay":
                center = t.params.get("center") or t.params.get("center_from")
                if isinstance(center, str) and center.startswith("context."):
                    # resolve path context.user_geo -> (lat, lon)
                    cur: Any = ctx
                    for key in center.split(".")[1:]:
                        if isinstance(cur, dict) and key in cur:
                            cur = cur[key]
                        else:
                            cur = None
                            break
                    center = cur
                if isinstance(center, (list, tuple)) and len(center) == 2:
                    params[f"{t.id}_lat"] = float(center[0])
                    params[f"{t.id}_lon"] = float(center[1])
                elif isinstance(center, dict) and "lat" in center and "lon" in center:
                    params[f"{t.id}_lat"] = float(center["lat"])
                    params[f"{t.id}_lon"] = float(center["lon"])
                else:
                    params[f"{t.id}_lat"] = 0.0
                    params[f"{t.id}_lon"] = 0.0

        for t in irn.soft:
            self._emit_term(irn, t, params, lines)

        sum_expr = (
            " + ".join([f"w_{t.id} * s_{t.id}" for t in irn.soft])
            if irn.soft
            else "0.0"
        )
        script_source = f"{func_src} " + "\n".join(lines) + f"\nreturn {sum_expr};"

        body: dict[str, Any] = {
            "size": irn.k,
            "query": {
                "bool": {
                    "filter": [f for f in filters if f != {"match_all": {}}],
                    "must": [
                        {
                            "script_score": {
                                "query": {"match_all": {}},
                                "script": {"params": params, "source": script_source},
                            }
                        }
                    ],
                }
            },
        }
        return body
