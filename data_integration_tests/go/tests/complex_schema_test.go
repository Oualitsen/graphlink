package tests

import (
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	db "graphlink.dev/storetests/clients/complex"
)

const (
	ref1  = "65f100000000000000000101"
	ref2  = "65f100000000000000000102"
	ref3  = "65f100000000000000000103"
	since = "2026-04-01T10:00:00Z"
)

var awkward = []string{"class", "query", "prefix", "update", "tag", "value", "key", "filter", "options", "result", "operators",
	"document", "variables", "adapter", "sort"}

func minimalCustomer(name string) map[string]any {
	return map[string]any{"fullName": name, "ratio": 0.5, "balance": "1.00", "since": "2025-01-01T00:00:00Z", "refs": []any{},
		"amounts": []any{}, "status": "CLOSED", "priorities": []any{}, "nicknames": []any{},
		"profile": map[string]any{"first": name, "last": "z"}, "addresses": []any{}}
}

func annCustomer() map[string]any {
	input := minimalCustomer("ann")
	for _, field := range awkward {
		input[field] = field + "-v"
	}
	for key, value := range map[string]any{
		"default": true, "new": 7, "limit": 3, "skip": 4, "score": 10, "big": int64(9000000000), "ratio": 1.5, "balance": "12.50",
		"cents": "150", "day": "2026-03-15", "since": since, "ownerRef": ref1, "refs": []any{ref1, ref2}, "friendIds": []any{"f1", "f2"},
		"amounts": []any{"1.5", "2.25"}, "days": []any{"2026-01-01", "2026-02-01"}, "status": "ACTIVE", "maybeStatus": "SUSPENDED",
		"priorities": []any{"LOW", "HIGH"}, "nicknames": []any{"a", nil}, "matrix": []any{[]any{1, 2}, []any{3}},
		"shapes": []any{[]any{map[string]any{"x": 1, "y": 2}}},
		"profile": map[string]any{"first": "Ann", "last": "Lee", "born": "1990-05-06", "contact": map[string]any{
			"email": "ann@example.com", "phones": []any{map[string]any{"number": "1", "kind": "MOBILE"}, map[string]any{"number": "2", "kind": "HOME"}}}},
		"previous":  map[string]any{"city": "Nice", "geo": map[string]any{"lat": 43.7, "lng": 7.2}},
		"addresses": []any{map[string]any{"city": "Paris", "zip": "75"}, map[string]any{"city": "Lyon", "zip": "69", "labels": []any{"work"}}},
		"tree": map[string]any{"label": "root", "children": []any{map[string]any{"label": "child",
			"children": []any{map[string]any{"label": "leaf"}}}}},
	} {
		input[key] = value
	}
	return input
}

type complexFixture struct {
	t        *testing.T
	client   *db.GraphLinkDataClient
	database *mongo.Database
	ann, bob string
}

func complexClient(t *testing.T) *complexFixture {
	database := connect(t, "graphlink_go_complex")
	f := &complexFixture{t: t, client: db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database)), database: database}
	create := func(input map[string]any) string {
		return must[string](t)(f.client.Mutations.CreateCustomer(ctx, must[db.CustomerInput](t)(db.CustomerInputFromJson(input))))
	}
	f.ann = create(annCustomer())
	f.bob = create(minimalCustomer("bob"))
	return f
}

func (f *complexFixture) customer(id string) *db.Customer {
	return must[*db.Customer](f.t)(f.client.Queries.FindCustomer(ctx, db.CustomerFilter{Id: p(id)}, nil))
}

func (f *complexFixture) stored(id string) bson.M {
	oid, _ := bson.ObjectIDFromHex(id)
	var document bson.M
	if err := f.database.Collection("customers").FindOne(ctx, bson.M{"_id": oid}).Decode(&document); err != nil {
		f.t.Fatal(err)
	}
	return document
}

func (f *complexFixture) names(filter db.CustomerFilter) []string {
	f.t.Helper()
	options := db.NewGLFindCustomersOptions().Sort(db.GlCustomerSortFieldName, db.GlSortDirectionAsc)
	out := []string{}
	for _, customer := range must[[]db.Customer](f.t)(f.client.Queries.FindCustomers(ctx, &filter, options)) {
		out = append(out, customer.Name)
	}
	return out
}

