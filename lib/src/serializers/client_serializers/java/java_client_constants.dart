import 'package:graphlink/src/persisted_queries.dart';

const subscriptionListenerName = 'GraphLinkSubscriptionListener';
const subscriptionListenerRef = subscriptionListenerName;
const clientName = 'GraphLinkClient';
const clientExceptionName = 'GraphLinkException';
const clientExceptionNameRef = clientExceptionName;

const gqSubscriptionListener = '''
public interface ${subscriptionListenerName}<T> {
  void onMessage(T response) ;
  default void  onComplete(){}
  default void  onError(${clientExceptionNameRef} error) {}
}
''';

const graphqlWsMessageTypesClass = '''
public class GraphqlWsMessageTypes {
  /// Client initializes connection.
  /// Example: { "type": "connection_init", "payload": { "authToken": "abc123" } }
  public static final String connectionInit = "connection_init";

  /// Server acknowledges connection.
  /// Example: { "type": "connection_ack" }
  public static final String connectionAck = "connection_ack";

  /// Client subscribes to an operation.
  /// Example:
  /// {
  ///   "id": "1",
  ///   "type": "subscribe",
  ///   "payload": { "query": "...", "variables": {} }
  /// }
  public static final String subscribe = "subscribe";

  /// Client or server pings for keep-alive.
  /// Example: { "type": "ping", "payload": {} }
  public static final String ping = "ping";

  /// Response to ping.
  /// Example: { "type": "pong" }
  public static final String pong = "pong";

  /// Server sends subscription data.
  /// Example:
  /// {
  ///   "id": "1",
  ///   "type": "next",
  ///   "payload": { "data": { "newMessage": { "id": "42", "content": "Hi" } } }
  /// }
  public static final String next = "next";

  /// Server sends a fatal error for a subscription.
  /// Example: { "id": "1", "type": "error", "payload": { "message": "Validation failed" } }
  public static final String error = "error";

  /// Client or server completes subscription.
  /// Example: { "id": "1", "type": "complete" }
  public static final String complete = "complete";
}
''';

