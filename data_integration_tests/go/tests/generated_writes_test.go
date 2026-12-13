package tests

import (
	"reflect"
	"strings"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"

	db "graphlink.dev/storetests/clients/users"
)

const date = "2026-04-01T10:00:00Z"

func named(name string) db.UserFilter { return db.UserFilter{Name: p(name)} }

func userInput(name string) db.UserInput {
	return db.UserInput{Name: p(name), Status: db.UserStatusTrial, Tags: []string{"a"}, CreatedAt: date}
}

func writesClient(t *testing.T) (*db.GraphLinkDataClient, func(string) bson.M) {
	client, database := usersClient(t, "graphlink_go_writes")
	stored := func(name string) bson.M {
		var document bson.M
		if err := database.Collection("users").FindOne(ctx, bson.M{"user_name": name}).Decode(&document); err != nil {
			t.Fatal(err)
		}
		return document
	}
	return client, stored
}

func findUser(t *testing.T, client *db.GraphLinkDataClient, filter db.UserFilter) *db.User {
	t.Helper()
	return must[*db.User](t)(client.Queries.FindUser(ctx, filter, nil))
}

func count(t *testing.T, client *db.GraphLinkDataClient, filter *db.UserFilter) int {
	t.Helper()
	return must[int](t)(client.Queries.CountUsers(ctx, filter))
}

func TestGeneratedWritesCreatesOne(t *testing.T) {
	client, stored := writesClient(t)
	id := must[string](t)(client.Mutations.CreateUser(ctx, db.UserInput{
		Name: p("zed"), Status: db.UserStatusActive, Tags: []string{}, Address: &db.AddressInput{City: "Nice"}, CreatedAt: date}))
	found := findUser(t, client, db.UserFilter{Id: &id})
	equal(t, "zed", *found.Name)
	document := stored("zed")
	if _, ok := document["_id"].(bson.ObjectID); !ok {
		t.Fatalf("_id is %T", document["_id"])
	}
	if _, ok := document["createdAt"].(bson.DateTime); !ok {
		t.Fatalf("createdAt is %T", document["createdAt"])
	}
	if _, found := document["age"]; found {
		t.Fatal("age was stored")
	}
	for _, element := range document["address"].(bson.D) {
		if element.Key == "zip" {
			t.Fatal("zip was stored")
		}
	}
}

func TestGeneratedWritesCreatesMany(t *testing.T) {
	client, _ := writesClient(t)
	ids := must[[]string](t)(client.Mutations.CreateUsers(ctx, []db.UserInput{userInput("x"), userInput("y")}))
	equal(t, "y", *findUser(t, client, db.UserFilter{Id: &ids[1]}).Name)
	equal(t, 0, len(must[[]string](t)(client.Mutations.CreateUsers(ctx, []db.UserInput{}))))
	equal(t, 5, count(t, client, nil))
}

func TestGeneratedWritesUpdatesMany(t *testing.T) {
	client, _ := writesClient(t)
	result := must[db.GlUpdateResult](t)(client.Mutations.BanUsers(ctx, db.UserFilter{AgeFilter: &db.GlFloatFilter{Gte: p(18.0)}}, db.UserPatch{
		Status:          p(db.UserStatusBanned),
		AgeUpdate:       &db.GlFloatUpdate{Inc: p(1.0)},
		TagsUpdate:      &db.GlStringListRequiredUpdate{PushAll: []string{"x", "y"}},
		CreatedAtUpdate: &db.GlDateTimeRequiredUpdate{Max: p("2027-01-01T00:00:00Z")},
		Address:         &db.AddressPatch{Zip: p("1000")},
	}))
	equal(t, 2, result.Matched)
	equal(t, 2, result.Modified)
	bob := findUser(t, client, named("bob"))
	equal(t, 26.0, *bob.Age)
	equal(t, db.UserStatusBanned, bob.Status)
	equalSlices(t, []string{"vip", "x", "y"}, bob.Tags)
	equal(t, "Paris", *bob.Address.City)
	equal(t, "1000", *bob.Address.Zip)
	equal(t, "2027-01-01T00:00:00Z", bob.CreatedAt)
}

func TestGeneratedWritesRemovesFromListsAndUnsets(t *testing.T) {
	client, _ := writesClient(t)
	must[db.GlUpdateResult](t)(client.Mutations.BanUsers(ctx, named("bob"), db.UserPatch{
		NameUpdate: &db.GlStringUpdate{Unset: p(true)}, TagsUpdate: &db.GlStringListRequiredUpdate{Pop: p(db.GlPopFromLast)}}))
	user := findUser(t, client, db.UserFilter{Id: p(bob)})
	if user.Name != nil {
		t.Fatal("name was not unset")
	}
	equal(t, 0, len(user.Tags))
}

func TestGeneratedWritesUpserts(t *testing.T) {
	client, _ := writesClient(t)
	patch := db.UserPatch{Status: p(db.UserStatusTrial), CreatedAtUpdate: &db.GlDateTimeRequiredUpdate{SetOnInsert: p(date)},
		TagsUpdate: &db.GlStringListRequiredUpdate{SetOnInsert: []string{"new"}}}
	inserted := must[db.GlUpsertResult](t)(client.Mutations.SaveUser(ctx, named("zed"), patch))
	equal(t, 0, inserted.Matched)
	equal(t, "zed", *findUser(t, client, db.UserFilter{Id: inserted.UpsertedId}).Name)
	matched := must[db.GlUpsertResult](t)(client.Mutations.SaveUser(ctx, named("zed"), patch))
	equal(t, 1, matched.Matched)
	if matched.UpsertedId != nil {
		t.Fatal("expected no upserted id")
	}
}

