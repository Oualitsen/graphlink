package tests

import (
	"errors"
	"math/big"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	complexdb "graphlink.dev/storetests/clients/complex"
	nativedb "graphlink.dev/storetests/clients/nativew"
	db "graphlink.dev/storetests/clients/users"
)

func kindOf(t *testing.T, err error) db.GLDbErrorKind {
	t.Helper()
	var failure *db.GLDbError
	if !errors.As(err, &failure) {
		t.Fatalf("expected a *GLDbError, got %T: %v", err, err)
	}
	return failure.Kind
}

func TestErrorsADuplicateKeyIsDuplicateKeyWithTheDriverErrorAsCause(t *testing.T) {
	database := connect(t, "graphlink_go_errors")
	counters := complexdb.NewGraphLinkDataClient(complexdb.NewGLMongoAdapter(database))
	must[int](t)(counters.Mutations.CreateCounter(ctx, complexdb.CounterInput{Id: 1, Hits: 1}))
	_, err := counters.Mutations.CreateCounter(ctx, complexdb.CounterInput{Id: 1, Hits: 2})
	var failure *complexdb.GLDbError
	if !errors.As(err, &failure) || failure.Kind != complexdb.GLDbDuplicateKey {
		t.Fatalf("expected DUPLICATE_KEY, got %v", err)
	}
	if !mongo.IsDuplicateKeyError(errors.Unwrap(failure)) {
		t.Fatalf("the cause is not the driver error: %v", failure.Cause)
	}
}

func TestErrorsARefusedArgumentIsInvalidArgument(t *testing.T) {
	users, _ := usersClient(t, "graphlink_go_errors")
	_, err := users.Mutations.BanUsers(ctx, db.UserFilter{}, db.UserPatch{Name: p("x")})
	equal(t, db.GLDbInvalidArgument, kindOf(t, err))
	_, err = db.GLStoreOid("not an id")
	equal(t, db.GLDbInvalidArgument, kindOf(t, err))
}

func TestErrorsAnUndecodableStoredDocumentIsDecode(t *testing.T) {
	users, database := usersClient(t, "graphlink_go_errors")
	must[any](t)(database.Collection("users").InsertOne(ctx, bson.M{"user_name": "x", "tags": bson.A{}, "createdAt": "2026-01-01T00:00:00Z"}))
	_, err := users.Queries.FindUsers(ctx, nil, nil)
	equal(t, db.GLDbDecode, kindOf(t, err))
	_, err = db.GLStoreReadOid("not a tag")
	equal(t, db.GLDbDecode, kindOf(t, err))
}

func TestErrorsAFailureOfTheDatabaseIsDatabaseWithTheDriverErrorAsCause(t *testing.T) {
	client, err := mongo.Connect(options.Client().ApplyURI("mongodb://127.0.0.1:1").SetServerSelectionTimeout(200 * time.Millisecond))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = client.Disconnect(ctx) })
	users := db.NewGraphLinkDataClient(db.NewGLMongoAdapter(client.Database("x")))
	_, err = users.Queries.FindUsers(ctx, nil, nil)
	equal(t, db.GLDbDatabase, kindOf(t, err))
	if errors.Unwrap(err) == nil {
		t.Fatal("the driver error is lost")
	}
}

func TestErrorsEveryRefusalIsAGLDbException(t *testing.T) {
	natives := nativedb.NewGraphLinkDataClient(nativedb.NewGLMongoAdapter(connect(t, "graphlink_go_errors")))
	_, err := natives.Mutations.PurgeBefore(ctx, nil)
	var emptyFilter *nativedb.GLDbError
	if !errors.As(err, &emptyFilter) || emptyFilter.Kind != nativedb.GLDbInvalidArgument {
		t.Fatalf("expected INVALID_ARGUMENT, got %v", err)
	}

	e := editsClient(t)
	_, err = e.client.Mutations.UpdateOrders(ctx, complexdb.OrderFilter{Id: p(e.id)}, editing(complexdb.LineFilter{Sku: p("A1")}, complexdb.LinePatch{}))
	var emptyPatch *complexdb.GLDbError
	if !errors.As(err, &emptyPatch) || emptyPatch.Kind != complexdb.GLDbInvalidArgument {
		t.Fatalf("expected INVALID_ARGUMENT, got %v", err)
	}

	users, database := usersClient(t, "graphlink_go_errors")
	must[any](t)(database.Collection("users").InsertMany(ctx, []any{bson.M{}, bson.M{}}))
	_, err = users.Queries.FindUser(ctx, db.UserFilter{}, nil)
	equal(t, db.GLDbDecode, kindOf(t, err))
}

func TestErrorsALongBeyond64BitsIsRefused(t *testing.T) {
	beyond := new(big.Int).Lsh(big.NewInt(1), 63)
	_, err := db.GLStoreWide(beyond)
	equal(t, db.GLDbInvalidArgument, kindOf(t, err))
	_, err = db.GLStoreWide(new(big.Int).Sub(new(big.Int).Neg(beyond), big.NewInt(1)))
	equal(t, db.GLDbInvalidArgument, kindOf(t, err))
}

func TestErrorsAFailedNativeWriteIsDatabase(t *testing.T) {
	database := connect(t, "graphlink_go_errors")
	counters := complexdb.NewGraphLinkDataClient(complexdb.NewGLMongoAdapter(database))
	must[any](t)(database.Collection("counters").InsertOne(ctx, bson.M{"_id": 1, "hits": "many"}))
	_, err := counters.Mutations.IncCounterHitsLiteral(ctx, 1)
	var failure *complexdb.GLDbError
	if !errors.As(err, &failure) || failure.Kind != complexdb.GLDbDatabase {
		t.Fatalf("expected DATABASE, got %v", err)
	}
	if errors.Unwrap(err) == nil {
		t.Fatal("the driver error is lost")
	}
}