func (f *complexFixture) matchesAnn(filter db.CustomerFilter) {
	f.t.Helper()
	names := f.names(filter)
	if len(names) != 1 || names[0] != "ann" {
		query, _ := filter.ToStore()
		f.t.Fatalf("expected [ann], got %v for %v", names, query)
	}
}

func (f *complexFixture) update(id string, patch db.CustomerPatch) {
	f.t.Helper()
	must[db.GlUpdateResult](f.t)(f.client.Mutations.UpdateCustomers(ctx, db.CustomerFilter{Id: p(id)}, patch))
}

func embedded(t *testing.T, value any) bson.M {
	t.Helper()
	out := bson.M{}
	for _, element := range value.(bson.D) {
		out[element.Key] = element.Value
	}
	return out
}

func objectID(hex string) bson.ObjectID {
	id, _ := bson.ObjectIDFromHex(hex)
	return id
}

func TestComplexSchemaStoresEveryTypeAsItsOwnBsonType(t *testing.T) {
	f := complexClient(t)
	document := f.stored(f.ann)
	equal(t, "ann", document["full_name"].(string))
	equal(t, objectID(ref1), document["ownerRef"].(bson.ObjectID))
	refs := document["refs"].(bson.A)
	equal(t, objectID(ref2), refs[1].(bson.ObjectID))
	equal(t, "12.50", document["balance"].(bson.Decimal128).String())
	equal(t, "150", document["cents"].(bson.Decimal128).String())
	if _, ok := document["since"].(bson.DateTime); !ok {
		t.Fatalf("since is %T", document["since"])
	}
	equal(t, "2026-03-15", document["day"].(string))
	profile := embedded(t, document["profile"])
	if _, ok := profile["born"].(bson.DateTime); !ok {
		t.Fatalf("born is %T", profile["born"])
	}
	equal(t, "Lee", profile["last_name"].(string))
	equal(t, "Nice", embedded(t, document["previous"])["town"].(string))
	equal(t, int64(9000000000), document["big"].(int64))
}

func TestComplexSchemaStoresFieldsWithAwkwardNames(t *testing.T) {
	f := complexClient(t)
	document := f.stored(f.ann)
	for _, field := range awkward {
		equal(t, field+"-v", document[field].(string))
	}
}

func TestComplexSchemaReadsBackWhatWasWritten(t *testing.T) {
	f := complexClient(t)
	c := f.customer(f.ann)
	equal(t, "class-v", *c.Class)
	equal(t, "document-v", *c.Document)
	equal(t, "prefix-v", *c.Prefix)
	equal(t, true, *c.Default)
	equal(t, 7, *c.New)
	equal(t, int64(9000000000), *c.Big)
	equal(t, "12.50", c.Balance)
	equal(t, 150, *c.Cents)
	equal(t, "2026-03-15", *c.Day)
	equal(t, since, c.Since)
	equal(t, ref1, *c.OwnerRef)
	equalSlices(t, []string{ref1, ref2}, c.Refs)
	equalSlices(t, []string{"1.5", "2.25"}, c.Amounts)
	equal(t, "a", *c.Nicknames[0])
	if c.Nicknames[1] != nil {
		t.Fatal("expected a null nickname")
	}
	equal(t, 3, c.Matrix[1][0])
	equal(t, 2, c.Shapes[0][0].Y)
	equal(t, "1990-05-06", *c.Profile.Born)
	equal(t, db.PhoneKindHome, *c.Profile.Contact.Phones[1].Kind)
	equal(t, "leaf", c.Tree.Children[0].Children[0].Label)
}

func TestComplexSchemaFiltersFieldsWithAwkwardNames(t *testing.T) {
	f := complexClient(t)
	for _, filter := range []db.CustomerFilter{
		{Class: p("class-v")}, {Query: p("query-v")}, {Prefix: p("prefix-v")}, {Update: p("update-v")}, {Tag: p("tag-v")},
		{Value: p("value-v")}, {Key: p("key-v")}, {Filter: p("filter-v")}, {Options: p("options-v")}, {Operators: p("operators-v")},
		{Document: p("document-v")}, {Sort: p("sort-v")},
		{Default: p(true), New: p(7), Limit: p(3), Skip: p(4)},
		{PrefixFilter: &db.GlStringFilter{Regex: p("^prefix")}},
		{Or: []db.CustomerFilter{{Query: p("query-v")}, {Query: p("none")}}},
	} {
		f.matchesAnn(filter)
	}
}

