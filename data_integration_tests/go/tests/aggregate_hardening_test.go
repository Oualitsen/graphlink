package tests

import (
	"fmt"
	"sort"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	db "graphlink.dev/storetests/clients/aggregate"
)

// Edge cases of declared aggregations that the feature tests do not reach.

func aggregateHardening(t *testing.T) (*db.GraphLinkDataQueries, *mongo.Collection) {
	database := connect(t, "graphlink_go_aggregate_hardening")
	return db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database)).Queries, database.Collection("sales")
}

func hSale(customer any, amount, units any, placedAt string) bson.M {
	at := instant(placedAt)
	return bson.M{"customerId": customer, "channel": "WEB", "amount": amount, "units": units,
		"placedAt": bson.NewDateTimeFromTime(at), "day": placedAt[:10], "stamp": at.UnixMilli(), "seconds": at.Unix(),
		"shipping": bson.M{"city": "Paris"}}
}

func hSales(t *testing.T, sales *mongo.Collection, documents ...bson.M) {
	t.Helper()
	items := make([]any, len(documents))
	for i, document := range documents {
		items[i] = document
	}
	if _, err := sales.InsertMany(ctx, items); err != nil {
		t.Fatal(err)
	}
}

func hThreeCustomers(t *testing.T, sales *mongo.Collection) {
	hSales(t, sales, hSale("c1", 10.0, 1, "2026-01-10T10:00:00Z"), hSale("c1", 20.0, 1, "2026-01-11T10:00:00Z"),
		hSale("c2", 5.0, 1, "2026-01-12T10:00:00Z"), hSale("c3", 100.0, 1, "2026-01-13T10:00:00Z"))
}

func hFiftyCustomers(t *testing.T, sales *mongo.Collection) {
	documents := []bson.M{}
	for i := 0; i < 50; i++ {
		documents = append(documents, hSale(fmt.Sprintf("c%d", i), 1.0, 1, "2026-01-10T10:00:00Z"))
	}
	hSales(t, sales, documents...)
}

func hCustomers(rows []db.ByCustomer) []string {
	out := []string{}
	for _, row := range rows {
		if row.CustomerId == nil {
			out = append(out, "<nil>")
		} else {
			out = append(out, *row.CustomerId)
		}
	}
	return out
}

func TestAggregateHardeningALimitOfZeroReturnsNoRow(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hThreeCustomers(t, sales)
	equal(t, 0, len(must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, nil, db.NewGLByCustomerOptions().Limit(0)))))
}

func TestAggregateHardeningANegativeLimitOrSkipIsRefusedBeforeTheDatabase(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hThreeCustomers(t, sales)
	_, err := queries.ByCustomer(ctx, nil, nil, db.NewGLByCustomerOptions().Limit(-1))
	hRefused(t, err)
	_, err = queries.ByCustomer(ctx, nil, nil, db.NewGLByCustomerOptions().Skip(-1))
	hRefused(t, err)
}

func TestAggregateHardeningPagesWithoutASortCoverEveryGroupOnce(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hFiftyCustomers(t, sales)
	seen := map[string]bool{}
	for page := 0; page < 10; page++ {
		for _, c := range hCustomers(must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, nil, db.NewGLByCustomerOptions().Skip(page*5).Limit(5)))) {
			seen[c] = true
		}
	}
	equal(t, 50, len(seen))
}

func TestAggregateHardeningPagesSortedOnEqualValuesCoverEveryGroupOnce(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hFiftyCustomers(t, sales)
	seen := map[string]bool{}
	for page := 0; page < 10; page++ {
		options := db.NewGLByCustomerOptions().Sort(db.GlByCustomerSortFieldOrders, db.GlSortDirectionDesc).Skip(page * 5).Limit(5)
		for _, c := range hCustomers(must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, nil, options))) {
			seen[c] = true
		}
	}
	equal(t, 50, len(seen))
}

