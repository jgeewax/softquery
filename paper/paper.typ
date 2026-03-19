#import "@preview/charged-ieee:0.1.4": ieee

#let ProjectName = "SoftQuery"
#let ProjectSubtitle = "Bridging Hard Constraints and Soft Preferences in Natural Language Queries"

// --- Code block styling ---
// Shrink block code to fit IEEE columns without excessive wrapping
#show raw.where(block: true): it => block(
  fill: luma(246),
  inset: (x: 8pt, y: 8pt),
  radius: 2pt,
  width: 100%,
  text(size: 8pt, it),
)
// Shrink inline code slightly so it doesn't tower over body text
#show raw.where(block: false): it => text(size: 7.5pt, it)

#show: ieee.with(
  title: [#ProjectName: #ProjectSubtitle],
  abstract: [
    Structured query languages like SQL provide precise mechanisms for data retrieval, but often fail to capture the fuzzy intent expressed in natural language, while keyword- and embedding-based search allow semantic flexibility but lack the guarantees of structured querying. Existing natural language interfaces to databases (NLIDBs) typically translate queries directly into SQL, which can over-constrain results and exclude data users might still consider relevant. We introduce #ProjectName: a flexible natural language querying system that integrates structured filtering with ranked preference scoring to better align results with human intent. #ProjectName distinguishes between hard predicates (_MUST_ constraints akin to SQL's `WHERE` clause) and soft scorers (_SHOULD_ preferences expressed as ranking functions with adjustable weights). Natural language input is parsed into both components, preserving SQL's auditability while supporting ranked retrieval that reflects user priorities (e.g., "blue would be ideal"). We present the design of #ProjectName, including a library of scoring operators across numeric, categorical, semantic (e.g., geopoint), and temporal fields, an execution model that combines hard filtering with preference scoring, and a prototype evaluation illustrating improved alignment with user expectations compared to NL2SQL and embedding-only baselines. By bridging precision with flexibility, #ProjectName advances more conversational, transparent, and user-aligned database interaction.
  ],
  authors: (
    (
      name: "JJ Geewax",
      organization: [Google DeepMind],
      location: [Singapore],
      email: "jjg@google.com",
    ),
  ),
  index-terms: (
    ProjectName,
    "fuzzy querying",
    "natural language interfaces for databases (NLIDB)",
    "semantic querying",
    "hybrid search",
    "ranking functions",
    "soft constraints",
    "structured data retrieval",
    "large language models",
    "nl2sql",
    "embedding query",
    "natural language",
  ),
  bibliography: bibliography("references.bib"),
)

= Introduction

The increasing volume of data, combined with the complexity, ambiguity, and flexibility of queries necessitate the development of advanced systems that allow intuitive and efficient data retrieval. Traditional querying methods often require users to possess specialized knowledge of query languages, posing a barrier to non-expert users. The complexity of Natural Language Interfaces to Databases (NLIDBs) have emerged as a promising solution, allowing users to interact with databases using natural language queries @liu2025suql, lowering the entry barrier and enhancing accessibility.

NLIDBs are designed to bridge the gap between human intent and structured querying. Yet most existing approaches treat user input as a set of strict logical conditions, directly mapping phrases into SQL-style predicates. While this provides auditability and precise filtering, it often forces users' nuanced intent into overly rigid constraints. A query such as "find blue cars under \$20,000, blue would be ideal" illustrates the issue: current systems either enforce "blue" as a non-negotiable filter, potentially excluding all relevant options, or ignore it altogether, losing the user's stated preference. The result is a brittle interaction model that fails to capture the spirit of what the user actually wants.

Large language models (LLMs) have improved the ability to interpret natural language intent, but without guidance they are simply better at expressing rigid constraints. Traditional querying mechanisms such as SQL excel at this type of filtering but lacks a principled way to encode soft preferences, while embedding-based similarity seen in modern vector databases captures fuzzy similarity but only on a conceptual level. What is missing is a framework that can systematically distinguish between requirements that must hold and preferences that should influence ranking. Such a paradigm would allow systems to balance the precision of structured queries with the flexibility of graded similarity scoring, aligning results more closely with how people naturally express intent over structured data.

To address this challenge, we propose #ProjectName, a querying paradigm that explicitly separates hard constraints from soft preferences in the interpretation of natural language as a machine-readable query. With #ProjectName, must-have requirements are translated into SQL-style matching predicates, ensuring the expected precision of traditional database queries, while preferences are expressed as weighted scoring functions that influence ranking without applying strict constraints to potential results. This dual representation allows a query like "find blue cars in the USA, priced under \$20,000, blue would be ideal" to enforce the geographic location as a hard filter while treating the price and color as ranked preferences using different scoring functions based on inferred or explicit human preferences. This produces results that are faithful to the overall intent of the user and that avoid overly constraining the set of results to an empty set. By combining structured filtering with graded similarity scoring using a variety of scoring functions depending on intent and data type, #ProjectName captures the spirit of user intent rather than only the letter, enabling more natural and user-aligned database interaction.

This paper makes the following contributions:
+ we introduce the #ProjectName paradigm, which integrates structured filtering with weighted similarity scoring;
+ we design a library of scoring operators spanning numeric, categorical, semantic, and temporal dimensions;
+ we develop an execution model that unifies SQL-style predicates with ranked retrieval; and
+ we implement a prototype system and present an evaluation demonstrating improved alignment with user expectations.

= Background and Related Work

The ability to query structured data sets with fuzzy intent rather than a formally structured query (e.g., SQL) is not novel, and there are many existing solutions that aim to make it possible to retrieve matching results using non-SQL inputs. These include:
+ natural language interfaces to databases (NLIDB), which translate natural-language descriptions into executable queries;
+ semantic search using embedding-based retrieval, which allows non-keyword-based search and retrieval over unstructured text;
+ hybrid search, which combines these together according to modality; and
+ fuzzy logic and graded ranking in IR/DB systems.
Here it is worthwhile to summarize the operating principles of each, highlight limitations that motivate the design and need for #ProjectName, and demonstrate these limitations with a concrete example.

== Natural Language Interfaces for Databases (NLIDB)

*Operating principle.*
NLIDBs aim to allow users to interact with structured databases using natural language interactions rather than formal query languages. Recent systems rely on LLMs to transform user input (either a single statement or a chat-style conversation) combined with a database schema into a structured query directly executable by a database. These LLMs often incorporate more verbose schema documentation and example queries to improve grounding, robustness, and accuracy.

*Limitations.*
Natural language frequently expresses soft preferences ("around", "ideally", "prefer") that do not map cleanly to specific filters (e.g., `WHERE` clauses in a SQL statement).
Further, these preferences do not always have an equal level of importance to the user.
Systems like NL2SQL often
(i) lack the ability to distinguish between optional preferences and mandatory preferences;
(ii) harden vague preferences into specific criteria;
(iii) are unable to express relative importance of different criteria; and
(iv) omits an aggregate multi-signal ranking across results.
A characteristic failure mode is the zero-/overflow pathology: either no results satisfy the criteria (over-constrained) or many do but lack meaningful ranking (under-constrained) that was present in the original natural language input.
Multi-turn refinement of importance is also awkward when the only edit primitive is to adjust the firm criteria rather than adjust a preference weighting or scoring function.

*Example.*
Given the query "friends around 30 in Singapore, ideally into hiking.", a typical NLIDB might convert this into a SQL query that will find records that match the criteria exactly.

```sql
SELECT id, name, city, age, hobbies
FROM friends
WHERE city = 'Singapore'
  AND ABS(age - 30) <= 5
  AND 'hiking' = ANY(hobbies);
```

Notice that the phrase "around 30" was translated to SQL which would more accurately be expressed as "within 5 years of 30". This inference of "around" meaning "within 5 years of" is based on the best-effort internal understanding of the system in translating the natural language into a `WHERE` condition in SQL.
The optional interest in "hiking" has also been translated into hard requirement, with the soft preference being lost entirely.

A better output would understand the user's intent and distinguish between the hard requirements (location) and the soft preferences (age and interest), resulting in only records that match the location requirement but ranking records that are closer to the soft preferences first in the result set (see @sec:flex-vs-firm and @koudas2006relaxing @martinenghi2014taxonomy).

== Hybrid and Semantic Search

*Operating principle.*
Modern engines combine lexical matching (e.g., BM25) with dense vector similarity, often via weighted rescoring pipelines or a `script_score` that composes multiple features @robertson2009bm25 @elasticsearch_script_score @elasticsearch_cosine_similarity @elasticsearch_dense_vector. Relational systems increasingly expose vector indexes (e.g., pgvector) to support similarity over text or multimodal fields @pgvector. Structure-aware pretraining can improve dense retrieval on tabular/structured data @li2023santa.

*Limitations.*
While effective for unstructured text, these pipelines frequently treat structured attributes as either (a) hard boolean filters or (b) ad-hoc numeric boosts. They typically lack a unified, type-aware catalog of fuzzy operators (e.g., soft minima/maxima, saturating utilities, set containment, temporal/spatial decay) with consistent normalization across units. Consequences include: (i) symmetric distance-to-target applied where a one-sided threshold would be more faithful (e.g., "at least 2 bedrooms"), (ii) dominance by signals with incompatible scales, and (iii) limited explainability because scores are not tied to attribute semantics.

