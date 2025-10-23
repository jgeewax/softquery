# SoftQuery Prototype Architecture

Purpose: Define a concrete, backend-agnostic design you can implement next in Python that turns a single conversational line into a SoftQuery, supports multiple serializers (SQL, Elasticsearch), and provides a library of calibrated decay functions (directional and symmetric) for ranking.

Key single-turn example we will drive end to end:

- Input: i want to find an apartment near me, 3k rent limit, at least 2 br
- Output: A SoftQuery IR with hard predicates and soft scorers, then serializations for SQL and Elasticsearch.

---

## 1. System overview

The prototype is a pipeline of well-isolated components:

- Schema registry: declares fields, data types, and available scorer families per field
- NL parser: extracts attributes, values, must vs should cues, and emphasis weights from text
- IR builder: constructs a canonical, backend-neutral SoftQuery IR
- Scorer library: typed, normalized [0,1] scorers including soft_max, soft_min, Gaussian/exp proximity, temporal recency, spatial distance, set similarity
- Weighting: maps linguistic emphasis to numeric weights and normalizes
- Serializers: adapt the IR to execution backends (PostgreSQL/pgvector, Elasticsearch) without changing semantics
- Executor: runs hard predicates, computes soft scores, and aggregates a global score for ranking
- Explainer + relaxation: surfaces per-signal contributions; proposes principled relaxations if the hard pass set is empty

Mermaid architecture:

```mermaid
flowchart TD
  U[User utterance] --> P[NL parser]
  P --> IR[SoftQuery IR]
  SR[Schema registry] --> P
  SR --> IR
  IR --> SL[Scorer library]
  IR --> W[Weighting]
  IR --> S1[SQL serializer]
  IR --> S2[ES serializer]
  S1 --> DB[SQL db]
  S2 --> ES[Elasticsearch]
  DB --> X[Results + explanation]
  ES --> X
```

Non-goals for the prototype: learning-to-rank, joins beyond a single logical entity, and persistent state across turns. You can extend the same IR later to multi-turn.

---

## 2. Data types and operator families

Each field declares its type and which scorer families are valid. All soft scorers output a normalized value in [0,1] where higher is better with respect to the stated preference.

- Numeric: soft_min, soft_max, gaussian, exponential, absolute, ratio, range
- Boolean: soft boolean with mismatch penalty alpha
- Categorical/text labels: exact, ontology distance, label embedding cosine
- Set/list: Jaccard, containment, semantic set similarity
- Temporal: recency decay, proximity to target date
- Spatial: haversine distance decay

Operator shapes (directional examples):

- soft_max(x; t, tau) = exp(-max(0, x - t)/tau) less is better, saturates at t
- soft_min(x; t, tau) = exp(-max(0, t - x)/tau) more is better, saturates at t
- saturating_more(x; k) = 1 - exp(-x/k)
- saturating_less(x; k) = exp(-x/k)

Symmetric proximity:

- f_exp(x; q, tau) = exp(-abs(x - q)/tau)
- f_gauss(x; q, sigma) = exp(-((x-q)^2)/(2\*sigma^2))

Temporal and spatial:

- recency(t; now, tau) = exp(-(now - t)/tau)
- spatial_decay(latlon; center, rho) = exp(-haversine_km/ rho)

Bedroom directionality rule of thumb:

- Phrase "at least 2 br" uses soft_min(bedrooms; t=2, tau_b), i.e., flat line after threshold: do not penalize 3 vs 2

---

## 3. Intermediate Representation (IR)

The IR is a compact, backend-agnostic object that separates filtering from scoring and supports weighted aggregation.

JSON shape:

```json
{
  "entity": "apartments",
  "k": 20,
  "context": {
    "user_geo": [1.29027, 103.851959],
    "now": "2025-10-21T11:00:00Z"
  },
  "hard": [{ "field": "city", "op": "in", "value": ["Singapore"] }],
  "soft": [
    {
      "id": "s_price",
      "field": "price",
      "op": "soft_max",
      "params": { "t": 3000, "tau": 200 },
      "weight": 0.35
    },
    {
      "id": "s_bed",
      "field": "bedrooms",
      "op": "soft_min",
      "params": { "t": 2, "tau": 1 },
      "weight": 0.25
    },
    {
      "id": "s_dist",
      "field": "latlon",
      "op": "spatial_decay",
      "params": { "center_from": "context.user_geo", "rho": 5.0 },
      "weight": 0.4
    }
  ],
  "aggregation": { "type": "weighted_sum" }
}
```

Conventions:

- All soft scores are in [0,1]; the aggregator is monotone (start with weighted_sum)
- The field type determines valid ops; serializers will validate availability
- Params can reference context (e.g., context.user_geo)

Table-driven alternative (for extensibility):

```json
{
  "weights": { "s_price": 0.35, "s_bed": 0.25, "s_dist": 0.4 },
  "terms": [
    {
      "id": "s_price",
      "type": "numeric.soft_max",
      "field": "price",
      "params": { "t": 3000, "tau": 200 }
    },
    {
      "id": "s_bed",
      "type": "numeric.soft_min",
      "field": "bedrooms",
      "params": { "t": 2, "tau": 1 }
    },
    {
      "id": "s_dist",
      "type": "spatial.decay",
      "field": "latlon",
      "params": { "center_from": "context.user_geo", "rho": 5.0 }
    }
  ]
}
```

---

## 4. Component design and Python interfaces

The following skeletons show class boundaries for a clean implementation:

