# Data layer: SQL

**Status (2026-12-14): ready for implementation.** Decided with the user, one decision at a time. Two parts are not
final and are built last: the declared upsert (step S6, needs a deeper look with the user first) and XML (step S7).
Multi-tenancy is out of this plan (decision 14, later).

Read first: `CLAUDE.md` (IR decides, serializers render through `*CodeGenUtils`, IR tests first, never the full test
suite), `data-layer-vision.md` (principles 5, 11, 12), `data-layer-mongo.md`, `data-layer-storage-layout.md`,
`data-layer-native-queries.md`, `data-layer-aggregations.md`, `data-layer-inferred-resolvers.md`,
`data-layer-resolution-engine.md`.

## Goal

The data layer generates typed clients for SQL databases, as it does for MongoDB: entities, declared operations,
filters, patches, projections, resolved fields, aggregations and native queries. Many vendors: Postgres, MySQL,
MariaDB, SQLite, SQL Server, Oracle.

The SQL is standard SQL wherever the vendors agree. Where they don't, one dialect class per vendor answers a closed list
of hooks. Everything is decided at generation time, in the IR. The generated code holds finished SQL for one vendor.

## What stays the same as MongoDB

Entities (`@glEntity`, `@glId`, `@glField`), `@glData(entity:)` operations, `@glFilter` / `@glPatch` declarations, the
shortcut member (`name: "bob"` means equals / set), `and` / `or` / `not`, options and sort, projections through
selection sets, resolved fields and the resolution engine, aggregations, `toStore` / `fromStore`, error kinds, an
adapter that takes a map and returns a map, sessions in the adapter.

No joins to read data: a related object is fetched by a resolver, one batched query per level, only when selected.

## Decisions

### D1. Standard SQL plus vendor dialects

`GLSqlDialect extends GLStoreDialect` writes standard SQL. A vendor (`GLPostgresDialect`, `GLMySqlDialect`, ...)
overrides only the hooks where it differs:

| Hook | Standard answer | Examples of vendor answers |
|---|---|---|
| quoting a name | `"name"` | MySQL `` `name` ``, SQL Server `[name]` |
| reserved words | per vendor list | |
| paging | `OFFSET n ROWS FETCH FIRST n ROWS ONLY` | MySQL, SQLite `LIMIT … OFFSET …` |
| nulls order | `NULLS FIRST` / `NULLS LAST` | MySQL, SQL Server: a `CASE` sort key |
| null-safe not-equal (where needed) | `IS DISTINCT FROM` | MySQL `NOT (a <=> b)` |
| returning rows | `RETURNING` | SQL Server `OUTPUT`; MySQL: none (capability off) |
| new id after insert | `RETURNING` | MySQL: driver generated keys |
| date grouping | | `date_trunc`, `DATE_FORMAT`, `strftime`, ... |
| regex | | Postgres `~`, MySQL `REGEXP`, none on some |
| JSON member access | `JSON_VALUE` | SQLite `json_extract`, Postgres `->>` |
| capabilities | | arrays, JSON, findAndModify, returning, ... |

A hook can answer "not supported": the IR then refuses the feature at generation, and the error names the vendor and the
fix. Nothing is emulated (principle 11).

### D2. Config

One `dataConfig` replaces `mongodbConfig`. The store is a value. Settings that describe the database sit at the top,
not inside a language key, so every language reads the same values.

```json
"dataConfig": {
  "store": "postgres",
  "naming": "snake_case",
  "dateTime": "zoned",
  "boolean": "native",
  "sqlTypes": { "UserStatus": "user_status" },
  "java": { "packageName": "com.example.db" }
}
```

- `store`: `postgres`, `mysql`, `mariadb`, `sqlite`, `sqlserver`, `oracle`, `mongodb`.
- One store per data source, one dialect per generation.
- Several data sources: `dataConfig` may be a list of sources, each with a `name`, a `store` and its own `schemaPaths`
  (for example `graphql/sql/*.gql` and `graphql/mongodb/*.gql`). Each source gets its own client, runtime and package.
  A resolved field from one source to another is hand-written (`infer: false`). Mappers from entities to API types are
  not built yet; they are not part of this plan.

### D3. Column names and quoting

- Order: `@glField(name:)` on the field, then `@glEntity(naming: SNAKE_CASE)`, then `naming` in `dataConfig`.
  Embedded types follow the entity that stores them; an embedded type stored by two entities with different naming is
  an error.
- Quote only when needed: a plain name (`[a-z_][a-z0-9_]*`, not reserved on that vendor) is written unquoted, so each
  vendor folds it as it folded the user's DDL; any other name is quoted exactly.
