# Data layer: geospatial data (`@glGeo`)

**Status (2026-12-14): plan. Shape decided by the schema; `type` is the directive argument, matching GeoJSON.**

Geo is an annotation that reinterprets an already-valid GraphQL field/type as geospatial data. Two storage forms,
behind the one directive, and the **schema decides the shape** in both:

- **Legacy coordinate pair** (the existing `[Float!]!` data): `@glGeo` on a **field** that is a nested numeric list.
  The list nesting *is* the shape. Stored as the bare array, `2d` index. No reshape.
- **GeoJSON** (RFC 7946, the standard): `@glGeo` on a **type** whose `coordinates` field carries the shape. Stored
  as `{type, coordinates}`, `2dsphere` index — the only form that gets `$nearSphere` and `$geoIntersects`.

## The directive

`@glGeo(type: …)`, one new built-in directive registered in `built_in_dirctive_definitions.dart`. The argument is
named `type` because GeoJSON itself has a `type` field, and the directive is what supplies that field's value on
write. Values: `POINT | LINESTRING | POLYGON | MULTIPOINT | MULTILINESTRING | MULTIPOLYGON` (`GeometryCollection`
deferred).

| Placement | Meaning | `type` |
|---|---|---|
| **field** | the field is a legacy coordinate array | optional — inferred from nesting, except depth 2 |
| **type** | the type is a GeoJSON geometry, stored as `{type, coordinates}` | required |

## Legacy coordinate pairs (field-level)

```graphql
type Car @glEntity(name: "cars") {
  make: String
  model: String
  location: [Float!]! @glGeo              # POINT, inferred
}
```

The geometry is inferred from the list nesting; `type`, when given, must match:

| Depth | Field type | Geometry |
|---|---|---|
| 1 | `[N!]!` | `POINT` (only kind at this depth) |
| 2 | `[[N!]!]!` | **ambiguous** — `LINESTRING`, `POLYGON` or `MULTIPOINT`; an error without an explicit `type` |
| 3 | `[[[N!]!]!]!` | `MULTILINESTRING` (only kind) |
| 4 | `[[[[N!]!]!]!]!` | `MULTIPOLYGON` (only kind) |

`N` is a number: `Float`, `Int`, `Long`, or a custom scalar whose `valueKindOf` is numeric. `Float` is canonical.

Depth 2 is the one place inference cannot help (three kinds share `[[N!]!]!` and store identically), so it is
**specified or it errors at generation** — no silent default.

## GeoJSON (type-level)

