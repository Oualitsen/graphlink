package tests

import (
	"errors"
	"strings"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	db "graphlink.dev/storetests/clients/engine"
)

type engineRecording struct {
	adapter  db.GLDbAdapter
	commands []string
}

func (r *engineRecording) Execute(c contextType, command map[string]any) (map[string]any, error) {
	name, ok := command["find"].(string)
	if !ok {
		name, _ = command["findOneAndUpdate"].(string)
	}
	r.commands = append(r.commands, name)
	return r.adapter.Execute(c, command)
}

type engineResolvers struct {
	calls         int
	throughClient bool
}

func (r *engineResolvers) Items(c contextType, dbctx db.GLDbContext, keys []string) (map[string][]db.ItemRow, error) {
	r.calls++
	filter := &db.ItemFilter{OrderIdFilter: &db.GlidFilter{In: keys}}
	if r.throughClient {
		if _, err := dbctx.Client.Queries.FindItems(c, filter, nil); err != nil {
			return nil, err
		}
	}
	rows, err := dbctx.Rows.FindItems(c, filter, nil)
	found := map[string][]db.ItemRow{}
	for _, row := range rows {
		found[row.OrderId] = append(found[row.OrderId], row)
	}
	return found, err
}

func (r *engineResolvers) Order(c contextType, dbctx db.GLDbContext, keys []string) (map[string]*db.OrderRow, error) {
	filter := &db.OrderFilter{IdFilter: &db.GlidFilter{In: keys}}
	if r.throughClient {
		if _, err := dbctx.Client.Queries.FindOrders(c, filter, nil); err != nil {
			return nil, err
		}
	}
	rows, err := dbctx.Rows.FindOrders(c, filter, nil)
	found := map[string]*db.OrderRow{}
	for _, row := range rows {
		found[row.Id] = p(row)
	}
	return found, err
}

// Reports reads through the client on purpose: the recursion ends with the hierarchy.
func (r *engineResolvers) Reports(c contextType, dbctx db.GLDbContext, keys []string) (map[string][]db.EmployeeRow, error) {
	employees, err := dbctx.Client.Queries.FindEmployees(c, &db.EmployeeFilter{ManagerIdFilter: &db.GlidFilter{In: keys}}, nil)
	found := map[string][]db.EmployeeRow{}
	for _, e := range employees {
		found[*e.ManagerId] = append(found[*e.ManagerId], db.EmployeeRow{Id: e.Id, Name: e.Name, ManagerId: e.ManagerId})
	}
	return found, err
}

type engineFixture struct {
	t         *testing.T
	client    *db.GraphLinkDataClient
	database  *mongo.Database
	recording *engineRecording
	resolvers *engineResolvers
	ann       string
}

func (f *engineFixture) insert(collection string, document bson.M) string {
	result, err := f.database.Collection(collection).InsertOne(ctx, document)
	if err != nil {
		f.t.Fatal(err)
	}
	return result.InsertedID.(bson.ObjectID).Hex()
}

func engineClient(t *testing.T) *engineFixture {
	database := connect(t, "graphlink_go_engine")
	r := &engineResolvers{}
	recording := &engineRecording{adapter: db.NewGLMongoAdapter(database)}
	f := &engineFixture{t: t, database: database, recording: recording, resolvers: r,
		client: db.NewGraphLinkDataClient(recording, r, r, r)}
	f.ann = f.insert("users", bson.M{"user_name": "ann"})
	f.insert("users", bson.M{"user_name": "bob"})
	for _, entry := range []struct {
		total int
		sku   string
	}{{10, "apple"}, {20, "pear"}} {
		order := f.insert("orders", bson.M{"user_id": f.ann, "total": entry.total})
		f.insert("items", bson.M{"orderId": order, "sku": entry.sku})
	}
	f.insert("profiles", bson.M{"userId": f.ann, "bio": "hi"})
	return f
}

