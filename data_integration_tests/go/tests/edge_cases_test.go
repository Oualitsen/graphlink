package tests

import (
	"errors"
	"fmt"
	"math"
	"math/big"
	"reflect"
	"sort"
	"strings"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	complexdb "graphlink.dev/storetests/clients/complex"
	querydb "graphlink.dev/storetests/clients/native"
	nativedb "graphlink.dev/storetests/clients/nativew"
	db "graphlink.dev/storetests/clients/users"
)

// Values a caller or another program can get wrong, on the users, complex and native-writes schemas.

const edgeAnn = "65f100000000000000000002"

type edge struct {
	database *mongo.Database
	users    *db.GraphLinkDataClient
	complex  *complexdb.GraphLinkDataClient
	nativew  *nativedb.GraphLinkDataClient
	native   *querydb.GraphLinkDataClient
}

func edgeCases(t *testing.T) edge {
	users, database := usersClient(t, "graphlink_go_edge_cases")
	return edge{database: database, users: users,
		complex: complexdb.NewGraphLinkDataClient(complexdb.NewGLMongoAdapter(database)),
		nativew: nativedb.NewGraphLinkDataClient(nativedb.NewGLMongoAdapter(database)),
		native:  querydb.NewGraphLinkDataClient(querydb.NewGLMongoAdapter(database))}
}

func (e edge) insert(t *testing.T, collection string, document bson.M) {
	t.Helper()
	if _, err := e.database.Collection(collection).InsertOne(ctx, document); err != nil {
		t.Fatal(err)
	}
}

func (e edge) stored(t *testing.T, collection string, id any) bson.M {
	t.Helper()
	var document bson.M
	if err := e.database.Collection(collection).FindOne(ctx, bson.M{"_id": id}).Decode(&document); err != nil {
		t.Fatal(err)
	}
	return document
}

func (e edge) count(t *testing.T, collection string, filter bson.M) int64 {
	t.Helper()
	n, err := e.database.Collection(collection).CountDocuments(ctx, filter)
	if err != nil {
		t.Fatal(err)
	}
	return n
}

func edgeUser(name, createdAt string) db.UserInput {
	return db.UserInput{Name: p(name), Status: db.UserStatusTrial, Tags: []string{}, CreatedAt: createdAt}
}

func edgeFailsNaming(t *testing.T, field string, err error) {
	t.Helper()
	if err == nil || !strings.Contains(err.Error(), field) {
		t.Fatalf("expected an error naming %s, got %v", field, err)
	}
}

func edgeCustomer(t *testing.T, name, born string) complexdb.CustomerInput {
	input := minimalCustomer(name)
	input["profile"] = map[string]any{"first": name, "last": "z", "born": born}
	return must[complexdb.CustomerInput](t)(complexdb.CustomerInputFromJson(input))
}

// Users

func TestEdgeCasesSortsByIdDescendingAcrossPages(t *testing.T) {
	e := edgeCases(t)
	for i := 0; i < 20; i++ {
		e.insert(t, "users", hRaw("same"))
	}
	cursor, err := e.database.Collection("users").Find(ctx, bson.M{})
	if err != nil {
		t.Fatal(err)
	}
	var all []bson.M
	if err := cursor.All(ctx, &all); err != nil {
		t.Fatal(err)
	}
	expected := []string{}
	for _, document := range all {
		expected = append(expected, document["_id"].(bson.ObjectID).Hex())
	}
	sort.Sort(sort.Reverse(sort.StringSlice(expected)))
	seen := []string{}
	for page := 0; page < 5; page++ {
		options := db.NewGLFindUsersOptions().Sort(db.GlUserSortFieldId, db.GlSortDirectionDesc).Skip(page * 5).Limit(5)
		for _, user := range must[[]db.User](t)(e.users.Queries.FindUsers(ctx, nil, options)) {
			seen = append(seen, user.Id)
		}
	}
	equalSlices(t, expected, seen)
}

func TestEdgeCasesAnEmptyBatchCreatesNothing(t *testing.T) {
	e := edgeCases(t)
	equal(t, 0, len(must[[]string](t)(e.users.Mutations.CreateUsers(ctx, []db.UserInput{}))))
	equal(t, int64(3), e.count(t, "users", bson.M{}))
}