func TestAggregateHardeningCombinesHavingConditions(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hThreeCustomers(t, sales)
	byName := func() *db.GLByCustomerOptions {
		return db.NewGLByCustomerOptions().Sort(db.GlByCustomerSortFieldCustomerId, db.GlSortDirectionAsc)
	}
	having := func(filter db.ByCustomerFilter) []string {
		return hCustomers(must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, &filter, byName())))
	}
	twoOrders := db.ByCustomerFilter{Orders: p(int64(2))}
	big := db.ByCustomerFilter{TotalFilter: &db.GlFloatFilter{Gt: p(50.0)}}
	equalSlices(t, []string{"c1", "c3"}, having(db.ByCustomerFilter{Or: []db.ByCustomerFilter{twoOrders, big}}))
	equalSlices(t, []string{"c2", "c3"}, having(db.ByCustomerFilter{Not: &twoOrders}))
	equalSlices(t, []string{"c1", "c2", "c3"}, having(db.ByCustomerFilter{}))
	equalSlices(t, []string{"c1", "c2", "c3"}, having(db.ByCustomerFilter{OrdersFilter: &db.GlLongFilter{}}))
}

func TestAggregateHardeningReadsAmountsStoredAsIntegers(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hSales(t, sales, hSale("c1", int32(10), 1, "2026-01-10T10:00:00Z"), hSale("c1", int64(20), 1, "2026-01-11T10:00:00Z"))
	c1 := must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, nil, nil))[0]
	equal(t, 30.0, c1.Total)
	equal(t, 10.0, *c1.Smallest)
	equal(t, 20.0, *c1.Largest)
	equal(t, 15.0, *c1.Average)
}

func TestAggregateHardeningSumsAnIntegerFieldStoredWithMixedNumberTypes(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hSales(t, sales, hSale("c1", 1.0, int32(1), "2026-01-10T10:00:00Z"), hSale("c1", 1.0, 2.0, "2026-01-11T10:00:00Z"),
		hSale("c1", 1.0, int64(3), "2026-01-12T10:00:00Z"))
	equal(t, int64(6), must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, nil, nil))[0].Units)
}

func TestAggregateHardeningSumsBeyondTheIntRange(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hSales(t, sales, hSale("c1", 1.0, int32(2147483647), "2026-01-10T10:00:00Z"), hSale("c1", 1.0, int32(2147483647), "2026-01-11T10:00:00Z"))
	equal(t, int64(2*2147483647), must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, nil, nil))[0].Units)
}

func TestAggregateHardeningTotalsOverMissingAmountsAreZeroAndNull(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hSales(t, sales, bson.M{"customerId": "c1", "channel": "WEB", "units": 1,
		"placedAt": bson.NewDateTimeFromTime(time.Unix(0, 0)), "shipping": bson.M{"city": "Paris"}})
	totals := must[db.Totals](t)(queries.Totals(ctx, nil))
	equal(t, int64(1), totals.Orders)
	equal(t, 0.0, totals.Total)
	if totals.Average != nil || totals.Largest != nil {
		t.Fatalf("expected nil average and largest, got %v %v", totals.Average, totals.Largest)
	}
}

func TestAggregateHardeningAcceptsAFixedOffsetAsTheTimeZone(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hSales(t, sales, hSale("c1", 1.0, 1, "2026-01-31T23:30:00Z"))
	equal(t, "2026-01-31T18:30:00Z", must[[]db.TruncMonth](t)(queries.TruncMonth(ctx, nil, db.NewGLTruncMonthOptions().Timezone("+05:30")))[0].Start)
	equal(t, 5, must[[]db.PartHour](t)(queries.PartHour(ctx, nil, db.NewGLPartHourOptions().Timezone("+05:30")))[0].Value)
}

func TestAggregateHardeningKeepsTheStartOfAMonthAcrossADaylightSavingChange(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hSales(t, sales, hSale("c1", 1.0, 1, "2026-03-31T10:00:00Z"), hSale("c1", 1.0, 1, "2026-11-02T10:00:00Z"))
	starts := []string{}
	for _, row := range must[[]db.TruncMonth](t)(queries.TruncMonth(ctx, nil, db.NewGLTruncMonthOptions().Timezone("America/New_York"))) {
		starts = append(starts, row.Start)
	}
	sort.Strings(starts)
	equalSlices(t, []string{"2026-03-01T05:00:00Z", "2026-11-01T04:00:00Z"}, starts)
}

func TestAggregateHardeningAnEmptyTimeZoneIsRefusedBeforeTheDatabase(t *testing.T) {
	queries, sales := aggregateHardening(t)
	hSales(t, sales, hSale("c1", 1.0, 1, "2026-01-31T23:30:00Z"))
	_, err := queries.TruncMonth(ctx, nil, db.NewGLTruncMonthOptions().Timezone(""))
	hRefused(t, err)
}