- Every selected column of generated SQL gets a quoted alias with its stored name (`created_at AS "created_at"`), so
  every vendor returns exactly the key `fromStore` reads (Postgres folds to lowercase, Oracle to uppercase).

### D4. Commands: text pieces and params

```json
{ "sql": ["SELECT id AS \"id\", name AS \"name\" FROM users WHERE age > ", " AND name = ", ""],
  "params": [{"$glInt": "18"}, "bob"],
  "result": "rows" }
```

- n params, n+1 pieces. Each adapter joins the pieces with its driver's placeholder (`?`, `$1`, `%s` with `%` doubled,
  `:1`). Nothing parses SQL at runtime.
- Values are always bound by the driver. Never escaped, never put into the text.
- A filter drops its null members, so one operation can produce several SQL texts. Statement caching is left to the
  drivers.
- `result`: `rows`, `count` (and the returning forms), so the adapter knows which call to make.
- Results: `{"rows": [...]}`, `{"count": n}`. Rows are maps keyed by the quoted aliases.

### D5. Values: GraphLink tags with the `$gl` prefix (also on MongoDB)

GraphLink owns its value format. It replaces the MongoDB Extended JSON tags everywhere (step 0a).

| Type | Tag |
|---|---|
| `Int` | `{"$glInt": "12"}` |
| `Long` | `{"$glLong": "12"}` |
| `Float` | `{"$glFloat": "1.5"}` |
| `BigDecimal` | `{"$glDecimal": "12.50"}` |
| `DateTime` | `{"$glInstant": "2026-12-14T10:00:00Z"}` |
| `Date` | `{"$glDate": "2026-12-03"}` (tagged on MongoDB too; its stored form there does not change) |
| ObjectId (MongoDB only) | `{"$glObjectId": "65f1…"}` |
| UUID | `{"$glUuid": "…"}` |
| binary | `{"$glBinary": "<base64>"}` |
| JSON | `{"$glJson": …}` |
| vector | `{"$glVector": [...]}` (designed with vectors) |
| a null parameter | `{"$glNull": "<type>"}`: a null is bound with its type (Postgres refuses `$1 IS NULL` on an untyped parameter) |

- Adapters turn tags into driver types and driver values back into tags, so `fromStore` and its strict rules are the
  same for every store.
