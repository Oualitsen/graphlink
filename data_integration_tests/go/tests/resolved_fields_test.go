package tests

import (
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	db "graphlink.dev/storetests/clients/resolved"
)

type resolvers struct {
	t            *testing.T
	calls        []string
	ann          string
	withoutStats bool
}

func (r *resolvers) Orders(c contextType, dbctx db.GLDbContext, keys []string) (map[string][]db.OrderRow, error) {
	r.calls = append(r.calls, fmt.Sprintf("orders %d %v", len(keys), dbctx.Selection.StorePaths()))
	rows, err := dbctx.Rows.FindOrders(c, &db.OrderFilter{UserIdFilter: &db.GlidFilter{In: keys}}, nil)
	if err != nil {
		return nil, err
	}
	found := map[string][]db.OrderRow{}
	for _, row := range rows {
		found[row.UserId] = append(found[row.UserId], row)
	}
	return found, nil
}

func (r *resolvers) Stats(_ contextType, dbctx db.GLDbContext, key db.UserStatsKey) (db.Stats, bool, error) {
	r.calls = append(r.calls, fmt.Sprintf("stats %s %v", key.Region, dbctx.Selection.Paths()))
	if r.withoutStats {
		return db.Stats{}, false, nil
	}
	visits := 0
	if key.Id == r.ann {
		visits = 3
	}
	return db.Stats{Visits: visits}, true, nil
}

func (r *resolvers) Label(_ contextType, _ db.GLDbContext, key db.UserLabelKey) (*string, bool, error) {
	return p(key.Document + "-" + key.Found + "-" + key.Err), true, nil
}

func (r *resolvers) Password(_ contextType, _ db.GLDbContext, keys []string) (map[string]*string, error) {
	r.calls = append(r.calls, fmt.Sprintf("password %d", len(keys)))
	return map[string]*string{r.ann: p("secret")}, nil
}

func (r *resolvers) Mood(_ contextType, _ db.GLDbContext, keys []string) (map[string]*db.Mood, error) {
	r.calls = append(r.calls, fmt.Sprintf("mood %v", keys))
	return map[string]*db.Mood{"a": p(db.MoodGood)}, nil
}

func (r *resolvers) Rank(_ contextType, _ db.GLDbContext, keys []db.Region) (map[db.Region]int, error) {
	r.calls = append(r.calls, fmt.Sprintf("rank %v", keys))
	ranks := map[db.Region]int{}
	for _, region := range keys {
		ranks[region] = 2
		if region == db.RegionNorth {
			ranks[region] = 1
		}
	}
	return ranks, nil
}

func (r *resolvers) User(c contextType, dbctx db.GLDbContext, keys []string) (map[string]*db.UserRow, error) {
	r.calls = append(r.calls, fmt.Sprintf("user %d", len(keys)))
	rows, err := dbctx.Rows.FindUsers(c, &db.UserFilter{IdFilter: &db.GlidFilter{In: keys}}, nil)
	if err != nil {
		return nil, err
	}
	found := map[string]*db.UserRow{}
	for _, row := range rows {
		found[row.Id] = p(row)
	}
	return found, nil
}

type resolvedFixture struct {
	client        *db.GraphLinkDataClient
	database      *mongo.Database
	resolvers     *resolvers
	ann, bob, joe string
}

func resolvedClient(t *testing.T) *resolvedFixture {
	database := connect(t, "graphlink_go_resolved")
	r := &resolvers{t: t}
	client := db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database), r, r)
	create := func(name string, region db.Region, nickname *string) string {
		return must[string](t)(client.Mutations.CreateUser(ctx, db.UserInput{Name: name, Region: region, Nickname: nickname}))
	}
	f := &resolvedFixture{client: client, database: database, resolvers: r}
	f.ann = create("ann", db.RegionNorth, p("a"))
	f.bob = create("bob", db.RegionNorth, nil)
	f.joe = create("joe", db.RegionSouth, p("a"))
	r.ann = f.ann
	for _, order := range []struct {
		user   string
		amount int
	}{{f.ann, 10}, {f.ann, 20}, {f.joe, 5}} {
		_, err := database.Collection("orders").InsertOne(ctx, bson.M{"userId": order.user, "amount": order.amount,
			"createdAt": bson.NewDateTimeFromTime(time.Now())})
		if err != nil {
			t.Fatal(err)
		}
	}
	r.calls = nil
	return f
}

func TestResolvedFieldsResolvesOnlyWhatIsSelectedInOneCall(t *testing.T) {
	f := resolvedClient(t)
	found := must[[]db.User_IdNameOrders](t)(f.client.Queries.UserOrders(ctx, nil, nil))
	equalSlices(t, []string{"orders 3 [userId amount]", "user 2"}, f.resolvers.calls)
	for _, user := range found {
		switch user.Id {
		case f.ann:
			equal(t, 2, len(user.Orders))
			equal(t, "ann", user.Orders[0].User.Name)
		case f.bob:
			if user.Orders == nil || len(user.Orders) != 0 {
				t.Fatalf("expected an empty list, got %v", user.Orders)
			}
		}
	}
}

