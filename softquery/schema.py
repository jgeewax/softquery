from __future__ import annotations

from typing import Literal

from pydantic import BaseModel, Field


DataType = Literal["numeric", "boolean", "set", "spatial", "temporal", "text"]


class FieldDef(BaseModel):
    name: str
    dtype: DataType
    ops: set[str] = Field(default_factory=set)


class SchemaRegistry(BaseModel):
    """
    Minimal schema/validation layer used by parsers and serializers to
    validate operator availability per field and entity.
    """

    entities: dict[str, dict[str, FieldDef]] = Field(default_factory=dict)

    def dtype_of(self, entity: str, field: str) -> DataType | None:
        fd = self.entities.get(entity, {}).get(field)
        return fd.dtype if fd else None

    def supports(self, entity: str, field: str, op: str) -> bool:
        fd = self.entities.get(entity, {}).get(field)
        return bool(fd and op in fd.ops)

    @classmethod
    def default(cls) -> "SchemaRegistry":
        num_ops = {
            "soft_max",
            "soft_min",
            "exp_proximity",
            "gaussian",
            "saturating_more",
            "saturating_less",
        }
        bool_ops = {"soft_boolean"}
        set_ops = {"jaccard", "containment"}
        spatial_ops = {"spatial_decay"}
        temporal_ops = {"recency"}
        text_ops = set()  # placeholder for exact/ontology/cosine

        apartments = {
            "id": FieldDef(name="id", dtype="text", ops=text_ops),
            "address": FieldDef(name="address", dtype="text", ops=text_ops),
            "price": FieldDef(name="price", dtype="numeric", ops=num_ops),
            "bedrooms": FieldDef(name="bedrooms", dtype="numeric", ops=num_ops),
            "lat": FieldDef(name="lat", dtype="numeric", ops=set()),
            "lon": FieldDef(name="lon", dtype="numeric", ops=set()),
            "latlon": FieldDef(name="latlon", dtype="spatial", ops=spatial_ops),
            "city": FieldDef(name="city", dtype="text", ops=text_ops),
        }

        friends = {
            "id": FieldDef(name="id", dtype="text", ops=text_ops),
            "name": FieldDef(name="name", dtype="text", ops=text_ops),
            "city": FieldDef(name="city", dtype="text", ops=text_ops),
            "age": FieldDef(name="age", dtype="numeric", ops=num_ops),
            "hobbies": FieldDef(name="hobbies", dtype="set", ops=set_ops),
        }

        restaurants = {
            "id": FieldDef(name="id", dtype="text", ops=text_ops),
            "name": FieldDef(name="name", dtype="text", ops=text_ops),
            "neighborhood": FieldDef(name="neighborhood", dtype="text", ops=text_ops),
            "open_now": FieldDef(name="open_now", dtype="boolean", ops=bool_ops),
            "tags": FieldDef(name="tags", dtype="set", ops=set_ops),
            "outdoor_seating": FieldDef(
                name="outdoor_seating", dtype="boolean", ops=bool_ops
            ),
        }

        return cls(
            entities={
                "apartments": apartments,
                "friends": friends,
                "restaurants": restaurants,
            }
        )


__all__ = ["DataType", "FieldDef", "SchemaRegistry"]