func TestGeneratedWritesRefusesUnknownMembersInsteadOfDroppingTheirCondition(t *testing.T) {
	client, _ := writesClient(t)
	members := func(v any) map[string]bool {
		out := map[string]bool{}
		typ := reflect.TypeOf(v)
		for i := 0; i < typ.NumField(); i++ {
			out[typ.Field(i).Name] = true
		}
		return out
	}
	declared := members(db.User{})
	for _, typ := range []struct {
		members map[string]bool
		suffix  string
	}{{members(db.UserFilter{}), "Filter"}, {members(db.UserPatch{}), "Update"}} {
		for member := range typ.members {
			if member == "And" || member == "Or" || member == "Not" {
				continue
			}
			if !declared[member] && !declared[strings.TrimSuffix(member, typ.suffix)] {
				t.Fatalf("unexpected member %s", member)
			}
		}
	}
	for _, typo := range []string{"Gtt", "Nmae", "Agee"} {
		if members(db.UserFilter{})[typo] || members(db.UserPatch{})[typo] {
			t.Fatalf("%s must not exist", typo)
		}
	}
	if members(db.UserPatch{})["AgeFilter"] {
		t.Fatal("a patch has no filter members")
	}
	equal(t, 3, count(t, client, nil))
}

func TestGeneratedWritesDeletes(t *testing.T) {
	client, _ := writesClient(t)
	equal(t, 1, must[db.GlDeleteResult](t)(client.Mutations.DeleteUsers(ctx, named("joe"))).Deleted)
	equal(t, 2, count(t, client, nil))
}

func TestGeneratedWritesUpdatesAndReturnsOne(t *testing.T) {
	client, _ := writesClient(t)
	equal(t, "robert", *must[*db.User](t)(client.Mutations.RenameUser(ctx, db.UserFilter{Id: p(bob)}, db.UserPatch{Name: p("robert")}, nil)).Name)
	if must[*db.User](t)(client.Mutations.RenameUser(ctx, named("nobody"), db.UserPatch{Name: p("x")}, nil)) != nil {
		t.Fatal("expected nil")
	}
}

func TestGeneratedWritesPopsOneInSortOrder(t *testing.T) {
	client, _ := writesClient(t)
	options := db.NewGLPopUserOptions().Sort(db.GlUserSortFieldAge, db.GlSortDirectionDesc)
	equal(t, "ann", *must[*db.User](t)(client.Mutations.PopUser(ctx, db.UserFilter{AgeFilter: &db.GlFloatFilter{Gt: p(0.0)}}, options)).Name)
	equal(t, 2, count(t, client, nil))
}

func TestGeneratedWritesRefusesToWriteWithoutAFilter(t *testing.T) {
	client, _ := writesClient(t)
	for _, filter := range []db.UserFilter{
		{}, {Name: nil}, {And: []db.UserFilter{}}, {And: []db.UserFilter{{}}}, {Or: []db.UserFilter{named("bob"), {}}},
	} {
		fails[db.GlDeleteResult](t, "matches every document")(client.Mutations.DeleteUsers(ctx, filter))
	}
	equal(t, 3, count(t, client, nil))
}

func TestGeneratedWritesRefusesToWriteWithAFilterThatMatchesEveryDocument(t *testing.T) {
	client, _ := writesClient(t)
	excludingNone := db.UserFilter{NameFilter: &db.GlStringFilter{Nin: []string{}}}
	nothing := db.UserFilter{NameFilter: &db.GlStringFilter{In: []string{}}}
	for _, filter := range []db.UserFilter{
		excludingNone, {And: []db.UserFilter{excludingNone}}, {Or: []db.UserFilter{named("bob"), excludingNone}}, {Not: &nothing},
		{Not: &db.UserFilter{Or: []db.UserFilter{}}},
	} {
		fails[db.GlDeleteResult](t, "matches every document")(client.Mutations.DeleteUsers(ctx, filter))
	}
	equal(t, 3, count(t, client, nil))
	equal(t, 3, count(t, client, &excludingNone))
}

func TestGeneratedWritesWritesWhenAnotherConditionNarrowsTheFilter(t *testing.T) {
	client, _ := writesClient(t)
	bobFilter := named("bob")
	equal(t, 0, must[db.GlDeleteResult](t)(client.Mutations.DeleteUsers(ctx, db.UserFilter{Not: &bobFilter, NameFilter: &db.GlStringFilter{In: []string{}}})).Deleted)
	equal(t, 0, must[db.GlDeleteResult](t)(client.Mutations.DeleteUsers(ctx, db.UserFilter{Not: &db.UserFilter{}})).Deleted)
	equal(t, 1, must[db.GlDeleteResult](t)(client.Mutations.DeleteUsers(ctx, db.UserFilter{Name: p("bob"), NameFilter: &db.GlStringFilter{Nin: []string{}}})).Deleted)
	equal(t, 2, count(t, client, nil))
}

func TestGeneratedWritesRefusesAPatchThatCannotBeApplied(t *testing.T) {
	client, _ := writesClient(t)
	fails[db.GlUpdateResult](t, "changes nothing")(client.Mutations.BanUsers(ctx, named("bob"), db.UserPatch{}))
	fails[db.GlUpdateResult](t, "twice")(client.Mutations.BanUsers(ctx, named("bob"), db.UserPatch{Age: p(1.0), AgeUpdate: &db.GlFloatUpdate{Inc: p(1.0)}}))
	fails[db.GlUpdateResult](t, "only applies to an upsert")(client.Mutations.BanUsers(ctx, named("bob"), db.UserPatch{AgeUpdate: &db.GlFloatUpdate{SetOnInsert: p(1.0)}}))
	equal(t, 25.0, *findUser(t, client, named("bob")).Age)
}