func TestComplexSchemaFiltersTaggedValues(t *testing.T) {
	f := complexClient(t)
	for _, filter := range []db.CustomerFilter{
		{Since: p(since)}, {SinceFilter: &db.GlDateTimeFilter{Gt: p("2026-01-01T00:00:00Z")}}, {Balance: p("12.50")},
		{BalanceFilter: &db.GlBigDecimalFilter{Gt: p("2")}}, {CentsFilter: &db.GlCentsFilter{In: []int{150, 151}}},
		{Day: p("2026-03-15")}, {DayFilter: &db.GlDateFilter{Lte: p("2026-03-15")}}, {OwnerRef: p(ref1)},
		{OwnerRefFilter: &db.GlRefFilter{In: []string{ref1, ref3}}}, {Refs: p(ref2)}, {RefsFilter: &db.GlRefListFilter{All: []string{ref1, ref2}}},
		{FriendIds: p("f2")}, {Amounts: p("2.25")}, {Days: p("2026-02-01")}, {BigFilter: &db.GlLongFilter{Gt: p(int64(8000000000))}},
		{PrioritiesFilter: &db.GlPriorityListFilter{All: []db.Priority{db.PriorityLow, db.PriorityHigh}}},
		{MaybeStatusFilter: &db.GlStatusFilter{IsNull: p(false)}},
	} {
		f.matchesAnn(filter)
	}
}

func TestComplexSchemaFiltersEmbeddedDocuments(t *testing.T) {
	f := complexClient(t)
	f.matchesAnn(db.CustomerFilter{Profile: &db.ProfileFilter{Last: p("Lee"), Born: p("1990-05-06")}})
	f.matchesAnn(db.CustomerFilter{Previous: &db.AddressFilter{Geo: &db.GeoFilter{Lat: p(43.7)}}})
	f.matchesAnn(db.CustomerFilter{Addresses: &db.AddressFilter{City: p("Lyon"), Zip: p("69")}})
	equal(t, 0, len(f.names(db.CustomerFilter{Addresses: &db.AddressFilter{City: p("Lyon"), Zip: p("75")}})))
	f.matchesAnn(db.CustomerFilter{Addresses: &db.AddressFilter{Labels: p("work")}})
	phone := func(number string, kind db.PhoneKind) db.CustomerFilter {
		return db.CustomerFilter{Profile: &db.ProfileFilter{Contact: &db.ContactFilter{Phones: &db.PhoneFilter{Number: p(number), Kind: p(kind)}}}}
	}
	f.matchesAnn(phone("2", db.PhoneKindHome))
	equal(t, 0, len(f.names(phone("2", db.PhoneKindMobile))))
	f.matchesAnn(db.CustomerFilter{Tree: &db.NodeFilter{Children: &db.NodeFilter{Label: p("child")}}})
	f.matchesAnn(db.CustomerFilter{Tree: &db.NodeFilter{Children: &db.NodeFilter{Children: &db.NodeFilter{Label: p("leaf")}}}})
	f.matchesAnn(db.CustomerFilter{Addresses: &db.AddressFilter{Or: []db.AddressFilter{{City: p("Paris")}, {City: p("none")}}}})
}

func TestComplexSchemaSortsByNestedAndTaggedPaths(t *testing.T) {
	f := complexClient(t)
	for _, field := range []db.GlCustomerSortField{db.GlCustomerSortFieldId, db.GlCustomerSortFieldClass, db.GlCustomerSortFieldBalance,
		db.GlCustomerSortFieldDay, db.GlCustomerSortFieldProfileLast, db.GlCustomerSortFieldProfileContactEmail,
		db.GlCustomerSortFieldPreviousGeoLat, db.GlCustomerSortFieldTreeLabel} {
		options := db.NewGLFindCustomersOptions().Sort(field, db.GlSortDirectionAsc)
		equal(t, 2, len(must[[]db.Customer](t)(f.client.Queries.FindCustomers(ctx, nil, options))))
	}
	options := db.NewGLFindCustomersOptions().Sort(db.GlCustomerSortFieldSince, db.GlSortDirectionDesc)
	equal(t, "ann", must[[]db.Customer](t)(f.client.Queries.FindCustomers(ctx, nil, options))[0].Name)
}