```python
from dataclasses import dataclass
from typing import Any, Callable, Dict, List, Optional, Protocol, Tuple

class Serializer(Protocol):
    def serialize(self, ir: "SoftQueryIR") -> Any: ...

@dataclass
class HardPredicate:
    field: str
    op: str
    value: Any

@dataclass
class SoftTerm:
    id: str
    field: str
    op: str
    params: Dict[str, Any]
    weight: float

@dataclass
class SoftQueryIR:
    entity: str
    k: int
    context: Dict[str, Any]
    hard: List[HardPredicate]
    soft: List[SoftTerm]
    aggregation: Dict[str, Any]

class ScorerLibrary:
    def numeric_soft_max(self, x, t, tau): ...
    def numeric_soft_min(self, x, t, tau): ...
    def gaussian(self, x, q, sigma): ...
    def exp_prox(self, x, q, tau): ...
    def recency(self, t, now, tau): ...
    def haversine_decay(self, latlon, center, rho): ...
    def set_jaccard(self, A, B): ...
    def set_containment(self, A, B): ...

class SQLSerializer:
    def __init__(self, schema_registry): self.schema = schema_registry
    def serialize(self, ir: SoftQueryIR) -> str: ...

class ESSerializer:
    def __init__(self, index_name: str): self.index = index_name
    def serialize(self, ir: SoftQueryIR) -> dict: ...

class NLParser:
    def __init__(self, schema_registry): self.schema = schema_registry
    def parse(self, text: str, context: Dict[str, Any]) -> SoftQueryIR: ...
```

Implementation guidance:

- Keep scorer math in Python for parity checks across backends
- Serializers must map each SoftTerm to an equivalent computed expression, clamped to [0,1]
- Add serialize_term(term) helpers in each serializer to avoid duplication

---

## 5. Scorer library details

Numeric (directional thresholds):

```python
import math

def soft_max(x: float, t: float, tau: float) -> float:
    return math.exp(-max(0.0, x - t) / float(tau))

def soft_min(x: float, t: float, tau: float) -> float:
    return math.exp(-max(0.0, t - x) / float(tau))

def saturating_more(x: float, k: float) -> float:
    return 1.0 - math.exp(-x / float(k))

def saturating_less(x: float, k: float) -> float:
    return math.exp(-x / float(k))

def exp_proximity(x: float, q: float, tau: float) -> float:
    return math.exp(-abs(x - q) / float(tau))
```

Temporal and spatial:

```python
def recency(timestamp_sec: float, now_sec: float, tau: float) -> float:
    return math.exp(-(now_sec - timestamp_sec) / float(tau))

def haversine_km(lat1, lon1, lat2, lon2):
    R = 6371.0088
    dlat = math.radians(lat2 - lat1)
    dlon = math.radians(lon2 - lon1)
    a = (math.sin(dlat/2)**2 +
         math.cos(math.radians(lat1))*math.cos(math.radians(lat2))*math.sin(dlon/2)**2)
    c = 2 * math.atan2(math.sqrt(a), math.sqrt(1-a))
    return R * c

def spatial_decay(point, center, rho_km: float) -> float:
    d = haversine_km(point.lat, point.lon, center.lat, center.lon)
    return math.exp(-d / float(rho_km))
```

Sets and booleans:

```python
def jaccard(A: list, B: list) -> float:
    a, b = set(A), set(B)
    u = len(a | b)
    return 0.0 if u == 0 else len(a & b) / u

def containment(A: list, B: list) -> float:
    b = set(B)
    return 0.0 if len(b) == 0 else len(set(A) & b) / float(len(b))

def soft_boolean(x: bool, q: bool, alpha: float = 0.2) -> float:
    return 1.0 if x == q else alpha
```

Directionality guidelines:

- Use soft_min for minimum-like phrases (at least 2 br)
- Use soft_max for budget or maxima (under 3000)
- Use symmetric proximity only when the user names a target like around 30 min

---

## 6. Serializers

6.1 SQL (PostgreSQL + optional pgvector)

Strategy:

- Render hard predicates into WHERE
- Render each SoftTerm into a computed column s_id in a WITH or subquery
- Aggregate with a weighted sum in ORDER BY
- Clamp scores into [0,1] and prefer numerically stable expressions

Example for the apartment query:

```sql
WITH scored AS (
  SELECT
    id, address, price, bedrooms, latlon,
    EXP(-GREATEST(0, price - 3000) / 200.0) AS s_price,
    EXP(-GREATEST(0, 2 - bedrooms) / 1.0)   AS s_bed,
    EXP(-haversine_km(latlon, :user_latlon) / 5.0) AS s_dist
  FROM apartments
  -- add optional city filter if available
)
SELECT
  id, address, price, bedrooms,
  0.35*s_price + 0.25*s_bed + 0.40*s_dist AS global_score
FROM scored
ORDER BY global_score DESC
LIMIT 20;
```

Notes:

- If haversine_km is not available, implement as a SQL function or approximate with ST_Distance in PostGIS
- If embeddings are needed later, add pgvector and convert distances to [0,1] similarities

  6.2 Elasticsearch script_score

```json
{
  "size": 20,
  "query": {
    "bool": {
      "filter": [],
      "must": [
        {
          "script_score": {
            "query": { "match_all": {} },
            "script": {
              "params": {
                "w_price": 0.35, "w_bed": 0.25, "w_dist": 0.40,
                "t_price": 3000, "tau_price": 200.0,
                "t_bed": 2, "tau_bed": 1.0,
                "user_lat": 1.29027, "user_lon": 103.851959, "rho": 5.0
              },
              "source": """
                double price = doc['price'].value;
                double bedrooms = doc['bedrooms'].value;
                double lat = doc['lat'].value;
                double lon = doc['lon'].value;
                double s_price = Math.exp(-Math.max(0.0, price - params.t_price) / params.tau_price);
                double s_bed   = Math.exp(-Math.max(0.0, params.t_bed - bedrooms) / params.tau_bed);
                double d = haversine(params.user_lat, params.user_lon, lat, lon);
                double s_dist  = Math.exp(-d / params.rho);
                return params.w_price*s_price + params.w_bed*s_bed + params.w_dist*s_dist;
              """
            }
          }
        }
      ]
    }
  }
}
```

---

## 7. End-to-end example: from text to IR to plans

Input: i want to find an apartment near me, 3k rent limit, at least 2 br

Heuristics:

- near me -> spatial_decay(latlon; context.user_geo, rho=5 km default)
- 3k rent limit -> soft_max(price; 3000, tau=200) unless user says must be under
- at least 2 br -> soft_min(bedrooms; 2, tau=1)

Produced IR:

```json
{
  "entity": "apartments",
  "k": 20,
  "context": { "user_geo": [1.29027, 103.851959] },
  "hard": [],
  "soft": [
    {
      "id": "s_price",
      "field": "price",
      "op": "soft_max",
      "params": { "t": 3000, "tau": 200 },
      "weight": 0.35
    },
    {
      "id": "s_bed",
      "field": "bedrooms",
      "op": "soft_min",
      "params": { "t": 2, "tau": 1 },
      "weight": 0.25
    },
    {
      "id": "s_dist",
      "field": "latlon",
      "op": "spatial_decay",
      "params": { "center_from": "context.user_geo", "rho": 5.0 },
      "weight": 0.4
    }
  ],
  "aggregation": { "type": "weighted_sum" }
}
```

Serializations: see Sections 6.1 and 6.2. Both compute s_price, s_bed, s_dist and rank by the same weighted sum.

---

## 8. Multi-domain sketches

8.1 Friends

- Text: friends around 30 in Singapore, ideally into hiking
- Hard: city = Singapore
- Soft: age proximity to 30 (exp), hobbies containment hiking, optional semantic similarity on bio/job_title

IR:

```json
{
  "entity": "friends",
  "k": 10,
  "hard": [{ "field": "city", "op": "eq", "value": "Singapore" }],
  "soft": [
    {
      "id": "s_age",
      "field": "age",
      "op": "exp_proximity",
      "params": { "q": 30, "tau": 5.0 },
      "weight": 0.5
    },
    {
      "id": "s_hike",
      "field": "hobbies",
      "op": "containment",
      "params": { "target": ["hiking"] },
      "weight": 0.5
    }
  ],
  "aggregation": { "type": "weighted_sum" }
}
```

8.2 Restaurants

- Text: open now in tiong bahru, prefer spicy and outdoor seating
- Hard: open_now = true, neighborhood = Tiong Bahru
- Soft: tag containment spicy, soft boolean outdoor_seating

IR:

```json
{
  "entity": "restaurants",
  "k": 10,
  "hard": [
    { "field": "open_now", "op": "eq", "value": true },
    { "field": "neighborhood", "op": "eq", "value": "Tiong Bahru" }
  ],
  "soft": [
    {
      "id": "s_spicy",
      "field": "tags",
      "op": "containment",
      "params": { "target": ["spicy"] },
      "weight": 0.6
    },
    {
      "id": "s_outdoor",
      "field": "outdoor_seating",
      "op": "soft_boolean",
      "params": { "q": true, "alpha": 0.2 },
      "weight": 0.4
    }
  ],
  "aggregation": { "type": "weighted_sum" }
}
```

---

## 9. Weighting strategy

Start with a simple heuristic:

- Detect emphasis words: must -> hard predicate or high weight; prefer/ideally -> medium weight; nice to have -> low weight
- Normalize weights to sum to 1.0
- Provide deterministic defaults per field type (e.g., a bit more weight to spatial if near me is present)

Later, plug in click feedback to adjust weights online without changing the IR.

---

## 10. Explanation and relaxation

- Explanation: return hard_pass boolean plus per-soft-term contributions; show the weighted sum
- Zero-results relaxation: estimate selectivity of hard filters; if empty, propose demoting the least emphasized hard term to soft or widening thresholds, always surfacing the change before applying

Example relaxation suggestion text:

- No apartments under 3000 found near you; show under 3200 with a small penalty instead

---

## 11. Implementation checklist

- Implement the IR dataclasses and the scorer math in Python
- Implement SQL and ES serializers with unit tests for equivalence on sample records
- Implement a minimal heuristic NL parser for the three domains above
- Add an evaluator that computes scores in Python to validate SQL/ES parity
- Write demo notebooks or scripts that take the single-line input and print IR + serialized plans

---

## 12. Appendix: small code snippets

Weighted aggregation:

```python
def aggregate(scores: dict[str, float], weights: dict[str, float]) -> float:
    total_w = sum(weights.values()) or 1.0
    return sum(weights[k] * scores[k] for k in scores) / total_w
```

Minimal heuristic cues for the apartment example:

```python
def parse_apartment(text: str, user_geo: tuple[float,float]) -> SoftQueryIR:
    t = text.lower()
    k = 20
    hard = []
    soft = []
    if "near me" in t:
        soft.append(SoftTerm("s_dist", "latlon", "spatial_decay",
                             {"center_from": "context.user_geo", "rho": 5.0}, 0.4))
    if "3k" in t or "3000" in t:
        soft.append(SoftTerm("s_price", "price", "soft_max", {"t": 3000, "tau": 200}, 0.35))
    if "at least 2" in t or "2 br" in t or "2 bedroom" in t:
        soft.append(SoftTerm("s_bed", "bedrooms", "soft_min", {"t": 2, "tau": 1}, 0.25))
    return SoftQueryIR("apartments", k, {"user_geo": user_geo}, hard, soft, {"type": "weighted_sum"})
```

Table of recommended operator defaults by phrase:

| Phrase cue         | Field type | Operator              | Params default  |
| ------------------ | ---------- | --------------------- | --------------- |
| under N            | numeric    | soft_max              | tau = 0.05 \* N |
| over N, at least N | numeric    | soft_min              | tau = 0.5       |
| around N           | numeric    | exp_proximity         | tau = 0.1 \* N  |
| near me            | spatial    | spatial_decay         | rho = 5 km      |
| open now           | boolean    | hard eq true          | —               |
| prefer X           | set/text   | containment or cosine | —               |

---

This document provides a concrete, implementation-ready plan to build a Python prototype that transforms a single conversational line into a SoftQuery IR, supports multiple serializers, and includes a principled, typed scorer library with both directional and symmetric decay options.

## 13. Serializer design details (deep dive)

This section provides the concrete design, mapping rules, validation, and example emissions for both SQL and Elasticsearch serializers. The goal is implementation-ready guidance that guarantees parity across backends and preserves the IR’s semantics.

### 13.1 Common serializer contract

- Input: a validated SoftQuery IR (entity, hard predicates, soft terms with weights and params, k, and optional context).
- Output:
  - SQLSerializer: a single SQL statement string that:
    - Applies hard predicates in WHERE (or a CTE scoped subset)
    - Computes each soft scorer term as a [0,1] normalized column s\_{id}
    - Aggregates via a monotone function (weighted_sum) in ORDER BY
    - Limits top-k
  - ESSerializer: an Elasticsearch query body (dict) that:
    - Applies hard predicates under bool.filter
    - Computes the weighted sum via script_score with painless
    - Returns size=k