func TestResolvedFieldsCallsNothingWhenNothingResolvedIsSelected(t *testing.T) {
	f := resolvedClient(t)
	equal(t, 3, len(must[[]db.User_Name](t)(f.client.Queries.UserNames(ctx, nil))))
	equal(t, 0, len(f.resolvers.calls))
}

func TestResolvedFieldsCallsOncePerKeyWithoutBatching(t *testing.T) {
	f := resolvedClient(t)
	for _, user := range must[[]db.User_IdNameRegion_90d7mr](t)(f.client.Queries.UserStats(ctx, nil, nil)) {
		if user.Name == "ann" {
			equal(t, 3, user.Stats.Visits)
		}
	}
	equalSlices(t, []string{"stats NORTH [visits]", "stats NORTH [visits]", "stats SOUTH [visits]"}, f.resolvers.calls)
}

func TestResolvedFieldsFailsWhenANonNullFieldHasNoValue(t *testing.T) {
	f := resolvedClient(t)
	f.resolvers.withoutStats = true
	_, err := f.client.Queries.UserStats(ctx, nil, nil)
	var resolveError *db.GLResolveError
	if !errors.As(err, &resolveError) {
		t.Fatalf("expected a GLResolveError, got %v", err)
	}
}

func TestResolvedFieldsSharesKeysAndSkipsNullOnes(t *testing.T) {
	f := resolvedClient(t)
	found := must[[]db.User_IdMoodNickname_16dx8th](t)(f.client.Queries.UserMoods(ctx, nil, nil))
	equalSlices(t, []string{"password 3", "mood [a]", "rank [NORTH SOUTH]"}, f.resolvers.calls)
	for _, user := range found {
		equal(t, user.Id == f.ann, user.Password != nil && *user.Password == "secret")
		equal(t, user.Id == f.bob, user.Mood == nil)
		rank := 1
		if user.Id == f.joe {
			rank = 2
		}
		equal(t, rank, user.Rank)
	}
}

func TestResolvedFieldsDoesNotAskForNoDocuments(t *testing.T) {
	f := resolvedClient(t)
	equal(t, 0, len(must[[]db.User_IdNameOrders](t)(f.client.Queries.UserOrders(ctx, &db.UserFilter{Name: p("nobody")}, nil))))
	if must[*db.User](t)(f.client.Queries.FindUser(ctx, db.UserFilter{Name: p("nobody")}, nil)) != nil {
		t.Fatal("expected nil")
	}
	equal(t, 0, len(f.resolvers.calls))
}

func TestResolvedFieldsResolvesAWholeEntityAndTheDocumentOfAWrite(t *testing.T) {
	f := resolvedClient(t)
	user := must[*db.User](t)(f.client.Queries.FindUser(ctx, db.UserFilter{Name: p("ann")}, nil))
	equal(t, "secret", *user.Password)
	equal(t, 2, len(user.Orders))
	f.resolvers.calls = nil
	renamed := must[*db.User](t)(f.client.Mutations.RenameUser(ctx, db.UserFilter{Id: p(f.ann)}, db.UserPatch{Name: p("anna")}, nil))
	equal(t, "anna", renamed.Name)
	if len(f.resolvers.calls) == 0 {
		t.Fatal("expected resolver calls")
	}
}

func TestResolvedFieldsNeverStoresAResolvedField(t *testing.T) {
	f := resolvedClient(t)
	user := must[*db.User](t)(f.client.Queries.FindUser(ctx, db.UserFilter{Id: p(f.ann)}, nil))
	stored := must[db.JsonObject](t)(user.ToStore())
	for _, key := range stored.Keys() {
		if key == "password" || key == "orders" {
			t.Fatalf("%s was stored", key)
		}
	}
	id, _ := bson.ObjectIDFromHex(f.ann)
	var document bson.M
	if err := f.database.Collection("users").FindOne(ctx, bson.M{"_id": id}).Decode(&document); err != nil {
		t.Fatal(err)
	}
	equal(t, "ann", document["user_name"].(string))
}

func TestResolvedFieldsNeedsEveryResolver(t *testing.T) {
	database := connect(t, "graphlink_go_resolved")
	r := &resolvers{t: t}
	defer func() {
		message, _ := recover().(string)
		if !strings.Contains(message, "userResolvers is missing") {
			t.Fatalf("expected a panic naming userResolvers, got %q", message)
		}
	}()
	db.NewGraphLinkDataClient(db.NewGLMongoAdapter(database), nil, r)
	t.Fatal("expected a panic")
}

func TestResolvedFieldsResolvesACompositeKeyWhoseFieldsAreNamedLikeGeneratedLocals(t *testing.T) {
	f := resolvedClient(t)
	if _, err := f.database.Collection("users").UpdateMany(ctx, bson.M{},
		bson.M{"$set": bson.M{"document": "d", "found": "f", "err": "e"}}); err != nil {
		t.Fatal(err)
	}
	for _, user := range must[[]db.User_DocumentErrFound_1nbg8zq](t)(f.client.Queries.UserLabels(ctx, nil)) {
		equal(t, "d-f-e", *user.Label)
	}
}
