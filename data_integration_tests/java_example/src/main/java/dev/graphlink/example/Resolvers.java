//package dev.graphlink.example;
//
//import dev.graphlink.example.generated.client.GLDbContext;
//import dev.graphlink.example.generated.inputs.GlidFilter;
//import dev.graphlink.example.generated.inputs.OrderFilter;
//import dev.graphlink.example.generated.resolvers.UserResolvers;
//import dev.graphlink.example.generated.types.OrderRow;
//
//import java.util.List;
//import java.util.Map;
//import java.util.stream.Collectors;
//
///** `User.orders`, written by hand: one query for all the users of a level. */
//public class Resolvers {
//
//    public Map<String, List<OrderRow>> orders(GLDbContext context, List<String> userIds) {
//        return context.rows.findOrders(new OrderFilter().userIdFilter(new GlidFilter().in(userIds))).stream()
//                .collect(Collectors.groupingBy(OrderRow::getUserId));
//    }
//}
