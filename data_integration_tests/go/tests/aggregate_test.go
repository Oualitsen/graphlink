package tests

import (
	"fmt"
	"math"
	"reflect"
	"sort"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	db "graphlink.dev/storetests/clients/aggregate"
)

func instant(iso string) time.Time {
	at, _ := time.Parse(time.RFC3339, iso)
	return at
}

type seedSale struct {
	customer   any
	channel    string
	amount     float64
	units      int
	placedAt   string
	note       any
	city       string
	billing    any
	hasNote    bool
	hasBilling bool
	noCustomer bool
}

func (s seedSale) document() bson.M {
	at := instant(s.placedAt)
	document := bson.M{
		"_id":      bson.NewObjectID(),
		"channel":  s.channel,
		"amount":   s.amount,
		"units":    s.units,
		"placedAt": bson.NewDateTimeFromTime(at),
		"day":      s.placedAt[:10],
		"stamp":    at.UnixMilli(),
		"seconds":  at.Unix(),
		"shipping": bson.M{"city": s.city},
	}
	if !s.noCustomer {
		document["customerId"] = s.customer
	}
	if s.hasNote {
		document["note"] = s.note
	}
	if s.hasBilling {
		document["billing"] = s.billing
	}
	return document
}

func aggregateClient(t *testing.T, seeded bool) *db.GraphLinkDataClient {
	database := connect(t, "graphlink_go_aggregate")
	if seeded {
		sales := []seedSale{
			{customer: "c1", channel: "WEB", amount: 10, units: 1, placedAt: "2026-01-31T23:30:00Z", note: "a", hasNote: true, city: "Paris", billing: bson.M{"city": "Lyon", "zip": "69000"}, hasBilling: true},
			{customer: "c1", channel: "SHOP", amount: 20, units: 2, placedAt: "2026-02-10T12:00:00Z", note: "a", hasNote: true, city: "Paris", billing: nil, hasBilling: true},
			{customer: "c1", channel: "WEB", amount: 30, units: 3, placedAt: "2026-03-31T22:30:00Z", note: nil, hasNote: true, city: "Lyon"},
			{customer: "c2", channel: "WEB", amount: 5, units: 1, placedAt: "2026-03-15T08:15:00Z", city: "Paris", billing: bson.M{"city": "Nice"}, hasBilling: true},
			{noCustomer: true, channel: "SHOP", amount: 100, units: 5, placedAt: "2027-01-01T00:30:00Z", note: "b", hasNote: true, city: "Lyon"},
			{customer: nil, channel: "WEB", amount: 1, units: 1, placedAt: "2026-06-15T12:00:00Z", note: "b", hasNote: true, city: "Paris"},
		}
		documents := []any{}
		for _, sale := range sales {
			documents = append(documents, sale.document())
		}
		if _, err := database.Collection("sales").InsertMany(ctx, documents); err != nil {
			t.Fatal(err)
		}
	}
	return db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database))
}

func text(value *string) string {
	if value == nil {
		return "null"
	}
	return *value
}

func counted[T any](rows []T, key func(T) string, count func(T) int64) map[string]int64 {
	out := map[string]int64{}
	for _, row := range rows {
		out[key(row)] = count(row)
	}
	return out
}

func sameMap(t *testing.T, expected, actual map[string]int64) {
	t.Helper()
	if !reflect.DeepEqual(expected, actual) {
		t.Fatalf("expected %v, got %v", expected, actual)
	}
}

func sorted(values []string) []string {
	out := append([]string{}, values...)
	sort.Strings(out)
	return out
}

func near(t *testing.T, expected float64, actual *float64) {
	t.Helper()
	if actual == nil || math.Abs(expected-*actual) > 1e-6 {
		t.Fatalf("expected about %v, got %v", expected, actual)
	}
}