func TestComplexSchemaSetsFieldsWithAwkwardNames(t *testing.T) {
	f := complexClient(t)
	f.update(f.bob, db.CustomerPatch{Class: p("c"), Query: p("q"), Prefix: p("p"), Update: p("u"), Tag: p("t"), Value: p("v"),
		Key: p("k"), Filter: p("f"), Options: p("o"), Result: p("r"), Operators: p("op"), Document: p("d"), Variables: p("va"),
		Adapter: p("a"), Sort: p("s"), Default: p(false), New: p(1)})
	c := f.customer(f.bob)
	for expected, actual := range map[string]*string{"c": c.Class, "q": c.Query, "p": c.Prefix, "u": c.Update, "t": c.Tag, "v": c.Value,
		"k": c.Key, "f": c.Filter, "o": c.Options, "r": c.Result, "op": c.Operators, "d": c.Document, "va": c.Variables, "a": c.Adapter,
		"s": c.Sort} {
		equal(t, expected, *actual)
	}
	equal(t, false, *c.Default)
}

func TestComplexSchemaPatchesTaggedValuesAndLists(t *testing.T) {
	f := complexClient(t)
	f.update(f.ann, db.CustomerPatch{
		BalanceUpdate: &db.GlBigDecimalRequiredUpdate{Inc: p("0.25")}, CentsUpdate: &db.GlCentsUpdate{Inc: p(5)},
		DayUpdate: &db.GlDateUpdate{Max: p("2027-01-01")}, BigUpdate: &db.GlLongUpdate{Inc: p(int64(1))},
		RefsUpdate: &db.GlRefListRequiredUpdate{AddToSet: p(ref3)}, Amounts: []string{"9.99"}, Days: []string{"2030-01-01"},
		FriendIdsUpdate: &db.GlidListUpdate{Pull: p("f1")}, PrioritiesUpdate: &db.GlPriorityListRequiredUpdate{PullAll: []db.Priority{db.PriorityLow}},
		OwnerRef: p(ref2), Matrix: [][]int{{9}}, Nicknames: []*string{nil, p("b")},
	})
	c := f.customer(f.ann)
	equal(t, "12.75", c.Balance)
	equal(t, 155, *c.Cents)
	equal(t, "2027-01-01", *c.Day)
	equal(t, int64(9000000001), *c.Big)
	equalSlices(t, []string{ref1, ref2, ref3}, c.Refs)
	equalSlices(t, []string{"9.99"}, c.Amounts)
	equalSlices(t, []string{"2030-01-01"}, c.Days)
	equalSlices(t, []string{"f2"}, c.FriendIds)
	equalSlices(t, []db.Priority{db.PriorityHigh}, c.Priorities)
	equal(t, ref2, *c.OwnerRef)
	equal(t, 9, c.Matrix[0][0])
	if c.Nicknames[0] != nil || *c.Nicknames[1] != "b" {
		t.Fatalf("nicknames %v", c.Nicknames)
	}
	f.update(f.ann, db.CustomerPatch{RefsUpdate: &db.GlRefListRequiredUpdate{Pull: p(ref1)}})
	f.update(f.ann, db.CustomerPatch{RefsUpdate: &db.GlRefListRequiredUpdate{PullAll: []string{ref2}}})
	equalSlices(t, []string{ref3}, f.customer(f.ann).Refs)
}