- MongoDB native queries stay written in Extended JSON (MongoDB's own language). The IR converts their literals to
  `$gl` tags at generation; adapters only ever see `$gl` tags.

### D6. Column types

The user's migrations choose the column types; GraphLink never writes DDL. Store-level settings, with defaults per
vendor (to review later with the user):

- `dateTime`: `zoned` (zone-aware columns; default on Postgres, SQL Server, Oracle), `utc` (zone-less columns holding
  UTC; default on MySQL, SQLite), or a zone name (zone-less columns holding that zone's wall clock; during the autumn
  clock change the earlier time is read). `zoned` on MySQL is an error. GraphLink never depends on the session time zone.
- `boolean`: `native` (default), `number` (1 / 0), `yn` ('Y' / 'N'). Reading a `Boolean` always accepts `0` / `1`.
- Precision stays at milliseconds (TypeScript's `Date` holds no more).
- A scalar's `db` entry in `typeMappings` overrides these per field.
- `sqlTypes` (in `dataConfig`) and `@glField(sqlType:)` (overrides it) name a type the user created, a Postgres enum
  type for example; the dialect writes `CAST(? AS user_status)`. Types a tag describes (JSON, UUID) need nothing.

### D7. Filters and patches: SQL's own language

The language of filters and patches belongs to the store. Shared with MongoDB: the declarations, the shortcut member,
`and` / `or` / `not`, roles, the empty-filter guard. SQL never shows MongoDB words, and the reverse.

SQL filter operators (to review later):

| Field type | Operators |
|---|---|
| all | `eq` `ne` `in` `notIn` `isNull` |
| ordered (numbers, dates) | + `lt` `lte` `gt` `gte` `between` |
| text | + `like` `notLike` `likeIgnoreCase` |
| regex | a vendor extension; refused where the vendor has none |

SQL patch operators:

| Field type | Operators |
|---|---|
| all | the shortcut (`SET x = ?`), `setNull`, `setDefault` (`SET x = DEFAULT`) |
| numbers | + `add` (`add(-1)` decrements), `multiply` |

- SQL null logic: `ne` is `<>` (NULL rows excluded), `add` on NULL stays NULL. Nulls are found with `isNull`.
- Nulls sort last ascending and first descending on every SQL vendor (the dialect forces it).
- Text comparison and order follow the column's collation; documented as the one place results may differ by vendor.
- Not on SQL: `regexOptions`, `all`, `size`, nested matching on list elements, `min` / `max`, list operators,
  `setOnInsert`.

### D8. Embedded objects and lists: the layout is explicit

On SQL an embedded field and a list field must declare `@glField(storage:)`. Without it, generation fails:

```
User.address is an embedded object on postgres: declare its layout with
@glField(storage: COLUMNS) or @glField(storage: JSON), or make Address an @glEntity.
```

| Layout | Holds | Filters | Patches |
|---|---|---|---|
| `COLUMNS` (built for MongoDB) | a single object | on members (plain SQL) | replace, merge, unset |
| `JSON` | an object or a list, every vendor | on members and "contains", through the dialect's JSON hook | replace, `setNull` |
| `ARRAY` | a list of scalars, Postgres only (a capability) | contains, contains all, length | replace, `setNull`, `append`, `remove` |
| `XML` (step S7) | as `JSON` | through the vendor's XPath hook | replace, `setNull` |

- Inside a JSON column: plain JSON in the API `toJson` form (dates as ISO text, numbers as numbers, stored names from
  `@glField`), no `$gl` tags; other programs read that column too.
- Merging into JSON or editing one element of a JSON list is refused (it would be a translation, principle 11).
- A one-to-one table, or values in their own table, is an `@glEntity` with a `@glResolved` field, not a layout.

### D9. Find one and modify it

Same declaration as on MongoDB (the return type is the entity, the sort picks the row), one statement:

```sql
UPDATE jobs SET status = ?, worker = ?
WHERE id = (SELECT id FROM jobs WHERE status = ? ORDER BY created_at LIMIT 1 FOR UPDATE)
RETURNING …
```

- A capability: refused where the vendor can't do it in one statement (MySQL; MariaDB for updates). Oracle needs a
  probe (`RETURNING … INTO`).
- `FOR UPDATE`: a concurrent caller waits. `SKIP LOCKED` (take the next row) comes later as an explicit option.

### D10. Native SQL

```graphql
revenueSince(since: DateTime, minTotal: Float!): [CustomerRevenue!]! @glData(native: """
  SELECT customer_id, SUM(total) AS total FROM orders
  WHERE ({since} IS NULL OR paid_at >= {since}) AND total >= {minTotal}
  GROUP BY customer_id
""")
revenueReport(year: Int!): [CustomerRevenue!]! @glData(nativeFile: "native/revenue_report.sql")
```

- Inline (`native:`) or a `.sql` file (`nativeFile:`). One text, written for the configured vendor, the developer's
  responsibility. GraphLink has no SQL parser and checks nothing inside the text.
- Slots: `{name}` where `name` is an argument of the field, wherever it appears; any other `{…}` is left as is.
  Every argument must be used. Split into pieces at generation.
- Null binds SQL NULL (typed, D5); nothing is dropped from a native query.
- The return type decides the result: an object or a list means rows (strict `fromStore`), `GLUpdateResult`,
  `GLDeleteResult` or `Int` means a row count.
- A list argument spreads into one placeholder per element at runtime; an empty list is refused before the database.

### D11. One rendering path for every store

The dialect produces a template per filter and patch member and operator. Templates are IR data, unit-tested per
dialect:

| Member | MongoDB | SQL (Postgres) |
|---|---|---|
| `ageFilter.gt` | `{"age": {"$gt": ●}}` | `age > ●` |
| `stockUpdate.add` | `{"$inc": {"stock": ●}}` | `stock = stock + ●` |

Generated code is the same for every store (`query.add(_ageGt, GLStore.integer(ageFilter.gt))`). The runtime has one
combiner per store family, which decides nothing: MongoDB merges documents, SQL joins fragments with `AND` / `OR` /
`NOT` and collects params. MongoDB's own constructs (`elementMatch`, element edits with `arrayFilters`, replace on
`COLUMNS`) become templates too. Done on MongoDB first (step 0b).

### D12. SQL-only extensions (in the plan, after the core)

MongoDB refuses them at generation.

1. **Update or delete returning the rows**: a mutation returning `[Job!]!` with a filter (and a patch). Same
   `RETURNING` capability as D9.
2. **Relational filters**: a filter member on a generated `@glResolved` relation (`UserFilter { orders: OrderFilter }`)
   renders `EXISTS (SELECT 1 FROM orders o WHERE o.user_id = users.id AND …)`. No join into the result.
3. **Many-to-many through a link table**: a generated resolver through a link entity, two batched queries, no join.
   The inferred-resolvers plan expects this extension of `byType`; the exact argument is decided when it is built.
4. **A list of ids in an `ARRAY` column**: a generated resolver with `WHERE id = ANY(?)` (Postgres).

### D13. Drivers per language

| Language | Library | Vendors |
|---|---|---|
| Java, Kotlin | JDBC | every vendor from the start |
| Go | `database/sql` | every vendor from the start |
| Python | psycopg first, then one library per vendor | Postgres first, others on demand |
| TypeScript | `pg` first, then one library per vendor | Postgres first, others on demand |
| Dart | `postgres` first | Postgres first, others on demand |
| Swift | not discussed | |

Each adapter turns its driver's values into the store map (`$gl` tags), so `fromStore` is the same everywhere. Known
traps: MySQL booleans as `0` / `1`, `pg` returns `bigint` and `numeric` as strings, SQLite dates as text, Oracle numbers
as `NUMBER`, timestamps with or without a zone. Errors map to the existing kinds; `DUPLICATE_KEY` from the vendor's
unique-violation code (Postgres `23505`, MySQL `1062`, SQL Server `2627` / `2601`, Oracle `ORA-00001`, SQLite
`SQLITE_CONSTRAINT_UNIQUE`; check each).

## Testing

1. **IR tests (Dart, `test/data_layer/`)**: every hook on every vendor, every template, every generation error.
   Inline schemas, no generated strings for IR rules (CLAUDE.md).
2. **SQL contract (Python)**: the SQL is always rendered by the IR, never written by hand in Python. A Dart test writes
   every case through every dialect to a JSON file (operation, vendor, SQL pieces, params, seed rows, expected rows).
   `data_integration_tests/sql/run_sql.py` starts each vendor in a container, creates the tables, seeds them, joins the
   pieces with the Python driver's placeholder, runs the SQL and compares results by value (decimals as numbers, times
   as UTC instants). Fast to write and fast to run; it proves the SQL is accepted and gives the same results on every
   vendor. One `make` target per vendor and one for all.