*Requirements.*
Hybrid search should elevate structured, type-specific scorers to first-class citizens with normalized $[0,1]$ semantics and monotone aggregation; provide defaults for directional preferences ("more is better" vs. "less is better"); and serialize these operators consistently across backends (e.g., SQL computed columns, Elasticsearch `script_score`). Structure-aware encoders can help for categorical/text attributes, but numeric and temporal preferences still require explicit operator families and calibration @robertson2009bm25 @pgvector @elasticsearch_script_score @li2023santa.

*Illustrative example.*
For "2 bedrooms under \$3000 near downtown," many hybrid stacks would hard-filter `price <= 3000` and then apply a distance-based boost centered at 2 bedrooms (penalizing 3 vs. 2). A type-aware design uses a soft minimum for bedrooms (non-decreasing utility after 2) and a soft maximum for price, producing rankings that better reflect common user preferences.

== Fuzzy Logic and Ranking in IR/DB

*Operating principle.*
Fuzzy IR and fuzzy SQL attach membership functions to conditions and combine them via t-norms or custom scoring to reflect graded satisfaction @gupta2015fuzzy @fsql2000. Production engines expose programmable scoring hooks (e.g., Elasticsearch `script_score`) to assemble multi-field relevance, and classical IR contributes lexical signals such as BM25 @robertson2009bm25 @elasticsearch_script_score.

*Limitations.*
Embedding fuzziness directly into selection predicates blurs the distinction between correctness-preserving filtering and preference-driven ranking, complicating auditing (e.g., compliance filters must remain crisp). Operator choices are often application-specific, with inconsistent scaling across attributes; without a typed operator catalog and normalization, systems are fragile to retuning and to the introduction of new signals.

*Requirements.*
A clear separation of concerns is needed: boolean filtering for must-haves; calibrated, type-aware scorers for preferences; monotone, normalized aggregation; and per-field score explanations for transparency and interactive reweighting.

*Synthesis via a running example.*
For "Singapore friends, around 30, ideally hiking":
- NL2SQL: crisp range and tag equality risk empty results if no exact hiker in $[25,35]$.
- Hybrid text+vector: may rank bios mentioning "hiking", but numeric proximity can be ignored or mis-scored if treated symmetrically rather than directionally.
- Fuzzy-only predicates: produce a single fuzzy truth value without a clearly auditable pass set.
A hard/soft split keeps `city='Singapore'` as the authoritative pass set and ranks by (i) exponential decay in $|"age"-30|$ and (ii) set containment for hobbies, with per-signal contributions exposed for explanation.

= Problem Statement and Design Goals

== Hard vs. Soft Query Semantics

We formalize two complementary semantics extracted from a natural language (NL) query: (1) hard predicates (_MUST_) that behave like classical `WHERE` filters and define the authoritative pass set; and (2) soft scorers (_SHOULD_) that produce graded similarity values in $[0,1]$ to rank the surviving rows. This separation retains the auditability and crisp guarantees of SQL while allowing flexibility and nuance typical of information retrieval and fuzzy logic @robertson2009bm25 @gupta2015fuzzy @fsql2000.

*Definition (Hard pass set).*
Given a database $R$ and a set of hard predicates $cal(H)={h_1,dots,h_k}$, the _hard pass set_ for query $Q$ is
$ "Pass"(Q) = { r in R | and.big_(j=1)^k h_j (r) }. $
Only tuples in $"Pass"(Q)$ are eligible for ranking and presentation. Hard predicates express truth-preserving constraints such as identity, legal compliance, and safety (e.g., "city = Singapore", $"price" <= 3000$). They are evaluated with standard database semantics and indexes.

*Definition (Soft scoring).*
A soft scorer $f_i$ is a type-aware function that maps a record attribute (possibly vectorized) and query parameters to a normalized score $f_i in [0,1]$ indicating how well the attribute satisfies a preference (e.g., proximity to a target number, semantic similarity between texts). Soft scorers induce a total or partial order over $"Pass"(Q)$. The global aggregation is described in the next subsection; we assume a monotone, normalized combiner so that improving any active signal cannot decrease the overall score.

*Motivation via examples.*
Users often blend absolutes and preferences in a single natural-language description. Treating everything as hard constraints is brittle (zero results) while treating everything as soft loses guarantees and transparency. The hard/soft split captures both.

- *Apartments.* "2 bedrooms under \$3000 near downtown, ideally newer than 2018, sea view would be great."
  - Hard: $"bedrooms" >= 2$, $"price" <= 3000$.
  - Soft: distance-decay to downtown; recency boost for $"year" >= 2018$ (Gaussian around 2019); boolean bonus for `sea_view`.
- *Hiring.* "Software engineers in Singapore; prefer strong Python; open-source contributions a plus."
  - Hard: $"location" =$ Singapore, $"title" in$ \{Software Engineer, SWE\}.
  - Soft: semantic similarity of skills/bio to "Python"; containment of OSS tags; recency of activity.
- *Friends dataset.* "Around 30 in Singapore, ideally into hiking."
  - Hard: $"city" =$ Singapore.
  - Soft: Gaussian proximity to age $30$; containment score for `hobbies` including hiking.

*Description-to-semantics mapping.*
NL cues like "must", "exactly", "never" map to hard predicates; phrases like "prefer", "ideally", "around", "close to" map to soft scorers with appropriate operator families (numeric proximity, set overlap, semantic similarity). A single phrase can yield both hard and soft for the same attribute if emphasis warrants it. For example, "older than 30" may produce the hard $"age" >= 30$ and also a soft proximity around the boundary to rank $31,32,dots$ ahead of $60+$ when other signals tie. However, by default #ProjectName avoids redundant duplication unless the user emphasizes both a requirement and a preference (to reduce unintended overconstraining).

*Worked examples with execution sketches.*
We illustrate with two short plans, showing that hard predicates compile to precise filters and soft scorers compile to ranking features.

_Example A (apartments)._ Two readings of the same description, highlighting flexible vs. firm constraints and directional preferences.

- *Firm guardrails (explicit "must").* Treat bedrooms and budget as hard, suitable when the user says "must be at least 2 bedrooms" and "absolutely under \$3000." This yields:

```sql
-- Hard filters (authoritative pass set)
SELECT id, address, bedrooms, price,
       year, sea_view, latlon
FROM apartments
WHERE bedrooms >= 2
  AND price <= 3000;
```

Soft scoring then applies outside (service layer) or inside the DB as computed columns (see later sections), producing a weighted sum for ranking.

- *Default flexible reading (implicit preferences).* Absent rigid cues, treat the budget and min-bedrooms as soft, directional preferences. Under this reading, an apartment at \$3001 is "OK" with a small penalty; 3 bedrooms can outrank 2 if other criteria tie, especially when floor area is larger at the same price. A sketch:

```sql
WITH scored AS (
  SELECT *, -- apartments cols
    EXP(-GREATEST(0, price - 3000)
        / 200.0)          AS s_price,
    EXP(-GREATEST(0, 2 - bedrooms)
        / 1.0)            AS s_bedrooms,
    1.0 - EXP(-sqft/600.0)
                           AS s_space,
    EXP(-haversine_km(latlon, cbd)
        / 5.0)            AS s_cbd,
    CASE WHEN year >= 2018 THEN 1.0
      ELSE EXP(-(2018-year)/4.0)
    END                    AS s_recency,
    CASE WHEN sea_view
      THEN 1.0 ELSE 0.2
    END                    AS s_view
  FROM apartments
)
SELECT id, address, bedrooms,
       price, year, sea_view
FROM scored
ORDER BY
    0.30*s_price
  + 0.20*s_bedrooms
  + 0.15*s_space
  + 0.20*s_cbd
  + 0.10*s_recency
  + 0.05*s_view DESC
LIMIT 10;
```

This avoids "distance-to-target = 2 bedrooms" scoring, which would incorrectly penalize 3 vs 2. Instead, bedrooms use a soft minimum (non-decreasing utility after the threshold) and size uses a saturating "more is better" curve. For the explicit "prefer a smaller place if possible" variant, flip the direction on space and (optionally) bedrooms, e.g., use a soft maximum on `sqft` and add a small penalty for bedrooms above 2. See @sec:flex-vs-firm for the general formulation.

_Example B (hiring)._ Hard: location and role. Soft: skills and OSS.

```json
{ "query": { "bool": {
  "filter": [
    {"term":
      {"location.keyword": "Singapore"}},
    {"terms":
      {"title.keyword":
        ["Software Engineer", "SWE"]}}
  ],
  "must": [{ "script_score": {
    "query": {"match_all": {}},
    "script": {
      "params": {
        "w_skills": 0.6,
        "w_oss": 0.4,
        "q_skills": "Python"
      },
      "source": "..."
    }
  }}]
}}}
```

