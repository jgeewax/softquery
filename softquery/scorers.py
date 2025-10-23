from __future__ import annotations

import math
from dataclasses import dataclass
from typing import Iterable


def _clamp01(x: float) -> float:
    return 0.0 if x < 0.0 else 1.0 if x > 1.0 else x


def _as_latlon(value: object) -> tuple[float, float] | None:
    # Accept (lat, lon), [lat, lon], or mapping with keys {"lat","lon"}
    if isinstance(value, (tuple, list)) and len(value) == 2:
        lat, lon = float(value[0]), float(value[1])
        return lat, lon
    if isinstance(value, dict) and "lat" in value and "lon" in value:
        return float(value["lat"]), float(value["lon"])
    return None


@dataclass(slots=True)
class ScorerLibrary:
    """
    Pure, normalized [0,1] scorers. Higher is always better relative to preference.
    """

    # ---------- Numeric (directional) ----------
    @staticmethod
    def soft_max(x: float, t: float, tau: float) -> float:
        return math.exp(-max(0.0, x - t) / float(tau))

    @staticmethod
    def soft_min(x: float, t: float, tau: float) -> float:
        return math.exp(-max(0.0, t - x) / float(tau))

    @staticmethod
    def saturating_more(x: float, k: float) -> float:
        return 1.0 - math.exp(-x / float(k))

    @staticmethod
    def saturating_less(x: float, k: float) -> float:
        return math.exp(-x / float(k))

    # ---------- Numeric (symmetric proximity) ----------
    @staticmethod
    def exp_proximity(x: float, q: float, tau: float) -> float:
        return math.exp(-abs(x - q) / float(tau))

    @staticmethod
    def gaussian(x: float, q: float, sigma: float) -> float:
        d = x - q
        return math.exp(-(d * d) / (2.0 * sigma * sigma))

    # ---------- Temporal ----------
    @staticmethod
    def recency(timestamp_sec: float, now_sec: float, tau: float) -> float:
        return math.exp(-(now_sec - timestamp_sec) / float(tau))

    # ---------- Spatial ----------
    @staticmethod
    def haversine_km(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
        R = 6371.0088
        dlat = math.radians(lat2 - lat1)
        dlon = math.radians(lon2 - lon1)
        a = (math.sin(dlat / 2.0) ** 2) + math.cos(math.radians(lat1)) * math.cos(
            math.radians(lat2)
        ) * (math.sin(dlon / 2.0) ** 2)
        c = 2.0 * math.atan2(math.sqrt(a), math.sqrt(1.0 - a))
        return R * c

    @classmethod
    def spatial_decay(
        cls,
        point: list[float] | dict[str, float],
        center: list[float] | dict[str, float],
        rho_km: float,
    ) -> float:
        p = _as_latlon(point)
        c = _as_latlon(center)
        if p is None or c is None:
            return 0.0
        d = cls.haversine_km(p[0], p[1], c[0], c[1])
        return math.exp(-d / float(rho_km))

    # ---------- Sets and booleans ----------
    @staticmethod
    def jaccard(a: Iterable[object], b: Iterable[object]) -> float:
        A, B = set(a or []), set(b or [])
        u = len(A | B)
        return 0.0 if u == 0 else len(A & B) / float(u)

    @staticmethod
    def containment(a: Iterable[object], b: Iterable[object]) -> float:
        B = list(b or [])
        if not B:
            return 0.0
        A = set(a or [])
        cnt = sum(1 for x in B if x in A)
        return cnt / float(len(B))

    @staticmethod
    def soft_boolean(x: bool | None, q: bool, alpha: float = 0.2) -> float:
        if x is None:
            return float(alpha)
        return 1.0 if bool(x) == bool(q) else float(alpha)