Validation before serialization:

- Check every SoftTerm.op is supported by the field data type (via schema registry)
- Check required params exist for each op (e.g., soft_max needs t, tau)
- Check weights are non-negative; if not normalized, normalize to sum to 1.0
- Check k within bounds (e.g., 1..1000), default to a safe max if unspecified
- Resolve context references (e.g., center_from: context.user_geo -> concrete lat/lon)

Operator support matrix (subset):

- numeric: soft_max, soft_min, exp_proximity, gaussian, saturating_more, saturating_less
- boolean: soft_boolean
- set/list: jaccard, containment
- text/categorical: exact, ontology_distance (optional), label_embedding_cosine (optional)
- temporal: recency, proximity_to_date (gaussian/exp)
- spatial: spatial_decay (haversine-based), region_boost (optional)

---

### 13.2 SQL serializer (PostgreSQL, optional pgvector, optional PostGIS)

#### 13.2.1 Emission strategy

- Use a CTE WITH scored AS (...) to compute all soft term columns.
- Render hard predicates in the CTE WHERE for early pruning.
- Compute each soft term as s\_{id} = expression guaranteed within [0,1].
- In the outer SELECT, compute global*score as a weighted sum of s*{id}, ORDER BY global_score DESC, LIMIT k.
- Use parameter placeholders for dynamic values if executing via a driver (psycopg2, asyncpg), or inline constants for simplicity in a prototype.

Structure:

```sql
WITH scored AS (
  SELECT
    -- base columns
    id, /* ... other fields you need for output ... */,
    -- soft terms (examples)
    EXP(-GREATEST(0, price - :t_price) / :tau_price) AS s_price,
    EXP(-GREATEST(0, :t_bedrooms - bedrooms) / :tau_bed) AS s_bed,
    EXP(-haversine_km(lat, lon, :user_lat, :user_lon) / :rho_km) AS s_dist
  FROM apartments
  WHERE /* hard predicates here if any */
)
SELECT
  id, /* ... */,
  (:w_price * s_price
   + :w_bed * s_bed
   + :w_dist * s_dist) AS global_score
FROM scored
ORDER BY global_score DESC
LIMIT :k;
```

Notes:

- If PostGIS is available, replace haversine_km with ST_DistanceSphere(ST_MakePoint(lon, lat), ST_MakePoint(:lon, :lat)) and adjust units.
- If pgvector is used for text embedding similarity, convert to [0,1] similarity as needed and clamp.

#### 13.2.2 Required helper UDFs (if PostGIS/pgvector helpers not present)

Haversine in plain PostgreSQL:

```sql
CREATE OR REPLACE FUNCTION haversine_km(lat1 double precision, lon1 double precision,
                                        lat2 double precision, lon2 double precision)
RETURNS double precision AS $$
DECLARE
  R constant double precision := 6371.0088;
  dlat double precision := radians(lat2 - lat1);
  dlon double precision := radians(lon2 - lon1);
  a    double precision;
BEGIN
  a := sin(dlat/2)^2 + cos(radians(lat1)) * cos(radians(lat2)) * sin(dlon/2)^2;
  RETURN R * 2 * atan2(sqrt(a), sqrt(1-a));
END;
$$ LANGUAGE plpgsql IMMUTABLE STRICT;
```

Clamp helper (if needed for safety; many formulas already produce [0,1]):

```sql
CREATE OR REPLACE FUNCTION clamp01(x double precision)
RETURNS double precision AS $$
BEGIN
  IF x < 0 THEN RETURN 0; END IF;
  IF x > 1 THEN RETURN 1; END IF;
  RETURN x;
END;
$$ LANGUAGE plpgsql IMMUTABLE STRICT;
```

Jaccard for arrays (simple version):

```sql
-- Assumes text[] arrays
CREATE OR REPLACE FUNCTION jaccard(a text[], b text[])
RETURNS double precision AS $$
DECLARE
  inter int;
  uni int;
BEGIN
  SELECT count(*) INTO inter
    FROM (SELECT UNNEST(a) EXCEPT DISTINCT SELECT UNNEST(a) EXCEPT SELECT UNNEST(a) INTERSECT SELECT UNNEST(b)) AS _; -- placeholder: see note below
  -- For production, prefer a more robust implementation using temporary sets or CTEs
  RETURN CASE WHEN uni = 0 THEN 0 ELSE inter::double precision / uni::double precision END;
END;
$$ LANGUAGE plpgsql;
```

Note: For production, implement intersection/union via unnest to temporary tables or CTE; here, you may also approximate containment via ANY/array functions.

Containment (desired tags B must be present in A):

```sql
-- score = |A ∩ B| / |B|
CREATE OR REPLACE FUNCTION containment(a text[], b text[])
RETURNS double precision AS $$
DECLARE
  cnt int;
  denom int := cardinality(b);
BEGIN
  SELECT count(*) INTO cnt FROM unnest(b) AS x WHERE x = ANY(a);
  IF denom = 0 THEN RETURN 0; END IF;
  RETURN cnt::double precision / denom::double precision;
END;
$$ LANGUAGE plpgsql IMMUTABLE STRICT;
```

Temporal recency (timestamps in seconds):

```sql
-- Example usage inline: EXP(-(EXTRACT(EPOCH FROM now()) - EXTRACT(EPOCH FROM ts))/tau)
```

#### 13.2.3 Mapping: IR operator to SQL expression

