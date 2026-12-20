# Enum `unknownValue__` references `GLDbException` in TypeScript and Python clients

Found while adding the null-presence tests for TypeScript and Python. Fixed with option 1 below: the enum's `toJson` / `to_json` throws a plain `Error` / `ValueError`, and `toStore` / `to_store` throws `GLDbException` (as Dart and Kotlin do). The null-presence tests and integration configs no longer set `strictEnums`.

## Symptom

A client without the data layer, with `strictEnums` off (the default), generates an enum with an `unknownValue__` member.
Its `toJson` throws `GLDbException`, which the file never imports, and which `client/` does not contain.

TypeScript (`enums/color.ts`): `tsc` fails with `Cannot find name 'GLDbException'`. At runtime, `toJson(Color.unknownValue__)` throws a `ReferenceError`.

```ts
export function toJson(value: Color): string {
   if (value === Color.unknownValue__) {
      throw new GLDbException(`Color.unknownValue__ cannot be serialized`);
   }
```

Python (`enums/color.py`): the file imports `from ..client.graph_link_store import GLDbException`, but `graph_link_store.py` is not generated for a client.
Importing the `generated` package fails with `ModuleNotFoundError: No module named 'generated.client.graph_link_store'`.
This breaks every Python client that has an enum and no data layer.

## Where

- `lib/src/serializers/typescript/typescript_json_codec.dart`: `_enumToJson`. The import is added only for entities (`_dbExceptionImport` in `_storeMethodsOf`) and in `_enumStoreFunctions`.
- `lib/src/serializers/python/python_json_codec.dart`: `enumMethods`. `to_json` raises `GLDbException`, and the import comes from the enum's store form.
- The store runtime (`graph-link-store.ts`, `graph_link_store.py`) is only written by the data-layer generator.

## Reproduce

Generate a client with `typeMappings` defaults and no `strictEnums`, from a schema with `enum Color { RED GREEN }` used by an input.
Run `tsc --noEmit` (TypeScript) or `import generated` (Python).

## Workaround in the tests

`strictEnums: true` removes `unknownValue__`, so the reference disappears. It is set in
`integration_tests/real/{typescript,python}_null_presence_tests_real/config.json` and in `test/null_presence/{typescript,python}_null_presence_test.dart`.

## Fix options

1. The client's `toJson` of an enum with `unknownValue__` throws a plain error (`Error` / `ValueError`) instead of `GLDbException`; the `GLDbException` form stays for the store form only.
2. Always generate the store runtime when an enum has an unknown value (adds a data-layer file to every client).

Option 1 is smaller and keeps the client free of data-layer types. Check what the other languages do for the same case first (Dart, Java, Kotlin, Swift, Go) so the behaviour stays the same everywhere.
Add a test that generates a client with an enum and typechecks or imports it, without `strictEnums`.
