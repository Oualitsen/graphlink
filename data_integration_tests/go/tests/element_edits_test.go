package tests

import (
	"fmt"
	"reflect"
	"strings"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	db "graphlink.dev/storetests/clients/complex"
)

type edits struct {
	t        *testing.T
	client   *db.GraphLinkDataClient
	database *mongo.Database
	id       string
}

func editsClient(t *testing.T) *edits {
	database := connect(t, "graphlink_go_element_edits")
	e := &edits{t: t, client: db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database)), database: database}
	e.id = must[string](t)(e.client.Mutations.CreateOrder(ctx, db.OrderInput{
		CustomerId: "65f100000000000000000001", CreatedAt: "2026-01-01T10:00:00Z", State: db.OrderStateDraft,
		Lines: []db.LineInput{{Sku: "A1", Qty: 1, Price: "10.00"}, {Sku: "B2", Qty: 5, Price: "20.00"}, {Sku: "A1", Qty: 3, Price: "30.00"}},
	}))
	return e
}

func editing(filter db.LineFilter, patch db.LinePatch) db.OrderPatch {
	return db.OrderPatch{LinesUpdate: &db.GlLineInputListRequiredUpdate{Update: &db.GlLineEdit{Filter: filter, Patch: patch}}}
}

func (e *edits) update(patch db.OrderPatch) db.GlUpdateResult {
	return must[db.GlUpdateResult](e.t)(e.client.Mutations.UpdateOrders(ctx, db.OrderFilter{Id: p(e.id)}, patch))
}

// first decodes the only document of a collection with its embedded documents as maps.
func (e *edits) first(collection string) string {
	var document bson.D
	if err := e.database.Collection(collection).FindOne(ctx, bson.M{}).Decode(&document); err != nil {
		e.t.Fatal(err)
	}
	return document.String()
}

func (e *edits) quantities() []int {
	order := must[*db.Order](e.t)(e.client.Mutations.UpdateOrder(ctx, db.OrderFilter{Id: p(e.id)},
		db.OrderPatch{State: p(db.OrderStateDraft)}, nil))
	out := []int{}
	for _, line := range order.Lines {
		out = append(out, line.Qty)
	}
	return out
}

func (e *edits) expect(quantities ...int) {
	e.t.Helper()
	if actual := e.quantities(); !reflect.DeepEqual(actual, quantities) {
		e.t.Fatalf("expected %v, got %v", quantities, actual)
	}
}

func TestElementEditsChangesOneMatchingElement(t *testing.T) {
	e := editsClient(t)
	equal(t, int64(1), e.update(editing(db.LineFilter{Sku: p("B2")}, db.LinePatch{Qty: p(9)})).Modified)
	e.expect(1, 9, 3)
}

func TestElementEditsChangesEveryMatchingElement(t *testing.T) {
	e := editsClient(t)
	e.update(editing(db.LineFilter{Sku: p("A1")}, db.LinePatch{Qty: p(9)}))
	e.expect(9, 5, 9)
}

func TestElementEditsChangesNothingWhenNoElementMatches(t *testing.T) {
	e := editsClient(t)
	result := e.update(editing(db.LineFilter{Sku: p("ZZ")}, db.LinePatch{Qty: p(9)}))
	if fmt.Sprint(result.Matched, result.Modified) != "1 0" {
		t.Fatalf("got %v", result)
	}
	e.expect(1, 5, 3)
}

func TestElementEditsChangesEveryElement(t *testing.T) {
	e := editsClient(t)
	e.update(db.OrderPatch{LinesUpdate: &db.GlLineInputListRequiredUpdate{UpdateAll: &db.LinePatch{Qty: p(7)}}})
	e.expect(7, 7, 7)
}

func TestElementEditsChangesTheParentAndItsElementsInOneWrite(t *testing.T) {
	e := editsClient(t)
	patch := editing(db.LineFilter{Sku: p("B2")}, db.LinePatch{Qty: p(2)})
	patch.State = p(db.OrderStatePaid)
	e.update(patch)
	if stored := e.first("orders"); !strings.Contains(stored, `"PAID"`) {
		t.Fatal(stored)
	}
	e.expect(1, 2, 3)
}