func TestComplexSchemaPatchesEmbeddedDocuments(t *testing.T) {
	f := complexClient(t)
	f.update(f.ann, db.CustomerPatch{
		Profile:  &db.ProfilePatch{Born: p("2000-01-01"), Contact: &db.ContactPatch{Email: p("new@example.com")}},
		Previous: &db.AddressPatch{Geo: &db.GeoPatch{Lat: p(1.0)}},
	})
	c := f.customer(f.ann)
	equal(t, "2000-01-01", *c.Profile.Born)
	equal(t, "Lee", c.Profile.Last)
	equal(t, "new@example.com", *c.Profile.Contact.Email)
	equal(t, 2, len(c.Profile.Contact.Phones))
	equal(t, 1.0, *c.Previous.Geo.Lat)
	equal(t, 7.2, *c.Previous.Geo.Lng)
}

func TestComplexSchemaReplacesAndUnsetsEmbeddedDocuments(t *testing.T) {
	f := complexClient(t)
	must[db.GlUpdateResult](t)(f.client.Mutations.ReplaceCustomers(ctx, db.CustomerFilter{Id: p(f.ann)},
		db.CustomerReplace{Previous: &db.AddressInput{City: "Lyon"}}))
	previous := f.customer(f.ann).Previous
	equal(t, "Lyon", *previous.City)
	if previous.Zip != nil || previous.Geo != nil {
		t.Fatal("expected no zip and no geo")
	}
	f.update(f.ann, db.CustomerPatch{PreviousUpdate: &db.GlAddressUpdate{Unset: p(true)}})
	if f.customer(f.ann).Previous != nil {
		t.Fatal("expected no previous")
	}
	equal(t, false, hasKey(f.stored(f.ann), "previous"))
}

func TestComplexSchemaGuardsAllButTheMutationThatAllowsAnEmptyFilter(t *testing.T) {
	f := complexClient(t)
	fails[db.GlUpdateResult](t, "matches every document")(f.client.Mutations.UpdateCustomers(ctx, db.CustomerFilter{}, db.CustomerPatch{Tag: p("all")}))
	equal(t, int64(2), int64(must[db.GlUpdateResult](t)(f.client.Mutations.UpdateAllCustomers(ctx, nil, db.CustomerPatch{Tag: p("all")})).Matched))
}

func TestComplexSchemaReturnsTheDocumentItUpdatesOrDeletes(t *testing.T) {
	f := complexClient(t)
	equal(t, "x", *must[*db.Customer](t)(f.client.Mutations.UpdateCustomer(ctx, db.CustomerFilter{Id: p(f.bob)}, db.CustomerPatch{Tag: p("x")}, nil)).Tag)
	equal(t, "bob", must[*db.Customer](t)(f.client.Mutations.DeleteCustomer(ctx, db.CustomerFilter{Id: p(f.bob)}, nil)).Name)
	equal(t, 1, must[int](t)(f.client.Queries.CountCustomers(ctx, nil)))
}

func TestComplexSchemaProjects(t *testing.T) {
	f := complexClient(t)
	card := must[[]db.Customer_ClassIdName_ypj2wq](t)(f.client.Queries.CustomerCards(ctx, &db.CustomerFilter{Id: p(f.ann)}, nil))[0]
	equal(t, "class-v", *card.Class)
	equal(t, "Lee", card.Profile.Last)
	equal(t, "2", card.Profile.Contact.Phones[1].Number)
	places := must[*db.Customer_AddressesPreviousShapes_1ysnl8x](t)(f.client.Queries.CustomerPlaces(ctx, db.CustomerFilter{Id: p(f.ann)}, nil))
	equal(t, "Nice", *places.Previous.City)
	equal(t, "69", *places.Addresses[1].Zip)
	equal(t, 1, places.Shapes[0][0].X)
	equal(t, "child", places.Tree.Children[0].Label)
	renamed := must[*db.Customer_BalanceNameSince](t)(f.client.Mutations.Rename(ctx, db.CustomerPatch{Name: p("anna")}, db.CustomerFilter{Id: p(f.ann)}, nil))
	equal(t, db.Customer_BalanceNameSince{Name: "anna", Balance: "12.50", Since: since}, *renamed)
}

