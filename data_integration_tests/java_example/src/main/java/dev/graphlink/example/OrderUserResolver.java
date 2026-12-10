package dev.graphlink.example;

import dev.graphlink.example.generated.client.GLDbContext;
import dev.graphlink.example.generated.inputs.GlidFilter;
import dev.graphlink.example.generated.inputs.UserFilter;
import dev.graphlink.example.generated.resolvers.OrderResolvers;
import dev.graphlink.example.generated.types.UserRow;

import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

/** `Order.user`, written by hand. */
public class OrderUserResolver implements OrderResolvers {

    @Override
    public Map<String, UserRow> user(GLDbContext context, List<String> userIds) {
        return context.rows.findUsers(new UserFilter().idFilter(new GlidFilter().in(userIds))).stream()
                .collect(Collectors.toMap(UserRow::getId, u -> u));
    }
}