func TestAggregateComputesEveryFunctionPerCustomerWithANullGroupForMissingAndNullKeys(t *testing.T) {
	queries := aggregateClient(t, true).Queries
	rows := map[string]db.ByCustomer{}
	for _, row := range must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, nil, nil)) {
		rows[text(row.CustomerId)] = row
	}
	equal(t, 3, len(rows))
	c1 := rows["c1"]
	equal(t, int64(3), c1.Orders)
	equal(t, 60.0, c1.Total)
	equal(t, int64(6), c1.Units)
	equal(t, int64(2), c1.Channels)
	near(t, 20, c1.Average)
	near(t, 10, c1.Smallest)
	near(t, 30, c1.Largest)
	near(t, 8.1649658, c1.SpreadPop)
	near(t, 10, c1.SpreadSamp)
	equal(t, "2026-03-31T22:30:00Z", text(c1.Last))
	c2 := rows["c2"]
	equal(t, int64(1), c2.Orders)
	near(t, 0, c2.SpreadPop)
	if c2.SpreadSamp != nil {
		t.Fatal("expected null")
	}
	none := rows["null"]
	equal(t, int64(2), none.Orders)
	equal(t, 101.0, none.Total)
	near(t, 50.5, none.Average)
}

func TestAggregateFiltersBeforeAndAfterTheGroupingSortsSkipsAndLimits(t *testing.T) {
	queries := aggregateClient(t, true).Queries
	web := must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, &db.SaleFilter{Channel: p(db.ChannelWeb)}, nil, nil))
	sameMap(t, map[string]int64{"c1": 2, "c2": 1, "null": 1}, counted(web, func(r db.ByCustomer) string { return text(r.CustomerId) }, func(r db.ByCustomer) int64 { return r.Orders }))

	big := must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, &db.ByCustomerFilter{TotalFilter: &db.GlFloatFilter{Gt: p(50.0)}}, nil))
	equal(t, 2, len(big))
	equal(t, 1, len(must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, &db.ByCustomerFilter{Orders: p(int64(3))}, nil))))

	desc := db.NewGLByCustomerOptions().Sort(db.GlByCustomerSortFieldTotal, db.GlSortDirectionDesc)
	totals := []float64{}
	for _, row := range must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, nil, desc)) {
		totals = append(totals, row.Total)
	}
	equalSlices(t, []float64{101, 60, 5}, totals)
	page := db.NewGLByCustomerOptions().Sort(db.GlByCustomerSortFieldTotal, db.GlSortDirectionDesc).Skip(1).Limit(1)
	rows := must[[]db.ByCustomer](t)(queries.ByCustomer(ctx, nil, nil, page))
	equal(t, 1, len(rows))
	equal(t, 60.0, rows[0].Total)
}

func TestAggregateGroupsByAPathIntoAnEmbeddedObjectAndBySeveralKeys(t *testing.T) {
	queries := aggregateClient(t, true).Queries
	cities := must[[]db.ByCity](t)(queries.ByCity(ctx, nil, nil))
	sameMap(t, map[string]int64{"Paris/69000": 1, "Paris/null": 3, "Lyon/null": 2},
		counted(cities, func(r db.ByCity) string { return r.City + "/" + text(r.BillingZip) }, func(r db.ByCity) int64 { return r.Orders }))
	pairs := must[[]db.ByChannelAndCustomer](t)(queries.ByChannelAndCustomer(ctx, nil, nil))
	sameMap(t, map[string]int64{"WEB/c1": 2, "SHOP/c1": 1, "WEB/c2": 1, "SHOP/null": 1, "WEB/null": 1},
		counted(pairs, func(r db.ByChannelAndCustomer) string { return string(r.Channel) + "/" + text(r.CustomerId) }, func(r db.ByChannelAndCustomer) int64 { return r.Orders }))
}

func TestAggregateCountsAndCollectsWhatHasAValueWhetherMissingOrNull(t *testing.T) {
	queries := aggregateClient(t, true).Queries
	stats := must[db.NoteStats](t)(queries.NoteStats(ctx, nil))
	equal(t, int64(4), stats.WithNote)
	equal(t, int64(2), stats.Notes)
	equalSlices(t, []string{"a", "a", "b", "b"}, sorted(stats.All))
	equalSlices(t, []string{"a", "b"}, sorted(stats.Distinct))
}