const subscriptionHandlerClass = '''
public class GraphLinkSubscriptionHandler {

  private final Map<String, ${subscriptionListenerRef}<Map<String, Object>>> listeners = new HashMap<>();
  private final Map<String, GraphLinkPayload> payloadsToHandle = new HashMap<>();
  private final Map<String, GraphLinkPayload> activePayloads = new HashMap<>();

  private final GraphLinkWebSocketAdapter adapter;
  private final GraphLinkJsonDecoder decoder;
  private final GraphLinkJsonEncoder encoder;
  private GraphLinkAckStatus ackStatus = GraphLinkAckStatus.NONE;
  private int ackGeneration = 0;
  private static final long ACK_TIMEOUT_SECONDS = 5;
  private final java.util.concurrent.ScheduledExecutorService ackTimer = java.util.concurrent.Executors.newSingleThreadScheduledExecutor(r -> {
    Thread thread = new Thread(r, "graphlink-ack-timeout");
    thread.setDaemon(true);
    return thread;
  });

  GraphLinkSubscriptionHandler(GraphLinkWebSocketAdapter adapter, GraphLinkJsonDecoder decoder, GraphLinkJsonEncoder encoder) {
    this.adapter = adapter;
    this.decoder = decoder;
    this.encoder = encoder;
    adapter.setMessageListener(this::onMessage);
    adapter.setReconnectListener(this::handleReconnect);
    adapter.setDisconnectListener(this::invalidateAckTimeout);
  }

  String getConnectionInit(String id) {
    Map<String, Object> initPayload = adapter.connectionInitPayload();
    Map<String, Object> message = new HashMap<>();
    message.put("type", GraphqlWsMessageTypes.connectionInit);
    if (id != null) message.put("id", id);
    if (initPayload != null) message.put("payload", initPayload);
    return encoder.encode(message);
  }

  String getPongMessage(String id) {
    return encoder.encode(GraphLinkSubscriptionMessage.builder()
        .type(GraphqlWsMessageTypes.pong)
        .id(id)
        .build());
  }

  String getSubscriptionMessage(String id, GraphLinkPayload payload) {
    GraphLinkSubscriptionPayload subscriptionPayload = GraphLinkSubscriptionPayload.builder()
        .query(payload.getQuery())
        .operationName(payload.getOperationName())
        .variables(payload.getVariables())
        .build();
    return encoder.encode(GraphLinkSubscriptionMessage.builder()
        .type(GraphqlWsMessageTypes.subscribe)
        .payload(subscriptionPayload)
        .id(id)
        .build());
  }

  public void initConnection(String id, GraphLinkPayload payload) {
    boolean shouldConnect = false;
    boolean shouldSend = false;
    synchronized (this) {
      switch (ackStatus) {
        case NONE:
          payloadsToHandle.put(id, payload);
          ackStatus = GraphLinkAckStatus.PROGRESS;
          shouldConnect = true;
          break;
        case PROGRESS:
          payloadsToHandle.put(id, payload);
          break;
        case ACKNOLEDGED:
          shouldSend = true;
          break;
      }
    }
    if (shouldConnect) {
      armAckTimeout();
      adapter.connect(() -> {
        adapter.sendMessage(getConnectionInit(id));
      }, (t) -> {
        notifyAllListenersOfError(t);
      });
    } else if (shouldSend) {
      adapter.sendMessage(getSubscriptionMessage(id, payload));
    }
  }

  private synchronized void invalidateAckTimeout() {
    ackGeneration++;
  }

  private void armAckTimeout() {
    int generation;
    synchronized (this) {
      generation = ++ackGeneration;
    }
    ackTimer.schedule(() -> {
      boolean waiting;
      synchronized (this) {
        waiting = ackStatus == GraphLinkAckStatus.PROGRESS && ackGeneration == generation;
      }
      if (waiting) {
        notifyAllListenersOfError(new RuntimeException("WebSocket server did not send connection_ack within " + ACK_TIMEOUT_SECONDS + " s"));
      }
    }, ACK_TIMEOUT_SECONDS, java.util.concurrent.TimeUnit.SECONDS);
  }

  private GraphLinkSubscriptionErrorMessageBase parseEvent(String event) {
    Map<String, Object> map = decoder.decode(event);
    Object payload = map.get("payload");
    if (payload instanceof Map) {
      return GraphLinkSubscriptionMessage.fromJson(map);
    } else {
      return GraphLinkSubscriptionErrorMessage.fromJson(map);
    }
  }

  public void handlePayload(GraphLinkPayload payload, ${subscriptionListenerRef}<Map<String, Object>> listener) {
    String uuid = UUID.randomUUID().toString();
    synchronized (this) {
      listeners.put(uuid, listener);
      activePayloads.put(uuid, payload);
    }
    initConnection(uuid, payload);
  }

  public void onMessage(String message) {
    GraphLinkSubscriptionErrorMessageBase event;
    try {
      event = parseEvent(message);
    } catch (RuntimeException e) {
      return;
    }
    String type = event.getType();
    if (type == null) return;
    switch (type) {
      case GraphqlWsMessageTypes.connectionAck:
        handleConnectionAck();
        break;
      case GraphqlWsMessageTypes.subscribe:
        break;
      case GraphqlWsMessageTypes.ping:
        adapter.sendMessage(getPongMessage(event.getId()));
        break;
      case GraphqlWsMessageTypes.next:
        handleNextMessage((GraphLinkSubscriptionMessage) event);
        break;
      case GraphqlWsMessageTypes.error:
        handleError((GraphLinkSubscriptionErrorMessage) event);
        break;
      case GraphqlWsMessageTypes.complete:
        handleComplete(event.getId());
        break;
    }
  }

  void handleError(GraphLinkSubscriptionErrorMessage error) {
    ${subscriptionListenerRef}<Map<String, Object>> listener;
    synchronized (this) {
      listener = listeners.remove(error.getId());
      activePayloads.remove(error.getId());
    }
    if (listener != null) {
      listener.onError(new ${clientExceptionNameRef}(error.getPayload()));
    }
  }

  void handleComplete(String id) {
    ${subscriptionListenerRef}<Map<String, Object>> removedListener;
    synchronized (this) {
      removedListener = listeners.remove(id);
      activePayloads.remove(id);
    }
    if (removedListener != null) {
      removedListener.onComplete();
    }
  }

  private void notifyAllListenersOfError(Throwable t) {
    List<${subscriptionListenerRef}<Map<String, Object>>> snapshot;
    synchronized (this) {
      snapshot = new ArrayList<>(listeners.values());
      listeners.clear();
      activePayloads.clear();
      payloadsToHandle.clear();
      ackStatus = GraphLinkAckStatus.NONE;
    }
    ${clientExceptionNameRef} error = ${clientExceptionNameRef}.of(Collections.singletonList(Collections.singletonMap("message", t.getMessage())));
    for (${subscriptionListenerRef}<Map<String, Object>> listener : snapshot) {
      listener.onError(error);
    }
  }

  private void handleReconnect() {
    Map<String, GraphLinkPayload> snapshot;
    synchronized (this) {
      snapshot = new HashMap<>(activePayloads);
      ackStatus = snapshot.isEmpty() ? GraphLinkAckStatus.NONE : GraphLinkAckStatus.PROGRESS;
      payloadsToHandle.putAll(snapshot);
    }
    if (!snapshot.isEmpty()) {
      String firstId = snapshot.keySet().iterator().next();
      armAckTimeout();
      adapter.sendMessage(getConnectionInit(firstId));
    }
  }

  void handleConnectionAck() {
    List<Map.Entry<String, GraphLinkPayload>> entries;
    synchronized (this) {
      this.ackStatus = GraphLinkAckStatus.ACKNOLEDGED;
      entries = new ArrayList<>(payloadsToHandle.entrySet());
      payloadsToHandle.clear();
    }
    for (Map.Entry<String, GraphLinkPayload> entry : entries) {
      adapter.sendMessage(getSubscriptionMessage(entry.getKey(), entry.getValue()));
    }
  }

  private void handleNextMessage(GraphLinkSubscriptionMessage message) {
    String id = message.getId();
    ${subscriptionListenerRef}<Map<String, Object>> listener;
    synchronized (this) {
      listener = listeners.get(id);
    }
    if (listener != null) {
      listener.onMessage(message.getPayload().getData());
    }
  }

}
''';