*Design properties.*
We adopt the following principles to align with both DB exactness and IR-style ranking:
+ *Safety of hard filters.* Adding a hard predicate can only shrink $"Pass"(Q)$; removing one can only expand it. Soft signals never admit tuples outside $"Pass"(Q)$ into the final set but only reorder those within it. This preserves the usual guarantees of crisp selection.
+ *Monotonic ranking signals.* Each soft scorer $f_i in [0,1]$ is calibrated such that higher means "better" w.r.t. the user's stated preference. Aggregation is monotone in each input (e.g., convex combination), so improving any single active signal (holding others fixed) cannot decrease the global score.
+ *Normalization across types.* Heterogeneous signals (numeric proximity, set containment, semantics) are mapped into a common $[0,1]$ scale to avoid a single type dominating due to units. This follows fuzzy membership-function practice @zadeh1965fuzzy @gupta2015fuzzy @fsql2000.
+ *Explainability.* Results expose both the boolean `hard_pass` and a per-field score breakdown. Users can see which hard constraints passed and how each preference contributed to the rank (see Section "Hybrid Boolean and Fuzzy Guarantees").

*Comparison to related semantics.*
- *Fuzzy SQL and soft predicates.* Languages like FSQL embed fuzzy conditions directly into SQL @fsql2000. #ProjectName instead separates concerns: crisp `WHERE` for must-haves, graded scorers for preferences, and an explicit, typed library of scorer families. This separation yields clearer guarantees and easier cross-backend serialization.
- *Probabilistic databases.* Probabilistic DBs model _data uncertainty_ and compute exact answers with probabilities @dalvi2007efficient. #ProjectName models _user preference uncertainty_: it keeps the data deterministic but attaches graded satisfaction signals to guide ranking. The two are complementary; in future work they could be combined by conditioning ranking on tuple-existence probabilities.
- *IR-style ranking.* IR uses scoring functions like BM25 and learned-to-rank @robertson2009bm25. #ProjectName generalizes this idea to heterogeneous structured attributes by providing per-type, normalized scorers and combining them with classical DB filtering.

*Common edge cases and their handling.*
- *Ambiguous numerics.* "around 30" becomes a soft numeric proximity (e.g., exponential decay) rather than a hard $[25,35]$ unless the user says "between 28 and 32 must". This avoids brittle cutoffs that exclude near-matches.
- *Disjunctive must-haves.* "Must be blue or green" maps to a single hard disjunction $"color" in {"blue","green"}$, not two separate soft preferences. "Prefer blue, green is okay" would instead make $"color"$ a soft categorical scorer whose target set is ordered (blue > green > others).
- *Missing values.* A missing attribute cannot satisfy a hard predicate. For soft scoring, missing can map to a small baseline (e.g., $alpha=0.1$) or be ignored for that scorer with explicit transparency to the user. This prevents accidental promotion of incomplete records.
- *Overlapping attributes.* If an input yields both a hard and soft condition on the same field (e.g., age), the soft scorer is calibrated around the hard boundary to provide intuitive ranking just beyond the cutoff, without double-counting.

*Mini-case studies.*
We present tiny, concrete IR snippets to emphasize how the split plays out.

_Case 1: Restaurants._ "Open now in Tiong Bahru; prefer spicy and outdoor seating."
- Hard: $"open_now" = "true"$, $"neighborhood" = "Tiong Bahru"$.
- Soft: tag containment for "spicy"; boolean bonus for $"outdoor_seating"$; distance decay to a user pin if provided.

_Case 2: Travel._ "Flights to Tokyo next weekend, ideally red-eye and aisle seat."
- Hard: $"dest" = "NRT/HND"$, $"date" in$ next-weekend.
- Soft: temporal proximity to preferred departure window; seat preference; airline loyalty similarity.

_Case 3: Friends (from @tab:schema)._ "Singapore friends, around 30, ideally into coffee or hiking." Hard: city; Soft: numeric proximity on age; set containment on hobbies with targets [coffee, hiking] and a small cross-tag semantic similarity for related tags (e.g., "trail running").

*Summary.*
Hard vs. soft semantics codify the difference between correctness-preserving constraints and preference-guided ranking. This split lets #ProjectName deliver (i) transparency through boolean pass plus score breakdown and (ii) portability across backends by emitting standard filters for must-haves and typed, normalized scorers for preferences.

== Firm vs. Flexible Constraints and Directional Preferences <sec:flex-vs-firm>

Users rarely mean "exactly this number"; they usually mean "what's better with minimal tradeoffs." #ProjectName operationalizes this by distinguishing:
- *Firm (hard) constraints*: explicit, truth-preserving guardrails (e.g., legal/compliance, identity, or clearly stated "must/never"). These populate $cal(H)$ and define $"Pass"(Q)$.
- *Flexible (soft) preferences*: directional utilities that reward "more is better" or "less is better" with diminishing returns. These populate $cal(F)$ and shape ranking within $"Pass"(Q)$.

*Directional vs. distance scoring.*
A common mistake is to use symmetric distance-to-target for attributes that are not targets but _thresholds_ or _directions_. For example, for bedrooms the description "2 bedrooms" typically means "at least 2"; a distance scorer centered at 2 would incorrectly rank 2 above 3. Instead we use _soft minimums/maximums_ and saturating utilities.

*Operator shapes (examples).* For a scalar $x$ and threshold $t$ with scale $tau>0$, a soft maximum ("at most $t$ is better") and soft minimum ("at least $t$ is better"):
$ "soft_max"(x; t,tau) = exp(-max(0, x - t) / tau), $
$ "soft_min"(x; t,tau) = exp(-max(0, t - x) / tau). $
For "more is better" with diminishing returns (e.g., floor area):
$ "saturating_more"(x; kappa) = 1 - exp(-x / kappa), $
and the "smaller is better" counterpart:
$ "saturating_less"(x; kappa) = exp(-x / kappa). $
All are normalized in $[0,1]$, monotone in the intended direction, and combine cleanly in the global score.

*Apartment example (default inference).*
Input: "2 bedrooms under \$3000 near downtown, ideally newer than 2018; sea view would be great."
- *Flexible defaults*: budget as $"soft_max"("price"; 3000,tau_p)$ so \$3001 is "OK" with a small penalty; min-bedrooms as $"soft_min"("bedrooms"; 2,tau_b)$ so 3 is not penalized; space as $"saturating_more"("sqft";kappa)$ to prefer bigger when price and other signals tie.
- *Resulting behavior*: if a 3BR is much larger and costs the same as a 2BR with otherwise identical attributes, the 3BR ranks higher. A symmetric distance-to-2 scorer would do the opposite, which contradicts typical human preferences.