func TestElementEditsIncrementsAnElement(t *testing.T) {
	e := editsClient(t)
	e.update(editing(db.LineFilter{Sku: p("B2")}, db.LinePatch{PriceUpdate: &db.GlBigDecimalRequiredUpdate{Inc: p("1.50")}}))
	stored := e.first("orders")
	for _, price := range []string{`"10.00"`, `"21.50"`, `"30.00"`} {
		if !strings.Contains(stored, price) {
			t.Fatalf("missing %s in %s", price, stored)
		}
	}
}

func TestElementEditsTheElementFilterTakesOperatorsAndLogic(t *testing.T) {
	e := editsClient(t)
	e.update(editing(db.LineFilter{QtyFilter: &db.GlIntFilter{Gt: p(2)}}, db.LinePatch{Qty: p(0)}))
	e.expect(1, 0, 0)
	either := db.LineFilter{Or: []db.LineFilter{{Sku: p("B2")}, {Qty: p(1)}}}
	e.update(editing(either, db.LinePatch{Qty: p(8)}))
	e.expect(8, 8, 0)
}

func TestElementEditsFindAndModifyTakesAnElementEdit(t *testing.T) {
	e := editsClient(t)
	order := must[*db.Order](t)(e.client.Mutations.UpdateOrder(ctx, db.OrderFilter{Id: p(e.id)},
		editing(db.LineFilter{Sku: p("B2")}, db.LinePatch{Qty: p(6)}), nil))
	if order.Lines[1].Qty != 6 {
		t.Fatal(order.Lines)
	}
}

func TestElementEditsEditsNestAndUseStoredNames(t *testing.T) {
	e := editsClient(t)
	id := must[string](t)(e.client.Mutations.CreateBooking(ctx, db.BookingInput{Label: "a", Ward: db.WardInput{Code: "W1"}}))
	change := func(patch db.BookingPatch) {
		must[db.GlUpdateResult](t)(e.client.Mutations.UpdateBookings(ctx, db.BookingFilter{Id: p(id)}, patch))
	}
	change(db.BookingPatch{Stays: []db.StayInput{
		{Room: "r1", Guests: []db.GuestInput{{Name: "ann", Age: p(30)}, {Name: "bob", Age: p(40)}}},
		{Room: "r2", Guests: []db.GuestInput{{Name: "ann", Age: p(50)}}},
	}})
	rename := &db.GlGuestEdit{Filter: db.GuestFilter{Name: p("ann")}, Patch: db.GuestPatch{Name: p("amy"), Age: p(31)}}
	change(db.BookingPatch{StaysUpdate: &db.GlStayInputListUpdate{Update: &db.GlStayEdit{
		Filter: db.StayFilter{Room: p("r1")},
		Patch:  db.StayPatch{GuestsUpdate: &db.GlGuestInputListUpdate{Update: rename}},
	}}})
	stored := e.first("bookings")
	if strings.Count(stored, `"amy"`) != 1 || strings.Count(stored, `"ann"`) != 1 || !strings.Contains(stored, "31") {
		t.Fatal(stored)
	}
}

func (e *edits) refused(message string, patch db.OrderPatch) {
	e.t.Helper()
	_, err := e.client.Mutations.UpdateOrders(ctx, db.OrderFilter{Id: p(e.id)}, patch)
	if err == nil || !strings.Contains(err.Error(), message) {
		e.t.Fatalf("expected %q, got %v", message, err)
	}
	e.expect(1, 5, 3)
}

func TestElementEditsAnEmptyElementFilterIsRefused(t *testing.T) {
	e := editsClient(t)
	e.refused("element filter of 'lines' is empty", editing(db.LineFilter{}, db.LinePatch{Qty: p(9)}))
}

func TestElementEditsAnEmptyElementPatchIsRefused(t *testing.T) {
	e := editsClient(t)
	e.refused("element patch of 'lines' changes nothing", editing(db.LineFilter{Sku: p("A1")}, db.LinePatch{}))
}

func TestElementEditsOneOperatorPerList(t *testing.T) {
	e := editsClient(t)
	changed := &db.GlLineEdit{Filter: db.LineFilter{Sku: p("A1")}, Patch: db.LinePatch{Qty: p(9)}}
	e.refused("changes 'lines' twice", db.OrderPatch{LinesUpdate: &db.GlLineInputListRequiredUpdate{
		Push: &db.LineInput{Sku: "C3", Qty: 1, Price: "1.00"}, Update: changed}})
	e.refused("changes 'lines' twice", db.OrderPatch{Lines: []db.LineInput{{Sku: "C3", Qty: 1, Price: "1.00"}},
		LinesUpdate: &db.GlLineInputListRequiredUpdate{Update: changed}})
}