The developer declares the geometry as their own type; its `coordinates` field (GeoJSON's own field name) is the
shape, and `@glGeo(type:)` supplies the `type` value. The schema decides the shape — the generator only validates that
the `coordinates` nesting matches `type`, then wraps/unwraps:

```graphql
type Point      @glGeo(type: POINT)      { coordinates: [Float!]! }
type LineString @glGeo(type: LINESTRING) { coordinates: [[Float!]!]! }
type Polygon    @glGeo(type: POLYGON)    { coordinates: [[[Float!]!]!]! }

type Clinic @glEntity(name: "clinics") { location: Point }   # {type:"Point", coordinates:[lng,lat]}
```

The type has exactly one field, `coordinates`. Required nesting per `type` (note this differs from the legacy table
above, because GeoJSON wraps the value in `coordinates`, shifting `POLYGON` and `MULTILINESTRING` one level deeper):

| `type` | `coordinates` field type |
|---|---|
| `POINT` | `[N!]!` — `[lng, lat]`, lng first |
| `LINESTRING` | `[[N!]!]!` |
| `POLYGON` | `[[[N!]!]!]!` — rings |
| `MULTIPOINT` | `[[N!]!]!` |
| `MULTILINESTRING` | `[[[N!]!]!]!` |
| `MULTIPOLYGON` | `[[[[N!]!]!]!]!` |

`toStore` writes `{type: <declared type>, coordinates: <the field>}`; `fromStore` strips `type` and reads
`coordinates` back. No fixed field vocabulary — the user's `coordinates` field *is* the shape. Extra GeoJSON members
(`bbox`, foreign members) are deferred: v1 is exactly `type` + `coordinates`.

## IR validation (the "is the type correct" check)

In a new `gl_grammar_geo_extension.dart`: `geoTypeOf`, `isGeoField`, `isGeoType`, and `validateGeo()` run once over
every store type.

**Field-level (legacy):**

1. **Nesting matches.** `type` if given must be one of the kinds valid at that depth; depth 2 without `type` errors.
   ```
   Car.location: @glGeo(type: POLYGON) needs a list of coordinate pairs ([[Float!]!]!), but the field is [Float!]!
   Car.path: a [[Float!]!]! field is ambiguous (LINESTRING, POLYGON or MULTIPOINT) — set @glGeo(type: …)
   ```
2. **Elements are numbers** (`Float`/`Int`/`Long`/numeric scalar), not `String`, `Boolean`, enum or object.
3. **No nullable elements.** The list and inner lists are non-null; only the field itself may be optional.
4. **Placement.** On an entity or embedded-type field only; not on a field with arguments or a resolved field.

**Type-level (GeoJSON):**

5. **Shape.** The type has exactly one field, named `coordinates`, whose nesting matches its `type` (table above);
   a `POINT` with `coordinates: [[Float!]!]!` errors. No other fields.
6. **Not an entity.** A `@glGeo` type has no `@glId`, is not `@glEntity`, and is only reachable from entity/embedded
   fields.

No value-level checks (a `POINT`'s pair length, a `POLYGON`'s closed rings): a malformed value fails at the index,
which is MongoDB's job — consistent with "GraphLink does not manage indexes".

## Filter operators

For a geo field in a `@glFilter` input: the equality member (whole-value exact match, rarely used) plus a
`locationFilter` comparison member of a generated per-type kind (`GLPointFilter`, `GLPolygonFilter`, …), generated only
when used, following the `GL<Type>Filter` convention.

`GLPointFilter` (the priority for v1):

| Operator | Legacy `2d` emits | GeoJSON `2dsphere` emits |
|---|---|---|
| `near(center, maxDistance, minDistance)` | `{ $near: center, $maxDistance: d, $minDistance: m }` | `{ $near: { $geometry: center, $maxDistance: d } }` |
| `nearSphere(center, maxDistance)` | — | `{ $nearSphere: … }` |
| `withinBox(southWest, northEast)` | `{ $geoWithin: { $box: [sw, ne] } }` | — |
| `withinPolygon(points)` | `{ $geoWithin: { $polygon: [[lng,lat], …] } }` | — |
| `withinCircle(center, radius)` | `{ $geoWithin: { $center: [center, radius] } }` | — |
| `within(geometry)` | — | `{ $geoWithin: { $geometry: … } }` |
| `intersects(geometry)` | — | `{ $geoIntersects: { $geometry: … } }` |

The line/polygon kinds reuse the `$geoWithin` shapes and, in GeoJSON, `within` / `intersects`. `$near`/`$nearSphere`
return results nearest-first, so no sort field and no options change. The neutral IR names the operators; the `$` names
and the `$geoWithin`/`$geometry` shape belong to the Mongo dialect, as every other operator does today.

## Patch and serialization

- **Patch** — nothing new in either form. `$set` whole / `unset`; the existing row produces it, and `@glGeo` only
  ensures the IR does **not** add `inc`/`mul`/`min`/`max`/list operators to a geo field.
- **`toStore` / `fromStore`** — legacy: pass-through (the value already is the array). GeoJSON: wrap `coordinates` in
  `{type, coordinates}` and unwrap on read; new runtime in the 7 languages, in the `COLUMNS`/`flat` spirit.

## Sort, aggregation, indexes

- Sort: none (a geo value has no order).
- Aggregations: none for v1 (`$geoNear` and its distance field are the future distance feature, a separate plan).
- Indexes: the user's responsibility; generated code emits the query and MongoDB rejects it if the index is missing.

## Open decisions

1. **Operator set for v1** — recommend `POINT` first (`near` + the `$geoWithin` shapes for legacy;
   `near`/`nearSphere`/`within`/`intersects` for GeoJSON); line/polygon kinds get their rows when a real field needs
   them. The `type` enum and validation cover all six from day one.
2. **Element type** — recommend any numeric kind, not `Float` alone, so `[Int!]!` coordinates need no rewriting.

## Tests

IR first, inline schemas, each failing today:

- `test/data_layer/geo_ir_test.dart` (new): `geoTypeOf` for every kind and both placements; the legacy nesting matrix
  — each depth accepted on the right kind, refused on the wrong one (both directions), depth 2 without `type` errors,
  `String`/enum/object elements refused, nullable elements refused, `@glGeo` on a resolved field refused; the GeoJSON
  shape — `POINT` needs `coordinates: [Float!]!`, `POLYGON` needs `coordinates: [[[Float!]!]!]!`, a `POINT` with the
  wrong `coordinates` nesting errors, extra fields are refused.
- Filter: `POINT` gets its operators; `POLYGON` gets no `near`.
- Patch: `POINT` gets `$set`/`unset` and no `inc`/`mul`/list operators.

Suite (all six Mongo languages, same names in `tests.json`, `scripts/parity.py` OK): a legacy `POINT` field and a
GeoJSON `POINT` field on entities in `schema/complex.graphql` (or a new `geo.graphql`); assert `toStore` round-trips
the pair / the `{type, coordinates}` object and the `near` command builds with the right operator and distance.

Docs: `site/docs-src/data-layer.md` — `@glGeo`, both placements, the geometry tables, the validation rules, the
operator sets, and "you create the `2d`/`2dsphere` index". CHANGELOG under Unreleased.

Run `fvm dart test test/data_layer/` (log to a file, grep failures), regenerate every suite client, then the six
suites, red before and green after.
