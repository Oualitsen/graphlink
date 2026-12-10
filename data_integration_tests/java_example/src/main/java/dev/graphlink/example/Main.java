package dev.graphlink.example;

import com.mongodb.ConnectionString;
import com.mongodb.MongoClientSettings;
import com.mongodb.client.MongoClient;
import com.mongodb.client.MongoClients;
import com.mongodb.client.MongoDatabase;
import com.mongodb.event.CommandListener;
import com.mongodb.event.CommandStartedEvent;
import dev.graphlink.example.generated.adapters.GLMongoAdapter;
import dev.graphlink.example.generated.client.GraphLinkDataClient;
import dev.graphlink.example.generated.enums.GlOrderSortField;
import dev.graphlink.example.generated.enums.GlSortDirection;
import dev.graphlink.example.generated.enums.OrderStatus;
import dev.graphlink.example.generated.inputs.GLFindOrdersOptions;
import dev.graphlink.example.generated.inputs.GlFloatFilter;
import dev.graphlink.example.generated.inputs.OrderFilter;
import dev.graphlink.example.generated.inputs.OrderInput;
import dev.graphlink.example.generated.inputs.OrderPatch;
import dev.graphlink.example.generated.inputs.UserFilter;
import dev.graphlink.example.generated.inputs.UserInput;
import dev.graphlink.example.generated.types.Order;
import dev.graphlink.example.generated.types.User;
import dev.graphlink.example.generated.types.User_IdNameOrders;
import org.bson.BsonDocument;

import java.time.Instant;
import java.util.Arrays;
import java.util.List;

public class Main {

    public static void main(String[] args) {
        String uri = System.getenv().getOrDefault("MONGO_URI", "mongodb://127.0.0.1:27018");
        MongoClientSettings settings = MongoClientSettings.builder()
                .applyConnectionString(new ConnectionString(uri))
                .addCommandListener(new CommandPrinter())
                .build();
        try (MongoClient mongo = MongoClients.create(settings)) {
            MongoDatabase database = mongo.getDatabase("graphlink_example");
            database.drop();
            run(new GraphLinkDataClient(new GLMongoAdapter(database), new Resolvers(), new OrderUserResolver()));
        }
    }

    private static void run(GraphLinkDataClient client) {
        title("insert");
        String ann = client.mutations.createUser(UserInput.builder().name("ann").email("ann@example.com").build());
        String bob = client.mutations.createUser(UserInput.builder().name("bob").email("bob@example.com").build());
        order(client, ann, 25, OrderStatus.PAID);
        order(client, ann, 120, OrderStatus.NEW);
        order(client, bob, 60, OrderStatus.NEW);

        title("find, only the selected fields");
        for (User user : client.queries.userNames()) {
            System.out.println(user.toJson());
        }

        title("filter, sort and limit");
        OrderFilter big = new OrderFilter().totalFilter(new GlFloatFilter().gt(50.0));
        GLFindOrdersOptions options = new GLFindOrdersOptions().sort(GlOrderSortField.TOTAL, GlSortDirection.DESC).limit(10);
        for (Order order : client.queries.findOrders(big, options)) {
            System.out.println(order.toJson());
        }

        title("users with their orders (resolved field)");
        for (User_IdNameOrders user : client.queries.usersWithOrders(null)) {
            System.out.println(user.toJson());
        }

        title("one whole user: its resolved fields are filled too");
        User found = client.queries.findUser(new UserFilter().name("ann"));
        System.out.println(found.toJson());

        title("update");
        System.out.println(client.mutations
                .updateOrders(new OrderFilter().userId(ann).status(OrderStatus.NEW), new OrderPatch().status(OrderStatus.PAID))
                .toJson());

        title("count and delete");
        System.out.println("paid: " + client.queries.countOrders(new OrderFilter().status(OrderStatus.PAID)));
        System.out.println(client.mutations.deleteOrders(new OrderFilter().userId(bob)).toJson());
    }

    private static void order(GraphLinkDataClient client, String userId, double total, OrderStatus status) {
        client.mutations.createOrder(OrderInput.builder()
                .userId(userId)
                .total(total)
                .status(status)
                .createdAt(Instant.now().toString())
                .build());
    }

    private static void title(String text) {
        System.out.println("\n=== " + text + " ===");
    }

    /** Prints what the generated client sends to MongoDB. */
    private static final class CommandPrinter implements CommandListener {
        private static final List<String> SHOWN = Arrays.asList("find", "insert", "update", "delete", "count", "aggregate");
        private static final List<String> HIDDEN = Arrays.asList("lsid", "$db", "$clusterTime", "$readPreference");

        @Override
        public void commandStarted(CommandStartedEvent event) {
            if (!SHOWN.contains(event.getCommandName())) return;
            // A copy: the command of a read cannot be modified.
            BsonDocument command = new BsonDocument();
            event.getCommand().forEach((key, value) -> {
                if (!HIDDEN.contains(key)) command.put(key, value);
            });
            System.out.println("  mongo> " + command.toJson());
        }
    }
}