func TestComplexSchemaWorksWithAStringId(t *testing.T) {
	f := complexClient(t)
	m := f.client.Mutations
	equal(t, "pen", must[string](t)(m.CreateProduct(ctx, db.ProductInput{Sku: "pen", Title: "Pen", Price: "1.20", Stock: 5})))
	equalSlices(t, []string{"cup"}, must[[]string](t)(m.CreateProducts(ctx, []db.ProductInput{{Sku: "cup", Title: "Cup", Price: "3", Stock: 1}})))
	equal(t, "Pen", must[*db.Product](t)(f.client.Queries.FindProduct(ctx, db.ProductFilter{Sku: p("pen")}, nil)).Title)
	inserted := must[db.GlUpsertResult](t)(m.SaveProduct(ctx, db.ProductFilter{Sku: p("ink")}, db.ProductPatch{Title: p("Ink"),
		PriceUpdate: &db.GlBigDecimalRequiredUpdate{SetOnInsert: p("2")}, StockUpdate: &db.GlIntRequiredUpdate{Inc: p(4)}}))
	equal(t, "ink", *inserted.UpsertedId)
	equal(t, 4, must[*db.Product](t)(f.client.Queries.FindProduct(ctx, db.ProductFilter{Sku: p("ink")}, nil)).Stock)
}

func TestComplexSchemaWorksWithAnIntId(t *testing.T) {
	f := complexClient(t)
	m := f.client.Mutations
	equal(t, 5, must[int](t)(m.CreateCounter(ctx, db.CounterInput{Id: 5, Hits: 1})))
	equal(t, int64(3), must[*db.Counter](t)(m.Hit(ctx, db.CounterFilter{Id: p(5)}, db.CounterPatch{HitsUpdate: &db.GlLongRequiredUpdate{Inc: p(int64(2))}}, nil)).Hits)
	equal(t, "6", *must[db.GlUpsertResult](t)(m.SaveCounter(ctx, db.CounterFilter{Id: p(6)}, db.CounterPatch{Hits: p(int64(1))})).UpsertedId)
	equal(t, 6, must[*db.Counter](t)(f.client.Queries.FindCounter(ctx, db.CounterFilter{Id: p(6)}, nil)).Id)
}

func TestComplexSchemaWorksWithAnEntityThatImplementsAnInterface(t *testing.T) {
	f := complexClient(t)
	id := must[string](t)(f.client.Mutations.CreateOrder(ctx, db.OrderInput{CustomerId: f.ann, CreatedAt: since, State: db.OrderStateDraft,
		Lines: []db.LineInput{{Sku: "pen", Qty: 2, Price: "1.20"}, {Sku: "cup", Qty: 1, Price: "3"}}}))
	expensive := db.OrderFilter{Lines: &db.LineFilter{Sku: p("cup"), PriceFilter: &db.GlBigDecimalFilter{Gte: p("3")}}}
	equal(t, id, must[[]db.Order](t)(f.client.Queries.FindOrders(ctx, &expensive, nil))[0].Id)
	equal(t, "cup", must[[]db.Order_CreatedAtLines](t)(f.client.Queries.OrderLines(ctx, &expensive, nil))[0].Lines[1].Sku)
	equal(t, db.OrderStatePaid, must[*db.Order](t)(f.client.Mutations.UpdateOrder(ctx, db.OrderFilter{Id: p(id)}, db.OrderPatch{State: p(db.OrderStatePaid)}, nil)).State)
}

func TestComplexSchemaWorksWithAnEntityNamedDocument(t *testing.T) {
	f := complexClient(t)
	id := must[string](t)(f.client.Mutations.CreateDocument(ctx, db.DocumentInput{List: []string{"a"}, Map: p("m")}))
	equal(t, "m", *must[[]db.Document](t)(f.client.Queries.FindDocuments(ctx, &db.DocumentFilter{Id: p(id), List: p("a")}, nil))[0].Map)
	if must[*db.Document](t)(f.client.Mutations.UpdateDocument(ctx, db.DocumentFilter{Map: p("none")}, db.DocumentPatch{Map: p("x")}, nil)) != nil {
		t.Fatal("expected nil")
	}
	equal(t, int64(1), int64(must[db.GlDeleteResult](t)(f.client.Mutations.DeleteDocuments(ctx, db.DocumentFilter{Id: p(id)})).Deleted))
	equal(t, 0, len(must[[]db.Document](t)(f.client.Queries.FindDocuments(ctx, nil, nil))))
}