func TestEdgeCasesImpossibleCalendarDatesAreRefused(t *testing.T) {
	e := edgeCases(t)
	for _, date := range []string{"2026-02-30T10:00:00Z", "2026-04-31T10:00:00Z", "2026-13-01T10:00:00Z",
		"2026-04-01T24:00:00Z", "2026-04-01T10:60:00Z", "2026-04-01T10:00:00+0200"} {
		t.Run(date, func(t *testing.T) {
			_, err := e.users.Mutations.CreateUser(ctx, edgeUser("zed", date))
			hRefused(t, err)
		})
	}
	equal(t, int64(3), e.count(t, "users", bson.M{}))
}

func TestEdgeCasesABadDateInAPatchIsRefusedBeforeTheDatabase(t *testing.T) {
	e := edgeCases(t)
	ann := must[bson.ObjectID](t)(bson.ObjectIDFromHex(edgeAnn))
	before := e.stored(t, "users", ann)
	for _, date := range []string{"yesterday", "2026-02-30T10:00:00Z"} {
		t.Run(date, func(t *testing.T) {
			_, err := e.users.Mutations.BanUsers(ctx, db.UserFilter{Name: p("ann")}, db.UserPatch{CreatedAt: p(date)})
			hRefused(t, err)
		})
	}
	equal(t, before["createdAt"], e.stored(t, "users", ann)["createdAt"])
}

func TestEdgeCasesAMalformedIdInAFilterIsRefused(t *testing.T) {
	e := edgeCases(t)
	_, err := e.users.Queries.FindUsers(ctx, &db.UserFilter{Id: p("bad")}, nil)
	hRefused(t, err)
	_, err = e.users.Queries.FindUsers(ctx, &db.UserFilter{IdFilter: &db.GlidFilter{In: []string{"bad"}}}, nil)
	hRefused(t, err)
	_, err = e.users.Mutations.DeleteUsers(ctx, db.UserFilter{IdFilter: &db.GlidFilter{Nin: []string{"bad"}}})
	hRefused(t, err)
	equal(t, int64(3), e.count(t, "users", bson.M{}))
}

func TestEdgeCasesADateStoredAsTextNamesTheField(t *testing.T) {
	e := edgeCases(t)
	e.insert(t, "users", hWith(hRaw("texted"), "createdAt", "2026-01-01T00:00:00Z"))
	_, err := e.users.Queries.FindUser(ctx, db.UserFilter{Name: p("texted")}, nil)
	edgeFailsNaming(t, "createdAt", err)
}

func TestEdgeCasesAListStoredAsAValueNamesTheField(t *testing.T) {
	e := edgeCases(t)
	e.insert(t, "users", hWith(hRaw("flat"), "tags", "vip"))
	_, err := e.users.Queries.FindUser(ctx, db.UserFilter{Name: p("flat")}, nil)
	edgeFailsNaming(t, "tags", err)
}

func TestEdgeCasesAnEmbeddedDocumentStoredAsAValueNamesTheField(t *testing.T) {
	e := edgeCases(t)
	e.insert(t, "users", hWith(hRaw("flat"), "address", "Paris"))
	_, err := e.users.Queries.FindUser(ctx, db.UserFilter{Name: p("flat")}, nil)
	edgeFailsNaming(t, "address", err)
}

func TestEdgeCasesAnUpsertCountsOnlyTheEqualitiesOfItsFilter(t *testing.T) {
	e := edgeCases(t)
	patch := db.UserPatch{Tags: []string{}, CreatedAt: p("2026-04-01T10:00:00Z")}
	trial := db.UserStatusTrial
	must[db.GlUpsertResult](t)(e.users.Mutations.SaveUser(ctx,
		db.UserFilter{And: []db.UserFilter{{Name: p("new")}, {Status: &trial}}}, patch))
	equal(t, db.UserStatusTrial, must[*db.User](t)(e.users.Queries.FindUser(ctx, db.UserFilter{Name: p("new")}, nil)).Status)
	_, err := e.users.Mutations.SaveUser(ctx,
		db.UserFilter{Name: p("other"), StatusFilter: &db.GlUserStatusFilter{In: []db.UserStatus{db.UserStatusTrial}}}, patch)
	edgeFailsNaming(t, "status", hRefused(t, err))
	equal(t, int64(0), e.count(t, "users", bson.M{"user_name": "other"}))
}

