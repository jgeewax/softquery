from __future__ import annotations

import os
import re
from dataclasses import dataclass
from typing import Any

from pydantic import BaseModel

from .ir import HardPredicate, SoftQueryIR, SoftTerm, Aggregation
from .schema import SchemaRegistry

# ----------------------------
# Heuristic, deterministic NL → IR
# ----------------------------

_NUM_RE = re.compile(r"(?P<num>\d+(?:\.\d+)?)\s*(?P<suf>[kKmM])?")
_BED_RE = re.compile(r"(?:at\s+least\s+)?(?P<bed>\d+)\s*(?:br|bed|bedroom)s?")
_AGE_AROUND_RE = re.compile(r"(?:around|about|~)\s*(?P<age>\d{2})\b")
_IN_CITY_RE = re.compile(r"\bin\s+([A-Z][A-Za-z\s]+)\b")


def _parse_number(token: str) -> float:
    m = _NUM_RE.search(token)
    if not m:
        return float("nan")
    x = float(m.group("num"))
    suf = m.group("suf")
    if suf:
        if suf.lower() == "k":
            x *= 1_000.0
        elif suf.lower() == "m":
            x *= 1_000_000.0
    return x


@dataclass(slots=True)
class HeuristicNLParser:
    schema: SchemaRegistry

    def parse(self, text: str, context: dict[str, Any] | None = None) -> SoftQueryIR:
        t = text.lower()
        ctx: dict[str, Any] = dict(context or {})
        # Domain detection
        if "apartment" in t or "rent" in t or "bedroom" in t or "br" in t:
            return self._apartments(t, ctx)
        if "friend" in t or "friends" in t:
            return self._friends(t, ctx)
        if "restaurant" in t or "restaurants" in t or "open now" in t:
            return self._restaurants(t, ctx)
        # Fallback to apartments as a sensible default for the prototype
        return self._apartments(t, ctx)

    # ---- Domain builders ----
    def _apartments(self, t: str, ctx: dict[str, Any]) -> SoftQueryIR:
        entity = "apartments"
        hard: list[HardPredicate] = []
        soft: list[SoftTerm] = []
        k = 20

        # near me → spatial decay
        if "near me" in t or "nearby" in t or "close to me" in t:
            soft.append(
                SoftTerm(
                    id="s_dist",
                    field="latlon",
                    op="spatial_decay",
                    params={"center_from": "context.user_geo", "rho": 5.0},
                    weight=0.40,
                )
            )

        # price limit: "under/limit N", "N budget", "3k rent"
        budget = None
        if "limit" in t or "under" in t or "budget" in t or "rent" in t:
            m = _NUM_RE.search(t)
            if m:
                budget = _parse_number(m.group(0))
        if budget:
            tau = max(1.0, 0.05 * budget)  # table default: tau = 0.05 * N
            soft.append(
                SoftTerm(
                    id="s_price",
                    field="price",
                    op="soft_max",
                    params={"t": float(budget), "tau": float(tau)},
                    weight=0.35,
                )
            )

        # bedrooms: "at least 2 br"
        bed = None
        mb = _BED_RE.search(t)
        if mb:
            bed = int(mb.group("bed"))
        if bed:
            soft.append(
                SoftTerm(
                    id="s_bed",
                    field="bedrooms",
                    op="soft_min",
                    params={"t": bed, "tau": 1.0},
                    weight=0.25,
                )
            )

        return SoftQueryIR(
            entity=entity,
            k=k,
            context=ctx,
            hard=hard,
            soft=soft,
            aggregation=Aggregation(),
        )

    def _friends(self, t: str, ctx: dict[str, Any]) -> SoftQueryIR:
        entity = "friends"
        hard: list[HardPredicate] = []
        soft: list[SoftTerm] = []
        k = 10

        # city
        mcity = _IN_CITY_RE.search(t)
        if mcity:
            hard.append(
                HardPredicate(field="city", op="eq", value=mcity.group(1).strip())
            )

        # around 30
        mage = _AGE_AROUND_RE.search(t)
        if mage:
            q = float(mage.group("age"))
            soft.append(
                SoftTerm(
                    id="s_age",
                    field="age",
                    op="exp_proximity",
                    params={"q": q, "tau": 5.0},
                    weight=0.5,
                )
            )

        # hiking preference
        if "hiking" in t or "hike" in t:
            soft.append(
                SoftTerm(
                    id="s_hike",
                    field="hobbies",
                    op="containment",
                    params={"target": ["hiking"]},
                    weight=0.5,
                )
            )

        return SoftQueryIR(
            entity=entity,
            k=k,
            context=ctx,
            hard=hard,
            soft=soft,
            aggregation=Aggregation(),
        )

    def _restaurants(self, t: str, ctx: dict[str, Any]) -> SoftQueryIR:
        entity = "restaurants"
        hard: list[HardPredicate] = []
        soft: list[SoftTerm] = []
        k = 10

        # open now
        if "open now" in t:
            hard.append(HardPredicate(field="open_now", op="eq", value=True))

        # neighborhood
        mnb = _IN_CITY_RE.search(t)
        if mnb:
            hard.append(
                HardPredicate(field="neighborhood", op="eq", value=mnb.group(1).strip())
            )

        # prefer spicy
        if "spicy" in t:
            soft.append(
                SoftTerm(
                    id="s_spicy",
                    field="tags",
                    op="containment",
                    params={"target": ["spicy"]},
                    weight=0.6,
                )
            )

        # outdoor seating
        if "outdoor" in t:
            soft.append(
                SoftTerm(
                    id="s_outdoor",
                    field="outdoor_seating",
                    op="soft_boolean",
                    params={"q": True, "alpha": 0.2},
                    weight=0.4,
                )
            )

        return SoftQueryIR(
            entity=entity,
            k=k,
            context=ctx,
            hard=hard,
            soft=soft,
            aggregation=Aggregation(),
        )


