# Data layer integration tests

Plan: `../plans/data-layer-mongo.md`. Needs Docker, a JDK and Maven.

```bash
make java        # start MongoDB in a container, run the Java suite, remove the container
```

`MONGO_PORT` (default 27917) and `MONGO_IMAGE` (default `mongo:7`) can be overridden.

| Path | Content |
|---|---|
| `schema/users.graphql` | The schema every language generates from |
| `cases/binder_cases.json` | The conformance table shared by every language |
| `java/` | The Java suite |

## The case table

- `commands`: `plan` + `vars` must bind to `command`; running `command` on the `seed` data must give `result`
  (`"*"` = any value) and, when present, leave the collection as `after`.
- `documents`: a `stored` document must be normalized to `expected` before `fromJson`.
- `entities`: the descriptors the binder needs.

## What is checked today

Only `command` → `result` / `after`, through the hand-written `OracleAdapter`. Nothing is generated yet, so `plan`,
`vars`, `entities` and `documents` are **not exercised**: they are checked once the Java runtime exists
(build order step 6), and the same commands then also run through the generated adapter.

The plan does not fix these, so the table's choices are drafts: the JSON shape of the descriptors, the command keys of
`count`, `updateMany`, `deleteMany` and `findOneAnd*`, and the sort pairs in `vars`. Inserts have no case: their command
and result shapes are not defined yet.

`java/config.json` is not used until `mongodbConfig` is wired into the generator (step 7).