func TestElementEditsSetOnInsertCannotChangeAnElement(t *testing.T) {
	e := editsClient(t)
	e.refused("setOnInsert cannot change an element", editing(db.LineFilter{Sku: p("A1")},
		db.LinePatch{QtyUpdate: &db.GlIntRequiredUpdate{SetOnInsert: p(1)}}))
}

func TestElementEditsAnElementEditOnAnOptionalListSkipsADocumentWithoutIt(t *testing.T) {
	e := editsClient(t)
	baskets := e.database.Collection("baskets")
	line := func(sku string, qty int32) bson.M { return bson.M{"sku": sku, "qty": qty} }
	if _, err := baskets.InsertMany(ctx, []any{
		bson.M{"_id": 1, "owner": "o", "status": "NEW", "lines": bson.A{line("A1", 1), line("B2", 2)}},
		bson.M{"_id": 2, "owner": "o", "status": "NEW"},
		bson.M{"_id": 3, "owner": "o", "status": "NEW", "lines": nil},
		bson.M{"_id": 4, "owner": "o", "status": "NEW", "lines": bson.A{line("A1", 3)}},
	}); err != nil {
		t.Fatal(err)
	}
	type row struct {
		Status string `bson:"status"`
		Lines  []struct {
			Qty int `bson:"qty"`
		} `bson:"lines"`
	}
	rows := func() ([][]int, []string) {
		cursor, err := baskets.Find(ctx, bson.M{})
		if err != nil {
			t.Fatal(err)
		}
		var found []row
		if err := cursor.All(ctx, &found); err != nil {
			t.Fatal(err)
		}
		quantities, statuses := [][]int{}, []string{}
		for _, one := range found {
			var list []int
			if one.Lines != nil {
				list = []int{}
				for _, l := range one.Lines {
					list = append(list, l.Qty)
				}
			}
			quantities, statuses = append(quantities, list), append(statuses, one.Status)
		}
		return quantities, statuses
	}

	all := must[db.GlUpdateResult](t)(e.client.Mutations.UpdateBaskets(ctx, db.BasketFilter{Owner: p("o")},
		db.BasketPatch{Status: p("DONE"), LinesUpdate: &db.GlLineInputListUpdate{UpdateAll: &db.LinePatch{Qty: p(7)}}}))
	equal(t, "2 2", fmt.Sprint(all.Matched, all.Modified))
	quantities, statuses := rows()
	if !reflect.DeepEqual(quantities, [][]int{{7, 7}, nil, nil, {7}}) || !reflect.DeepEqual(statuses, []string{"DONE", "NEW", "NEW", "DONE"}) {
		t.Fatalf("got %v %v", quantities, statuses)
	}

	some := must[db.GlUpdateResult](t)(e.client.Mutations.UpdateBaskets(ctx, db.BasketFilter{Owner: p("o")},
		db.BasketPatch{LinesUpdate: &db.GlLineInputListUpdate{Update: &db.GlLineEdit{Filter: db.LineFilter{Sku: p("A1")}, Patch: db.LinePatch{Qty: p(1)}}}}))
	equal(t, "2 2", fmt.Sprint(some.Matched, some.Modified))
	if quantities, _ = rows(); !reflect.DeepEqual(quantities, [][]int{{1, 7}, nil, nil, {1}}) {
		t.Fatalf("got %v", quantities)
	}
}

func TestElementEditsAnUpsertRefusesAnElementEdit(t *testing.T) {
	e := editsClient(t)
	_, err := e.client.Mutations.SaveBaskets(ctx, db.BasketFilter{Owner: p("o")},
		db.BasketPatch{LinesUpdate: &db.GlLineInputListUpdate{UpdateAll: &db.LinePatch{Qty: p(7)}}})
	if err == nil || !strings.Contains(err.Error(), "saveBaskets: an element edit cannot be inserted; use an update for 'lines'") {
		t.Fatalf("got %v", err)
	}
}