*Explicit counter-preference (smaller is better).*
If the user adds "prefer a smaller place if possible (hate cleaning; heating is expensive)," flip the direction on size and optionally bedrooms:
$ f_("size") <- "saturating_less"("sqft"; kappa_s), $
$ f_("bedrooms") <- "soft_max"("bedrooms"; 2,tau_b'), $
so 1--2 bedrooms and lower area are rewarded (subject to any firm guardrails the user still requires). The rest of the pipeline is unchanged; only the operator family and/or weight for the affected fields is updated in the IR.

*When to choose firm vs. flexible.*
By default, #ProjectName treats numeric thresholds and counts as flexible unless the input contains unambiguous hard cues ("must", "absolutely no more than", "never", legal/safety constraints) or the application policy dictates firmness (e.g., compliance). This yields:
+ _Graceful near-miss handling_: \$3001 is not dropped; it's down-weighted.
+ _Human-aligned tradeoffs_: 3BR is not penalized vs. 2BR; larger floor area breaks ties in the intuitive direction.
+ _Override-friendly behavior_: explicit anti-preferences ("smaller if possible") simply switch operator direction and/or weights.

== Global Ranking Model

We define a global ranking score
$ s(r | Q) = sum_(i=1)^(m) w_i f_i (r[a_i], Q), $
with $w_i >= 0$ and $sum_i w_i = 1$,
where each field-level scorer $f_i$ maps a value (possibly vectorized) to $[0,1]$. The weights $w_i$ reflect user emphasis inferred from phrasing or interaction history. Example Python sketch:

```python
def exp_proximity(
  x: float, q: float, tau: float,
) -> float:
    return math.exp(
        -abs(x - q) / float(tau))

def jaccard(
  a: Iterable[object],
  b: Iterable[object],
) -> float:
    A, B = set(a), set(b)
    inter = len(A & B)
    union = len(A | B)
    return 0.0 if union == 0 \
        else inter / union

def global_score(
  record: dict[str, Any],
  scorers: dict[str, Callable[..., float]],
  weights: dict[str, float],
) -> float:
    return sum(
        weights[k] * scorers[k](record[k])
        for k in scorers)
```

= #ProjectName Methodology

== Query Interpretation

From a conversational turn $t$, we extract candidate attributes, values, and operators and ground them against the active schema. The parser emits a pair of products: (i) hard predicates $cal(H)={h_j}$ that define the authoritative pass set and (ii) soft scorers $cal(F)={f_i}$ that capture graded preferences with weights. The interpretation layer is explicitly _typed_: numeric phrases map to directional or symmetric proximity operators depending on cues ("under"/"at least" vs. "around"), set-valued phrases map to containment or Jaccard, boolean desires map to soft booleans, and spatial/temporal phrases map to decays relative to a context anchor (e.g., user location or current time). Unit normalization (e.g., "3k" $->$ 3000) and coreference resolution ("make that closer to 35") ensure that subsequent turns edit prior state rather than duplicating terms. When cues are ambiguous, conservative defaults prefer directional utilities for thresholds and moderate weights; explicit must/never phrases become hard predicates. All proposed terms are validated against the schema registry for type and operator support before entering the IR.

*Emitted products.*
- Hard predicates $cal(H)={h_j}$ capture crisp constraints (e.g., $"price" <= 100$; $"city" in {"Singapore"}$) that are evaluated in the database engine or search backend to form the pass set.
- Soft scorers $cal(F)={f_i}$ capture preferences (e.g., "ideally blue", "near downtown") as normalized $[0,1]$ utilities with interpretable parameters (e.g., $tau$ for decay rate) and are aggregated monotonically.

Weights are allocated by the LLM, which interprets linguistic emphasis ("must", "prefer", "ideally") to assign non-negative weights that are then capped and renormalized ($sum_i w_i=1$). Negation and conflicts are resolved transparently: a field will not simultaneously carry contradictory hard predicates; if both hard and soft are warranted (e.g., "at least 2 bedrooms" and "smaller preferred"), the soft scorer is calibrated around the hard boundary to avoid double-counting and to rank near-misses intuitively. The output is a backend-neutral intermediate representation (IR) consumed by the executor and serializers.

Ambiguity and robustness are addressed by conservative defaults and explicit user-visible edits. Threshold-like phrases default to directional operators with moderate decay scales; purely suggestive cues default to lower weights that can be increased interactively. When parsing yields conflicting signals (e.g., both "must" and "ideally" on the same field), the system prefers a single hard predicate and calibrates a soft scorer around the boundary to rank near-misses without double-counting. All proposed terms are validated against the schema registry before plan construction to ensure backend support and type correctness.

== Conversation-to-Query Translation and Cross-System Serialization

#ProjectName turns a multi-turn conversation into an intermediate representation (IR) that cleanly separates hard predicates (_MUST_) from soft, graded scorers (_SHOULD_) with weights. The IR is backend-agnostic and can be serialized into execution plans for multiple systems. While the design is cross-system, our proof-of-concept provides concrete adapters for PostgreSQL (SQL with UDFs and pgvector) and Elasticsearch (JSON query with `script_score`) @pgvector @elasticsearch_script_score.

=== Multi-turn C2Q pipeline

We maintain a conversational state $S_t = chevron.l cal(H)_t, cal(F)_t, bold(w)_t, cal(E)_t chevron.r$ at turn $t$, where $cal(H)$ are hard predicates, $cal(F)$ are soft scorers, $bold(w)$ are weights, and $cal(E)$ stores entity/slot memory and schema links.

+ Schema and context tracking. Load a schema map (columns, types, supported scorer families) and maintain a memory of referenced entities/values across turns (e.g., previous cities, ages, pronouns).
+ Attribute and operator extraction. From input $u_t$, detect attributes, candidate values, operators, and modality cues ("must", "prefer", negation). Normalize units (e.g., "\~30" $->$ numerical target, "near me" $->$ geo point).
+ Coreference and ellipsis resolution. Resolve pronouns and incomplete phrases against $cal(E)_(t-1)$ (e.g., "make that closer to 35" updates the prior age target).
+ State update as edits. Apply edits to the IR:
  - `add_hard`, `add_soft(field, scorer, params)`, `adjust_weight(field, Delta)`
  - relax (hard $->$ soft) or strengthen (soft $->$ hard)
  - delete/negate constraints when instructed
+ Consistency check. Validate that $cal(H)_t$ does not contain contradictory predicates and that all referenced fields exist in the active schema.
+ Weighting. The LLM assigns weights based on linguistic emphasis and intent; renormalize $sum_i w_i = 1$.
+ Planability check. Ensure each active soft scorer has an implementation for the target backend(s); fallback (e.g., lexical when embedding is unavailable).

This pipeline treats conversation as a sequence of edits to the IR: add, modify, or remove hard/soft terms; adjust weights; and relax or strengthen constraints with traceability. Coreference resolution and unit normalization ensure that follow-up turns ("make that closer to 35," "under 2.8k is fine") mutate prior parameters rather than creating duplicates. Before execution, the planner verifies that each active soft term has an emission strategy for the target backend(s) and falls back or demotes gracefully when capabilities are missing, preserving the semantics of the hard pass set.

*Intermediate Representation (IR).* We use a compact, backend-neutral IR:

```json
{ "table": "friends",
  "hard": [
    {"field": "city",
     "op": "in",
     "value": ["Singapore"]}
  ],
  "soft": [
    {"field": "age",
     "op": "gaussian",
     "params": {"q": 30, "sigma": 5},
     "weight": 0.6},
    {"field": "hobbies",
     "op": "containment",
     "params": {"target": ["hiking"]},
     "weight": 0.4}
  ],
  "k": 10
}
```

Example conversation $->$ IR: "friends around 30 in Singapore, ideally into hiking, techy background" maps to a hard filter on `city`, a Gaussian proximity scorer on `age`, set containment on `hobbies`, and embedding cosine similarity on `job_title`/`bio`. Weights reflect emphasis words ("ideally", domain salience, recency).

=== Proof-of-concept serialization: PostgreSQL (SQL)

Given pgvector for text embeddings @pgvector and simple UDFs for numeric proximity, the IR serializes to a single `SELECT` with a `WHERE` for $cal(H)$, computed columns for each soft scorer $f_i in cal(F)$, and an `ORDER BY` the weighted sum. Assume: (1) `friends(job_title_embed, bio_embed)` are unit-normalized `vector` columns, (2) `embed(text)` returns a `vector`, and (3) `<=>` is pgvector's cosine distance operator.

```sql
WITH scoped AS (
  SELECT id, name, city, age,
    hobbies, job_title_embed,
    bio_embed,
    exp(-abs(age - 30)/5.0)
      AS s_age,
    CASE WHEN 'hiking' = ANY(hobbies)
      THEN 1.0 ELSE 0.0 END
      AS s_hobbies,
    1.0 - (job_title_embed
      <=> embed('tech'))  AS s_job,
    1.0 - (bio_embed
      <=> embed('tech'))  AS s_bio
  FROM friends
  WHERE city = 'Singapore'
)
SELECT
  id, name, city, age,
  (0.45*s_age
   + 0.25*s_hobbies
   + 0.15*s_job
   + 0.15*s_bio) AS global_score
FROM scoped
ORDER BY global_score DESC
LIMIT 10;
```

Notes: (a) more faithful set similarity (e.g., Jaccard) can be implemented as a SQL/UDF; (b) if embeddings are not unit-normalized, convert distance to similarity via an appropriate transformation and clamp to $[0,1]$.

=== Proof-of-concept serialization: Elasticsearch (JSON + script_score)

For Elasticsearch, we place hard predicates under `bool.filter` and use `script_score` to compute the weighted sum of typed signals @elasticsearch_script_score. Numeric proximity uses an exponential decay; text similarity uses `cosineSimilarity` over dense vector fields @elasticsearch_cosine_similarity @elasticsearch_dense_vector. The query vector is produced by the same `embed` function used above and provided via `params`.

```json
{ "size": 10,
  "query": { "bool": {
    "filter": [
      { "term":
        { "city.keyword": "Singapore" }}
    ],
    "must": [{ "script_score": {
      "query": { "match_all": {} },
      "script": {
        "params": {
          "w_age": 0.45,
          "w_hobbies": 0.25,
          "w_job": 0.15,
          "w_bio": 0.15,
          "q_age": 30, "tau": 5.0,
          "q_vec": ["/* embed() */"]
        },
        "source": "..."
      }
    }}]
  }}
}
```

This preserves the same IR semantics: $cal(H)$ executes as precise filters; each $f_i in cal(F)$ contributes a normalized score; the global score is the weighted sum used for ranking. Additional backends simply implement the same IR-to-plan adapter without changing the conversation or scoring logic.

== Scoring Functions by Data Type

SoftQuery's typed scorer families provide calibrated, monotone utilities that map heterogeneous attributes into a shared $[0,1]$ space, enabling safe aggregation and intuitive tradeoffs across numeric, categorical, textual, temporal, spatial, and set-valued data. Rather than treating all preferences as symmetric distance-to-target, the system distinguishes threshold-like directions (e.g., "at most," "at least") from target-like affinities (e.g., "around"), selecting families such as `soft_max`/`soft_min` or exponential/Gaussian proximity accordingly. Each operator is normalized, oriented so that higher is always better with respect to the stated preference, and parameterized with interpretable scales (e.g., $tau$ for how quickly utility saturates or decays). This design aligns scoring with human phrasing, avoids unit dominance across fields, and supports consistent serialization to SQL/ES expressions and a Python evaluator for parity checks.

=== Numeric Fields

Numeric preferences are typically expressed either as thresholds ("under/below," "at least/over") or as targets ("around/close to"). We map threshold-like phrases to directional operators that penalize only on the dispreferred side---`soft_max` for at-most and `soft_min` for at-least---ensuring monotone, saturating utilities that align with how users trade off near misses. Target-like phrases are mapped to symmetric proximity families (`exp_proximity` or `gaussian`) whose decay scale controls how quickly utility falls as $|x-q|$ grows. Default scales are interpretable and type-aware (e.g., budgets: $tau = 0.05 t$ for "under $t$"; integer counts like bedrooms: $tau = 1$; targets: $tau = 0.1 q$), and all operators are normalized to $[0,1]$ with "higher is better" orientation. This prevents unit dominance across attributes and makes weighted aggregation safe and explainable. The same families serialize to SQL (`EXP(-GREATEST(...) / tau)`) and Elasticsearch (Painless math) and are implemented in the Python evaluator for parity. Importantly, we avoid symmetric distance for semantics that imply a one-sided threshold (e.g., "2 bedrooms" usually means "at least 2"), preventing counterintuitive penalties for 3 vs. 2.

For a numeric attribute $x$ and target $q$:
- Absolute proximity:
  $ f_("abs")(x; q, s) = max{0, 1 - |x - q| / s}. $
- Exponential decay:
  $ f_(exp)(x; q, tau) = exp(-|x - q| / tau). $
- Gaussian decay:
  $ f_(cal(N))(x; q, sigma) = exp(-(x - q)^2 / (2 sigma^2)). $
- Range proximity:
  $ f_("range")(x; [q_1,q_2], s) = max{0, 1 - "dist"(x,[q_1,q_2]) / s}. $
- Ratio (scale-invariant):
  $ f_("ratio")(x; q) = 1 - |x - q| / max(x, q). $

=== Categorical Fields

Categorical preferences vary from exact identity ("must be blue") to fuzzy affinities ("prefer dark colors"). We treat crisp identity and disjunctions as hard predicates when phrased as must-haves, and we expose soft categorical scorers when phrased as preferences. For soft scoring, we support exact-equality bonuses, ontology-aware similarity when the domain provides a taxonomy (e.g., region, product category), and label-embedding similarity to capture near-synonyms and visually/semantically adjacent classes (e.g., dark gray vs. black). Scores are clamped to $[0,1]$ and oriented so that preferred categories (or sets of categories) receive higher utility. The choice among signals is governed by schema capabilities: if no taxonomy or embeddings are available, we fall back to exact matches and small baselines; when embeddings exist, they provide graded preferences while the hard/soft split preserves auditability.

We use a mixture of signals:
- Exact match: $f(x; q) = bb(1)[x = q]$.
- Ontology/hierarchy: similarity via taxonomy distance (e.g., region, product category).
- Embedding similarity over labels: $f(x; q) = cos(phi(x), phi(q))$.

Black vs. dark gray example: even when neither equals "black", color embeddings place dark gray/navy closer to black than orange, yielding $f("dark gray"; "black") > f("orange"; "black")$.

=== Text Fields

Free-text attributes (names, titles, bios, descriptions) benefit from both lexical and semantic signals. Lexical ranking (e.g., BM25) excels at precise keyword cues and short queries, while dense embeddings capture paraphrases and broader topical affinity. #ProjectName allows hybridization by linearly combining these signals within the soft scorer library and normalizing them into the shared $[0,1]$ range. When a vector backend (e.g., pgvector) is present, cosine similarity is computed natively and converted to similarity if the operator returns a distance; otherwise, the system falls back to lexical-only scoring. This design preserves a single aggregation contract even as backends differ in capability, and it keeps text semantics from dominating unrelated numeric or set-valued preferences through normalization.

Text attributes use lexical and semantic signals:
- BM25/term overlap for precision on keywords @robertson2009bm25.
- Embedding cosine similarity for semantics: $ f(x; q) = (phi(x) dot phi(q)) / (||phi(x)|| dot.c ||phi(q)||). $
- Hybrid combinations (e.g., $0.5 dot "BM25" + 0.5 dot "cosine"$) are supported.

=== Boolean Fields

Binary attributes often appear as soft desires ("prefer outdoor seating," "ideally has sea view") even when they could be enforced as hard predicates. To avoid throwing away otherwise strong candidates, we model boolean preferences with a soft baseline: a match receives 1.0 and a non-match receives a tunable $alpha in [0,0.5]$, with missing values defaulting to $alpha$ for transparency. Phrasing controls whether the same attribute is treated as hard (e.g., "must be open now") or soft ("prefer open late"); the soft formulation improves ranking continuity and supports counterfactual explanations ("this item would rise if it had outdoor seating"). The parameter $alpha$ encodes the strength of the user's insistence and can be learned from interactions.

Boolean preferences apply a soft penalty instead of a hard zero:
$ f(x; q) = cases(1 & "if" x = q, alpha & "if" x != q), $
with $0 <= alpha <= 0.5$ tuned by emphasis.

=== Sets and Lists

Set-valued attributes (tags, skills, hobbies) naturally invite overlap-based utilities. We use containment when the query enumerates desired elements ("ideally hiking or coffee"), scoring by $|A inter B|\/|B|$ to reward covering the wish list; we use Jaccard when the intent is "overall overlap," scoring by $|A inter B|\/|A union B|$. For semantic tag spaces, we can embed labels and average pairwise cosines to credit near-misses (e.g., "trail running" toward "hiking"). All scores are normalized to $[0,1]$ and inexpensive to compute, with SQL UDFs or ES scripts for portability. This family yields intuitive explanations ("covered 2 of 3 desired tags") and combines well with numeric or spatial preferences in the global score.

For sets $A$ (record) and $B$ (query):
- Jaccard similarity: $f = |A inter B| / |A union B|$.
- Containment preference: $f = |A inter B| / |B|$ when $B$ enumerates desired tags.

For semantic tags, embed elements and average pairwise cosine similarities.

=== Temporal and Spatial Fields

Temporal and spatial preferences are ubiquitous and benefit from calibrated decays. For time, a recency decay $f(t)=exp(-(t_("now")-t)\/tau)$ maps newer items to higher utility with interpretable half-lives via $tau$; when users specify target windows ("around Friday night"), symmetric proximity centered at the target timestamp is more faithful. For space, we compute great-circle distance (haversine) from a user-provided center and apply an exponential decay with scale $rho$ that encodes a "comfort radius." Hard geofences (e.g., "must be in Singapore") remain in $cal(H)$, while distance preferences stay soft to rank nearby items first without dropping near-misses. Both operators are closed-form, normalized, and serialize cleanly to SQL/ES; they compose with other signals without unit conflict.

Temporal:
- Recency decay: $f(t) = exp(-(t_("now") - t)\/tau)$.
- Proximity to target date: Gaussian around $q_t$.

Spatial:
- Distance decay using haversine distance $d$: $f = exp(-d\/rho)$.
- Region membership provides a boost even outside exact polygon boundaries.

== Weighting Strategies

Weight and operator assignment is driven by two complementary sources, with a consistent normalization and safety policy:
- LLM-assigned weights and operator choices. The LLM receives the schema (fields, data types, and supported operator families per entity) alongside the user's utterance and any available context (e.g., location, current time). It interprets intent to select operator families and assign preliminary weights, which are then validated against the schema and renormalized. By default, we cap any single weight at $0.7$ to avoid dominance and renormalize so $sum_i w_i = 1$. The LLM also distinguishes hard requirements from soft preferences based on linguistic emphasis (e.g., _must/only_ $->$ hard predicate; _prefer/ideally/around_ $->$ soft term).
- Learned updates from interactions. From clicks or pairwise preferences, fit a simple logistic regression or pairwise-ranking model on per-field scores to adjust $w_i$ online while retaining non-negativity and normalization. Hard predicates remain unaffected by learning to preserve guarantees.

Concretely, given extracted candidate soft terms ${f_i}$ with raw weights ${tilde(w)_i}$ from the LLM:
$ w_i <- min(tilde(w)_i, 0.7), quad w_i >= 0, quad sum_i w_i = 1. $
If a backend lacks support for a chosen operator (e.g., due to schema constraints), we either (i) substitute with the closest supported family (e.g., `gaussian` $->$ `exp_proximity`) or (ii) drop the term and renormalize, surfacing the change to the user.

Operator and weight assignment algorithm (sketch):

```python
def parse_query(
  text: str,
  context: dict[str, Any] | None,
  schema: SchemaRegistry,
) -> SoftQueryIR:
  # Build a schema description for the LLM
  schema_desc = schema.describe()

  # The LLM receives the full schema and
  # user utterance, then reasons about
  # intent to produce structured output.
  system_prompt=SYSTEM_PROMPT.format(
    schema=schema_desc)
  agent = Agent(
    model,
    system_prompt=system_prompt,
    result_type=ParsedIR,
  )
  result = agent.run_sync(
    f"Query: {text}\nContext: {context}")

  # Validate against schema and normalize
  ir = schema.validate(
    to_softquery_ir(result.data))
  Z = sum(t.weight for t in ir.soft)
  for t in ir.soft: t.weight /= Z
  return ir
```

By delegating intent interpretation entirely to the LLM, the parser generalizes across domains and phrasings without brittle keyword matching, while the schema validation and weight normalization pipeline ensures that the resulting IR is always well-formed and safe.

== Execution Model (Schema-Time vs Runtime)

#ProjectName balances portability and performance by dividing responsibilities between schema-time declarations and runtime activation. At schema-time, developers register fields, data types, and candidate scorer families, which anchors type safety, enables indexing/UDF setup, and documents intended operator semantics. At runtime, the parser selects a small subset of terms and assigns weights based on the current utterance and context, yielding compact per-query plans that only compute what is needed. This split mirrors established IR/DB practice: capability provisioning up front, intent-specific plan construction on demand, and a clear contract for serializer backends. Crucially, the executor enforces that the hard pass set is evaluated first and that soft scoring and aggregation are applied only to surviving rows, preserving crisp guarantees while enabling graded ranking.

Two assignment stages:
- Schema-time: declare candidate scorer families per column (e.g., salary $->$ \{absolute, ratio\}), enabling indexing/UDFs (e.g., pgvector for text) and optional UDF installs for normalized scorers (e.g., `soft_min`, `soft_max`, containment).
- Runtime: the parser activates a subset and assigns weights based on the current query; the planner validates operators against the registry, selects a backend (SQL/ES/service layer), and materializes an execution plan that computes per-term scores and a monotone weighted sum.

This hybrid balances efficiency (predeclared operators) with flexibility (intent-specific activation). In-database execution uses UDFs and indexes; a service layer can compute scores externally when DB support is limited. Capability detection prefers UDF mode when functions are present (short, auditable SQL) and falls back to portable expressions otherwise, keeping semantics identical.

*Planner algorithm (sketch).*

```python
def plan_and_execute(
    ir: SoftQueryIR,
    backends: Any,
    schema: SchemaRegistry,
    cache: dict[str, Any],
) -> list[dict[str, Any]]:
  # 1) Validate & normalize
  ir = schema.validate(ir).normalized()
  # 2) Capability detection
  supported = {
    t.id: schema.supports(
      ir.entity,
      t.field,
      t.op
    )
    for t in ir.soft
  }
  if not all(supported.values()):
    ir = substitute_or_drop(ir, schema)
  # 3) Backend selection
  if backends.sql.available:
    return sql_execute(sql_serialize(ir))
  if backends.es.available:
    return es_execute(es_serialize(ir))
  # 4) Service-layer fallback
  return python_evaluate(ir, cache)
```

*Caching, stability, and relaxation.*
The executor caches query embeddings and resolved context (e.g., `context.user_geo`) across turns to avoid recomputation, and uses numerically stable formulations in SQL/ES (`EXP(-GREATEST(...)/tau)`; clamped divisions for set functions). Missing values never satisfy hard predicates and map to conservative baselines for soft terms (e.g., $alpha$ for booleans, $0$ for containment), ensuring transparency and avoiding silent promotion. When $"Pass"(Q)=nothing$, the planner proposes relaxations ordered by estimated selectivity impact (e.g., widen a numeric bound, demote the least-emphasized hard predicate to a soft term) and records accepted changes for auditability. Cross-backend parity is enforced by comparing a sample of Python-evaluated scores to SQL/ES outputs within small tolerances; discrepancies trigger a registry check to ensure emitted operators remain in the normalized $[0,1]$ range. Finally, top-$k$ selection may leverage backend-native early termination (e.g., ES block-max) or a service-layer threshold algorithm (TA/NRA) when executing in Python, without altering the monotone aggregation semantics.

== Hybrid Boolean and Fuzzy Guarantees

We return both a boolean hard pass and a soft global score.
Let

$ H(r | Q) = and.big_(j) h_j (r[a_j], Q) in {0,1} $

and

$ quad s(r | Q) = sum_i w_i f_i (r[a_i], Q). $
Execution evaluates $H$ first, then computes $s$ for ranking. Results are annotated with both. Python sketch:

```python
def evaluate(
  record: dict[str, Any],
  hard_preds: list[Callable[..., bool]],
  soft_scorers: dict[str, Callable[..., float]],
  weights: dict[str, float],
) -> dict[str, Any]:
  hard_pass = all(h(record) for h in hard_preds)
  scores = {
    k: f(record)
    for k, f in soft_scorers.items()
  }
  global_score = sum(
    weights[k] * scores[k]
    for k in scores
  )
  return {
    "hard_pass": hard_pass,
    "soft_scores": scores,
    "global_score": global_score,
  }
```

In practice, this separation allows the system to return both an auditable boolean pass indicator and an interpretable per-field contribution vector alongside the global score. Front-ends can render this breakdown to justify rankings ("age proximity contributed 0.34," "hobby containment contributed 0.41"), and users can adjust weights or demote/promote terms without altering the hard constraints. When the hard pass set is empty, the system proposes visible relaxations (e.g., widen a range, demote the least-emphasized hard predicate) and records the change for reproducibility.

= Prototype Implementation

== System Architecture

The prototype is a modular pipeline with well-isolated components connected by a typed, backend-neutral IR. This separation allows us to evolve conversation understanding, scoring, and execution independently while preserving auditability and cross-backend parity. At a high level, the _Schema Registry_ declares fields, types, and candidate scorer families (operator catalog) per entity; the _Parser_ (LLM-based) converts the utterance and context into an IR containing hard predicates and soft terms with proposed weights; the _Planner/Serializers_ validate capabilities and emit executable plans for SQL or Elasticsearch; and the _Evaluator_ provides a pure-Python oracle used for testing and as a service-layer fallback. An _Explainer/Relaxer_ surfaces per-term contributions and proposes principled relaxations when the hard pass set is empty.

// Note: The TikZ diagram from the LaTeX version is omitted here.
// A Typst diagram library (e.g., fletcher) could be used to recreate it.

*Components.*

*Schema Registry.* Declares each field's data type (numeric, boolean, set, spatial, temporal, text) and allowed operator families. This prevents emitting unsupported terms and guides default parameterization (e.g., decay scales).

*NL Parser.* The parser receives the schema (fields, data types, supported operator families) and the user's utterance, and uses an LLM to interpret intent and produce a structured IR. The LLM selects operator families, assigns parameters and weights, and distinguishes hard requirements from soft preferences. The resulting IR is validated against the schema registry and weights are normalized. This approach generalizes across domains and phrasings without brittle keyword matching.

*IR.* A compact object recording entity, $k$, context, $cal(H)$, $cal(F)$ with parameters and weights, and aggregation type. IRs are immutable snapshots for explanation and auditing.

*Planner/Serializers.* Validate capabilities against the registry, then emit either a single SQL `SELECT` (hard predicates in `WHERE`, soft terms as computed columns, weighted sum in `ORDER BY`) or an ES query (`bool.filter` for hard predicates, `script_score` for the weighted sum). Capability detection prefers UDFs when available and falls back to portable expressions otherwise.

*Evaluator.* Computes hard_pass, per-term scores, and global score in Python with the same formulas as the serializers, serving both as a reference for parity tests and as a service-layer fallback when no backend is available.

*Explainer/Relaxer.* Surfaces per-field contributions and proposes principled relaxations when $"Pass"(Q)=nothing$ (e.g., widen a numeric range, demote the least-emphasized hard predicate), always requiring user confirmation and recording the change.

*Data flow and state.*
The system treats a conversation as a sequence of IR edits: add/remove hard/soft terms, adjust parameters, and reweight. Context (e.g., user location) and cached artifacts (e.g., query embeddings) are threaded through the pipeline. Backends execute plans close to data to minimize movement; the service layer aggregates, explains, and logs decisions for reproducibility.

== Example Queries

These examples illustrate how natural-language phrases are mapped into a combination of crisp hard predicates and typed soft scorers with weights, and how the same intermediate representation drives equivalent plans across backends. We emphasize the contrast between threshold-like constraints (encoded with directional operators) and target-like affinities (encoded with symmetric proximity), and we show how additional signals (e.g., spatial or set containment) contribute transparently to the global score. Each example can be edited interactively by adjusting weights or swapping operator families without changing the underlying hard pass set.

Examples:
- "friends similar in age to me": hard: none or $"age" in ["me"-5, "me"+5]$; soft: $f_(exp)("age"; "me", tau)$. Weights emphasize age and possibly location if mentioned.
- "colleagues who work in tech and live nearby": hard: $"occupation" in$ Tech; soft: text(title, bio) semantic similarity to "tech", spatial distance decay from user location.

Illustrative scoring call:

```python
scorers: dict[str, Callable[..., float]] = {
  "age": lambda r: exp_proximity(
    r["age"],
    me_age,
    tau=5,
  ),
  "location": lambda r: math.exp(
    -haversine(r["latlon"], me_latlon)
    / 10.0
  ),
  "bio": lambda r: cosine(
    embed(r["bio"]),
    embed("tech"),
  ),
}
weights: dict[str, float] = {
  "age": 0.5,
  "location": 0.3,
  "bio": 0.2,
}
```

== Implementation Details and Code Mapping

Our prototype is implemented in Python with a minimal, typed IR and a calibrated scorer library. The following components correspond to the methodology described above (file paths reference our open-source prototype):
- IR and normalization: `SoftQueryIR`, `SoftTerm`, and `HardPredicate`; weight normalization ensures $sum w_i=1$ and $w_i >= 0$.
- Scorer families: directional and symmetric numeric utilities, temporal recency, spatial decay, set similarity, and soft booleans; all produce values in $[0,1]$.
- Evaluator: computes `hard_pass`, per-term scores, and global score by weighted sum; used for parity tests against serializer emissions.
- Serializers: backend adapters for SQL (PostgreSQL) and Elasticsearch; hard predicates compile to precise filters, soft terms to computed columns or painless script contributions, aggregated as a weighted sum.
- Schema registry: validates that a field supports a chosen operator family; prevents emitting operators not supported by the backend.
- Parser: LLM-based parser that receives the schema and utterance, interprets intent, and emits a validated IR.

A compact end-to-end example:

```python
from softquery import (
  SchemaRegistry,
  NLParser,
  SQLSerializer,
  ESSerializer,
)

schema = SchemaRegistry.default()
parser = NLParser(schema)

text = ("friends around 30 in Singapore"
        ", ideally into hiking.")
ir = parser.parse(text, context={
  "user_geo": (1.29027, 103.851959)})

sql = SQLSerializer(schema)
es  = ESSerializer(
  index_name="friends",
  schema=schema,
)
print(sql.serialize(ir)[:240])
print(
  es.serialize(ir)["query"]["bool"].keys()
)
```

This program produces a hard city filter and two soft terms (age proximity and hobby containment), then serializes to both SQL and Elasticsearch with matched semantics (cf. Sections 5.2--5.3).

= Evaluation

== Datasets and Setup

We evaluate #ProjectName on a synthetic "Friends" dataset designed to exercise heterogeneous attribute types and the corresponding fuzzy scorer families. Records are generated by sampling: (1) names from a multicultural pool; (2) ages from a clipped normal distribution ($mu=34$, $sigma=12$, clipped to $[18,75]$); (3) cities from a curated list of Asia-Pacific cities with fixed geocoordinates; (4) hobbies from a catalog of 30 tags (1--4 per user); (5) job_titles from a list of 200 common roles; (6) short bios by templating and paraphrasing role- and hobby-specific phrases; and (7) is_active from a Bernoulli(0.7). We evaluate table sizes $N in {10"k", 50"k", 100"k"}$ to study latency and ranking stability as scale increases.

#figure(
  table(
    columns: (auto, auto, auto, 1fr),
    stroke: none,
    table.hline(),
    table.header([*Column*], [*Type*], [*Example*], [*Soft scorer families*]),
    table.hline(),
    [`id`], [integer], [$1..N$], [none (identifier)],
    [`name`], [text], [Ava Tan], [lexical, embedding cosine],
    [`age`], [numeric], [$18..75$], [absolute/gaussian prox., ratio],
    [`city`], [categorical], [Singapore, ...], [exact, ontology, label embed.],
    [`latlon`], [spatial], [$(1.29, 103.85)$], [haversine distance decay],
    [`hobbies`], [set\<text\>], [\[hiking, ...\]], [Jaccard, containment, sem. set],
    [`job_title`], [text], [Software Eng.], [lexical, embedding cosine],
    [`bio`], [text], [loves hiking...], [lexical, embedding cosine],
    [`is_active`], [boolean], [true/false], [soft boolean with penalty],
    table.hline(),
  ),
  caption: [Schema of the synthetic Friends dataset and representative fuzzy scorer families per column.],
) <tab:schema>

