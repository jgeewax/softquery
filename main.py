from __future__ import annotations

import json
import os
import time
from typing import Any, Dict, List

from softquery import (
    ESSerializer,
    HeuristicNLParser,
    LLMAssistedParser,
    SQLSerializer,
    SchemaRegistry,
    SoftQueryIR,
    evaluate_batch,
)


def _pretty(obj: Any) -> str:
    return json.dumps(obj, indent=2, ensure_ascii=False)


def demo_input() -> tuple[str, Dict[str, Any]]:
    text = "i want to find an apartment near me, 3k rent limit, at least 2 br"
    context = {
        "user_geo": (1.29027, 103.851959),  # Singapore downtown
        "now": time.time(),  # epoch seconds for temporal scorers
    }
    return text, context


def build_ir(text: str, context: Dict[str, Any], schema: SchemaRegistry) -> SoftQueryIR:
    use_llm = os.getenv("SOFTQUERY_USE_LLM", "").lower() in {"1", "true", "yes"}
    if use_llm:
        try:
            return LLMAssistedParser(schema).parse(text, context)
        except Exception:
            # graceful fallback
            return HeuristicNLParser(schema).parse(text, context)
    return HeuristicNLParser(schema).parse(text, context)


def example_records() -> List[Dict[str, Any]]:
    # Minimal synthetic sample for ranking/evaluation
    return [
        {
            "id": "apt_01",
            "address": "Near CBD",
            "price": 2900,
            "bedrooms": 2,
            "lat": 1.283,  # slightly south-west
            "lon": 103.851,
        },
        {
            "id": "apt_02",
            "address": "City fringe",
            "price": 3200,
            "bedrooms": 3,
            "lat": 1.313,
            "lon": 103.82,
        },
        {
            "id": "apt_03",
            "address": "Farther out",
            "price": 2500,
            "bedrooms": 1,
            "lat": 1.36,
            "lon": 103.94,
        },
    ]


def run_demo() -> None:
    schema = SchemaRegistry.default()
    text, context = demo_input()

    ir = build_ir(text, context, schema)
    ir_norm = ir.normalized()

    print("\n=== Input ===")
    print(text)

    print("\n=== SoftQuery IR ===")
    print(_pretty(ir_norm.model_dump()))

    # Serializations
    sql_query = SQLSerializer(schema).serialize(ir_norm)
    es_query = ESSerializer(index_name=ir_norm.entity, schema=schema).serialize(ir_norm)

    print("\n=== SQL Plan (PostgreSQL expression mode) ===")
    print(sql_query)

    print("\n=== Elasticsearch script_score Body ===")
    print(_pretty(es_query))

    # Local evaluator parity check
    print("\n=== Local Evaluation (top-k) ===")
    ranked = evaluate_batch(ir_norm, example_records())
    for i, rec in enumerate(ranked, 1):
        meta = rec.get("_softquery", {})
        print(
            f"{i:2d}. {rec['id']:7s} | score={meta.get('score', 0.0):.4f} | "
            f"price={rec.get('price')} | br={rec.get('bedrooms')} | addr={rec.get('address')}"
        )

    print("\nDone.")


def main() -> None:
    run_demo()


if __name__ == "__main__":
    main()