// Complex: dates, references and decimals in filters and patches

func TestEdgeCasesBadValuesInAFilterAreRefused(t *testing.T) {
	e := edgeCases(t)
	must[string](t)(e.complex.Mutations.CreateCustomer(ctx, edgeCustomer(t, "ann", "1990-05-06")))
	for name, filter := range map[string]complexdb.CustomerFilter{
		"since":       {Since: p("yesterday")},
		"ownerRef":    {OwnerRef: p("bad")},
		"balance":     {Balance: p("abc")},
		"sinceFilter": {SinceFilter: &complexdb.GlDateTimeFilter{Gt: p("2026-02-30T00:00:00Z")}},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := e.complex.Queries.FindCustomers(ctx, &filter, nil)
			hRefused(t, err)
		})
	}
}

func TestEdgeCasesBadValuesInAPatchAreRefusedBeforeTheDatabase(t *testing.T) {
	e := edgeCases(t)
	id := must[string](t)(e.complex.Mutations.CreateCustomer(ctx, edgeCustomer(t, "ann", "1990-05-06")))
	oid := must[bson.ObjectID](t)(bson.ObjectIDFromHex(id))
	before := e.stored(t, "customers", oid)
	for name, patch := range map[string]complexdb.CustomerPatch{
		"since":         {Since: p("yesterday")},
		"balance abc":   {Balance: p("abc")},
		"balance 1.2.3": {Balance: p("1.2.3")},
		"ownerRef":      {OwnerRef: p("bad")},
		"born":          {Profile: &complexdb.ProfilePatch{Born: p("1990-02-30")}},
	} {
		t.Run(name, func(t *testing.T) {
			_, err := e.complex.Mutations.UpdateCustomers(ctx, complexdb.CustomerFilter{Id: p(id)}, patch)
			hRefused(t, err)
		})
	}
	after := e.stored(t, "customers", oid)
	for key, value := range before {
		if !equalValues(value, after[key]) {
			t.Fatalf("%s changed from %v to %v", key, value, after[key])
		}
	}
}

func equalValues(a, b any) bool {
	return bsonText(a) == bsonText(b)
}

func bsonText(value any) string {
	data, err := bson.MarshalExtJSON(bson.M{"v": value}, true, false)
	if err != nil {
		return err.Error()
	}
	return string(data)
}

func TestEdgeCasesBadBirthdaysAreRefused(t *testing.T) {
	e := edgeCases(t)
	for _, born := range []string{"1990-02-30", "1990-13-01", "06/05/1990", "1990-05-06T00:00:00Z"} {
		t.Run(born, func(t *testing.T) {
			_, err := e.complex.Mutations.CreateCustomer(ctx, edgeCustomer(t, "zed", born))
			hRefused(t, err)
		})
	}
	equal(t, int64(0), e.count(t, "customers", bson.M{}))
}

func TestEdgeCasesALongBeyondTheDoublePrecisionReadsExactly(t *testing.T) {
	e := edgeCases(t)
	e.insert(t, "counters", bson.M{"_id": 1, "hits": int64(9007199254740993)})
	counter := must[*complexdb.Counter](t)(e.complex.Queries.FindCounter(ctx, complexdb.CounterFilter{Id: p(1)}, nil))
	equal(t, int64(9007199254740993), counter.Hits)
}

func TestEdgeCasesALongIsStoredAsA64BitInteger(t *testing.T) {
	e := edgeCases(t)
	must[int](t)(e.complex.Mutations.CreateCounter(ctx, complexdb.CounterInput{Id: 2, Hits: 9000000000}))
	equal(t, int64(1), e.count(t, "counters", bson.M{"_id": 2, "hits": bson.M{"$type": "long"}}))
}

