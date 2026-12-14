package tests

import (
	"context"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	db "graphlink.dev/storetests/clients/nativew"
)

const writeAt = "2026-04-01T10:00:00Z"

type counting struct {
	adapter db.GLDbAdapter
	sent    *int
}

func (c counting) Execute(ctx context.Context, command map[string]any) (map[string]any, error) {
	*c.sent++
	return c.adapter.Execute(ctx, command)
}

func writeDate(text string) bson.DateTime {
	at, _ := time.Parse(time.RFC3339, text)
	return bson.NewDateTimeFromTime(at)
}

type writes struct {
	database *mongo.Database
	client   *db.GraphLinkDataClient
	first    bson.ObjectID
	sent     *int
}

func nativeWrites(t *testing.T) writes {
	database := connect(t, "graphlink_go_native_writes")
	first := bson.NewObjectID()
	order := func(id bson.ObjectID, status, createdAt string) bson.M {
		created := writeDate(createdAt)
		return bson.M{"_id": id, "status": status, "total": 10.5, "createdAt": created, "items": bson.A{
			bson.M{"s": "a", "qty": 1, "addedAt": created}, bson.M{"s": "b", "qty": 2, "addedAt": created}}}
	}
	if _, err := database.Collection("orders").InsertMany(ctx, []any{
		order(first, "NEW", "2026-01-01T00:00:00Z"),
		order(bson.NewObjectID(), "NEW", "2026-02-01T00:00:00Z"),
		order(bson.NewObjectID(), "PAID", "2026-03-01T00:00:00Z"),
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := database.Collection("jobs").InsertMany(ctx, []any{
		bson.M{"status": "PENDING", "rank": 2},
		bson.M{"status": "PENDING", "rank": 1, "orderId": first.Hex()},
		bson.M{"status": "DONE", "rank": 0},
	}); err != nil {
		t.Fatal(err)
	}
	sent := new(int)
	client := db.NewGraphLinkDataClient(counting{db.NewGLMongoAdapter(database), sent})
	return writes{database, client, first, sent}
}

type storedOrder struct {
	Status string        `bson:"status"`
	Total  float64       `bson:"total"`
	PaidAt bson.DateTime `bson:"paidAt"`
	Items  []bson.M      `bson:"items"`
}

func (w writes) stored(t *testing.T) storedOrder {
	var order storedOrder
	if err := w.database.Collection("orders").FindOne(ctx, bson.M{"_id": w.first}).Decode(&order); err != nil {
		t.Fatal(err)
	}
	return order
}

func (w writes) count(t *testing.T, collection string, filter bson.M) int64 {
	return must[int64](t)(w.database.Collection(collection).CountDocuments(ctx, filter))
}

func TestNativeWritesUpdatesOne(t *testing.T) {
	w := nativeWrites(t)
	equal(t, int64(1), must[db.GlUpdateResult](t)(w.client.Mutations.MarkPaid(ctx, w.first.Hex(), writeAt)).Modified)
	equal(t, "PAID", w.stored(t).Status)
	equal(t, writeDate(writeAt), w.stored(t).PaidAt)
	equal(t, int64(2), w.count(t, "orders", bson.M{"status": "PAID"}))
}

func TestNativeWritesUpdatesEveryMatchWithMulti(t *testing.T) {
	w := nativeWrites(t)
	equal(t, int64(2), must[db.GlUpdateResult](t)(w.client.Mutations.CancelAll(ctx, p(db.OrderStatusNew))).Matched)
	equal(t, int64(2), w.count(t, "orders", bson.M{"status": "CANCELLED"}))
}

func TestNativeWritesEditsAnElementOfAList(t *testing.T) {
	w := nativeWrites(t)
	must[db.GlUpdateResult](t)(w.client.Mutations.SetItemQty(ctx, w.first.Hex(), "b", 9))
	items := w.stored(t).Items
	equalSlices(t, []int32{1, 9}, []int32{items[0]["qty"].(int32), items[1]["qty"].(int32)})
}

func TestNativeWritesPushesAnInputUnderItsStoredNames(t *testing.T) {
	w := nativeWrites(t)
	must[db.GlUpdateResult](t)(w.client.Mutations.AddItem(ctx, w.first.Hex(), db.OrderItemInput{
		Sku: "c", Qty: 3, AddedAt: writeAt, Priority: p(db.PriorityHigh), Note: &db.ItemNoteInput{Text: "gift"}}))
	items := w.stored(t).Items
	equal(t, any("c"), items[2]["s"])
	equal(t, any(int32(3)), items[2]["qty"])
	equal(t, any(writeDate(writeAt)), items[2]["addedAt"])
	equal(t, any("HIGH"), items[2]["priority"])
	equal(t, "gift", must[*db.Order](t)(w.client.Queries.OrderById(ctx, w.first.Hex())).Items[2].Note.Text)
}

func TestNativeWritesADottedArgumentReadsARenamedInputField(t *testing.T) {
	w := nativeWrites(t)
	must[db.GlUpdateResult](t)(w.client.Mutations.SetFirstItem(ctx, w.first.Hex(), db.OrderItemInput{
		Sku: "z", Qty: 7, AddedAt: writeAt, Note: &db.ItemNoteInput{Text: "n"}}))
	items := w.stored(t).Items
	equal(t, any("z"), items[0]["s"])
	equal(t, any(int32(7)), items[0]["qty"])
	equal(t, any(writeDate(writeAt)), items[0]["addedAt"])
	item := must[*db.Order](t)(w.client.Queries.OrderById(ctx, w.first.Hex())).Items[0]
	equal(t, "z", item.Sku)
	equal(t, "n", item.Note.Text)
}

func TestNativeWritesPushesEveryInputOfAList(t *testing.T) {
	w := nativeWrites(t)
	must[db.GlUpdateResult](t)(w.client.Mutations.AddItems(ctx, w.first.Hex(), []db.OrderItemInput{
		{Sku: "c", Qty: 3, AddedAt: writeAt}, {Sku: "d", Qty: 4, AddedAt: writeAt}}))
	items := w.stored(t).Items
	equal(t, 4, len(items))
	equal(t, any("d"), items[3]["s"])
	// A null field of an input is left out.
	equal(t, 3, len(items[3]))
}

func TestNativeWritesRunsAPipelineAndUpserts(t *testing.T) {
	w := nativeWrites(t)
	if must[db.GlUpsertResult](t)(w.client.Mutations.SaveTotals(ctx, w.first.Hex(), p(25.5))).UpsertedId != nil {
		t.Fatal("expected no upsert")
	}
	equal(t, 25.5, w.stored(t).Total)
	if w.stored(t).PaidAt == 0 {
		t.Fatal("expected paidAt")
	}
	missing := bson.NewObjectID().Hex()
	equal(t, missing, *must[db.GlUpsertResult](t)(w.client.Mutations.SaveTotals(ctx, missing, p(5.5))).UpsertedId)
	equal(t, int64(4), w.count(t, "orders", bson.M{}))
}

func TestNativeWritesLeavesWhatANullArgumentNames(t *testing.T) {
	w := nativeWrites(t)
	must[db.GlUpdateResult](t)(w.client.Mutations.Rename(ctx, w.first.Hex(), nil, p(db.OrderStatusPaid)))
	equal(t, 10.5, w.stored(t).Total)
	equal(t, "PAID", w.stored(t).Status)
}

func TestNativeWritesRefusesAnUpdateLeftEmpty(t *testing.T) {
	w := nativeWrites(t)
	fails[db.GlUpdateResult](t, "changes nothing")(w.client.Mutations.Rename(ctx, w.first.Hex(), nil, nil))
	fails[db.GlUpdateResult](t, "changes nothing")(w.client.Mutations.Recompute(ctx, w.first.Hex(), nil))
	equal(t, 0, *w.sent)
}

func TestNativeWritesDeletesOneOrEveryMatch(t *testing.T) {
	w := nativeWrites(t)
	equal(t, int64(1), must[db.GlDeleteResult](t)(w.client.Mutations.PurgeOne(ctx, db.OrderStatusNew)).Deleted)
	equal(t, int64(1), w.count(t, "orders", bson.M{"status": "NEW"}))
	equal(t, int64(2), must[db.GlDeleteResult](t)(w.client.Mutations.PurgeBefore(ctx, p("2027-01-01T00:00:00Z"))).Deleted)
}

func TestNativeWritesRefusesAFilterLeftEmpty(t *testing.T) {
	w := nativeWrites(t)
	fails[db.GlDeleteResult](t, "the filter is empty")(w.client.Mutations.PurgeBefore(ctx, nil))
	fails[db.GlUpdateResult](t, "the filter is empty")(w.client.Mutations.CancelAll(ctx, nil))
	equal(t, 0, *w.sent)
	equal(t, int64(3), w.count(t, "orders", bson.M{}))
}

func TestNativeWritesDeletesEverythingWhenTheFieldAllowsAnEmptyFilter(t *testing.T) {
	w := nativeWrites(t)
	equal(t, int64(3), must[db.GlDeleteResult](t)(w.client.Mutations.Wipe(ctx, nil)).Deleted)
}

func TestNativeWritesReturnsTheDocumentAfterTheChangeAndResolvesIt(t *testing.T) {
	w := nativeWrites(t)
	claimed := must[*db.Job](t)(w.client.Mutations.ClaimNext(ctx, "w1"))
	equal(t, 1, claimed.Rank)
	equal(t, db.JobStatusRunning, claimed.Status)
	equal(t, "w1", *claimed.Worker)
	equal(t, 10.5, claimed.Order.Total)
}

func TestNativeWritesReturnsTheDocumentBeforeTheChange(t *testing.T) {
	w := nativeWrites(t)
	if must[*db.Job_IdOrderIdRank_y15pdt](t)(w.client.Mutations.PeekNext(ctx, "w1")).Worker != nil {
		t.Fatal("expected the document before the change")
	}
	equal(t, "w1", *must[*db.Job_IdOrderIdRank_y15pdt](t)(w.client.Mutations.PeekNext(ctx, "w2")).Worker)
}

// The sort keys are in the order the command writes them: PENDING before DONE, then by rank.
func TestNativeWritesSortsByTheKeysInTheOrderTheyAreWritten(t *testing.T) {
	// Go orders map keys at random, so one run could pass by chance.
	for run := 0; run < 5; run++ {
		w := nativeWrites(t)
		jobs := must[[]db.Job_IdOrderIdRank_y15pdt](t)(w.client.Queries.JobsByState(ctx))
		equalSlices(t, []int{1, 2, 0}, []int{jobs[0].Rank, jobs[1].Rank, jobs[2].Rank})
		equal(t, 1, must[*db.Job_IdOrderIdRank_y15pdt](t)(w.client.Mutations.ReserveNext(ctx, "w1")).Rank)
	}
}

func TestNativeWritesRemovesAndReturnsTheDocument(t *testing.T) {
	w := nativeWrites(t)
	equal(t, db.JobStatusDone, must[*db.JobState](t)(w.client.Mutations.TakeJob(ctx, db.JobStatusDone)).Status)
	if must[*db.JobState](t)(w.client.Mutations.TakeJob(ctx, db.JobStatusDone)) != nil {
		t.Fatal("expected nil")
	}
	equal(t, int64(2), w.count(t, "jobs", bson.M{}))
}

func TestNativeWritesALiteralNullInANativeSetClearsTheField(t *testing.T) {
	w := nativeWrites(t)
	var job bson.M
	if err := w.database.Collection("jobs").FindOne(ctx, bson.M{"rank": 1}).Decode(&job); err != nil {
		t.Fatal(err)
	}
	if _, err := w.database.Collection("jobs").UpdateOne(ctx, bson.M{"_id": job["_id"]}, bson.M{"$set": bson.M{"worker": "w1"}}); err != nil {
		t.Fatal(err)
	}
	must[db.GlUpdateResult](t)(w.client.Mutations.Unassign(ctx, job["_id"].(bson.ObjectID).Hex(), p(db.JobStatusDone)))
	var after bson.M
	if err := w.database.Collection("jobs").FindOne(ctx, bson.M{"_id": job["_id"]}).Decode(&after); err != nil {
		t.Fatal(err)
	}
	if value, present := after["worker"]; !present || value != nil {
		t.Fatalf("expected worker to be null, got %v (present %v)", value, present)
	}
	equal(t, "DONE", after["status"].(string))
}

func TestNativeWritesANumberLiteralOnAScalarStoredAsANumberIsStoredInItsDeclaredType(t *testing.T) {
	w := nativeWrites(t)
	timers := w.database.Collection("timers")
	if _, err := timers.InsertOne(ctx, bson.M{}); err != nil {
		t.Fatal(err)
	}
	must[db.GlUpdateResult](t)(w.client.Mutations.ResetDeadlines(ctx))
	longs, err := timers.CountDocuments(ctx, bson.M{"deadline": bson.M{"$type": "long"}})
	if err != nil {
		t.Fatal(err)
	}
	if longs != 1 {
		t.Fatalf("%d deadlines are long, want 1", longs)
	}
}

func TestNativeWritesANativeDeleteWithALiteralNullDeletesOnlyTheMatchingDocuments(t *testing.T) {
	w := nativeWrites(t)
	if _, err := w.database.Collection("orders").UpdateOne(ctx, bson.M{"_id": w.first}, bson.M{"$set": bson.M{"paidAt": writeDate(writeAt)}}); err != nil {
		t.Fatal(err)
	}
	equal(t, int64(1), must[db.GlDeleteResult](t)(w.client.Mutations.PurgeUnpaid(ctx, db.OrderStatusNew)).Deleted)
	equal(t, int64(1), w.count(t, "orders", bson.M{"status": "NEW", "_id": w.first}))
	equal(t, int64(2), w.count(t, "orders", bson.M{}))
}

func TestNativeWritesArgumentsNamedLikeGeneratedCodeArePassedAsGivenByAWrite(t *testing.T) {
	w := nativeWrites(t)
	equal(t, int64(0), must[db.GlUpdateResult](t)(w.client.Mutations.DocUpdate(ctx, "nobody")).Matched)
	equal(t, int64(0), must[db.GlDeleteResult](t)(w.client.Mutations.DocDelete(ctx, "nobody")).Deleted)
	if must[*db.Job_IdOrderIdRank_y15pdt](t)(w.client.Mutations.DocModify(ctx, "nobody")) != nil {
		t.Fatal("expected nil")
	}
	if must[db.GlUpsertResult](t)(w.client.Mutations.DocUpsert(ctx, "nobody", "someone")).UpsertedId == nil {
		t.Fatal("expected an upserted id")
	}
}