# ----------------------------
# Optional LLM-assisted parser (pydantic-ai)
# ----------------------------


class LLMParsedIR(BaseModel):
    entity: str
    # minimal surface; we will post-process to SoftQueryIR using our types
    hard: list[dict] = []
    soft: list[dict] = []
    k: int | None = None


@dataclass(slots=True)
class LLMAssistedParser:
    schema: SchemaRegistry
    # model name can be OPENAI or other per pydantic-ai; users set env accordingly
    model: str = "openai:gpt-4o-mini"

    def parse(self, text: str, context: dict[str, Any] | None = None) -> SoftQueryIR:
        """
        Tries LLM parse; on failure, falls back to heuristics.
        Expect API keys via environment variables supported by pydantic-ai.
        """
        try:
            from pydantic_ai import Agent, Tool
        except Exception:
            # Fallback to heuristics if pydantic_ai not available at runtime
            return HeuristicNLParser(self.schema).parse(text, context)

        sys_prompt = (
            "Extract a SoftQuery with an entity among {apartments,friends,restaurants}. "
            "Return minimal JSON with keys: entity, hard (list of {field, op, value}), "
            "soft (list of {id, field, op, params, weight}), and optional k. "
            "Operator choices and defaults follow: "
            "under N -> soft_max(field; t=N, tau=0.05*N), at least N -> soft_min(field; t=N, tau=1), "
            "around N -> exp_proximity(field; q=N, tau=0.1*N), near me -> spatial_decay(latlon; center_from=context.user_geo, rho=5.0)."
        )
        agent = Agent(self.model, system_prompt=sys_prompt)
        res = agent.run_sync(text)

        # Prefer structured data from the result when available
        data_obj = getattr(res, "data", None)

        # Expect dict; else attempt JSON decode from string form
        if not isinstance(data_obj, dict):
            import json

            try:
                data_obj = json.loads(str(res))
            except Exception:
                # Fallback to deterministic heuristic parser on any failure
                return HeuristicNLParser(self.schema).parse(text, context)

        parsed: dict = data_obj  # type: ignore[assignment]

        # Coerce to our IR safely
        lir = LLMParsedIR.model_validate(parsed)
        ir = SoftQueryIR(
            entity=lir.entity,
            k=lir.k or 20,
            context=dict(context or {}),
            hard=[HardPredicate(**h) for h in lir.hard],
            soft=[SoftTerm(**s) for s in lir.soft],
            aggregation=Aggregation(),
        )
        return ir.normalized()