const defaultWsAdapterJava11 = '''
public class DefaultGraphLinkWebSocketAdapter implements GraphLinkWebSocketAdapter {

  private final String url;
  private final Supplier<Map<String, String>> headersProvider;
  private final HttpClient httpClient;
  private final ScheduledExecutorService scheduler = Executors.newSingleThreadScheduledExecutor();
  private final Integer maxReconnectAttempts;
  private final long maxReconnectDelayMs;
  private final List<String> protocols;
  private static final java.util.Set<Integer> FATAL_CLOSE_CODES = new java.util.HashSet<>(java.util.Arrays.asList(4400, 4401, 4403, 4409));

  private volatile WebSocket webSocket;
  private volatile Consumer<String> messageListener;
  private volatile Runnable reconnectListener;
  private volatile Runnable disconnectListener;
  private volatile boolean disposed = false;
  private final AtomicInteger reconnectAttempts = new AtomicInteger(0);

  public DefaultGraphLinkWebSocketAdapter(String url) {
    this(url, null, HttpClient.newHttpClient(), 10, 30_000L);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider) {
    this(url, headersProvider, HttpClient.newHttpClient(), 10, 30_000L);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider, HttpClient httpClient) {
    this(url, headersProvider, httpClient, 10, 30_000L);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Integer maxReconnectAttempts, long maxReconnectDelayMs) {
    this(url, null, HttpClient.newHttpClient(), maxReconnectAttempts, maxReconnectDelayMs);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider, Integer maxReconnectAttempts, long maxReconnectDelayMs) {
    this(url, headersProvider, HttpClient.newHttpClient(), maxReconnectAttempts, maxReconnectDelayMs);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider, HttpClient httpClient, Integer maxReconnectAttempts, long maxReconnectDelayMs) {
    this(url, headersProvider, httpClient, maxReconnectAttempts, maxReconnectDelayMs, List.of("graphql-transport-ws"));
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider, HttpClient httpClient, Integer maxReconnectAttempts, long maxReconnectDelayMs, List<String> protocols) {
    this.url = url;
    this.headersProvider = headersProvider;
    this.httpClient = httpClient;
    this.maxReconnectAttempts = maxReconnectAttempts;
    this.maxReconnectDelayMs = maxReconnectDelayMs;
    this.protocols = protocols;
  }

  public int getReconnectAttempts() {
    return reconnectAttempts.get();
  }

  @Override
  public void connect(Runnable onConnect, Consumer<Throwable> onFailure) {
    disposed = false;
    reconnectAttempts.set(0);
    connectInternal(onConnect, onFailure);
  }

  private void connectInternal(Runnable onConnect, Consumer<Throwable> onFailure) {
    java.net.http.WebSocket.Builder wsBuilder = httpClient.newWebSocketBuilder();
    if (!protocols.isEmpty()) {
      wsBuilder.subprotocols(protocols.get(0), protocols.subList(1, protocols.size()).toArray(new String[0]));
    }

    if (headersProvider != null) {
      Map<String, String> h = headersProvider.get();
      if (h != null) h.forEach(wsBuilder::header);
    }
    wsBuilder.buildAsync(URI.create(url), new WebSocket.Listener() {
          private final StringBuilder buffer = new StringBuilder();

          @Override
          public void onOpen(WebSocket ws) {
            webSocket = ws;
            ws.request(1);
            onConnect.run();
          }

          @Override
          public CompletionStage<?> onText(WebSocket ws, CharSequence data, boolean last) {
            buffer.append(data);
            ws.request(1);
            if (last) {
              String message = buffer.toString();
              buffer.setLength(0);
              Consumer<String> listener = messageListener;
              if (listener != null) listener.accept(message);
            }
            return CompletableFuture.completedFuture(null);
          }

          @Override
          public CompletionStage<?> onClose(WebSocket ws, int statusCode, String reason) {
            if (!disposed) {
              if (FATAL_CLOSE_CODES.contains(statusCode)) {
                onFailure.accept(new RuntimeException("WebSocket closed by the server with code " + statusCode + ", not retrying"));
              } else {
                scheduleReconnect(onFailure);
              }
            }
            return CompletableFuture.completedFuture(null);
          }

          @Override
          public void onError(WebSocket ws, Throwable error) {
            if (!disposed) scheduleReconnect(onFailure);
          }
        }).exceptionally(t -> {
          if (!disposed) scheduleReconnect(onFailure);
          return null;
        });
  }

  private void scheduleReconnect(Consumer<Throwable> onFailure) {
    Runnable onDisconnect = disconnectListener;
    if (onDisconnect != null) onDisconnect.run();
    if (disposed) return;
    int attempts = reconnectAttempts.incrementAndGet();
    if (maxReconnectAttempts != null && attempts > maxReconnectAttempts) {
      onFailure.accept(new RuntimeException("Max reconnect attempts reached"));
      return;
    }
    long baseDelay = Math.min(1000L * (1L << Math.min(attempts - 1, 30)), maxReconnectDelayMs);
    long jitter = (long) (Math.random() * 1000);
    scheduler.schedule(() -> {
      if (disposed) return;
      connectInternal(() -> {
        reconnectAttempts.set(0);
        Runnable listener = reconnectListener;
        if (listener != null) listener.run();
      }, onFailure);
    }, baseDelay + jitter, TimeUnit.MILLISECONDS);
  }

  @Override
  public void setMessageListener(Consumer<String> listener) {
    this.messageListener = listener;
  }

  @Override
  public void sendMessage(String message) {
    WebSocket ws = webSocket;
    if (ws != null) ws.sendText(message, true);
  }

  @Override
  public void close() {
    disposed = true;
    scheduler.shutdownNow();
    WebSocket ws = webSocket;
    if (ws != null) ws.sendClose(WebSocket.NORMAL_CLOSURE, "");
  }

  @Override
  public Map<String, Object> connectionInitPayload() {
    if (headersProvider == null) return null;
    Map<String, String> headers = headersProvider.get();
    if (headers == null || headers.isEmpty()) return null;
    return new HashMap<>(headers);
  }

  @Override
  public void setReconnectListener(Runnable onReconnect) {
    this.reconnectListener = onReconnect;
  }

  @Override
  public void setDisconnectListener(Runnable onDisconnect) {
    this.disconnectListener = onDisconnect;
  }
}
''';