To make the dataset concrete, @tab:samples shows five illustrative rows (free-text truncated). Latitude/longitude are fixed per city; user-specific proximity is captured via distance-based scorers at query time.

#figure(
  scope: "parent",
  placement: top,
  table(
    columns: (auto, auto, auto, auto, auto, auto, auto, 1fr, auto),
    stroke: none,
    align: (center, left, left, center, left, left, left, left, center),
    table.hline(),
    table.header([*id*], [*name*], [*city*], [*age*], [*latlon*], [*hobbies*], [*job_title*], [*bio*], [*act.*]),
    table.hline(),
    [1],
    [Ava Tan],
    [Singapore],
    [29],
    [(1.29, 103.85)],
    [\[hiking, music\]],
    [Data Analyst],
    [enjoys hiking, coffee...],
    [T],
    [2],
    [Liam Chen],
    [Taipei],
    [41],
    [(25.03, 121.56)],
    [\[cycling, coffee\]],
    [Product Mgr.],
    [building consumer apps...],
    [T],
    [3],
    [Noor Ali],
    [Kuala Lumpur],
    [35],
    [(3.14, 101.69)],
    [\[cooking, reading\]],
    [Teacher],
    [passionate about books...],
    [F],
    [4],
    [Kai Nguyen],
    [Ho Chi Minh],
    [27],
    [(10.82, 106.63)],
    [\[gaming\]],
    [Software Eng.],
    [backend services...],
    [T],
    [5],
    [Mei Lin],
    [Hong Kong],
    [33],
    [(22.32, 114.17)],
    [\[yoga, travel\]],
    [Designer],
    [user-centered design...],
    [T],
    table.hline(),
  ),
  caption: [Five example records from the Friends dataset. Textual fields are truncated for space.],
) <tab:samples>

