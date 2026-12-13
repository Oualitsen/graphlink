package tests

import (
	"testing"

	"go.mongodb.org/mongo-driver/v2/mongo"

	db "graphlink.dev/storetests/clients/users"
)

const bob = "65f100000000000000000001"

func usersClient(t *testing.T, name string) (*db.GraphLinkDataClient, *mongo.Database) {
	database := connect(t, name)
	users := seed(t)["users"]
	items := make([]any, len(users))
	for i, user := range users {
		items[i] = user
	}
	if _, err := database.Collection("users").InsertMany(ctx, items); err != nil {
		t.Fatal(err)
	}
	return db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database)), database
}

func userNames(t *testing.T, client *db.GraphLinkDataClient, filter db.UserFilter) []string {
	t.Helper()
	sorted := db.NewGLFindUsersOptions().Sort(db.GlUserSortFieldName, db.GlSortDirectionAsc)
	users := must[[]db.User](t)(client.Queries.FindUsers(ctx, &filter, sorted))
	names := []string{}
	for _, user := range users {
		names = append(names, *user.Name)
	}
	return names
}

func TestGeneratedClientFindsEverythingDecoded(t *testing.T) {
	client, _ := usersClient(t, "graphlink_go_client")
	users := must[[]db.User](t)(client.Queries.FindUsers(ctx, nil, nil))
	equal(t, 3, len(users))
	for _, user := range users {
		if user.Id == bob {
			equal(t, "bob", *user.Name)
			equal(t, db.UserStatusActive, user.Status)
			equal(t, "Paris", *user.Address.City)
			equal(t, "2026-01-01T10:00:00Z", user.CreatedAt)
			return
		}
	}
	t.Fatal("bob not found")
}

func TestGeneratedClientFiltersByEqualityAndId(t *testing.T) {
	client, _ := usersClient(t, "graphlink_go_client")
	names := func(filter db.UserFilter) []string { return userNames(t, client, filter) }
	equalSlices(t, []string{"ann"}, names(db.UserFilter{Name: p("ann")}))
	equalSlices(t, []string{"bob"}, names(db.UserFilter{Id: p(bob)}))
	equalSlices(t, []string{"ann", "joe"}, names(db.UserFilter{IdFilter: &db.GlidFilter{Ne: p(bob)}}))
}

func TestGeneratedClientFiltersWithOperators(t *testing.T) {
	client, _ := usersClient(t, "graphlink_go_client")
	names := func(filter db.UserFilter) []string { return userNames(t, client, filter) }
	equalSlices(t, []string{"bob"}, names(db.UserFilter{
		StatusFilter: &db.GlUserStatusFilter{In: []db.UserStatus{db.UserStatusActive, db.UserStatusTrial}},
		AgeFilter:    &db.GlFloatFilter{Gte: p(18.0), Lt: p(30.0)},
	}))
	equalSlices(t, []string{"bob"}, names(db.UserFilter{Age: p(25.0), AgeFilter: &db.GlFloatFilter{Gt: p(10.0)}}))
	equalSlices(t, []string{"ann"}, names(db.UserFilter{NameFilter: &db.GlStringFilter{Regex: p("^an")}}))
	equalSlices(t, []string{}, names(db.UserFilter{StatusFilter: &db.GlUserStatusFilter{In: []db.UserStatus{}}}))
}

func TestGeneratedClientFiltersListsAndEmbeddedDocuments(t *testing.T) {
	client, _ := usersClient(t, "graphlink_go_client")
	names := func(filter db.UserFilter) []string { return userNames(t, client, filter) }
	equalSlices(t, []string{"bob"}, names(db.UserFilter{Tags: p("vip")}))
	equalSlices(t, []string{"ann"}, names(db.UserFilter{TagsFilter: &db.GlStringListFilter{Size: p(0)}}))
	equalSlices(t, []string{"ann"}, names(db.UserFilter{Address: &db.AddressFilter{City: p("Lyon")}}))
}

func TestGeneratedClientCombinesFilters(t *testing.T) {
	client, _ := usersClient(t, "graphlink_go_client")
	names := func(filter db.UserFilter) []string { return userNames(t, client, filter) }
	vip := db.UserFilter{Tags: p("vip")}
	inLyon := db.UserFilter{Address: &db.AddressFilter{City: p("Lyon")}}
	equalSlices(t, []string{"ann", "bob"}, names(db.UserFilter{Or: []db.UserFilter{vip, inLyon}}))
	equalSlices(t, []string{"joe"}, names(db.UserFilter{Not: &db.UserFilter{Or: []db.UserFilter{vip, inLyon}}}))
	equalSlices(t, []string{}, names(db.UserFilter{And: []db.UserFilter{vip, inLyon}}))
	equalSlices(t, []string{}, names(db.UserFilter{Or: []db.UserFilter{}}))
}

func TestGeneratedClientPages(t *testing.T) {
	client, _ := usersClient(t, "graphlink_go_client")
	options := db.NewGLFindUsersOptions().Sort(db.GlUserSortFieldCreatedAt, db.GlSortDirectionDesc).Limit(1).Skip(1)
	page := must[[]db.User](t)(client.Queries.FindUsers(ctx, nil, options))
	equal(t, 1, len(page))
	equal(t, "ann", *page[0].Name)
}

func TestGeneratedClientFindsOne(t *testing.T) {
	client, _ := usersClient(t, "graphlink_go_client")
	equal(t, "bob", *must[*db.User](t)(client.Queries.FindUser(ctx, db.UserFilter{Name: p("bob")}, nil)).Name)
	if must[*db.User](t)(client.Queries.FindUser(ctx, db.UserFilter{Name: p("nobody")}, nil)) != nil {
		t.Fatal("expected nil")
	}
	fails[*db.User](t, "more than one match")(client.Queries.FindUser(ctx, db.UserFilter{}, nil))
	youngest := db.NewGLFindUserOptions().Sort(db.GlUserSortFieldAge, db.GlSortDirectionAsc)
	equal(t, "joe", *must[*db.User](t)(client.Queries.FindUser(ctx, db.UserFilter{}, youngest)).Name)
}

func TestGeneratedClientCountsAndChecks(t *testing.T) {
	client, _ := usersClient(t, "graphlink_go_client")
	equal(t, 3, must[int](t)(client.Queries.CountUsers(ctx, nil)))
	equal(t, 1, must[int](t)(client.Queries.CountUsers(ctx, &db.UserFilter{Status: p(db.UserStatusBanned)})))
	equal(t, true, must[bool](t)(client.Queries.HasUser(ctx, db.UserFilter{Name: p("bob")})))
}

func TestGeneratedClientFetchesOnlyTheSelection(t *testing.T) {
	client, _ := usersClient(t, "graphlink_go_client")
	equal(t, "bob", *must[[]db.User_IdName](t)(client.Queries.UserNames(ctx, &db.UserFilter{Id: p(bob)}, nil))[0].Name)
}