func TestResolutionEngineRunsOneReadPerFieldAndLevel(t *testing.T) {
	f := engineClient(t)
	users, err := f.client.Queries.UserOrders(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	equalSlices(t, []string{"users", "orders", "items"}, f.recording.commands)
	equal(t, 1, f.resolvers.calls)
	equal(t, "apple", users[0].Orders[0].Items[0].Sku)
	equal(t, 0, len(users[1].Orders))
}

func TestResolutionEngineGoesAsDeepAsTheOperationSelects(t *testing.T) {
	f := engineClient(t)
	users, err := f.client.Queries.UserDeep(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	equalSlices(t, []string{"users", "orders", "users", "orders"}, f.recording.commands)
	equal(t, 2, len(users[0].Orders[0].User.Orders))
}

func TestResolutionEngineDoesNotResolveWhatIsNotSelected(t *testing.T) {
	f := engineClient(t)
	orders, err := f.client.Queries.OrderTotals(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	equal(t, 2, len(orders))
	equalSlices(t, []string{"orders"}, f.recording.commands)
}

func TestResolutionEngineSendsNoReadForNoDocuments(t *testing.T) {
	f := engineClient(t)
	users, err := f.client.Queries.FindUsers(ctx, &db.UserFilter{Name: p("nobody")}, nil)
	if err != nil {
		t.Fatal(err)
	}
	equal(t, 0, len(users))
	equalSlices(t, []string{"users"}, f.recording.commands)
}

func TestResolutionEngineFailsOnASecondValueForASingleField(t *testing.T) {
	f := engineClient(t)
	users, err := f.client.Queries.UserProfiles(ctx, nil)
	if err != nil {
		t.Fatal(err)
	}
	equal(t, "hi", *users[0].Profile.Bio)
	equal(t, true, users[1].Profile == nil)
	f.insert("profiles", bson.M{"userId": f.ann, "bio": "again"})
	_, err = f.client.Queries.UserProfiles(ctx, nil)
	if err == nil || !strings.Contains(err.Error(), "User.profile has more than one value for "+f.ann) {
		t.Fatalf("unexpected error %v", err)
	}
}

func TestResolutionEngineResolvesTheDocumentOfAWrite(t *testing.T) {
	f := engineClient(t)
	renamed, err := f.client.Mutations.RenameUser(ctx, db.UserFilter{Id: p(f.ann)}, db.UserPatch{Name: p("anna")}, nil)
	if err != nil {
		t.Fatal(err)
	}
	equal(t, 2, len(renamed.Orders))
}

func TestResolutionEngineReadsRowsWithoutResolving(t *testing.T) {
	f := engineClient(t)
	rows, err := f.client.Rows.FindOrders(ctx, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	equal(t, 2, len(rows))
	equalSlices(t, []string{"orders"}, f.recording.commands)
	equal(t, 0, f.resolvers.calls)
}

func TestResolutionEngineFailsOnAResolverThatLoopsThroughTheClient(t *testing.T) {
	f := engineClient(t)
	orders, err := f.client.Queries.FindOrders(ctx, nil, nil)
	if err != nil {
		t.Fatal(err)
	}
	equal(t, "ann", orders[0].User.Name)
	f.resolvers.throughClient = true
	_, err = f.client.Queries.FindItems(ctx, nil, nil)
	var resolveError *db.GLResolveError
	if !errors.As(err, &resolveError) || !strings.Contains(err.Error(), "resolves back into itself") ||
		!strings.Contains(err.Error(), "Read with context.rows") {
		t.Fatalf("unexpected error %v", err)
	}
}

func TestResolutionEngineLetsARecursionThatEndsGoThrough(t *testing.T) {
	f := engineClient(t)
	boss := f.insert("employees", bson.M{"name": "boss"})
	lead := f.insert("employees", bson.M{"name": "lead", "managerId": boss})
	f.insert("employees", bson.M{"name": "dev", "managerId": lead})
	found, err := f.client.Queries.FindEmployees(ctx, &db.EmployeeFilter{Name: p("boss")}, nil)
	if err != nil {
		t.Fatal(err)
	}
	equal(t, "lead", found[0].Reports[0].Name)
}

func TestResolutionEngineAStoredKeyOfTheWrongTypeIsDecode(t *testing.T) {
	f := engineClient(t)
	oid, _ := bson.ObjectIDFromHex(f.ann)
	for _, stored := range []any{oid, 5, bson.M{"a": 1}, bson.A{1}} {
		if _, err := f.database.Collection("orders").DeleteMany(ctx, bson.M{}); err != nil {
			t.Fatal(err)
		}
		f.insert("orders", bson.M{"user_id": stored, "total": 1})
		_, err := f.client.Queries.OrderUsers(ctx, nil)
		var failure *db.GLDbError
		if !errors.As(err, &failure) {
			t.Fatalf("expected a *GLDbError for %v, got %T: %v", stored, err, err)
		}
		equal(t, db.GLDbDecode, failure.Kind)
		if !strings.Contains(failure.Message, "user_id") {
			t.Fatalf("the message does not name user_id: %s", failure.Message)
		}
	}
}