Workload. We construct natural-language queries covering numeric proximity (e.g., "close to age 30"), spatial preference ("near downtown Singapore"), categorical desire ("prefer tech roles"), and interest overlap ("ideally into hiking or coffee"). Unless stated otherwise, we generate 200 queries and collect pairwise preference judgments for the top-10 results per query to compute ranking metrics.

Setup. Text fields (`name`, `job_title`, `bio`, and hobby labels) are embedded with a sentence-transformer model @reimers2019sentencebert; embeddings are stored with a vector index (e.g., HNSW via pgvector @malkov2018hnsw @pgvector). Hard predicates execute with standard SQL indexes where applicable. Numeric and temporal scorers use lightweight UDFs; spatial proximity uses haversine distance with a tunable decay radius. For each query, we first evaluate hard predicates to prune, then compute active soft scorers and aggregate the global score $s(r|Q)$.

== Baselines

We benchmark #ProjectName against commonly deployed approaches that represent different corners of the design space. First, an NL2SQL translation baseline executes only crisp `WHERE` clauses inferred from the utterance, with no graded ranking beyond deterministic ordering (e.g., by `id`). This stresses the brittleness of hardening soft cues into ranges or exact matches, and often leads either to empty results or to large, unranked pass sets. Second, a pure embedding baseline computes dense vectors over concatenated textual attributes and ranks by cosine similarity; this captures semantics in free text but is agnostic to the typed nature and directionality of structured attributes (e.g., prices, counts, dates). Third, a keyword IR baseline ranks with BM25 over the same textual fields while applying any structured predicates as boolean filters; this tends to favor lexical overlap and struggles when the salient cues are numeric proximity or directional constraints. Across all baselines we follow best practices for each family (embedding model choice per @reimers2019sentencebert, BM25 defaults per @robertson2009bm25), and we keep schema-time indexes comparable (e.g., vector indexes for embedding baselines, B-tree/GiST for structured columns) to isolate the effect of query semantics rather than indexing alone. Where relevant, we also include an optional hybrid text baseline that linearly combines BM25 and cosine on text attributes; despite improving over single-modality text ranking, it remains limited on typed, non-text preferences and lacks the hard/soft semantics of #ProjectName.

