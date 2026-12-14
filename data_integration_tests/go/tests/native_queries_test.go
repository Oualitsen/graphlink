package tests

import (
	"errors"
	"sort"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"

	db "graphlink.dev/storetests/clients/native"
)

func nativeClient(t *testing.T) (*db.GraphLinkDataClient, bson.ObjectID) {
	database := connect(t, "graphlink_go_native")
	first := bson.NewObjectID()
	order := func(id bson.ObjectID, customer, status string, amount float64, paidAt string) bson.M {
		var paid any
		if paidAt != "" {
			at, _ := time.Parse(time.RFC3339, paidAt)
			paid = bson.NewDateTimeFromTime(at)
		}
		return bson.M{"_id": id, "customerId": customer, "status": status, "amount": amount, "paidAt": paid}
	}
	_, err := database.Collection("orders").InsertMany(ctx, []any{
		order(first, "c1", "PAID", 10.5, "2026-01-10T00:00:00Z"),
		order(bson.NewObjectID(), "c1", "PAID", 30.5, "2026-03-10T00:00:00Z"),
		order(bson.NewObjectID(), "c1", "NEW", 5.5, ""),
		order(bson.NewObjectID(), "c2", "SHIPPED", 7.5, "2026-02-10T00:00:00Z"),
	})
	if err != nil {
		t.Fatal(err)
	}
	return db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database)), first
}

func totals(orders []db.Order) []float64 {
	out := []float64{}
	for _, order := range orders {
		out = append(out, order.Total)
	}
	return out
}

func TestNativeQueriesFindsWithArgumentsAndDropsAnEmptySlot(t *testing.T) {
	client, _ := nativeClient(t)
	equalSlices(t, []float64{30.5, 10.5}, totals(must[[]db.Order](t)(client.Queries.PaidSince(ctx, "c1", p("2026-01-01T00:00:00Z")))))
	equalSlices(t, []float64{30.5}, totals(must[[]db.Order](t)(client.Queries.PaidSince(ctx, "c1", p("2026-02-01T00:00:00Z")))))
	equal(t, 3, len(must[[]db.Order](t)(client.Queries.PaidSince(ctx, "c1", nil))))
}

func TestNativeQueriesDecodesAProjectedObjectType(t *testing.T) {
	client, _ := nativeClient(t)
	summaries := must[[]db.OrderSummary](t)(client.Queries.OrderSummaries(ctx, "c2"))
	equal(t, 1, len(summaries))
	equal(t, 7.5, summaries[0].Total)
}

func TestNativeQueriesAggregatesFromAFile(t *testing.T) {
	client, _ := nativeClient(t)
	revenue := must[[]db.CustomerRevenue](t)(client.Queries.RevenueByCustomer(ctx, "2026-01-01T00:00:00Z"))
	equal(t, 2, len(revenue))
	equal(t, db.CustomerRevenue{CustomerId: "c1", Total: 41, Orders: 2}, revenue[0])
	equal(t, 1, len(must[[]db.CustomerRevenue](t)(client.Queries.RevenueByCustomer(ctx, "2026-03-01T00:00:00Z"))))
}

func TestNativeQueriesDistinctReturnsEnums(t *testing.T) {
	client, _ := nativeClient(t)
	statuses := map[db.OrderStatus]bool{}
	for _, status := range must[[]db.OrderStatus](t)(client.Queries.UsedStatuses(ctx)) {
		statuses[status] = true
	}
	equal(t, 3, len(statuses))
	equal(t, true, statuses[db.OrderStatusShipped])
}

func TestNativeQueriesCounts(t *testing.T) {
	client, _ := nativeClient(t)
	equal(t, 3, must[int](t)(client.Queries.PaidCount(ctx, "2026-01-01T00:00:00Z")))
	equal(t, 1, must[int](t)(client.Queries.PaidCount(ctx, "2026-03-01T00:00:00Z")))
}

func TestNativeQueriesAnIdArgumentIsAnObjectId(t *testing.T) {
	client, first := nativeClient(t)
	equal(t, 10.5, must[*db.Order_IdTotal](t)(client.Queries.OrderById(ctx, first.Hex())).Total)
	if must[*db.Order_IdTotal](t)(client.Queries.OrderById(ctx, bson.NewObjectID().Hex())) != nil {
		t.Fatal("expected nil")
	}
}

func TestNativeQueriesASingleResultThrowsWhenThereAreMany(t *testing.T) {
	client, _ := nativeClient(t)
	fails[*db.Order_Id](t, "more than one result")(client.Queries.AnyOrderOf(ctx, "c1"))
	if must[*db.Order_Id](t)(client.Queries.AnyOrderOf(ctx, "c2")) == nil {
		t.Fatal("expected an order")
	}
}