- numeric.soft_max(x; t, tau): EXP(-GREATEST(0, x - t)/tau)
- numeric.soft_min(x; t, tau): EXP(-GREATEST(0, t - x)/tau)
- numeric.exp_proximity(x; q, tau): EXP(-ABS(x - q)/tau)
- numeric.gaussian(x; q, sigma): EXP(-POWER(x - q, 2)/(2\*POWER(sigma, 2)))
- numeric.saturating_more(x; k): 1 - EXP(-x/k)
- numeric.saturating_less(x; k): EXP(-x/k)
- boolean.soft_boolean(x; q, alpha): CASE WHEN x = q THEN 1.0 ELSE alpha END
- set.containment(A; B): containment(A, B) UDF or inline count/denom computation
- set.jaccard(A; B): jaccard(A, B) UDF
- temporal.recency(ts; now, tau): EXP(-(now_ts - ts)/tau) with now_ts = EXTRACT(EPOCH FROM NOW())
- spatial.decay(latlon; center, rho): EXP(-haversine_km(lat, lon, c_lat, c_lon)/rho)

Embedding similarity (pgvector):

- Given unit-normalized vectors and cosine distance operator <=>:
  - similarity in [0,2] distance d: s = 1 - d (if unit-normalized and using cosine distance returning [0,2] mapped to [0,1])
  - safer: s = 0.5 \* (1 - d) + 0.5 to clamp to [0,1] when ranges vary; or use dot product function if available.

Missing values:

- Wrap with COALESCE to map NULLs to a neutral/baseline value; e.g., s = COALESCE(expr, 0.2)

#### 13.2.4 End-to-end SQL examples

Apartments example (no hard filters):

```sql
WITH scored AS (
  SELECT
    id, address, price, bedrooms, lat, lon,
    EXP(-GREATEST(0, price - 3000) / 200.0) AS s_price,
    EXP(-GREATEST(0, 2 - bedrooms) / 1.0)   AS s_bed,
    EXP(-haversine_km(lat, lon, 1.29027, 103.851959) / 5.0) AS s_dist
  FROM apartments
)
SELECT
  id, address, price, bedrooms,
  0.35*s_price + 0.25*s_bed + 0.40*s_dist AS global_score
FROM scored
ORDER BY global_score DESC
LIMIT 20;
```

Friends example (hard city filter, age proximity, hobby containment):

```sql
WITH scored AS (
  SELECT
    id, name, city, age, hobbies,
    EXP(-ABS(age - 30)/5.0) AS s_age,
    containment(hobbies, ARRAY['hiking']) AS s_hike
  FROM friends
  WHERE city = 'Singapore'
)
SELECT id, name, city, age,
       0.5*s_age + 0.5*s_hike AS global_score
FROM scored
ORDER BY global_score DESC
LIMIT 10;
```

Restaurants example (hard open_now + neighborhood):

```sql
WITH scored AS (
  SELECT
    id, name, neighborhood, open_now, tags,
    CASE WHEN open_now THEN 1.0 ELSE 0.0 END AS s_open,  -- hard is in WHERE but can be exposed
    containment(tags, ARRAY['spicy']) AS s_spicy,
    CASE WHEN outdoor_seating THEN 1.0 ELSE 0.2 END AS s_outdoor
  FROM restaurants
  WHERE open_now = true
    AND neighborhood = 'Tiong Bahru'
)
SELECT id, name,
       0.6*s_spicy + 0.4*s_outdoor AS global_score
FROM scored
ORDER BY global_score DESC
LIMIT 10;
```

---

### 13.3 Elasticsearch serializer (script_score with painless)

#### 13.3.1 Index assumptions

- Numeric fields (price: double, bedrooms: integer)
- Boolean fields (open_now: boolean)
- Categorical/tags as keyword or keyword array (tags.keyword)
- Spatial as either:
  - lat/lon stored separately as numeric fields, or
  - geo_point field (then use arc distance; script must handle it)
- Optional: dense_vector fields for embeddings (e.g., job_title_vec, bio_vec)

#### 13.3.2 Emission strategy

- Place hard predicates under bool.filter for precise filtering
- Use script_score to compute the weighted sum of soft scorers
- Prefer doc.containsKey checks to avoid missing-field errors
- Provide all operator parameters and weights via params
- Implement haversine in the script or use ES geo APIs if geo_point mapping is used

Script scaffolding:

```json
{
  "size": 20,
  "query": {
    "bool": {
      "filter": [
        /* hard predicates here */
      ],
      "must": [
        {
          "script_score": {
            "query": { "match_all": {} },
            "script": {
              "params": {
                /* weights and operator params here */
              },
              "source": "/* painless script combining soft terms */"
            }
          }
        }
      ]
    }
  }
}
```

#### 13.3.3 Painless snippets for operators

Utility: haversine (km):

```text
double haversine(double lat1, double lon1, double lat2, double lon2) {
  double R = 6371.0088;
  double dLat = Math.toRadians(lat2 - lat1);
  double dLon = Math.toRadians(lon2 - lon1);
  double a = Math.sin(dLat/2.0)*Math.sin(dLat/2.0)
           + Math.cos(Math.toRadians(lat1))*Math.cos(Math.toRadians(lat2))
           * Math.sin(dLon/2.0)*Math.sin(dLon/2.0);
  return R * 2.0 * Math.atan2(Math.sqrt(a), Math.sqrt(1.0 - a));
}
```

Numeric directional:

```text
double soft_max(double x, double t, double tau) { return Math.exp(-Math.max(0.0, x - t)/tau); }
double soft_min(double x, double t, double tau) { return Math.exp(-Math.max(0.0, t - x)/tau); }
double exp_prox(double x, double q, double tau) { return Math.exp(-Math.abs(x - q)/tau); }
double gaussian(double x, double q, double sigma) {
  double d = x - q;
  return Math.exp(-(d*d)/(2.0*sigma*sigma));
}
double sat_more(double x, double k) { return 1.0 - Math.exp(-x/k); }
double sat_less(double x, double k) { return Math.exp(-x/k); }
```

Set/list:

```text
double containment(def tags, def target) {
  if (target == null || target.length == 0) return 0.0;
  if (tags == null) return 0.0;
  int cnt = 0;
  for (t in target) { if (tags.contains(t)) cnt++; }
  return ((double) cnt) / ((double) target.length);
}
```

Soft boolean:

```text
double soft_boolean(boolean x, boolean q, double alpha) { return x == q ? 1.0 : alpha; }
```

Spatial decay:

