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

func TestElementEditsChangeEveryMatchingElement(t *testing.T) {
	e := editsClient(t)
	e.update(editing(db.LineFilter{Sku: p("A1")}, db.LinePatch{Qty: p(9)}))
	e.expect(9, 5, 9)
}

func TestElementEditsChangeNothingWhenNoElementMatches(t *testing.T) {
	e := editsClient(t)
	result := e.update(editing(db.LineFilter{Sku: p("ZZ")}, db.LinePatch{Qty: p(9)}))
	if fmt.Sprint(result.Matched, result.Modified) != "1 0" {
		t.Fatalf("got %v", result)
	}
}

func TestElementEditsChangeEveryElement(t *testing.T) {
	e := editsClient(t)
	e.update(db.OrderPatch{LinesUpdate: &db.GlLineInputListRequiredUpdate{UpdateAll: &db.LinePatch{Qty: p(7)}}})
	e.expect(7, 7, 7)
}

func TestElementEditsChangeTheParentAndIncrementAnElement(t *testing.T) {
	e := editsClient(t)
	patch := editing(db.LineFilter{Sku: p("B2")}, db.LinePatch{PriceUpdate: &db.GlBigDecimalRequiredUpdate{Inc: p("1.50")}})
	patch.State = p(db.OrderStatePaid)
	e.update(patch)
	stored := e.first("orders")
	if !strings.Contains(stored, `"21.50"`) || !strings.Contains(stored, `"PAID"`) {
		t.Fatal(stored)
	}
}

func TestElementEditsTakeOperatorsAndLogic(t *testing.T) {
	e := editsClient(t)
	either := db.LineFilter{Or: []db.LineFilter{{Sku: p("B2")}, {QtyFilter: &db.GlIntFilter{Gt: p(2)}}}}
	e.update(editing(either, db.LinePatch{Qty: p(0)}))
	e.expect(1, 0, 0)
}

func TestElementEditsWorkWithFindAndModify(t *testing.T) {
	e := editsClient(t)
	order := must[*db.Order](t)(e.client.Mutations.UpdateOrder(ctx, db.OrderFilter{Id: p(e.id)},
		editing(db.LineFilter{Sku: p("B2")}, db.LinePatch{Qty: p(6)}), nil))
	if order.Lines[1].Qty != 6 {
		t.Fatal(order.Lines)
	}
}

func TestElementEditsNestAndUseStoredNames(t *testing.T) {
	e := editsClient(t)
	id := must[string](t)(e.client.Mutations.CreateBooking(ctx, db.BookingInput{Label: "a", Ward: db.WardInput{Code: "W1"}}))
	change := func(patch db.BookingPatch) {
		must[db.GlUpdateResult](t)(e.client.Mutations.UpdateBookings(ctx, db.BookingFilter{Id: p(id)}, patch))
	}
	change(db.BookingPatch{Stays: []db.StayInput{
		{Room: "r1", Guests: []db.GuestInput{{Name: "ann", Age: p(30)}, {Name: "bob", Age: p(40)}}},
		{Room: "r2", Guests: []db.GuestInput{{Name: "ann", Age: p(50)}}},
	}})
	rename := &db.GlGuestEdit{Filter: db.GuestFilter{Name: p("ann")}, Patch: db.GuestPatch{Name: p("amy")}}
	change(db.BookingPatch{StaysUpdate: &db.GlStayInputListUpdate{Update: &db.GlStayEdit{
		Filter: db.StayFilter{Room: p("r1")},
		Patch:  db.StayPatch{GuestsUpdate: &db.GlGuestInputListUpdate{Update: rename}},
	}}})
	stored := e.first("bookings")
	if strings.Count(stored, `"amy"`) != 1 || strings.Count(stored, `"ann"`) != 1 {
		t.Fatal(stored)
	}
}

func TestElementEditsAreRefused(t *testing.T) {
	e := editsClient(t)
	changed := &db.GlLineEdit{Filter: db.LineFilter{Sku: p("A1")}, Patch: db.LinePatch{Qty: p(9)}}
	cases := map[string]db.OrderPatch{
		"element filter of 'lines' is empty":     editing(db.LineFilter{}, db.LinePatch{Qty: p(9)}),
		"element patch of 'lines' changes nothing": editing(db.LineFilter{Sku: p("A1")}, db.LinePatch{}),
		"changes 'lines' twice": {LinesUpdate: &db.GlLineInputListRequiredUpdate{
			Push: &db.LineInput{Sku: "C3", Qty: 1, Price: "1.00"}, Update: changed}},
		"setOnInsert cannot change an element": editing(db.LineFilter{Sku: p("A1")},
			db.LinePatch{QtyUpdate: &db.GlIntRequiredUpdate{SetOnInsert: p(1)}}),
	}
	for message, patch := range cases {
		_, err := e.client.Mutations.UpdateOrders(ctx, db.OrderFilter{Id: p(e.id)}, patch)
		if err == nil || !strings.Contains(err.Error(), message) {
			t.Fatalf("expected %q, got %v", message, err)
		}
	}
	e.expect(1, 5, 3)
}
