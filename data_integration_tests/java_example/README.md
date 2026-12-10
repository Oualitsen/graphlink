# Java data layer example

Users and their orders on MongoDB, through the generated client. Needs Docker, a JDK, Maven and `fvm`.

```bash
make run      # generate, start MongoDB (port 27018), run Main
make shell    # mongosh on the data the last run left
make stop     # remove the container
```

| File | Content |
|---|---|
| `schema.graphql` | Entities, filters, patch and data operations |
| `operations.graphql` | Named selections: each becomes a client method with its own result type |
| `src/main/java/dev/graphlink/example/Main.java` | The calls; each Mongo command is printed as `mongo>` |
| `src/main/java/dev/graphlink/example/Resolvers.java` | `User.orders`, written by hand (`infer: false`) |
| `src/main/java/dev/graphlink/example/OrderUserResolver.java` | `Order.user`, written by hand |
| `src/main/java/dev/graphlink/example/generated/` | Generated, not committed |

After changing a `.graphql` file, `make run` regenerates.

`User.orders` and `Order.user` point at each other. A resolver fills one level and reads with `context.rows`, which
resolves nothing; GraphLink resolves what the selection asks for below it. Reading through `context.client` instead
fails with a `GLResolveException` naming the loop. Removing `infer: false` lets GraphLink generate the resolver.
