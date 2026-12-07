package tests

import (
	"errors"
	"fmt"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	db "graphlink.dev/storetests/clients/resolved"
)

// resolvers reads the orders through the client the context carries.
type resolvers struct {
	t            *testing.T
	calls        []string
	ann          string
	withoutStats bool
}

func (r *resolvers) Orders_TotalUserUserId(c contextType, dbctx db.GLDbContext, keys []string) (map[string][]db.Order_TotalUserUserId, error) {
	r.calls = append(r.calls, fmt.Sprintf("orders %d %v", len(keys), dbctx.Selection.StorePaths()))
	found := map[string][]db.Order_TotalUserUserId{}
	for _, key := range keys {
		orders, err := dbctx.Client.Queries.PlainOrders(c, &db.OrderFilter{UserId: p(key)}, nil)
		if err != nil {
			return nil, err
		}
		for _, order := range orders {
			found[key] = append(found[key], db.Order_TotalUserUserId{UserId: key, Total: order.Total,
				User: &db.User_Name{Name: fmt.Sprintf("owner of %d", order.Total)}})
		}
	}
	return found, nil
}

func (r *resolvers) Stats_Visits(_ contextType, dbctx db.GLDbContext, key db.UserStatsKey) (db.Stats_Visits, bool, error) {
	r.calls = append(r.calls, fmt.Sprintf("stats %s %v", key.Region, dbctx.Selection.Paths()))
	if r.withoutStats {
		return db.Stats_Visits{}, false, nil
	}
	visits := 0
	if key.Id == r.ann {
		visits = 3
	}
	return db.Stats_Visits{Visits: visits}, true, nil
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

func (r *resolvers) Orders(contextType, db.GLDbContext, []string) (map[string][]db.Order, error) {
	r.calls = append(r.calls, "all orders")
	return map[string][]db.Order{}, nil
}

func (r *resolvers) Stats(contextType, db.GLDbContext, db.UserStatsKey) (db.Stats, bool, error) {
	r.calls = append(r.calls, "all stats")
	return db.Stats{Visits: 1}, true, nil
}

func (r *resolvers) User(_ contextType, _ db.GLDbContext, keys []string) (map[string]*db.User, error) {
	r.calls = append(r.calls, fmt.Sprintf("user %d", len(keys)))
	return map[string]*db.User{}, nil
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

func TestResolvedOnlyWhatIsSelectedInOneCall(t *testing.T) {
	f := resolvedClient(t)
	found := must[[]db.User_IdNameOrders](t)(f.client.Queries.UserOrders(ctx, nil, nil))
	equalSlices(t, []string{"orders 3 [userId amount]"}, f.resolvers.calls)
	for _, user := range found {
		switch user.Id {
		case f.ann:
			equal(t, 2, len(user.Orders))
			equal(t, "owner of 10", user.Orders[0].User.Name)
		case f.bob:
			if user.Orders == nil || len(user.Orders) != 0 {
				t.Fatalf("expected an empty list, got %v", user.Orders)
			}
		}
	}
}

func TestResolvedNothingWhenNothingResolvedIsSelected(t *testing.T) {
	f := resolvedClient(t)
	equal(t, 3, len(must[[]db.User_Name](t)(f.client.Queries.UserNames(ctx, nil))))
	equal(t, 0, len(f.resolvers.calls))
}

func TestResolvedOncePerKeyWithoutBatching(t *testing.T) {
	f := resolvedClient(t)
	for _, user := range must[[]db.User_IdNameRegion_90d7mr](t)(f.client.Queries.UserStats(ctx, nil, nil)) {
		if user.Name == "ann" {
			equal(t, 3, user.Stats.Visits)
		}
	}
	equalSlices(t, []string{"stats NORTH [visits]", "stats NORTH [visits]", "stats SOUTH [visits]"}, f.resolvers.calls)
}

func TestResolvedFailsWhenANonNullFieldHasNoValue(t *testing.T) {
	f := resolvedClient(t)
	f.resolvers.withoutStats = true
	_, err := f.client.Queries.UserStats(ctx, nil, nil)
	var resolveError *db.GLResolveError
	if !errors.As(err, &resolveError) {
		t.Fatalf("expected a GLResolveError, got %v", err)
	}
}

func TestResolvedSharesKeysAndSkipsNullOnes(t *testing.T) {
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

func TestResolvedDoesNotAskForNoDocuments(t *testing.T) {
	f := resolvedClient(t)
	equal(t, 0, len(must[[]db.User_IdNameOrders](t)(f.client.Queries.UserOrders(ctx, &db.UserFilter{Name: p("nobody")}, nil))))
	if must[*db.User](t)(f.client.Queries.FindUser(ctx, db.UserFilter{Name: p("nobody")}, nil)) != nil {
		t.Fatal("expected nil")
	}
	equal(t, 0, len(f.resolvers.calls))
}

func TestResolvedAWholeEntityAndTheDocumentOfAWrite(t *testing.T) {
	f := resolvedClient(t)
	user := must[*db.User](t)(f.client.Queries.FindUser(ctx, db.UserFilter{Name: p("ann")}, nil))
	equal(t, "secret", *user.Password)
	equal(t, 0, len(user.Orders))
	f.resolvers.calls = nil
	renamed := must[*db.User](t)(f.client.Mutations.RenameUser(ctx, db.UserFilter{Id: p(f.ann)}, db.UserPatch{Name: p("anna")}, nil))
	equal(t, "anna", renamed.Name)
	if len(f.resolvers.calls) == 0 {
		t.Fatal("expected resolver calls")
	}
}

func TestResolvedIsNeverStored(t *testing.T) {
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