const defaultWsAdapterOkHttp = '''
public class DefaultGraphLinkWebSocketAdapter implements GraphLinkWebSocketAdapter {

  private final String url;
  private final Supplier<Map<String, String>> headersProvider;
  private final OkHttpClient httpClient;
  private final ScheduledExecutorService scheduler = Executors.newSingleThreadScheduledExecutor();
  private final Integer maxReconnectAttempts;
  private final long maxReconnectDelayMs;
  private final List<String> protocols;
  private static final java.util.Set<Integer> FATAL_CLOSE_CODES = new java.util.HashSet<>(java.util.Arrays.asList(4400, 4401, 4403, 4409));

  private volatile WebSocket webSocket;
  private volatile Consumer<String> messageListener;
  private volatile Runnable reconnectListener;
  private volatile Runnable disconnectListener;
  private volatile boolean disposed = false;
  private final AtomicInteger reconnectAttempts = new AtomicInteger(0);

  public DefaultGraphLinkWebSocketAdapter(String url) {
    this(url, null, new OkHttpClient(), 10, 30_000L);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider) {
    this(url, headersProvider, new OkHttpClient(), 10, 30_000L);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider, OkHttpClient httpClient) {
    this(url, headersProvider, httpClient, 10, 30_000L);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Integer maxReconnectAttempts, long maxReconnectDelayMs) {
    this(url, null, new OkHttpClient(), maxReconnectAttempts, maxReconnectDelayMs);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider, Integer maxReconnectAttempts, long maxReconnectDelayMs) {
    this(url, headersProvider, new OkHttpClient(), maxReconnectAttempts, maxReconnectDelayMs);
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider, OkHttpClient httpClient, Integer maxReconnectAttempts, long maxReconnectDelayMs) {
    this(url, headersProvider, httpClient, maxReconnectAttempts, maxReconnectDelayMs, List.of("graphql-transport-ws"));
  }

  public DefaultGraphLinkWebSocketAdapter(String url, Supplier<Map<String, String>> headersProvider, OkHttpClient httpClient, Integer maxReconnectAttempts, long maxReconnectDelayMs, List<String> protocols) {
    this.url = url;
    this.headersProvider = headersProvider;
    this.httpClient = httpClient;
    this.maxReconnectAttempts = maxReconnectAttempts;
    this.maxReconnectDelayMs = maxReconnectDelayMs;
    this.protocols = protocols;
  }

  public int getReconnectAttempts() {
    return reconnectAttempts.get();
  }

  protected Request buildRequest() {
    Request.Builder builder = new Request.Builder()
        .url(url);
    if (!protocols.isEmpty()) {
      builder.header("Sec-WebSocket-Protocol", String.join(", ", protocols));
    }
    if (headersProvider != null) {
      Map<String, String> headers = headersProvider.get();
      if (headers != null) headers.forEach(builder::header);
    }
    return builder.build();
  }

  @Override
  public void connect(Runnable onConnect, Consumer<Throwable> onFailure) {
    disposed = false;
    reconnectAttempts.set(0);
    connectInternal(onConnect, onFailure);
  }

  private void connectInternal(Runnable onConnect, Consumer<Throwable> onFailure) {
    httpClient.newWebSocket(buildRequest(), new WebSocketListener() {
      @Override
      public void onOpen(WebSocket ws, Response response) {
        webSocket = ws;
        onConnect.run();
      }

      @Override
      public void onMessage(WebSocket ws, String text) {
        Consumer<String> listener = messageListener;
        if (listener != null) listener.accept(text);
      }

      @Override
      public void onClosing(WebSocket ws, int code, String reason) {
        ws.close(1000, null);
      }

      @Override
      public void onClosed(WebSocket ws, int code, String reason) {
        if (disposed) return;
        if (FATAL_CLOSE_CODES.contains(code)) {
          onFailure.accept(new RuntimeException("WebSocket closed by the server with code " + code + ", not retrying"));
        } else {
          scheduleReconnect(onFailure);
        }
      }

      @Override
      public void onFailure(WebSocket ws, Throwable t, Response response) {
        if (!disposed) scheduleReconnect(onFailure);
      }
    });
  }

  private void scheduleReconnect(Consumer<Throwable> onFailure) {
    Runnable onDisconnect = disconnectListener;
    if (onDisconnect != null) onDisconnect.run();
    if (disposed) return;
    int attempts = reconnectAttempts.incrementAndGet();
    if (maxReconnectAttempts != null && attempts > maxReconnectAttempts) {
      onFailure.accept(new RuntimeException("Max reconnect attempts reached"));
      return;
    }
    long baseDelay = Math.min(1000L * (1L << Math.min(attempts - 1, 30)), maxReconnectDelayMs);
    long jitter = (long) (Math.random() * 1000);
    scheduler.schedule(() -> {
      if (disposed) return;
      connectInternal(() -> {
        reconnectAttempts.set(0);
        Runnable listener = reconnectListener;
        if (listener != null) listener.run();
      }, onFailure);
    }, baseDelay + jitter, TimeUnit.MILLISECONDS);
  }

  @Override
  public void setMessageListener(Consumer<String> listener) {
    this.messageListener = listener;
  }

  @Override
  public void sendMessage(String message) {
    WebSocket ws = webSocket;
    if (ws != null) ws.send(message);
  }

  @Override
  public void close() {
    disposed = true;
    scheduler.shutdownNow();
    WebSocket ws = webSocket;
    if (ws != null) ws.close(1000, null);
  }

  @Override
  public Map<String, Object> connectionInitPayload() {
    if (headersProvider == null) return null;
    Map<String, String> headers = headersProvider.get();
    if (headers == null || headers.isEmpty()) return null;
    return new HashMap<>(headers);
  }

  @Override
  public void setReconnectListener(Runnable onReconnect) {
    this.reconnectListener = onReconnect;
  }

  @Override
  public void setDisconnectListener(Runnable onDisconnect) {
    this.disconnectListener = onDisconnect;
  }
}
''';