```text
double s_dist = 1.0;
if (doc.containsKey('lat') && doc.containsKey('lon')) {
  double lat = doc['lat'].value;
  double lon = doc['lon'].value;
  double d = haversine(params.user_lat, params.user_lon, lat, lon);
  s_dist = Math.exp(-d / params.rho);
}
```

Embedding cosine (dense_vector):

```text
double s_job = 0.0;
if (doc.containsKey('job_title_vec')) {
  s_job = cosineSimilarity(params.q_vec, 'job_title_vec');
  // ensure non-negative if needed: s_job = Math.max(0.0, s_job);
}
```

#### 13.3.4 Example: apartments (soft price, soft bedrooms, spatial decay)

```json
{
  "size": 20,
  "query": {
    "bool": {
      "filter": [],
      "must": [
        {
          "script_score": {
            "query": { "match_all": {} },
            "script": {
              "params": {
                "w_price": 0.35, "w_bed": 0.25, "w_dist": 0.40,
                "t_price": 3000, "tau_price": 200.0,
                "t_bed": 2, "tau_bed": 1.0,
                "user_lat": 1.29027, "user_lon": 103.851959, "rho": 5.0
              },
              "source": """
                double soft_max(double x, double t, double tau) { return Math.exp(-Math.max(0.0, x - t)/tau); }
                double soft_min(double x, double t, double tau) { return Math.exp(-Math.max(0.0, t - x)/tau); }
                double haversine(double lat1, double lon1, double lat2, double lon2) {
                  double R = 6371.0088;
                  double dLat = Math.toRadians(lat2 - lat1);
                  double dLon = Math.toRadians(lon2 - lon1);
                  double a = Math.sin(dLat/2.0)*Math.sin(dLat/2.0)
                           + Math.cos(Math.toRadians(lat1))*Math.cos(Math.toRadians(lat2))
                           * Math.sin(dLon/2.0)*Math.sin(dLon/2.0);
                  return R * 2.0 * Math.atan2(Math.sqrt(a), Math.sqrt(1.0 - a));
                }
                double price = doc.containsKey('price') ? doc['price'].value : Double.POSITIVE_INFINITY;
                double bedrooms = doc.containsKey('bedrooms') ? doc['bedrooms'].value : 0.0;
                double s_price = soft_max(price, params.t_price, params.tau_price);
                double s_bed   = soft_min(bedrooms, params.t_bed, params.t_bed);
                double s_dist  = 0.0;
                if (doc.containsKey('lat') && doc.containsKey('lon')) {
                  double lat = doc['lat'].value;
                  double lon = doc['lon'].value;
                  double d = haversine(params.user_lat, params.user_lon, lat, lon);
                  s_dist = Math.exp(-d / params.rho);
                } else {
                  s_dist = 0.0;
                }
                return params.w_price*s_price + params.w_bed*s_bed + params.w_dist*s_dist;
              """
            }
          }
        }
      ]
    }
  }
}
```

Friends example (hard city = Singapore):

```json
{
  "size": 10,
  "query": {
    "bool": {
      "filter": [
        { "term": { "city.keyword": "Singapore" } }
      ],
      "must": [
        {
          "script_score": {
            "query": { "match_all": {} },
            "script": {
              "params": {
                "w_age": 0.5, "w_hike": 0.5,
                "q_age": 30, "tau": 5.0,
                "target": ["hiking"]
              },
              "source": """
                double exp_prox(double x, double q, double tau) { return Math.exp(-Math.abs(x - q)/tau); }
                double containment(def tags, def target) {
                  if (target == null || target.length == 0) return 0.0;
                  if (tags == null) return 0.0;
                  int cnt = 0;
                  for (t in target) { if (tags.contains(t)) cnt++; }
                  return ((double) cnt) / ((double) target.length);
                }
                double age = doc.containsKey('age') ? doc['age'].value : 1e9;
                double s_age = exp_prox(age, params.q_age, params.tau);
                def tags = doc.containsKey('hobbies.keyword') ? doc['hobbies.keyword'] : null;
                double s_hike = containment(tags, params.target);
                return params.w_age*s_age + params.w_hike*s_hike;
              """
            }
          }
        }
      ]
    }
  }
}
```

Restaurants example:

- Hard: open_now = true, neighborhood = Tiong Bahru
- Soft: containment(tags, ["spicy"]), soft_boolean(outdoor_seating, true, 0.2)

```json
{
  "size": 10,
  "query": {
    "bool": {
      "filter": [
        { "term": { "open_now": true } },
        { "term": { "neighborhood.keyword": "Tiong Bahru" } }
      ],
      "must": [
        {
          "script_score": {
            "query": { "match_all": {} },
            "script": {
              "params": {
                "w_spicy": 0.6, "w_outdoor": 0.4,
                "target": ["spicy"], "alpha": 0.2
              },
              "source": """
                double containment(def tags, def target) {
                  if (target == null || target.length == 0) return 0.0;
                  if (tags == null) return 0.0;
                  int cnt = 0;
                  for (t in target) { if (tags.contains(t)) cnt++; }
                  return ((double) cnt) / ((double) target.length);
                }
                double soft_boolean(boolean x, boolean q, double alpha) { return x == q ? 1.0 : alpha; }
                def tags = doc.containsKey('tags.keyword') ? doc['tags.keyword'] : null;
                double s_spicy = containment(tags, params.target);
                boolean has_outdoor = doc.containsKey('outdoor_seating') ? doc['outdoor_seating'].value : false;
                double s_outdoor = soft_boolean(has_outdoor, true, params.alpha);
                return params.w_spicy*s_spicy + params.w_outdoor*s_outdoor;
              """
            }
          }
        }
      ]
    }
  }
}
```

#### 13.3.5 Hard predicate mapping in ES

- equality for keyword: { "term": { "field.keyword": "Value" } }
- numeric range: { "range": { "price": { "lte": 3000 } } }
- disjunctions: { "terms": { "field.keyword": ["A","B"] } }
- geo filters (if geo_point): use geo_distance query before script_score to pre-prune

---

### 13.4 Parity, testing, and fallbacks

Parity testing:

- Implement a Python evaluator for each SoftTerm (same formulas) and run it over a sample batch
- Compare Python global_score with SQL and ES outputs on the same records (allow small epsilon differences)

