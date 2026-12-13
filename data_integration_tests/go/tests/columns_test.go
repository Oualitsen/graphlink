package tests

import (
	"strings"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	db "graphlink.dev/storetests/clients/complex"
)

type columns struct {
	t        *testing.T
	client   *db.GraphLinkDataClient
	database *mongo.Database
}

func columnsClient(t *testing.T) *columns {
	database := connect(t, "graphlink_go_columns")
	return &columns{t: t, client: db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database)), database: database}
}

func booking(label, code string, floor *int, bed *int, nurse *db.NurseInput) db.BookingInput {
	ward := db.WardInput{Code: code, Floor: floor}
	if bed != nil {
		ward.Bed = &db.BedInput{Number: *bed}
	}
	return db.BookingInput{Label: label, Ward: ward, Nurse: nurse}
}

func (c *columns) create(input db.BookingInput) string {
	return must[string](c.t)(c.client.Mutations.CreateBooking(ctx, input))
}

func (c *columns) stored(id string) bson.M {
	oid, _ := bson.ObjectIDFromHex(id)
	var document bson.M
	if err := c.database.Collection("bookings").FindOne(ctx, bson.M{"_id": oid}).Decode(&document); err != nil {
		c.t.Fatal(err)
	}
	return document
}

func (c *columns) found(id string) db.Booking {
	return must[[]db.Booking](c.t)(c.client.Queries.FindBookings(ctx, &db.BookingFilter{Id: p(id)}, nil))[0]
}

func (c *columns) update(id string, patch db.BookingPatch) {
	must[db.GlUpdateResult](c.t)(c.client.Mutations.UpdateBookings(ctx, db.BookingFilter{Id: p(id)}, patch))
}

func (c *columns) replace(id string, patch db.BookingReplace) {
	must[db.GlUpdateResult](c.t)(c.client.Mutations.ReplaceBookings(ctx, db.BookingFilter{Id: p(id)}, patch))
}

func (c *columns) rooms(id string) []string {
	out := []string{}
	for _, stay := range c.found(id).Stays {
		out = append(out, stay.Room)
	}
	return out
}

func hasKey(document bson.M, key string) bool {
	_, found := document[key]
	return found
}

func subset(t *testing.T, expected map[string]any, document bson.M) {
	t.Helper()
	for key, value := range expected {
		actual := document[key]
		if n, ok := actual.(int32); ok {
			actual = int(n)
		}
		if n, ok := actual.(int64); ok {
			actual = int(n)
		}
		if actual != value {
			t.Fatalf("%s: expected %v, got %v (%T)", key, value, document[key], document[key])
		}
	}
}

func TestColumnsInsertWritesTheColumnsOfTheParent(t *testing.T) {
	c := columnsClient(t)
	document := c.stored(c.create(booking("a", "W1", p(2), p(7), &db.NurseInput{Name: "Ann", Shift: p("night")})))
	subset(t, map[string]any{"ward_c": "W1", "ward_floor": 2, "ward_bed_number": 7, "rn_name": "Ann", "rn_shift": "night"}, document)
	equal(t, false, hasKey(document, "ward"))
	equal(t, false, hasKey(document, "nurse"))
}

func TestColumnsAnAbsentOptionalObjectWritesNothing(t *testing.T) {
	c := columnsClient(t)
	id := c.create(booking("a", "W1", nil, nil, nil))
	for key := range c.stored(id) {
		if strings.HasPrefix(key, "rn_") || key == "ward_bed_number" {
			t.Fatalf("%s was stored", key)
		}
	}
	read := c.found(id)
	if read.Nurse != nil || read.Ward.Bed != nil {
		t.Fatal("expected no nurse and no bed")
	}
	equal(t, "W1", read.Ward.Code)
}

func TestColumnsReadsTheColumnsBack(t *testing.T) {
	c := columnsClient(t)
	read := c.found(c.create(booking("a", "W1", p(2), p(7), &db.NurseInput{Name: "Ann"})))
	equal(t, 2, *read.Ward.Floor)
	equal(t, 7, read.Ward.Bed.Number)
	equal(t, "Ann", read.Nurse.Name)
	if read.Nurse.Shift != nil {
		t.Fatal("expected no shift")
	}
}

func TestColumnsFiltersOnTheColumns(t *testing.T) {
	c := columnsClient(t)
	c.create(booking("a", "W1", p(2), p(7), &db.NurseInput{Name: "Ann"}))
	c.create(booking("b", "W2", p(3), p(8), nil))
	find := func(filter db.BookingFilter) []db.Booking {
		return must[[]db.Booking](t)(c.client.Queries.FindBookings(ctx, &filter, nil))
	}
	equal(t, 1, len(find(db.BookingFilter{Ward: &db.WardFilter{Code: p("W2")}})))
	equal(t, "a", find(db.BookingFilter{Nurse: &db.NurseFilter{Name: p("Ann")}})[0].Label)
	equal(t, "b", find(db.BookingFilter{Ward: &db.WardFilter{Bed: &db.BedFilter{Number: p(8)}}})[0].Label)
}