String defaultClientAdapterJava11(bool withParam) => '''
public class DefaultGraphLinkClientAdapter implements GraphLinkClientAdapter {

  private final String url;
  private final Supplier<Map<String, String>> headersProvider;
  private final GraphLinkJsonDecoder decoder;
  private final HttpClient httpClient;

  public DefaultGraphLinkClientAdapter(String url, GraphLinkJsonDecoder decoder) {
    this(url, null, decoder);
  }

  public DefaultGraphLinkClientAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonDecoder decoder) {
    this(url, headersProvider, decoder, HttpClient.newBuilder().version(HttpClient.Version.HTTP_1_1).build());
  }

  public DefaultGraphLinkClientAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonDecoder decoder, HttpClient httpClient) {
    this.url = url;
    this.headersProvider = headersProvider;
    this.decoder = decoder;
    this.httpClient = httpClient;
  }

  @Override
  public String execute(String payload${withParam ? ', String operationName': ''}) {
    try {
      HttpRequest.Builder builder = HttpRequest.newBuilder()
          .uri(URI.create(${withParam ? 'url + "?operationName=" + operationName' : 'url'}))
          .header("Content-Type", "application/json")
          .POST(HttpRequest.BodyPublishers.ofString(payload));
      if (headersProvider != null) {
        Map<String, String> headers = headersProvider.get();
        if (headers != null) headers.forEach(builder::header);
      }
      HttpResponse<String> response = httpClient.send(builder.build(), HttpResponse.BodyHandlers.ofString());
      return GraphLinkException.checkStatus(response.statusCode(), response.body(), decoder);
    } catch (GraphLinkException e) {
      throw e;
    } catch (Exception e) {
      throw new RuntimeException(e);
    }
  }
}
''';

String defaultClientAdapterOkHttp(bool withParam) => '''
public class DefaultGraphLinkClientAdapter implements GraphLinkClientAdapter {

  private static final MediaType JSON = MediaType.get("application/json");

  private final String url;
  private final Supplier<Map<String, String>> headersProvider;
  private final GraphLinkJsonDecoder decoder;
  private final OkHttpClient httpClient;

  public DefaultGraphLinkClientAdapter(String url, GraphLinkJsonDecoder decoder) {
    this(url, null, decoder);
  }

  public DefaultGraphLinkClientAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonDecoder decoder) {
    this(url, headersProvider, decoder, new OkHttpClient());
  }

  public DefaultGraphLinkClientAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonDecoder decoder, OkHttpClient httpClient) {
    this.url = url;
    this.headersProvider = headersProvider;
    this.decoder = decoder;
    this.httpClient = httpClient;
  }

  @Override
  public String execute(String payload${withParam ? ', String operationName': ''}) {
    try {
      Request.Builder builder = new Request.Builder()
          .url(${withParam ? 'url + "?operationName=" + operationName' : 'url'})
          .post(RequestBody.create(payload, JSON));
      if (headersProvider != null) {
        Map<String, String> headers = headersProvider.get();
        if (headers != null) headers.forEach(builder::header);
      }
      try (Response response = httpClient.newCall(builder.build()).execute()) {
        return GraphLinkException.checkStatus(response.code(), response.body().string(), decoder);
      }
    } catch (GraphLinkException e) {
      throw e;
    } catch (Exception e) {
      throw new RuntimeException(e);
    }
  }
}
''';

String defaultClientAdapterOkHttpWithUpload(bool withParam) => '''
public class DefaultGraphLinkClientAdapter implements GraphLinkClientAdapter, GraphLinkMultipartAdapter {

  private static final MediaType JSON = MediaType.get("application/json");

  private final String url;
  private final Supplier<Map<String, String>> headersProvider;
  private final GraphLinkJsonDecoder decoder;
  private final OkHttpClient httpClient;

  public DefaultGraphLinkClientAdapter(String url, GraphLinkJsonDecoder decoder) {
    this(url, null, decoder);
  }

  public DefaultGraphLinkClientAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonDecoder decoder) {
    this(url, headersProvider, decoder, new OkHttpClient());
  }

  public DefaultGraphLinkClientAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonDecoder decoder, OkHttpClient httpClient) {
    this.url = url;
    this.headersProvider = headersProvider;
    this.decoder = decoder;
    this.httpClient = httpClient;
  }

  @Override
  public String execute(String payload${withParam ? ', String operationName': ''}) {
    try {
      Request.Builder builder = new Request.Builder()
          .url(${withParam ? 'url + "?operationName=" + operationName' : 'url'})
          .post(RequestBody.create(payload, JSON));
      if (headersProvider != null) {
        Map<String, String> headers = headersProvider.get();
        if (headers != null) headers.forEach(builder::header);
      }
      try (Response response = httpClient.newCall(builder.build()).execute()) {
        return GraphLinkException.checkStatus(response.code(), response.body().string(), decoder);
      }
    } catch (GraphLinkException e) {
      throw e;
    } catch (Exception e) {
      throw new RuntimeException(e);
    }
  }

  @Override
  public String executeMultipart(String operations, String mapJson, Map<String, GLUpload> files, UploadProgressCallback onProgress) throws IOException {
    MultipartBody.Builder bodyBuilder = new MultipartBody.Builder().setType(MultipartBody.FORM);
    bodyBuilder.addFormDataPart("operations", operations);
    bodyBuilder.addFormDataPart("map", mapJson);
    for (Map.Entry<String, GLUpload> entry : files.entrySet()) {
      GLUpload upload = entry.getValue();
      RequestBody fileBody = new RequestBody() {
        @Override public MediaType contentType() { return MediaType.parse(upload.getMimeType()); }
        @Override public long contentLength() { return upload.getLength(); }
        @Override public void writeTo(okio.BufferedSink sink) throws IOException {
          sink.writeAll(okio.Okio.source(upload.getStream()));
        }
      };
      String filename = upload.getFilename() != null ? upload.getFilename() : entry.getKey();
      bodyBuilder.addFormDataPart(entry.getKey(), filename, fileBody);
    }
    RequestBody body = bodyBuilder.build();
    if (onProgress != null && body.contentLength() > 0) body = new ProgressRequestBody(body, onProgress);
    Request.Builder reqBuilder = new Request.Builder().url(url).post(body);
    if (headersProvider != null) {
      Map<String, String> headers = headersProvider.get();
      if (headers != null) headers.forEach(reqBuilder::header);
    }
    try (Response response = httpClient.newCall(reqBuilder.build()).execute()) {
      return GraphLinkException.checkStatus(response.code(), response.body().string(), decoder);
    }
  }

  private static final class ProgressRequestBody extends RequestBody {
    private final RequestBody delegate;
    private final UploadProgressCallback callback;

    ProgressRequestBody(RequestBody delegate, UploadProgressCallback callback) {
      this.delegate = delegate;
      this.callback = callback;
    }

    @Override public MediaType contentType() { return delegate.contentType(); }
    @Override public long contentLength() throws IOException { return delegate.contentLength(); }

    @Override
    public void writeTo(okio.BufferedSink sink) throws IOException {
      final long total = contentLength();
      final long[] sent = {0};
      okio.BufferedSink countingSink = okio.Okio.buffer(new okio.ForwardingSink(sink) {
        @Override public void write(okio.Buffer source, long byteCount) throws IOException {
          super.write(source, byteCount);
          sent[0] += byteCount;
          callback.onProgress(sent[0], total);
        }
      });
      delegate.writeTo(countingSink);
      countingSink.flush();
    }
  }
}
''';

