from __future__ import annotations

import json
from dataclasses import dataclass, field
from typing import Any

from pydantic import BaseModel

from .ir import Aggregation, HardPredicate, SoftQueryIR, SoftTerm
from .schema import SchemaRegistry


class LLMParsedIR(BaseModel):
    entity: str
    hard: list[dict] = []
    soft: list[dict] = []
    k: int | None = None


def _schema_description(schema: SchemaRegistry) -> str:
    """Build a human-readable schema summary for the LLM prompt."""
    parts: list[str] = []
    for entity, fields in schema.entities.items():
        field_lines: list[str] = []
        for name, fd in fields.items():
            ops = ", ".join(sorted(fd.ops)) if fd.ops else "(no scorers)"
            field_lines.append(f"    {name}: {fd.dtype} — ops: {ops}")
        parts.append(f"  {entity}:\n" + "\n".join(field_lines))
    return "\n".join(parts)


_SYSTEM_PROMPT = """\
You are a query-understanding component for SoftQuery, a system that converts \
natural language queries into a structured intermediate representation (IR) \
combining hard predicates (must-pass filters) and soft scoring terms \
(preferences that influence ranking).

Given a user's natural language query and a schema describing the available \
entities, fields, data types, and supported scoring operators, produce a \
JSON object with these keys:

- "entity": one of the entity names from the schema
- "hard": a list of hard predicates, each with {{"field", "op", "value"}}
    Valid ops: eq, neq, in, nin, lt, lte, gt, gte, range
    Use hard predicates for absolute requirements the user insists on.
- "soft": a list of soft scoring terms, each with \
{{"id", "field", "op", "params", "weight"}}
    The "op" must be one of the supported ops for that field in the schema.
    Choose operators that best match the user's intent for each field:
    - Directional upper bounds (e.g., price limits) → soft_max(t, tau)
    - Directional lower bounds (e.g., minimum bedrooms) → soft_min(t, tau)
    - Proximity to a target value (e.g., "around age 30") → exp_proximity(q, tau) or gaussian(q, sigma)
    - Geographic closeness → spatial_decay(center_from, rho)
    - Time recency → recency(now_from, tau)
    - Set overlap → containment(target) or jaccard(target)
    - Boolean preference → soft_boolean(q, alpha)
    Assign each soft term a weight reflecting its relative importance in the \
query. Weights will be normalized to sum to 1.
- "k": optional integer for how many results to return (default 20)

Guidelines:
- Only use fields and operators that exist in the schema below.
- Distinguish between hard requirements ("must", "only", "has to be") and \
soft preferences ("prefer", "ideally", "would be nice", "around", limits).
- When the user expresses a limit or threshold without absolute language, \
prefer a soft term over a hard predicate.
- Set reasonable params (e.g., tau for decay sharpness) based on the \
scale of the field values.
- If user context is provided (e.g., user_geo coordinates, current time), \
reference it in params using "context.key" notation (e.g., \
"center_from": "context.user_geo").

Schema:
{schema}
"""


@dataclass(slots=True)
class NLParser:
    """LLM-based natural language parser that converts utterances to SoftQueryIR."""

    schema: SchemaRegistry
    model: str = "openai:gpt-4o-mini"

    def parse(self, text: str, context: dict[str, Any] | None = None) -> SoftQueryIR:
        """Parse natural language into a SoftQueryIR using an LLM."""
        from pydantic_ai import Agent

        schema_desc = _schema_description(self.schema)
        sys_prompt = _SYSTEM_PROMPT.format(schema=schema_desc)

        if context:
            user_msg = f"Query: {text}\nContext: {json.dumps(context, default=str)}"
        else:
            user_msg = f"Query: {text}"

        agent = Agent(
            self.model,
            system_prompt=sys_prompt,
            result_type=LLMParsedIR,
        )
        result = agent.run_sync(user_msg)
        parsed = result.data

        ir = SoftQueryIR(
            entity=parsed.entity,
            k=parsed.k or 20,
            context=dict(context or {}),
            hard=[HardPredicate(**h) for h in parsed.hard],
            soft=[SoftTerm(**s) for s in parsed.soft],
            aggregation=Aggregation(),
        )
        return ir.normalized()