func TestAggregateKeepsMissingAndNullValuesInOneGroup(t *testing.T) {
	queries := aggregateClient(t, true).Queries
	notes := must[[]db.ByNote](t)(queries.ByNote(ctx, nil, nil))
	sameMap(t, map[string]int64{"a": 2, "b": 2, "null": 2},
		counted(notes, func(r db.ByNote) string { return text(r.Note) }, func(r db.ByNote) int64 { return r.Orders }))
}

func TestAggregateTotalsOfEveryDocumentAreOneRow(t *testing.T) {
	totals := must[db.Totals](t)(aggregateClient(t, true).Queries.Totals(ctx, nil))
	equal(t, int64(6), totals.Orders)
	equal(t, 166.0, totals.Total)
	near(t, 166.0/6, totals.Average)
	near(t, 100, totals.Largest)
	equalSlices(t, []string{"c1", "c2"}, sorted(totals.Customers))
}

func TestAggregateASingleRowIsZerosEmptyListsAndNulls(t *testing.T) {
	client := aggregateClient(t, false)
	totals := must[db.Totals](t)(client.Queries.Totals(ctx, nil))
	equal(t, int64(0), totals.Orders)
	equal(t, 0.0, totals.Total)
	if totals.Average != nil || totals.Largest != nil || len(totals.Customers) != 0 {
		t.Fatalf("unexpected %v", totals)
	}
	stats := must[db.NoteStats](t)(client.Queries.NoteStats(ctx, nil))
	equal(t, int64(0), stats.WithNote+stats.Notes)
}

func TestAggregateGroupedResultsAreEmptyLists(t *testing.T) {
	client := aggregateClient(t, false)
	equal(t, 0, len(must[[]db.ByCustomer](t)(client.Queries.ByCustomer(ctx, nil, nil, nil))))
	seeded := aggregateClient(t, true)
	equal(t, 0, len(must[[]db.ByCustomer](t)(seeded.Queries.ByCustomer(ctx, &db.SaleFilter{CustomerId: p("nobody")}, nil, nil))))
}

func startCounts(rows []db.TruncMonth) map[string]int64 {
	return counted(rows, func(r db.TruncMonth) string { return r.Start }, func(r db.TruncMonth) int64 { return r.Orders })
}

func TestAggregateTruncatesToEveryUnitInUTC(t *testing.T) {
	queries := aggregateClient(t, true).Queries
	years := must[[]db.TruncYear](t)(queries.TruncYear(ctx, nil, nil))
	sameMap(t, map[string]int64{"2026-01-01T00:00:00Z": 5, "2027-01-01T00:00:00Z": 1},
		counted(years, func(r db.TruncYear) string { return r.Start }, func(r db.TruncYear) int64 { return r.Orders }))
	quarters := must[[]db.TruncQuarter](t)(queries.TruncQuarter(ctx, nil, nil))
	sameMap(t, map[string]int64{"2026-01-01T00:00:00Z": 4, "2026-04-01T00:00:00Z": 1, "2027-01-01T00:00:00Z": 1},
		counted(quarters, func(r db.TruncQuarter) string { return r.Start }, func(r db.TruncQuarter) int64 { return r.Orders }))
	sameMap(t, map[string]int64{"2026-01-01T00:00:00Z": 1, "2026-02-01T00:00:00Z": 1, "2026-03-01T00:00:00Z": 2, "2026-06-01T00:00:00Z": 1, "2027-01-01T00:00:00Z": 1},
		startCounts(must[[]db.TruncMonth](t)(queries.TruncMonth(ctx, nil, nil))))
	weeks := must[[]db.TruncWeek](t)(queries.TruncWeek(ctx, nil, nil))
	sameMap(t, map[string]int64{"2026-01-26T00:00:00Z": 1, "2026-02-09T00:00:00Z": 1, "2026-03-30T00:00:00Z": 1,
		"2026-03-09T00:00:00Z": 1, "2026-06-15T00:00:00Z": 1, "2026-12-28T00:00:00Z": 1},
		counted(weeks, func(r db.TruncWeek) string { return r.Start }, func(r db.TruncWeek) int64 { return r.Orders }))
	equal(t, 6, len(must[[]db.TruncDay](t)(queries.TruncDay(ctx, nil, nil))))
	equal(t, 6, len(must[[]db.TruncHour](t)(queries.TruncHour(ctx, nil, nil))))
	equal(t, 6, len(must[[]db.TruncMinute](t)(queries.TruncMinute(ctx, nil, nil))))
}