Fallbacks:

- If an operator is not supported by a backend, either:
  - Replace with an approximate equivalent (e.g., spatial bounding box filter + exponential on approximated distance), or
  - Demote that term with a notice and renormalize weights
- If a field is missing in a record, assign a baseline alpha (e.g., 0.1–0.2) or skip the term and renormalize (transparent to the user)

Performance:

- Encourage early pruning via hard predicates
- If many soft terms exist, consider computing cheap ones first or pruning by thresholds (future work)
- In SQL, consider materialized views or precomputed features (e.g., normalized area utility) for common schemas

Security:

- Use parameter binding rather than string concatenation to avoid injection
- Validate fields and ops against the schema registry prior to emission

---

### 13.5 Operator registry and mapping layer

Introduce a registry to centralize operator mapping per backend:

- Registry entry:
  - op_key: e.g., numeric.soft_max
  - types: supported field types
  - sql_emitter: function(field_ref, params) -> SQL snippet string producing [0,1]
  - es_emitter: function(doc_accessors, params) -> painless snippet string producing [0,1]
  - default_params: if any
  - notes: normalization and edge cases

Benefits:

- One place to add or tune operators
- Serializer code remains small; it loops over soft terms and calls emitters
- Easier to maintain cross-backend parity

---

### 13.6 Mermaid: serialization flow

```mermaid
flowchart TD
  IR[SoftQuery IR] --> V[Validate + normalize]
  V --> M[Operator registry lookup]
  M --> SSQL[Build SQL plan]
  M --> SES[Build ES script_score]
  SSQL --> OUTSQL[SQL statement]
  SES --> OUTES[ES query body]
```

This deep-dive defines exact mapping rules, helper functions, and robust emission patterns so you can implement SQLSerializer and ESSerializer confidently and achieve backend parity on the apartment, friends, and restaurants examples.

## 13.7 SQL UDF bootstrap and arbitrary function support

Goal: allow the SQL serializer to reference reusable, audited functions instead of inlining long expressions everywhere. This section provides a ready-to-apply bootstrap DDL that:

- Creates a softquery schema
- Defines normalized, [0,1] scorer functions (IMMUTABLE where possible)
- Includes spatial, set, boolean, numeric operators
- Documents volatility, null-handling, permissions, and capability detection

Recommended approach

- Two emission modes:
  - Expression mode: inline math expressions (portable, no DB setup required)
  - UDF mode: call softquery UDFs (short SQL, centralized tuning)
- The serializer can auto-select UDF mode when functions are detected, else fall back to expressions.

  13.7.1 One-shot bootstrap (run once per database)

Apply this migration with your preferred tool or psql:

```sql
-- SoftQuery bootstrap DDL (PostgreSQL)

CREATE SCHEMA IF NOT EXISTS softquery AUTHORIZATION CURRENT_USER;

-- Normalization helper (mostly unnecessary given our scorer shapes)
CREATE OR REPLACE FUNCTION softquery.clamp01(x double precision)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT CASE WHEN x < 0 THEN 0 WHEN x > 1 THEN 1 ELSE x END;
$$;

-- Directional numeric scorers
CREATE OR REPLACE FUNCTION softquery.soft_max(x double precision, t double precision, tau double precision)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT exp(-GREATEST(0, x - t) / tau);
$$;

CREATE OR REPLACE FUNCTION softquery.soft_min(x double precision, t double precision, tau double precision)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT exp(-GREATEST(0, t - x) / tau);
$$;

CREATE OR REPLACE FUNCTION softquery.saturating_more(x double precision, k double precision)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT 1 - exp(-x / k);
$$;

CREATE OR REPLACE FUNCTION softquery.saturating_less(x double precision, k double precision)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT exp(-x / k);
$$;

-- Symmetric proximity
CREATE OR REPLACE FUNCTION softquery.exp_proximity(x double precision, q double precision, tau double precision)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT exp(-abs(x - q) / tau);
$$;

CREATE OR REPLACE FUNCTION softquery.gaussian(x double precision, q double precision, sigma double precision)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT exp(-(power(x - q, 2)) / (2 * power(sigma, 2)));
$$;

-- Temporal recency (timestamps passed explicitly keeps function IMMUTABLE)
CREATE OR REPLACE FUNCTION softquery.recency(ts timestamptz, now_ts timestamptz, tau double precision)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT exp(-(extract(epoch from (now_ts - ts))) / tau);
$$;

-- Soft boolean
CREATE OR REPLACE FUNCTION softquery.soft_boolean(x boolean, q boolean, alpha double precision DEFAULT 0.2)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT CASE WHEN x IS NULL THEN alpha
              WHEN x = q THEN 1.0
              ELSE alpha END;
$$;

-- Set containment: score = |A ∩ B| / |B|
-- Arrays of text. Treat NULL as empty set.
CREATE OR REPLACE FUNCTION softquery.containment(a text[], b text[])
RETURNS double precision
LANGUAGE sql
IMMUTABLE
AS $$
  WITH bset AS (SELECT unnest(COALESCE(b, ARRAY[]::text[])) AS x),
       aset AS (SELECT unnest(COALESCE(a, ARRAY[]::text[])) AS x),
       denom AS (SELECT COUNT(*) AS n FROM bset),
       inter AS (SELECT COUNT(*) AS n FROM bset WHERE x IN (SELECT x FROM aset))
  SELECT CASE WHEN (SELECT n FROM denom) = 0
              THEN 0.0
              ELSE (SELECT n FROM inter)::double precision
                   / (SELECT n FROM denom)::double precision
         END;
$$;

-- Optional: Jaccard |A ∩ B| / |A ∪ B|
CREATE OR REPLACE FUNCTION softquery.jaccard(a text[], b text[])
RETURNS double precision
LANGUAGE sql
IMMUTABLE
AS $$
  WITH a1 AS (SELECT DISTINCT unnest(COALESCE(a, ARRAY[]::text[])) AS x),
       b1 AS (SELECT DISTINCT unnest(COALESCE(b, ARRAY[]::text[])) AS x),
       inter AS (SELECT COUNT(*) AS n FROM a1 WHERE x IN (SELECT x FROM b1)),
       uni   AS (
         SELECT COUNT(*) AS n FROM (
           SELECT x FROM a1
           UNION
           SELECT x FROM b1
         ) AS u
       )
  SELECT CASE WHEN (SELECT n FROM uni) = 0
              THEN 0.0
              ELSE (SELECT n FROM inter)::double precision
                   / (SELECT n FROM uni)::double precision
         END;
$$;

-- Haversine distance in kilometers
CREATE OR REPLACE FUNCTION softquery.haversine_km(lat1 double precision, lon1 double precision,
                                                  lat2 double precision, lon2 double precision)
RETURNS double precision
LANGUAGE sql
IMMUTABLE
STRICT
AS $$
  SELECT
    6371.0088 * 2 * atan2(
      sqrt(
        sin(radians(lat2 - lat1)/2)^2
        + cos(radians(lat1)) * cos(radians(lat2)) * sin(radians(lon2 - lon1)/2)^2
      ),
      sqrt(
        1 - (
          sin(radians(lat2 - lat1)/2)^2
          + cos(radians(lat1)) * cos(radians(lat2)) * sin(radians(lon2 - lon1)/2)^2
        )
      )
    );
$$;

-- Optional: cosine similarity for pgvector (unit-normalized inputs recommended)
-- Requires CREATE EXTENSION IF NOT EXISTS vector;
-- Example usage: 1.0 - (vec1 <=> vec2)  -- maps cosine distance to similarity
-- Create a wrapper if you want explicit [0,1] clamping.

-- Permissions (optional)
GRANT USAGE ON SCHEMA softquery TO PUBLIC;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA softquery TO PUBLIC;
```