func TestNativeQueriesEnumArgumentsAndNullFilters(t *testing.T) {
	client, _ := nativeClient(t)
	equal(t, 2, len(must[[]db.Order_IdStatus](t)(client.Queries.OrdersWithStatus(ctx, p(db.OrderStatusPaid)))))
	equal(t, 4, len(must[[]db.Order_IdStatus](t)(client.Queries.OrdersWithStatus(ctx, nil))))
}

func TestNativeQueriesAnEmptyPipelineStageIsDropped(t *testing.T) {
	client, _ := nativeClient(t)
	equal(t, 3, len(must[[]db.Order_IdStatus](t)(client.Queries.PaidOrNew(ctx, []db.OrderStatus{db.OrderStatusPaid, db.OrderStatusNew}))))
	equal(t, 4, len(must[[]db.Order_IdStatus](t)(client.Queries.PaidOrNew(ctx, nil))))
}

func TestNativeQueriesALiteralNullInANativeFilterIsKept(t *testing.T) {
	client, _ := nativeClient(t)
	equalSlices(t, []float64{5.5}, totals(must[[]db.Order](t)(client.Queries.UnpaidOf(ctx, "c1"))))
	equalSlices(t, []float64{5.5}, totals(must[[]db.Order](t)(client.Queries.Unpaid(ctx))))
}

func TestNativeQueriesANativeDateLiteralInMillisecondsRuns(t *testing.T) {
	client, _ := nativeClient(t)
	found := totals(must[[]db.Order](t)(client.Queries.PaidFromFebruary(ctx)))
	sort.Float64s(found)
	equalSlices(t, []float64{7.5, 30.5}, found)
}

func TestNativeQueriesADistinctValueOfTheWrongTypeIsDecode(t *testing.T) {
	database := connect(t, "graphlink_go_native")
	client := db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database))
	orders := database.Collection("orders")
	for _, bad := range []struct {
		query, field string
		value        any
	}{{"usedCustomers", "customerId", 5}, {"usedCustomers", "customerId", nil}, {"usedStatuses", "status", 5}} {
		id := bson.NewObjectID()
		document := bson.M{"_id": id, "customerId": "c9", "status": "PAID", "amount": 1.0, "paidAt": nil}
		document[bad.field] = bad.value
		must[any](t)(orders.InsertOne(ctx, document))
		var err error
		if bad.query == "usedCustomers" {
			_, err = client.Queries.UsedCustomers(ctx)
		} else {
			_, err = client.Queries.UsedStatuses(ctx)
		}
		var failure *db.GLDbError
		if !errors.As(err, &failure) {
			t.Fatalf("%s: expected a *GLDbError, got %T: %v", bad.query, err, err)
		}
		equal(t, db.GLDbDecode, failure.Kind)
		if !strings.Contains(failure.Message, bad.query) {
			t.Fatalf("the message does not name %s: %s", bad.query, failure.Message)
		}
		must[any](t)(orders.DeleteOne(ctx, bson.M{"_id": id}))
	}
}

func TestNativeQueriesANativeCommandHoldsAnIntegerLiteralBeyond32Bits(t *testing.T) {
	client, _ := nativeClient(t)
	equal(t, 4, must[int](t)(client.Queries.SmallOrderCount(ctx)))
}

func TestNativeQueriesArgumentsNamedLikeGeneratedCodeArePassedAsGiven(t *testing.T) {
	client, _ := nativeClient(t)
	equal(t, 3, len(must[[]db.Order_CustomerIdId](t)(client.Queries.OrdersOfCustomer(ctx, "c1"))))
	equal(t, 3, must[int](t)(client.Queries.CountOfCustomer(ctx, "c1")))
	equal(t, 4, must[int](t)(client.Queries.OrdersMatching(ctx, "c1", "c2", "zz")))
	equal(t, 3, len(must[[]db.Order_CustomerIdId](t)(client.Queries.DocList(ctx, "c1"))))
	equal(t, 3, len(must[[]db.Order_CustomerIdId](t)(client.Queries.DocFound(ctx, "c1"))))
	if must[*db.Order_CustomerIdId](t)(client.Queries.DocOne(ctx, "c1")) == nil {
		t.Fatal("expected an order")
	}
	equal(t, 3, must[int](t)(client.Queries.DocCount(ctx, "c1")))
	equal(t, 1, len(must[[]string](t)(client.Queries.DocDistinct(ctx, "c1"))))
	equal(t, 2, len(must[[]db.CountOf](t)(client.Queries.DocAggregate(ctx, "c1"))))
}