== Metrics

We evaluate ranking quality with NDCG\@k and MRR computed against human preference judgments collected per query, where relevance labels reflect perceived alignment to the natural-language intent rather than strict logical satisfaction. NDCG\@k measures the quality of the entire top-$k$ ordering with graded relevance and logarithmic discounting, making it well-suited for lists where multiple items are acceptable but differ in desirability @jarvelin2002ndcg. MRR emphasizes the position of the first highly relevant item, which is important for interactive scenarios where users pick a single result. We also report pairwise win-rate from blind A/B comparisons of two top-$k$ lists per query to capture overall user preference without requiring absolute labels. For systems analysis, we break down latency into (i) hard predicate evaluation, (ii) soft scorer computation by type (numeric, set, spatial, temporal, vector), and (iii) aggregation/sorting. To ensure robustness, we compute bootstrap confidence intervals over queries and apply paired tests for statistical significance when comparing systems; when judgments are collected from multiple annotators, we measure inter-annotator agreement and adjudicate disagreements before metric computation. Finally, we validate cross-backend parity by comparing the Python evaluator's global scores to those produced by SQL/ES serialization on the same records, accepting small numeric tolerances due to floating-point differences.

== Results

Across synthetic and semi-synthetic utterances that mix structured and unstructured cues, #ProjectName consistently improves ranking quality relative to NL2SQL and text-only baselines. On queries with explicit directional numerics (e.g., "under \$3000," "at least 2 bedrooms," "around age 30"), we observe substantial NDCG\@10 gains over embedding-only retrieval, which lacks calibrated utilities for one-sided constraints. On utterances dominated by text semantics (e.g., preferences in bios or job titles), #ProjectName matches hybrid text baselines and often exceeds them when even mild numeric or set preferences are present. Ablations confirm that type-aware operator families drive these improvements: replacing soft minima/maxima with symmetric proximity degrades results for threshold-like intents, and removing set-containment scorers harms queries that enumerate desired tags. Weight sensitivity sweeps show graceful degradation: capping any single weight at 0.7 and normalizing yields stable ordering, while interaction-derived reweighting produces monotonic improvements. From a systems perspective, latency remains acceptable on tables up to 100k rows when (i) hard filters reduce candidate sets by 10--90%, (ii) vector similarities are indexed (e.g., HNSW via pgvector), and (iii) numeric/set/temporal scorers remain cheap closed-form computations. Backend parity checks show near-identical global scores across Python/SQL/ES implementations, validating that the IR and serializer contracts preserve semantics.

= Discussion

== Strengths and Limitations

*Strengths.* #ProjectName offers a principled separation of concerns between correctness-preserving filtering and preference-guided ranking. By promoting a typed catalog of scorer families (directional minima/maxima, symmetric proximity, set similarity, temporal recency, spatial decay) with normalized $[0,1]$ semantics, it avoids unit-mismatch pathologies and keeps aggregation monotone and interpretable. The hard/soft split provides auditability and compliance guarantees for must-haves while enabling fuzzy, human-aligned tradeoffs for should-haves. An explicit intermediate representation (IR) decouples conversation understanding from execution, making the approach portable across backends (SQL, Elasticsearch) and allowing a Python evaluator to serve as a parity oracle. The design is extensible: new fields opt into scorer families at schema-time, and runtime query interpretation activates just the needed terms with weights derived from cues or learned from interactions. Explanations are straightforward because per-term contributions are visible and directly tied to attribute semantics.