func TestEdgeCasesASmallLongIsStoredAsA64BitInteger(t *testing.T) {
	e := edgeCases(t)
	must[int](t)(e.complex.Mutations.CreateCounter(ctx, complexdb.CounterInput{Id: 3, Hits: 5}))
	must[complexdb.GlUpsertResult](t)(e.complex.Mutations.SaveCounter(ctx, complexdb.CounterFilter{Id: p(4)}, complexdb.CounterPatch{Hits: p(int64(7))}))
	equal(t, int64(1), e.count(t, "counters", bson.M{"_id": 3, "hits": bson.M{"$type": "long"}}))
	equal(t, int64(1), e.count(t, "counters", bson.M{"_id": 4, "hits": bson.M{"$type": "long"}}))
}

func TestEdgeCasesAScalarWithAnIntJSONTypeIsStoredAsA64BitInteger(t *testing.T) {
	e := edgeCases(t)
	must[int](t)(e.complex.Mutations.CreateTally(ctx, complexdb.TallyInput{Id: 1, N: 5}))
	equal(t, int64(1), e.count(t, "tallies", bson.M{"_id": 1, "n": bson.M{"$type": "long"}}))
}

func TestEdgeCasesALongWrittenInANativeCommandIsStoredAsA64BitInteger(t *testing.T) {
	e := edgeCases(t)
	must[int](t)(e.complex.Mutations.CreateCounter(ctx, complexdb.CounterInput{Id: 3, Hits: 1}))
	must[complexdb.GlUpdateResult](t)(e.complex.Mutations.SetCounterHits(ctx, 3))
	equal(t, int64(1), e.count(t, "counters", bson.M{"_id": 3, "hits": bson.M{"$type": "long", "$eq": 5}}))
}

func TestEdgeCasesALongLiteralInANativeCommandIsStoredAsA64BitInteger(t *testing.T) {
	e := edgeCases(t)
	must[int](t)(e.complex.Mutations.CreateCounter(ctx, complexdb.CounterInput{Id: 3, Hits: 1}))
	must[int](t)(e.complex.Mutations.CreateCounter(ctx, complexdb.CounterInput{Id: 4, Hits: 1}))
	e.insert(t, "counters", bson.M{"_id": 5})
	must[complexdb.GlUpdateResult](t)(e.complex.Mutations.SetCounterHitsLiteral(ctx, 3))
	must[complexdb.GlUpdateResult](t)(e.complex.Mutations.SetCounterHitsTo(ctx, 4, 6))
	must[complexdb.GlUpdateResult](t)(e.complex.Mutations.IncCounterHitsLiteral(ctx, 5))
	must[complexdb.GlUpsertResult](t)(e.complex.Mutations.UpsertCounterHitsLiteral(ctx, 6))
	for id, hits := range map[int]int{3: 5, 4: 6, 5: 2, 6: 7} {
		equal(t, int64(1), e.count(t, "counters", bson.M{"_id": id, "hits": bson.M{"$type": "long", "$eq": hits}}))
	}
}

func TestEdgeCasesAWholeNumberFloatIsStoredAsADouble(t *testing.T) {
	e := edgeCases(t)
	input := edgeCustomer(t, "ann", "1990-05-06")
	input.Ratio = 2
	must[string](t)(e.complex.Mutations.CreateCustomer(ctx, input))
	equal(t, int64(1), e.count(t, "customers", bson.M{"ratio": bson.M{"$type": "double"}}))
}

func TestEdgeCasesAnIntIsStoredAsA32BitInteger(t *testing.T) {
	e := edgeCases(t)
	must[int](t)(e.complex.Mutations.CreateCounter(ctx, complexdb.CounterInput{Id: 7, Hits: 1}))
	equal(t, int64(1), e.count(t, "counters", bson.M{"_id": bson.M{"$type": "int"}}))
}

func TestEdgeCasesAnIntBeyond32BitsIsRefused(t *testing.T) {
	for _, value := range []int64{3000000000, -2147483649} {
		_, err := complexdb.GLStoreWhole(value)
		var failure *complexdb.GLDbError
		if !errors.As(err, &failure) || failure.Kind != complexdb.GLDbInvalidArgument {
			t.Fatalf("expected INVALID_ARGUMENT for %d, got %v", value, err)
		}
	}
}

