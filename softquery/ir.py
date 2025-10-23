from __future__ import annotations

from typing import Any, Literal

from pydantic import BaseModel, Field, field_validator


class HardPredicate(BaseModel):
    field: str
    op: Literal["eq", "neq", "in", "nin", "lt", "lte", "gt", "gte", "range"]
    value: Any


class SoftTerm(BaseModel):
    id: str
    field: str
    op: Literal[
        "soft_max",
        "soft_min",
        "exp_proximity",
        "gaussian",
        "saturating_more",
        "saturating_less",
        "recency",
        "spatial_decay",
        "jaccard",
        "containment",
        "soft_boolean",
    ]
    params: dict[str, Any] = Field(default_factory=dict)
    weight: float = 0.0

    @field_validator("weight")
    @classmethod
    def non_negative_weight(cls, v: float) -> float:
        if v < 0:
            raise ValueError("weight must be non-negative")
        return float(v)


class Aggregation(BaseModel):
    type: Literal["weighted_sum"] = "weighted_sum"


class SoftQueryIR(BaseModel):
    entity: str
    k: int = 20
    context: dict[str, Any] = Field(default_factory=dict)
    hard: list[HardPredicate] = Field(default_factory=list)
    soft: list[SoftTerm] = Field(default_factory=list)
    aggregation: Aggregation = Field(default_factory=Aggregation)

    @field_validator("k")
    @classmethod
    def check_k(cls, v: int) -> int:
        if v < 1 or v > 1000:
            raise ValueError("k must be between 1 and 1000")
        return v

    def normalized(self) -> "SoftQueryIR":
        if not self.soft:
            return self
        total = sum(t.weight for t in self.soft)
        if total <= 0:
            w = 1.0 / len(self.soft)
            soft_terms = [t.model_copy(update={"weight": w}) for t in self.soft]
        else:
            soft_terms = [
                t.model_copy(update={"weight": t.weight / total}) for t in self.soft
            ]
        return self.model_copy(update={"soft": soft_terms})

    def weights(self) -> dict[str, float]:
        return {t.id: t.weight for t in self.soft}


__all__ = [
    "HardPredicate",
    "SoftTerm",
    "Aggregation",
    "SoftQueryIR",
]