func TestAggregateCutsThePartsOfADate(t *testing.T) {
	queries := aggregateClient(t, true).Queries
	byValue := func(values map[int64]int64) map[string]int64 {
		out := map[string]int64{}
		for key, count := range values {
			out[fmt.Sprint(key)] = count
		}
		return out
	}
	check := func(expected map[int64]int64, rows map[string]int64) { sameMap(t, byValue(expected), rows) }

	years := must[[]db.PartYear](t)(queries.PartYear(ctx, nil, nil))
	check(map[int64]int64{2026: 5, 2027: 1}, counted(years, func(r db.PartYear) string { return fmt.Sprint(r.Value) }, func(r db.PartYear) int64 { return r.Orders }))
	isoYears := must[[]db.PartIsoWeekYear](t)(queries.PartIsoWeekYear(ctx, nil, nil))
	check(map[int64]int64{2026: 6}, counted(isoYears, func(r db.PartIsoWeekYear) string { return fmt.Sprint(r.Value) }, func(r db.PartIsoWeekYear) int64 { return r.Orders }))
	weeks := must[[]db.PartIsoWeek](t)(queries.PartIsoWeek(ctx, nil, nil))
	check(map[int64]int64{5: 1, 7: 1, 14: 1, 11: 1, 25: 1, 53: 1}, counted(weeks, func(r db.PartIsoWeek) string { return fmt.Sprint(r.Value) }, func(r db.PartIsoWeek) int64 { return r.Orders }))
	quarters := must[[]db.PartQuarter](t)(queries.PartQuarter(ctx, nil, nil))
	check(map[int64]int64{1: 5, 2: 1}, counted(quarters, func(r db.PartQuarter) string { return fmt.Sprint(r.Value) }, func(r db.PartQuarter) int64 { return r.Orders }))
	months := must[[]db.PartMonth](t)(queries.PartMonth(ctx, nil, nil))
	check(map[int64]int64{1: 2, 2: 1, 3: 2, 6: 1}, counted(months, func(r db.PartMonth) string { return fmt.Sprint(r.Value) }, func(r db.PartMonth) int64 { return r.Orders }))
	days := must[[]db.PartDayOfMonth](t)(queries.PartDayOfMonth(ctx, nil, nil))
	check(map[int64]int64{31: 2, 10: 1, 15: 2, 1: 1}, counted(days, func(r db.PartDayOfMonth) string { return fmt.Sprint(r.Value) }, func(r db.PartDayOfMonth) int64 { return r.Orders }))
	for _, row := range must[[]db.PartDayOfWeek](t)(queries.PartDayOfWeek(ctx, nil, nil)) {
		if row.Value < 1 || row.Value > 7 {
			t.Fatalf("a day of the week is 1 to 7, got %d", row.Value)
		}
	}
	equal(t, 6, len(must[[]db.PartDayOfYear](t)(queries.PartDayOfYear(ctx, nil, nil))))
	hours := must[[]db.PartHour](t)(queries.PartHour(ctx, nil, nil))
	check(map[int64]int64{23: 1, 12: 2, 22: 1, 8: 1, 0: 1}, counted(hours, func(r db.PartHour) string { return fmt.Sprint(r.Value) }, func(r db.PartHour) int64 { return r.Orders }))
}