*Limitations.* The approach incurs additional runtime work compared to pure boolean filtering, especially when candidate sets are large and scorers include vector similarities or spatial distances. Operator calibration (e.g., selecting $tau$ for soft_max or soft_min) can be domain-dependent; poor defaults may under- or over-penalize near misses. Natural-language parsing remains ambiguous: distinguishing "must" from "prefer," or "around 30" from a strict range, can be error-prone without clear cues, and weight estimation is sensitive to phrasing. Backend feature gaps (e.g., lack of vector support) may require approximations or demoting terms. We mitigate these with (i) a schema registry that validates operator availability and enforces type-appropriate choices, (ii) weight caps and normalization to reduce dominance by any single signal, (iii) schema-aware LLM prompting that guides the model toward conservative, well-calibrated operator choices, (iv) cross-backend parity tests via a pure-Python evaluator, and (v) a visible relaxation loop that preserves user control when the hard pass set empties. Ultimately, ambiguity is a human factor; the system's transparency and editability are intended to keep users in the loop to correct misinterpretations quickly.

== Performance Characteristics

At a high level, end-to-end latency decomposes into (i) hard predicate evaluation to produce the authoritative pass set, (ii) computation of active soft scorers on surviving rows, and (iii) aggregation and top-$k$ selection. Let $N$ be table size and $p$ the selectivity of hard predicates; the scorer stage touches roughly $p N$ rows. Per-row cost is the sum of active term costs: directional and symmetric numeric utilities are constant-time; temporal recency is constant-time; spatial decay requires a haversine evaluation per row; set containment scales with the number of desired tags (typically tiny); vector similarity is linear in embedding dimension unless served by an ANN index. Thus, total cost is dominated by $p N$ times the mix of term costs, with vector and spatial terms most impactful when $p$ is high.

Pushdown matters. In SQL, mapping soft terms to computed columns inside a CTE and ordering by a weighted sum minimizes application I/O, benefits from predicate pushdown, and allows the planner to leverage available indexes. In Elasticsearch, placing crisp predicates under `bool.filter` prunes early; a `script_score` then computes the weighted sum per surviving document. When text similarity is involved, native vector operators and approximate indexes (e.g., HNSW in pgvector) reduce the cost of retrieving candidates before applying additional soft terms. For repeated workloads, precomputing or materializing heavy features (e.g., normalizing numeric utilities for frequently queried thresholds) can trade storage for latency.

Early termination and top-$k$ techniques further reduce work. Because #ProjectName aggregates monotone, non-negative, normalized scores, classic threshold algorithms (TA/NRA) can bound the best possible score for unseen rows and stop when no candidate can enter the top-$k$ @fagin2001ta. In lexical settings, WAND/Block-Max WAND prune with upper bounds at the posting-list level @broder2003wand @ding2011bmw. While vanilla SQL lacks listwise preordering per scorer, a service-layer executor can implement TA by maintaining partial lists (e.g., pre-sorted by individual terms) and short-circuiting once the threshold is met; in ES, block-max and field-capped strategies can lower the number of full script evaluations. Practical heuristics---such as evaluating cheap terms first to establish strong partial sums, or skipping expensive terms for candidates whose best-case bound cannot beat the current minimum---deliver measurable savings without changing ranking semantics.

Scaling considerations differ by backend. In-DB execution minimizes data movement and centralizes query planning but is constrained by available UDFs and function inlining; script-based ES execution is flexible and benefits from inverted indexes and block-level bounds but pays per-document script costs. Vector terms require careful tuning (e.g., HNSW `efSearch`/`M` parameters) to navigate the recall--latency tradeoff; we favor using vector indexes to shortlist semantic candidates and then applying the full weighted aggregation over a pruned set. Finally, throughput improves with batching (evaluating multiple queries amortizes I/O) and with caching of intermediate artifacts (e.g., query embeddings, resolved context such as geocenters). In all cases, the hard/soft split is performance-positive: tighter hard predicates reduce $p$, which linearly reduces the cost of soft scoring without compromising result quality.

== Future Directions

*Learning operator selection and weights.*
We plan to close the loop with interaction signals (clicks, dwell, pairwise preferences) to adapt both operator families and weights per field. Lightweight online learning can update $bold(w)$ without retraining the parser, while bandit-style exploration can compare candidate operators (e.g., `soft_min` vs. `exp_proximity`) under safety constraints.

*Explainability and counterfactuals.*
Beyond per-field score breakdowns, we will surface counterfactuals ("what minimal change would promote item $r$ by $k$ positions?") and contrastive explanations ("why did $r_1$ outrank $r_2$?"). These derive directly from monotone, normalized scorers and can improve trust and editability.

*Cost-aware execution and pushdown.*
Integrate scorer costs into planning: push cheap scorers down; pre-prune with tight hard predicates; short-circuit on partial sums when an upper bound cannot beat the current top-$k$. In SQL, use UDFs or materialized features for heavy operators; in ES, prefer native functions where available @elasticsearch_script_score.

*Diversity and group constraints.*
Extend aggregation with diversity-aware post-processing or constraints (e.g., enforce coverage across categories) without violating hard predicates. This is valuable in recommendation-like use cases where redundancy harms utility.

*Joins and multi-entity scoring.*
Generalize the IR to multi-table schemas and join predicates. Hard join keys remain crisp; soft scoring can apply to attributes across joined entities. Prior work on query relaxation for joins @koudas2006relaxing @martinenghi2014taxonomy offers principled lattices for widening when necessary.

*Robustness, safety, and policy.*
Support application-level policies that always produce hard constraints (e.g., compliance filters), enforce maximum weight caps per field, and audit logs that record both hard predicates and the soft scoring recipe that produced a ranked list.

*Evaluation at scale.*
Move from synthetic to public/tabular benchmarks and real datasets; measure parity between backends (Python evaluator vs. SQL/ES), sensitivity to operator parameters, and stability under schema drift.

*Modeling richer modalities.*
See below for media extensions; the same hard/soft split and $[0,1]$ normalization carry over to image/audio/video embeddings and their metadata.

=== Media queries

Extending to richer media follows the same hard/soft separation. For images, CLIP-style vision--language embeddings enable cosine-similarity scorers between an image field and a text or image query, supporting intents like "prefer photos with a beach at sunset" while keeping structural metadata (e.g., location, date) as hard predicates @radford2021clip. For audio, wav2vec 2.0 or log-mel spectrogram features allow preferences such as "prefer clear speech" or "upbeat music," again combined with hard filters on duration, language, or capture device @baevski2020wav2vec2. For video, segment-level embeddings can be pooled (mean/max or learned attention) and compared to query descriptors; temporal alignment windows can be expressed as soft proximity in time. In all cases, the normalized $[0,1]$ utilities make multimodal similarities commensurate with numeric, boolean, and set-valued signals, and vector indexes (e.g., HNSW) can shortlist candidates before full re-scoring. This preserves auditability for must-haves while unlocking graded, cross-modal preferences in ranking.

= Conclusion

#ProjectName reframes natural-language querying over structured data as a composition of crisp selection and calibrated preference scoring. By separating hard predicates (the authoritative pass set) from typed, normalized soft scorers aggregated by a monotone function, the system preserves the verifiability of SQL while capturing the graded intent present in everyday language. This design avoids brittle zero-result failures, supports principled relaxation when necessary, and exposes transparent per-field contributions for explanation and interactive reweighting.

Our Python prototype demonstrates that this abstraction is practical: a small library of operator families (directional thresholds, symmetric proximity, temporal/spatial decay, set similarity, soft booleans), a minimal schema registry, and two serializers (SQL, Elasticsearch) suffice to implement faithful backends with matched semantics. The same IR also supports a purely in-Python evaluator for parity testing and debugging. While our evaluation uses a synthetic but heterogeneous dataset, the methodology generalizes to real applications that blend compliance-style guardrails with nuanced preferences.

Future work will deepen learning from interactions to refine weights and operator choices, extend the IR to joins and diversity constraints, and integrate cost-aware planning for large-scale deployments. We expect #ProjectName to complement NL2SQL and hybrid search stacks: NL2SQL contributes crisp filters, while #ProjectName adds type-aware, auditable ranking that better reflects how users actually express tradeoffs.

= Acknowledgments

We are grateful to FHH for the initial spark: a physician-facing fuzzy search scenario that motivated the hard/soft split and the need for directional, type-aware scorer families. We also thank colleagues and collaborators who provided feedback on early drafts, experiments, and design tradeoffs. Any errors or omissions remain our own.

= GenAI Usage Disclosure

GenAI tools (RooCode with Claude 4 Sonnet and GPT 4.1, Overleaf's AI suggestions, Chat GPT, etc) have been used to debate the merits of the project, determine the novelty of the system, aid in the design, generate library code, perform code reviews, and suggest and make edits in all parts of the paper (e.g., help to make the abstract shorter). Gen AI search (Chat GPT with Search) was used to discover relevant references for the paper.