String defaultClientAdapterJava11WithUpload(bool withParam) => '''
public class DefaultGraphLinkClientAdapter implements GraphLinkClientAdapter, GraphLinkMultipartAdapter {

  private final String url;
  private final Supplier<Map<String, String>> headersProvider;
  private final GraphLinkJsonDecoder decoder;
  private final HttpClient httpClient;

  public DefaultGraphLinkClientAdapter(String url, GraphLinkJsonDecoder decoder) {
    this(url, null, decoder);
  }

  public DefaultGraphLinkClientAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonDecoder decoder) {
    this(url, headersProvider, decoder, HttpClient.newBuilder().version(HttpClient.Version.HTTP_1_1).build());
  }

  public DefaultGraphLinkClientAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonDecoder decoder, HttpClient httpClient) {
    this.url = url;
    this.headersProvider = headersProvider;
    this.decoder = decoder;
    this.httpClient = httpClient;
  }

  @Override
  public String execute(String payload${withParam ? ', String operationName': ''}) {
    try {
      HttpRequest.Builder builder = HttpRequest.newBuilder()
          .uri(URI.create(${withParam ? 'url + "?operationName=" + operationName' : 'url'}))
          .header("Content-Type", "application/json")
          .POST(HttpRequest.BodyPublishers.ofString(payload));
      if (headersProvider != null) {
        Map<String, String> headers = headersProvider.get();
        if (headers != null) headers.forEach(builder::header);
      }
      HttpResponse<String> response = httpClient.send(builder.build(), HttpResponse.BodyHandlers.ofString());
      return GraphLinkException.checkStatus(response.statusCode(), response.body(), decoder);
    } catch (GraphLinkException e) {
      throw e;
    } catch (Exception e) {
      throw new RuntimeException(e);
    }
  }

  @Override
  public String executeMultipart(String operations, String mapJson, Map<String, GLUpload> files, UploadProgressCallback onProgress) throws IOException {
    GLMultipartBody body = GLMultipartBody.ofGraphQL(operations, mapJson, files);
    java.io.InputStream in = body.getStream(onProgress);
    HttpRequest.BodyPublisher publisher = HttpRequest.BodyPublishers.ofInputStream(() -> in);
    if (body.getLength() >= 0) publisher = HttpRequest.BodyPublishers.fromPublisher(publisher, body.getLength());
    HttpRequest.Builder reqBuilder = HttpRequest.newBuilder()
        .uri(URI.create(url))
        .header("Content-Type", body.getContentType())
        .POST(publisher);
    if (headersProvider != null) {
      Map<String, String> headers = headersProvider.get();
      if (headers != null) headers.forEach(reqBuilder::header);
    }
    try {
      HttpResponse<String> response = httpClient.send(reqBuilder.build(), HttpResponse.BodyHandlers.ofString());
      return GraphLinkException.checkStatus(response.statusCode(), response.body(), decoder);
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new java.io.IOException(e);
    }
  }
}
''';

const jacksonCodecClass = '''
public class JacksonGraphLinkJsonCodec implements GraphLinkJsonEncoder, GraphLinkJsonDecoder {

  private final ObjectMapper mapper;

  public JacksonGraphLinkJsonCodec() {
    this(new ObjectMapper());
  }

  public JacksonGraphLinkJsonCodec(ObjectMapper mapper) {
    this.mapper = mapper;
  }

  @Override
  public String encode(Object obj) {
    try {
      return mapper.writeValueAsString(obj);
    } catch (Exception e) {
      throw new RuntimeException(e);
    }
  }

  @Override
  @SuppressWarnings("unchecked")
  public Map<String, Object> decode(String json) {
    try {
      return mapper.readValue(json, Map.class);
    } catch (Exception e) {
      throw new RuntimeException(e);
    }
  }
}
''';