Notes

- Volatility: most functions are IMMUTABLE (pure math). recency stays IMMUTABLE by passing now_ts explicitly.
- Nulls: soft_boolean handles NULL as alpha baseline; containment/jaccard treat NULL arrays as empty.
- Security: prefer parameter binding in application code; do not construct SQL strings by concatenation.

  13.7.2 Using UDF mode in the serializer

When the registry detects UDFs, map terms directly:

- numeric.soft_max(field; t, tau) -> softquery.soft_max(field, :t, :tau)
- numeric.soft_min(field; t, tau) -> softquery.soft_min(field, :t, :tau)
- spatial.decay(latlon; center, rho) -> exp(-softquery.haversine_km(lat, lon, :c_lat, :c_lon)/:rho)
- set.containment(a; b) -> softquery.containment(a, b)
- boolean.soft_boolean(x; q, alpha) -> softquery.soft_boolean(x, q, :alpha)

Example rewrite (apartments):

```sql
WITH scored AS (
  SELECT
    id, address, price, bedrooms, lat, lon,
    softquery.soft_max(price, 3000, 200.0) AS s_price,
    softquery.soft_min(bedrooms, 2, 1.0)   AS s_bed,
    exp(-softquery.haversine_km(lat, lon, 1.29027, 103.851959) / 5.0) AS s_dist
  FROM apartments
)
SELECT
  id, address, price, bedrooms,
  0.35*s_price + 0.25*s_bed + 0.40*s_dist AS global_score
FROM scored
ORDER BY global_score DESC
LIMIT 20;
```

13.7.3 Capability detection and fallbacks

At connection time (or first use), check which helpers exist, then select UDF or expression mode.

- Simple existence check:

```sql
SELECT to_regprocedure('softquery.haversine_km(double precision,double precision,double precision,double precision)') IS NOT NULL AS has_haversine;
```

- If PostGIS is installed:
  - Prefer ST_DistanceSphere(ST_MakePoint(lon,lat), ST_MakePoint(:lon,:lat)) for spherical km; divide by 1000 to convert m→km if needed.
  - The registry can prefer PostGIS path when available, else softquery.haversine_km, else inline haversine expression.

Serializer policy

- Try registry.prefer_udf = true
- If missing any referenced function, either:

  - Fall back to expression mode for that operator, or
  - Abort with a descriptive error ("missing softquery.haversine_km; run bootstrap DDL")

  13.7.4 Versioning and migrations

- Namespace all functions under softquery schema.
- Optionally suffix with \_v1 if you anticipate breaking changes later (soft_max_v1).
- Maintain a single bootstrap.sql migration checked into your repo for repeatable deployments.
- Add a softquery.meta table to track function set version if needed.

  13.7.5 Performance guidance

- IMMUTABLE functions can be inlined and are planner-friendly.
- For frequent heavy operators (e.g., containment on large arrays), consider materializing normalized features or partial indexes.
- Use WHERE hard predicates to prune early; keep the WITH scored set as small as possible.
- If using pgvector, create appropriate HNSW indexes (ivfflat/hnsw) and compute text similarities in the CTE with LIMIT/OFFSET carefully.

  13.7.6 Security and permissions

- Grant EXECUTE on functions to your application role explicitly in locked-down environments.
- Avoid SUPERUSER-required languages; we used LANGUAGE sql only here for portability.
- If you need PL/pgSQL, ensure trusted execution and least-privilege roles.

  13.7.7 Minimal bootstrap for demos

If you want the smallest viable set:

- softquery.soft_max
- softquery.soft_min
- softquery.exp_proximity
- softquery.haversine_km
- softquery.containment
- softquery.soft_boolean

You can add gaussian/saturating/jaccard as needed.

## 13.8 Serializer switch: UDF mode vs expression mode

Implementation tip for the SQL serializer:

- operator_registry[op].sql_emitter(mode="udf"|"expr")
- Example for soft_min:
  - udf: softquery.soft_min({field}, :t, :tau)
  - expr: EXP(-GREATEST(0, :t - {field}) / :tau)

Pseudo-logic:

```python
def emit_numeric_soft_min_sql(field, params, mode):
    t = params["t"]; tau = params["tau"]
    if mode == "udf":
        return f"softquery.soft_min({field}, {t}, {tau})"
    else:
        return f"EXP(-GREATEST(0, {t} - {field}) / {tau})"
```

This keeps parity while allowing short, auditable SQL when UDFs exist and portable SQL otherwise.