func TestEdgeCasesALongWrittenFromAnIntArgumentIsStoredAsA64BitInteger(t *testing.T) {
	e := edgeCases(t)
	must[int](t)(e.complex.Mutations.CreateCounter(ctx, complexdb.CounterInput{Id: 3, Hits: 1}))
	must[complexdb.GlUpdateResult](t)(e.complex.Mutations.AddCounterHits(ctx, 3, 4))
	equal(t, int64(1), e.count(t, "counters", bson.M{"_id": 3, "hits": bson.M{"$type": "long", "$eq": 5}}))
}

func TestEdgeCasesAnUpsertedLongFromTheFilterIsStoredAsA64BitInteger(t *testing.T) {
	e := edgeCases(t)
	must[complexdb.GlUpsertResult](t)(e.complex.Mutations.UpsertCounterByHits(ctx, 8))
	equal(t, int64(1), e.count(t, "counters", bson.M{"_id": 8, "hits": bson.M{"$type": "long", "$eq": 5}}))
}

func TestEdgeCasesAnIntBeyond32BitsInTheStoreIsDecode(t *testing.T) {
	e := edgeCases(t)
	price := must[bson.Decimal128](t)(bson.ParseDecimal128("1.00"))
	e.insert(t, "Product", bson.M{"_id": "p", "title": "t", "price": price, "stock": int64(3000000000)})
	_, err := e.complex.Queries.FindProduct(ctx, complexdb.ProductFilter{Sku: p("p")}, nil)
	edgeFailsNaming(t, "stock", err)
	var failure *complexdb.GLDbError
	if !errors.As(err, &failure) || failure.Kind != complexdb.GLDbDecode {
		t.Fatalf("expected DECODE, got %v", err)
	}
}

func TestEdgeCasesADecimalStoredAsADoubleReadsAsItsText(t *testing.T) {
	e := edgeCases(t)
	e.insert(t, "Product", bson.M{"_id": "p", "title": "t", "price": 1.5, "stock": 1})
	product := must[*complexdb.Product](t)(e.complex.Queries.FindProduct(ctx, complexdb.ProductFilter{Sku: p("p")}, nil))
	read, ok := new(big.Rat).SetString(product.Price)
	if !ok || read.Cmp(big.NewRat(3, 2)) != 0 {
		t.Fatalf("expected 1.5, read %q", product.Price)
	}
}

// Native writes

func TestEdgeCasesAStringArgumentOfAPipelineUpdateIsALiteral(t *testing.T) {
	e := edgeCases(t)
	job := bson.NewObjectID()
	e.insert(t, "jobs", bson.M{"_id": job, "status": "PENDING", "rank": 1})
	for _, worker := range []string{"$status", "$$ROOT", "$$NOW"} {
		t.Run(worker, func(t *testing.T) {
			must[nativedb.GlUpdateResult](t)(e.nativew.Mutations.AssignWorker(ctx, job.Hex(), worker))
			if stored := e.stored(t, "jobs", job)["worker"]; stored != worker {
				t.Fatalf("%q was evaluated by the pipeline and stored %v", worker, stored)
			}
		})
	}
}

// Native queries

func (e edge) orders(t *testing.T) {
	e.insert(t, "orders", bson.M{"_id": bson.NewObjectID(), "customerId": "c1", "status": "PAID", "amount": 7.5})
	e.insert(t, "orders", bson.M{"_id": bson.NewObjectID(), "customerId": "c2", "status": "NEW", "amount": 15.0})
}

func echoes(rows []querydb.Echo) []string {
	out := []string{}
	for _, row := range rows {
		if row.X == nil {
			out = append(out, "<nil>")
		} else {
			out = append(out, *row.X)
		}
	}
	return out
}