const gsonCodecClass = '''
public class GsonGraphLinkJsonCodec implements GraphLinkJsonEncoder, GraphLinkJsonDecoder {

  private final Gson gson;

  public GsonGraphLinkJsonCodec() {
    this(new GsonBuilder().serializeNulls().create());
  }

  public GsonGraphLinkJsonCodec(Gson gson) {
    this.gson = gson;
  }

  @Override
  public String encode(Object obj) {
    return gson.toJson(obj);
  }

  @Override
  @SuppressWarnings("unchecked")
  public Map<String, Object> decode(String json) {
    return gson.fromJson(json, Map.class);
  }
}
''';

const javaSha256 = r'''
public final class GraphLinkSha256 {
    private GraphLinkSha256() {}

    public static String hex(String input) {
        try {
            byte[] digest = MessageDigest.getInstance("SHA-256").digest(input.getBytes(StandardCharsets.UTF_8));
            StringBuilder result = new StringBuilder(digest.length * 2);
            for (byte b : digest) {
                result.append(Character.forDigit((b >> 4) & 0xF, 16)).append(Character.forDigit(b & 0xF, 16));
            }
            return result.toString();
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }
}
''';

const javaPersistedQueries = """
public final class GraphLinkPersistedQueries {
    private GraphLinkPersistedQueries() {}

    public static final int MIN_QUERY_LENGTH = ${persistedQueryMinLength};
    public static final String NOT_FOUND = "PersistedQueryNotFound";
    public static final String NOT_SUPPORTED = "PersistedQueryNotSupported";

    public static Map<String, Object> extensions(String hash) {
        Map<String, Object> persistedQuery = new HashMap<>();
        persistedQuery.put("version", 1);
        persistedQuery.put("sha256Hash", hash);
        Map<String, Object> extensions = new HashMap<>();
        extensions.put("persistedQuery", persistedQuery);
        return extensions;
    }

    public static String failure(String response, GraphLinkJsonDecoder decoder) {
        if (!response.contains("PersistedQuery") && !response.contains("PERSISTED_QUERY")) {
            return null;
        }
        Object errors = decoder.decode(response).get("errors");
        if (!(errors instanceof List)) {
            return null;
        }
        for (Object item : (List<?>) errors) {
            if (!(item instanceof Map)) {
                continue;
            }
            Map<?, ?> error = (Map<?, ?>) item;
            Object details = error.get("extensions");
            Object code = details instanceof Map ? ((Map<?, ?>) details).get("code") : null;
            if (NOT_FOUND.equals(error.get("message")) || "PERSISTED_QUERY_NOT_FOUND".equals(code)) {
                return NOT_FOUND;
            }
            if (NOT_SUPPORTED.equals(error.get("message")) || "PERSISTED_QUERY_NOT_SUPPORTED".equals(code)) {
                return NOT_SUPPORTED;
            }
        }
        return null;
    }
}
""";

const javaGetNotSupported = '''
public class GraphLinkGetNotSupported extends RuntimeException {
    public GraphLinkGetNotSupported(String message) {
        super(message);
    }
}
''';

const javaGetRequest = '''
public final class GraphLinkGetRequest {
    private GraphLinkGetRequest() {}

    public static String queryString(String payload, GraphLinkJsonDecoder decoder, GraphLinkJsonEncoder encoder) {
        Map<String, Object> body = decoder.decode(payload);
        List<String> parts = new ArrayList<>();
        Object operationName = body.get("operationName");
        if (operationName != null) {
            parts.add("operationName=" + escape(operationName.toString()));
        }
        Object variables = body.get("variables");
        if (variables instanceof Map && !((Map<?, ?>) variables).isEmpty()) {
            parts.add("variables=" + escape(encoder.encode(variables)));
        }
        parts.add("extensions=" + escape(encoder.encode(body.get("extensions"))));
        return String.join("&", parts);
    }

    private static String escape(String value) {
        try {
            return URLEncoder.encode(value, "UTF-8").replace("+", "%20");
        } catch (java.io.UnsupportedEncodingException e) {
            throw new IllegalStateException(e);
        }
    }
}
''';

String defaultGetAdapterJava11(bool withParam) => '''
public class DefaultGraphLinkGetAdapter implements GraphLinkClientAdapter {

  private final String url;
  private final Supplier<Map<String, String>> headersProvider;
  private final GraphLinkJsonEncoder encoder;
  private final GraphLinkJsonDecoder decoder;
  private final HttpClient httpClient;

  public DefaultGraphLinkGetAdapter(String url, GraphLinkJsonEncoder encoder, GraphLinkJsonDecoder decoder) {
    this(url, null, encoder, decoder);
  }

  public DefaultGraphLinkGetAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonEncoder encoder, GraphLinkJsonDecoder decoder) {
    this(url, headersProvider, encoder, decoder, HttpClient.newBuilder().version(HttpClient.Version.HTTP_1_1).build());
  }

  public DefaultGraphLinkGetAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonEncoder encoder, GraphLinkJsonDecoder decoder, HttpClient httpClient) {
    this.url = url;
    this.headersProvider = headersProvider;
    this.encoder = encoder;
    this.decoder = decoder;
    this.httpClient = httpClient;
  }

  @Override
  public String execute(String payload${withParam ? ', String operationName' : ''}) {
    HttpResponse<String> response;
    try {
      String separator = url.contains("?") ? "&" : "?";
      HttpRequest.Builder builder = HttpRequest.newBuilder()
          .uri(URI.create(url + separator + GraphLinkGetRequest.queryString(payload, decoder, encoder)))
          .GET();
      if (headersProvider != null) {
        Map<String, String> headers = headersProvider.get();
        if (headers != null) headers.forEach(builder::header);
      }
      response = httpClient.send(builder.build(), HttpResponse.BodyHandlers.ofString());
    } catch (Exception e) {
      throw new RuntimeException(e);
    }
    if (response.statusCode() == 405) {
      throw new GraphLinkGetNotSupported("GET is not allowed");
    }
    return GraphLinkException.checkStatus(response.statusCode(), response.body(), decoder);
  }
}
''';

