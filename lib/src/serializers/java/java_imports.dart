class JavaImports {
  static const map = "java.util.Map";
  static const hashMap = "java.util.HashMap";
  static const optional = "java.util.Optional";
  static const mono = "reactor.core.publisher.Mono";
  static const flux = "reactor.core.publisher.Flux";
  static const stream = "java.util.stream.Stream";
  static const collectors = "java.util.stream.Collectors";
  static const objects = "java.util.Objects";
  static const bigDecimal = "java.math.BigDecimal";
  static const unaryOperator = "java.util.function.UnaryOperator";
  static const list = "java.util.List";
  static const arrayList = "java.util.ArrayList";
  static const arrays = "java.util.Arrays";
  static const collections = "java.util.Collections";
  static const uuid = "java.util.UUID";
  static const concurrentHashMap = "java.util.concurrent.ConcurrentHashMap";
  static const reentrantLock = "java.util.concurrent.locks.ReentrantLock";
  static const treeMap = "java.util.TreeMap";
  static const function = "java.util.function.Function";
  static const supplier = "java.util.function.Supplier";
  static const consumer = "java.util.function.Consumer";
  static const set = "java.util.Set";
  static const hashSet = "java.util.HashSet";
  static const inputStream = "java.io.InputStream";
  static const byteArrayInputStream = "java.io.ByteArrayInputStream";
  static const fileInputStream = "java.io.FileInputStream";
  static const file = "java.io.File";
  static const ioException = "java.io.IOException";
  static const linkedHashMap = "java.util.LinkedHashMap";
  static const completableFuture = "java.util.concurrent.CompletableFuture";
  static const securityContext = "org.springframework.security.core.context.SecurityContext";
  static const securityContextHolder = "org.springframework.security.core.context.SecurityContextHolder";
  static const suppressWarnings = "java.lang.SuppressWarnings";
}

class SpringImports {
  static const controller = "org.springframework.stereotype.Controller";
  static const gqlArgument =
      "org.springframework.graphql.data.method.annotation.Argument";
  static const gqlDataFetchingEnvironment =
      "graphql.schema.DataFetchingEnvironment";
  static const gqlGraphQLContext = "graphql.GraphQLContext";
  static const gqlGraphQLException = "graphql.GraphQLException";
  static const repository = "org.springframework.stereotype.Repository";
  static const jpaRepository =
      "org.springframework.data.jpa.repository.JpaRepository";
  static const batchMapping =
      "org.springframework.graphql.data.method.annotation.BatchMapping";
  static const schemaMapping =
      "org.springframework.graphql.data.method.annotation.SchemaMapping";
  static const queryMapping =
      "org.springframework.graphql.data.method.annotation.QueryMapping";
  static const mutationMapping =
      "org.springframework.graphql.data.method.annotation.MutationMapping";
  static const subscriptionMapping =
      "org.springframework.graphql.data.method.annotation.SubscriptionMapping";
  static const multipartFile =
      "org.springframework.web.multipart.MultipartFile";
  static const filePart =
      "org.springframework.http.codec.multipart.FilePart";
}