3. **Adapters (per language and vendor)**: a fixture in the style of `fixtures/store_cases.json`: a column type and a
   stored value, and the map every adapter must produce. Then the generated client of each language against the real
   database, with the same test names in every language (`tests.json`, `make parity`).

## Steps

Each step: IR tests first, then serializers and runtime, then integration tests, docs and changelog.

| Step | Content | Done when |
|---|---|---|
| 0a | `$gl` tags in place of Extended JSON, MongoDB only: `GLStore` (7 languages), adapters, the three IR extensions that read or write tags (`native`, `native_write_types`, `aggregate`), native Extended JSON converted at generation, fixtures, docs | every MongoDB suite, store fixtures, command contract and `make parity` green |
| 0b | Templates (D11), MongoDB only: dialect templates, store-neutral serializers, one MongoDB combiner per runtime | the same suites green with no test changed |
| 0c | `dataConfig` (D2) in place of `mongodbConfig`, `naming`, `dateTime`, `boolean`, `sqlTypes`, data source lists | config tests; MongoDB suites green |
| S1 | `GLSqlDialect`, the vendor dialects, capabilities, quoting, aliases, layouts (D8), operator sets (D7), typed nulls; every generation error | IR tests for every hook and vendor |
| S2 | SQL contract runner in Python against Postgres, MySQL, MariaDB, SQLite, SQL Server, Oracle | every case green on every vendor, or refused by a capability |
| S3 | Java on Postgres: SQL combiner, JDBC adapter, reads, writes, find-and-modify, aggregations, native SQL, resolvers | Java suite green on Postgres |
| S4 | Java, Kotlin, Go on every vendor; Python, TypeScript, Dart on Postgres | each language's suite green, parity green |
| S5 | SQL-only extensions (D12), in the order listed | tests in every language |
| S6 | Declared upsert, **after a deeper look with the user** (below) | decided, then built |
| S7 | `XML` layout, starting with the languages that have a parser (not TypeScript, Dart) | |

## Upsert (step S6, not final)

Agreed direction: upsert on SQL is shaped the SQL way, "insert this row; if its key already exists, do this instead",
not MongoDB's filter and patch. Until S6, upsert is written as native SQL; insert, update, delete and `DUPLICATE_KEY`
are in the core.

Proposal to explore with the user before building: three forms with a required conflict key (`@glData(onConflict:
["sku"])`): overwrite the given columns, apply a patch on conflict (counters), or do nothing. Forms 1 and 3 first.
`GLUpsertResult { inserted, id }`, no `setOnInsert`. To look at together: an example per vendor (`ON CONFLICT`, `ON
DUPLICATE KEY`, `MERGE`), MySQL firing on any unique key, the names.

## Review later (decided for now)

- The `dateTime` and `boolean` settings and their defaults (D6).
- The SQL operator sets (D7).

## Out of this plan

- Multi-tenancy (database per tenant, schema per tenant, tenant column): decision 14, planned later.
- Mappers from entities of several data sources to API types.
- DDL and migrations (vision, principle 1).
- Joins to read data.