func TestAggregateCutsADateAndALongThatHoldsMillisecondsOrSecondsWrittenBackAsStored(t *testing.T) {
	queries := aggregateClient(t, true).Queries
	days := must[[]db.ByDay](t)(queries.ByDay(ctx, nil, nil))
	sameMap(t, map[string]int64{"2026-01-01": 1, "2026-02-01": 1, "2026-03-01": 2, "2026-06-01": 1, "2027-01-01": 1},
		counted(days, func(r db.ByDay) string { return r.Start }, func(r db.ByDay) int64 { return r.Orders }))
	for _, row := range must[[]db.ByStamp](t)(queries.ByStamp(ctx, nil, nil)) {
		equal(t, int64(0), row.Start%86400000)
	}
	months := map[int]bool{}
	for _, row := range must[[]db.BySeconds](t)(queries.BySeconds(ctx, nil, nil)) {
		equal(t, int64(0), row.Start%86400)
		months[row.Month] = true
	}
	equal(t, 4, len(months))
}

func TestAggregateCutsInTheTimeZoneOfTheOptions(t *testing.T) {
	queries := aggregateClient(t, true).Queries
	months := must[[]db.TruncMonth](t)(queries.TruncMonth(ctx, nil, db.NewGLTruncMonthOptions().Timezone("Europe/Paris")))
	sameMap(t, map[string]int64{"2026-01-31T23:00:00Z": 2, "2026-02-28T23:00:00Z": 1, "2026-03-31T22:00:00Z": 1,
		"2026-05-31T22:00:00Z": 1, "2026-12-31T23:00:00Z": 1}, startCounts(months))
	parts := must[[]db.PartMonth](t)(queries.PartMonth(ctx, nil, db.NewGLPartMonthOptions().Timezone("Europe/Paris")))
	got := map[int]int64{}
	for _, row := range parts {
		got[row.Value] = row.Orders
	}
	if !reflect.DeepEqual(map[int]int64{2: 2, 3: 1, 4: 1, 6: 1, 1: 1}, got) {
		t.Fatalf("got %v", got)
	}
	fails[[]db.TruncMonth](t, "")(queries.TruncMonth(ctx, nil, db.NewGLTruncMonthOptions().Timezone("Not/AZone")))
}

func TestAggregateANumberScalarIsStoredInItsDeclaredType(t *testing.T) {
	database := connect(t, "graphlink_go_aggregate")
	sale := seedSale{customer: "c1", channel: "WEB", amount: 10, units: 1, placedAt: "2026-01-31T23:30:00Z", city: "Paris"}
	if _, err := database.Collection("sales").InsertOne(ctx, sale.document()); err != nil {
		t.Fatal(err)
	}
	mutations := db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database)).Mutations
	must[db.GlUpdateResult](t)(mutations.RetimeSales(ctx, db.SaleFilter{CustomerId: p("c1")}, db.SaleTimesPatch{Stamp: p(int64(86400000)), Seconds: p(int64(86400))}))
	var types bson.M
	projection := bson.M{"stamp": bson.M{"$type": "$stamp"}, "seconds": bson.M{"$type": "$seconds"}}
	if err := database.Collection("sales").FindOne(ctx, bson.M{}, options.FindOne().SetProjection(projection)).Decode(&types); err != nil {
		t.Fatal(err)
	}
	equal(t, "long", types["stamp"].(string))
	equal(t, "long", types["seconds"].(string))
}

func TestAggregateCutsADayFromAnEpochStoredAsInt32(t *testing.T) {
	database := connect(t, "graphlink_go_aggregate")
	sale := seedSale{customer: "c1", channel: "WEB", amount: 10, units: 1, placedAt: "1970-01-02T10:00:00Z", city: "Paris"}.document()
	sale["stamp"], sale["seconds"] = int32(122400000), int32(122400)
	if _, err := database.Collection("sales").InsertOne(ctx, sale); err != nil {
		t.Fatal(err)
	}
	queries := db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database)).Queries
	stamps := must[[]db.ByStamp](t)(queries.ByStamp(ctx, nil, nil))
	equal(t, 1, len(stamps))
	equal(t, int64(86400000), stamps[0].Start)
	seconds := must[[]db.BySeconds](t)(queries.BySeconds(ctx, nil, nil))
	equal(t, 1, len(seconds))
	equal(t, int64(86400), seconds[0].Start)
	equal(t, 1, seconds[0].Month)
}