String defaultGetAdapterOkHttp(bool withParam) => '''
public class DefaultGraphLinkGetAdapter implements GraphLinkClientAdapter {

  private final String url;
  private final Supplier<Map<String, String>> headersProvider;
  private final GraphLinkJsonEncoder encoder;
  private final GraphLinkJsonDecoder decoder;
  private final OkHttpClient httpClient;

  public DefaultGraphLinkGetAdapter(String url, GraphLinkJsonEncoder encoder, GraphLinkJsonDecoder decoder) {
    this(url, null, encoder, decoder);
  }

  public DefaultGraphLinkGetAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonEncoder encoder, GraphLinkJsonDecoder decoder) {
    this(url, headersProvider, encoder, decoder, new OkHttpClient());
  }

  public DefaultGraphLinkGetAdapter(String url, Supplier<Map<String, String>> headersProvider, GraphLinkJsonEncoder encoder, GraphLinkJsonDecoder decoder, OkHttpClient httpClient) {
    this.url = url;
    this.headersProvider = headersProvider;
    this.encoder = encoder;
    this.decoder = decoder;
    this.httpClient = httpClient;
  }

  @Override
  public String execute(String payload${withParam ? ', String operationName' : ''}) {
    try {
      String separator = url.contains("?") ? "&" : "?";
      Request.Builder builder = new Request.Builder()
          .url(url + separator + GraphLinkGetRequest.queryString(payload, decoder, encoder))
          .get();
      if (headersProvider != null) {
        Map<String, String> headers = headersProvider.get();
        if (headers != null) headers.forEach(builder::header);
      }
      try (Response response = httpClient.newCall(builder.build()).execute()) {
        if (response.code() == 405) {
          throw new GraphLinkGetNotSupported("GET is not allowed");
        }
        return GraphLinkException.checkStatus(response.code(), response.body().string(), decoder);
      }
    } catch (GraphLinkGetNotSupported | GraphLinkException e) {
      throw e;
    } catch (Exception e) {
      throw new RuntimeException(e);
    }
  }
}
''';

const javaDomainMatcherHeader = r'''
public class GraphLinkDomainMatcher {
  private final Integer status;
  private final List<String> field;
  private final String value;
  private final BiFunction<Map<String, Object>, String, GraphLinkDomainError> build;

  public GraphLinkDomainMatcher(List<String> field, String value, BiFunction<Map<String, Object>, String, GraphLinkDomainError> build) {
    this(null, field, value, build);
  }

  public GraphLinkDomainMatcher(Integer status, List<String> field, String value, BiFunction<Map<String, Object>, String, GraphLinkDomainError> build) {
    this.status = status;
    this.field = field;
    this.value = value;
    this.build = build;
  }
''';

const javaDomainMatcherGraphQl = r'''

  public static Throwable resolve(Throwable error, String responseKey, List<GraphLinkDomainMatcher> matchers) {
    if (!(error instanceof GraphLinkException)) {
      return error;
    }
    for (GraphLinkError entry : ((GraphLinkException) error).getErrors()) {
      List<Object> path = entry.getPath();
      if (path == null || path.isEmpty() || !responseKey.equals(path.get(0))) {
        continue;
      }
      Map<String, Object> extensions = entry.getExtensions() == null ? Collections.<String, Object>emptyMap() : entry.getExtensions();
      String message = entry.getMessage() == null ? "" : entry.getMessage();
      for (GraphLinkDomainMatcher matcher : matchers) {
        Map<String, Object> root = new HashMap<>();
        root.put("message", message);
        root.put("path", path);
        root.put("extensions", extensions);
        Object found = root;
        for (String segment : matcher.field) {
          found = found instanceof Map ? ((Map<?, ?>) found).get(segment) : null;
        }
        if (!matcher.value.equals(found)) {
          continue;
        }
        try {
          return matcher.build.apply(extensions, message);
        } catch (RuntimeException ignored) {
          // a field is missing or has the wrong type: try the next matcher, then fall back
        }
      }
    }
    return error;
  }
''';

const javaDomainMatcherRest = r'''

  public static Throwable resolveRest(Throwable error, GraphLinkJsonDecoder decoder, List<GraphLinkDomainMatcher> matchers) {
    if (!(error instanceof RestError)) {
      return error;
    }
    RestError failure = (RestError) error;
    Map<String, Object> body = null;
    try {
      body = decoder.decode(failure.getBody());
    } catch (RuntimeException ignored) {
      // not a JSON object: only a status-only matcher can still match
    }
    for (GraphLinkDomainMatcher matcher : matchers) {
      if (matcher.status != null && matcher.status != failure.getStatus()) {
        continue;
      }
      if (matcher.field != null) {
        Object found = body;
        for (String segment : matcher.field) {
          found = found instanceof Map ? ((Map<?, ?>) found).get(segment) : null;
        }
        if (!matcher.value.equals(found)) {
          continue;
        }
      }
      Object message = body == null ? null : body.get("message");
      try {
        return matcher.build.apply(body == null ? Collections.<String, Object>emptyMap() : body, message instanceof String ? (String) message : "");
      } catch (RuntimeException ignored) {
        // a field is missing or has the wrong type: try the next matcher, then fall back
      }
    }
    return error;
  }
''';