func TestColumnsPatchesTheColumns(t *testing.T) {
	c := columnsClient(t)
	id := c.create(booking("a", "W1", p(2), p(7), nil))
	c.update(id, db.BookingPatch{Ward: &db.WardPatch{Floor: p(5), Bed: &db.BedPatch{Number: 9}},
		Nurse: &db.NursePatch{Name: "Joy", Shift: p("day")}})
	subset(t, map[string]any{"ward_floor": 5, "ward_bed_number": 9, "rn_shift": "day", "ward_c": "W1"}, c.stored(id))
}

func TestColumnsReplacesTheColumns(t *testing.T) {
	c := columnsClient(t)
	id := c.create(booking("a", "W1", p(2), p(7), &db.NurseInput{Name: "Ann", Shift: p("night")}))
	c.replace(id, db.BookingReplace{Ward: &db.WardInput{Code: "W9"}, Nurse: &db.NurseInput{Name: "Joy"}})
	document := c.stored(id)
	subset(t, map[string]any{"ward_c": "W9", "rn_name": "Joy"}, document)
	for _, key := range []string{"ward_floor", "ward_bed_number", "rn_shift"} {
		equal(t, false, hasKey(document, key))
	}
	read := c.found(id)
	if read.Ward.Bed != nil {
		t.Fatal("expected no bed")
	}
	equal(t, "Joy", read.Nurse.Name)
}

func TestColumnsUnsetsTheColumns(t *testing.T) {
	c := columnsClient(t)
	id := c.create(booking("a", "W1", p(2), p(7), &db.NurseInput{Name: "Ann", Shift: p("night")}))
	c.update(id, db.BookingPatch{NurseUpdate: &db.GlNurseUpdate{Unset: p(true)}})
	document := c.stored(id)
	equal(t, false, hasKey(document, "rn_name"))
	equal(t, false, hasKey(document, "rn_shift"))
	equal(t, "W1", document["ward_c"].(string))
	if c.found(id).Nurse != nil {
		t.Fatal("expected no nurse")
	}
}

func TestColumnsSetsEmptiesAndUnsetsAListOfEmbeddedDocuments(t *testing.T) {
	c := columnsClient(t)
	id := c.create(booking("a", "W1", p(2), p(7), nil))
	c.replace(id, db.BookingReplace{Stays: []db.StayInput{{Room: "1", Nights: p(2)}, {Room: "2"}}})
	equal(t, 2, len(c.found(id).Stays))
	c.replace(id, db.BookingReplace{Stays: []db.StayInput{}})
	stays := c.found(id).Stays
	if stays == nil || len(stays) != 0 {
		t.Fatalf("expected an empty list, got %v", stays)
	}
	equal(t, true, hasKey(c.stored(id), "stays"))
	c.update(id, db.BookingPatch{StaysUpdate: &db.GlStayInputListUpdate{Unset: p(true)}})
	equal(t, false, hasKey(c.stored(id), "stays"))
	if c.found(id).Stays != nil {
		t.Fatal("expected no stays")
	}
}

func TestColumnsChangesAListOfEmbeddedDocumentsElementByElement(t *testing.T) {
	c := columnsClient(t)
	id := c.create(booking("a", "W1", p(2), p(7), nil))
	two := db.StayInput{Room: "2"}
	c.update(id, db.BookingPatch{StaysUpdate: &db.GlStayInputListUpdate{Push: &db.StayInput{Room: "1", Nights: p(2)}}})
	c.update(id, db.BookingPatch{StaysUpdate: &db.GlStayInputListUpdate{PushAll: []db.StayInput{two, {Room: "3", Nights: p(1)}}}})
	equalSlices(t, []string{"1", "2", "3"}, c.rooms(id))
	c.update(id, db.BookingPatch{StaysUpdate: &db.GlStayInputListUpdate{Pop: p(db.GlPopFromFirst)}})
	equalSlices(t, []string{"2", "3"}, c.rooms(id))
	c.update(id, db.BookingPatch{StaysUpdate: &db.GlStayInputListUpdate{Pull: &db.StayFilter{Nights: p(1)}}})
	equalSlices(t, []string{"2"}, c.rooms(id))
	c.update(id, db.BookingPatch{StaysUpdate: &db.GlStayInputListUpdate{PullAll: []db.StayInput{two}}})
	equalSlices(t, []string{}, c.rooms(id))
}

func TestColumnsSortsOnTheColumns(t *testing.T) {
	c := columnsClient(t)
	c.create(booking("a", "W2", p(1), nil, nil))
	c.create(booking("b", "W1", p(1), nil, nil))
	sorted := must[[]db.Booking](t)(c.client.Queries.FindBookings(ctx, nil,
		db.NewGLFindBookingsOptions().Sort(db.GlBookingSortFieldWardCode, db.GlSortDirectionAsc)))
	equal(t, "b", sorted[0].Label)
	equal(t, "a", sorted[1].Label)
}