func TestEdgeCasesAStringArgumentOfAnyAggregationStageIsALiteral(t *testing.T) {
	e := edgeCases(t)
	e.orders(t)
	evaluated := []string{}
	check := func(stage string, read func() (any, error), expected any) {
		got, err := read()
		if err != nil {
			got = "error " + err.Error()
		}
		if fmt.Sprint(got) != fmt.Sprint(expected) {
			evaluated = append(evaluated, fmt.Sprintf("%s %v", stage, got))
		}
	}
	for _, s := range []string{"$status", "$$ROOT"} {
		check("$facet "+s, func() (any, error) {
			rows, err := e.native.Queries.EchoFacet(ctx, s)
			out := []string{}
			for _, row := range rows {
				out = append(out, echoes(row.A)...)
			}
			return out, err
		}, []string{s, s})
		check("$lookup let "+s, func() (any, error) {
			rows, err := e.native.Queries.EchoLookup(ctx, s)
			out := []string{}
			for _, row := range rows {
				out = append(out, echoes(row.O)...)
			}
			return out, err
		}, []string{s, s, s, s})
		check("$setWindowFields "+s, func() (any, error) {
			rows, err := e.native.Queries.EchoWindow(ctx, s)
			return echoes(rows), err
		}, []string{s, s})
		check("$unionWith "+s, func() (any, error) {
			rows, err := e.native.Queries.EchoUnion(ctx, s)
			return echoes(rows), err
		}, []string{s, s})
		check("$sortByCount "+s, func() (any, error) {
			rows, err := e.native.Queries.CountBy(ctx, s)
			out := []string{}
			for _, row := range rows {
				key := "<nil>"
				if row.Key != nil {
					key = *row.Key
				}
				out = append(out, fmt.Sprintf("%s=%d", key, row.Count))
			}
			return out, err
		}, []string{s + "=2"})
	}
	if len(evaluated) > 0 {
		t.Fatalf("arguments read as field paths: %v", evaluated)
	}
}

func TestEdgeCasesAListArgumentIsTheBoundariesOfABucketStage(t *testing.T) {
	e := edgeCases(t)
	e.orders(t)
	buckets := must[[]querydb.BucketOf](t)(e.native.Queries.AmountBuckets(ctx, []float64{0, 10, 20}))
	got := []string{}
	for _, b := range buckets {
		got = append(got, fmt.Sprintf("%v=%d", b.Low, b.Count))
	}
	equal(t, "[0=1 10=1]", fmt.Sprint(got))
}

// Numbers

func TestEdgeCasesAnIntWithAFractionIsRefusedBeforeTheDatabase(t *testing.T) {
	e := edgeCases(t)
	for name, extra := range map[string]any{"score": 1.5, "matrix": []any{[]any{1, 2.5}}} {
		t.Run(name, func(t *testing.T) {
			input := minimalCustomer("ann")
			input[name] = extra
			if _, err := complexdb.CustomerInputFromJson(input); err == nil {
				t.Fatalf("%s with a fraction was read into an int", name)
			}
		})
	}
	// An int cannot hold 2.5: the compiler refuses it, and so does reflection.
	defer func() {
		if recover() == nil {
			t.Fatal("reflection put 2.5 into an int")
		}
		equal(t, int64(0), e.count(t, "customers", bson.M{}))
	}()
	reflect.ValueOf(&complexdb.CustomerPatch{}).Elem().FieldByName("Score").Set(reflect.ValueOf(p(2.5)))
}

func TestEdgeCasesNanAndInfinitiesAreRefusedBeforeTheDatabase(t *testing.T) {
	e := edgeCases(t)
	bad := map[string]float64{"NaN": math.NaN(), "+Inf": math.Inf(1), "-Inf": math.Inf(-1)}
	for name, ratio := range bad {
		t.Run("create "+name, func(t *testing.T) {
			input := edgeCustomer(t, "ann", "1990-05-06")
			input.Ratio = ratio
			_, err := e.complex.Mutations.CreateCustomer(ctx, input)
			hRefused(t, err)
		})
	}
	equal(t, int64(0), e.count(t, "customers", bson.M{}))
	id := must[string](t)(e.complex.Mutations.CreateCustomer(ctx, edgeCustomer(t, "ann", "1990-05-06")))
	oid := must[bson.ObjectID](t)(bson.ObjectIDFromHex(id))
	before := e.stored(t, "customers", oid)
	for name, ratio := range bad {
		t.Run("patch "+name, func(t *testing.T) {
			_, err := e.complex.Mutations.UpdateCustomers(ctx, complexdb.CustomerFilter{Id: p(id)}, complexdb.CustomerPatch{Ratio: p(ratio)})
			hRefused(t, err)
		})
	}
	if after := e.stored(t, "customers", oid); !reflect.DeepEqual(before, after) {
		t.Fatalf("a refused patch changed the document: %s, then %s", bsonText(before), bsonText(after))
	}
}
