package tests

import (
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"

	complexdb "graphlink.dev/storetests/clients/complex"
	db "graphlink.dev/storetests/clients/users"
)

// Edge cases of reads and writes that the feature tests do not reach.

func hardeningClient(t *testing.T) (*db.GraphLinkDataClient, *mongo.Database) {
	return usersClient(t, "graphlink_go_hardening")
}

func hRaw(name any) bson.M {
	return bson.M{"user_name": name, "status": "ACTIVE", "tags": bson.A{}, "createdAt": bson.NewDateTimeFromTime(time.Unix(0, 0))}
}

func hInsert(t *testing.T, database *mongo.Database, documents ...bson.M) {
	t.Helper()
	items := make([]any, len(documents))
	for i, document := range documents {
		items[i] = document
	}
	if _, err := database.Collection("users").InsertMany(ctx, items); err != nil {
		t.Fatal(err)
	}
}

func hWith(document bson.M, key string, value any) bson.M {
	document[key] = value
	return document
}

func hUser(createdAt string) db.UserInput {
	return db.UserInput{Name: p("zed"), Status: db.UserStatusTrial, Tags: []string{}, CreatedAt: createdAt}
}

// hRefused fails unless err comes from the generated code rather than from the server.
func hRefused(t *testing.T, err error) error {
	t.Helper()
	if err == nil {
		t.Fatal("expected a refusal")
	}
	var server mongo.ServerError
	var failure *db.GLDbError
	if errors.As(err, &server) || (errors.As(err, &failure) && (failure.Kind == db.GLDbDatabase || failure.Kind == db.GLDbDuplicateKey)) {
		t.Fatalf("refused by the server, not by the client: %v", err)
	}
	return err
}

func TestHardeningALimitOfZeroReturnsNoRow(t *testing.T) {
	client, _ := hardeningClient(t)
	equal(t, 0, len(must[[]db.User](t)(client.Queries.FindUsers(ctx, nil, db.NewGLFindUsersOptions().Limit(0)))))
}

func TestHardeningANegativeLimitOrSkipIsRefusedBeforeTheDatabase(t *testing.T) {
	client, _ := hardeningClient(t)
	_, err := client.Queries.FindUsers(ctx, nil, db.NewGLFindUsersOptions().Limit(-1))
	hRefused(t, err)
	_, err = client.Queries.FindUsers(ctx, nil, db.NewGLFindUsersOptions().Skip(-1))
	hRefused(t, err)
}

func TestHardeningPagesSortedOnEqualValuesCoverEveryDocumentOnce(t *testing.T) {
	client, database := hardeningClient(t)
	if err := database.Drop(ctx); err != nil {
		t.Fatal(err)
	}
	for i := 0; i < 50; i++ {
		hInsert(t, database, hRaw(fmt.Sprintf("u%d", i)))
	}
	seen := map[string]bool{}
	for page := 0; page < 10; page++ {
		options := db.NewGLFindUsersOptions().Sort(db.GlUserSortFieldStatus, db.GlSortDirectionAsc).Skip(page * 5).Limit(5)
		for _, user := range must[[]db.User](t)(client.Queries.FindUsers(ctx, nil, options)) {
			seen[*user.Name] = true
		}
	}
	equal(t, 50, len(seen))
}

func TestHardeningSortsBySeveralFieldsInCallOrder(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hWith(hRaw("bob"), "age", 99.0))
	options := db.NewGLFindUsersOptions().Sort(db.GlUserSortFieldName, db.GlSortDirectionAsc).Sort(db.GlUserSortFieldAge, db.GlSortDirectionDesc)
	found := must[[]db.User](t)(client.Queries.FindUsers(ctx, &db.UserFilter{Name: p("bob")}, options))
	equal(t, 2, len(found))
	equal(t, 99.0, *found[0].Age)
	equal(t, 25.0, *found[1].Age)
}

func TestHardeningAnEmptyEmbeddedFilterIsNoCondition(t *testing.T) {
	client, _ := hardeningClient(t)
	equalSlices(t, []string{"ann", "bob", "joe"}, userNames(t, client, db.UserFilter{Address: &db.AddressFilter{}}))
	_, err := client.Mutations.DeleteUsers(ctx, db.UserFilter{Address: &db.AddressFilter{}})
	hRefused(t, err)
}

func TestHardeningAnEmptyOperatorFilterIsNoCondition(t *testing.T) {
	client, _ := hardeningClient(t)
	equalSlices(t, []string{"ann", "bob", "joe"}, userNames(t, client, db.UserFilter{NameFilter: &db.GlStringFilter{}}))
	_, err := client.Mutations.DeleteUsers(ctx, db.UserFilter{NameFilter: &db.GlStringFilter{}})
	hRefused(t, err)
}

func TestHardeningAnEmptyStringIsAValueNotAMissingCondition(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hRaw(""))
	equalSlices(t, []string{""}, userNames(t, client, db.UserFilter{Name: p("")}))
	equal(t, int64(1), must[db.GlDeleteResult](t)(client.Mutations.DeleteUsers(ctx, db.UserFilter{Name: p("")})).Deleted)
	equal(t, 3, count(t, client, nil))
}

func TestHardeningValuesThatLookLikeOperatorsAreCompared(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hRaw("$gt"), hRaw("a.b"))
	equalSlices(t, []string{"$gt"}, userNames(t, client, db.UserFilter{Name: p("$gt")}))
	equalSlices(t, []string{"a.b"}, userNames(t, client, db.UserFilter{NameFilter: &db.GlStringFilter{In: []string{"a.b"}}}))
	must[db.GlUpdateResult](t)(client.Mutations.BanUsers(ctx, db.UserFilter{Name: p("$gt")}, db.UserPatch{Name: p("$set")}))
	equalSlices(t, []string{"$set"}, userNames(t, client, db.UserFilter{Name: p("$set")}))
}

func TestHardeningRegexOptionsWithoutARegexAreRefusedBeforeTheDatabase(t *testing.T) {
	client, _ := hardeningClient(t)
	_, err := client.Queries.FindUsers(ctx, &db.UserFilter{NameFilter: &db.GlStringFilter{RegexOptions: p("i")}}, nil)
	hRefused(t, err)
}

func TestHardeningReadsAnExplicitNullLikeAMissingField(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hWith(hWith(hRaw("nil"), "age", nil), "address", nil))
	nil_ := findUser(t, client, db.UserFilter{Name: p("nil")})
	if nil_.Age != nil || nil_.Address != nil {
		t.Fatalf("expected no age and no address, got %v %v", nil_.Age, nil_.Address)
	}
}

func TestHardeningIsNullAlsoFindsAnExplicitNull(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hWith(hRaw("nil"), "age", nil))
	names := userNames(t, client, db.UserFilter{AgeFilter: &db.GlFloatFilter{IsNull: p(true)}})
	if !strings.Contains(strings.Join(names, ","), "nil") {
		t.Fatalf("expected nil in %v", names)
	}
}

func TestHardeningIgnoresFieldsTheSchemaDoesNotDeclare(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hWith(hWith(hRaw("old"), "legacy", bson.M{"x": 1}), "address", bson.M{"city": "Nice", "street": "x"}))
	equal(t, "Nice", *findUser(t, client, db.UserFilter{Name: p("old")}).Address.City)
}

func TestHardeningReadsAFloatStoredAsAnInteger(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hWith(hRaw("int"), "age", int32(30)), hWith(hRaw("long"), "age", int64(31)))
	equal(t, 30.0, *findUser(t, client, db.UserFilter{Name: p("int")}).Age)
	equal(t, 31.0, *findUser(t, client, db.UserFilter{Name: p("long")}).Age)
}

func TestHardeningAValueOfTheWrongTypeNamesTheField(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hRaw(int32(42)))
	_, err := client.Queries.FindUsers(ctx, nil, nil)
	if err == nil || !strings.Contains(err.Error(), "name") {
		t.Fatalf("expected an error naming the field, got %v", err)
	}
}

func TestHardeningAMissingRequiredFieldNamesTheField(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, bson.M{"user_name": "broken", "tags": bson.A{}, "createdAt": bson.NewDateTimeFromTime(time.Unix(0, 0))})
	_, err := client.Queries.FindUser(ctx, db.UserFilter{Name: p("broken")}, nil)
	if !strings.Contains(hRefused(t, err).Error(), "status") {
		t.Fatalf("expected the field in %v", err)
	}
}

func TestHardeningAnUnknownEnumValueNamesTheValue(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hWith(hRaw("enum"), "status", "DELETED"))
	_, err := client.Queries.FindUser(ctx, db.UserFilter{Name: p("enum")}, nil)
	if !strings.Contains(hRefused(t, err).Error(), "DELETED") {
		t.Fatalf("expected the value in %v", err)
	}
}

func TestHardeningWritesADateWithAnOffsetAsTheSameInstant(t *testing.T) {
	client, _ := hardeningClient(t)
	id := must[string](t)(client.Mutations.CreateUser(ctx, hUser("2026-04-01T12:00:00+02:00")))
	equal(t, "2026-04-01T10:00:00Z", findUser(t, client, db.UserFilter{Id: &id}).CreatedAt)
}

func TestHardeningKeepsTheMillisecondsOfADate(t *testing.T) {
	client, _ := hardeningClient(t)
	id := must[string](t)(client.Mutations.CreateUser(ctx, hUser("2026-04-01T10:00:00.123Z")))
	equal(t, "2026-04-01T10:00:00.123Z", findUser(t, client, db.UserFilter{Id: &id}).CreatedAt)
}

func TestHardeningADateBelowTheMillisecondIsRefusedNotTruncated(t *testing.T) {
	client, _ := hardeningClient(t)
	_, err := client.Mutations.CreateUser(ctx, hUser("2026-04-01T10:00:00.123456Z"))
	hRefused(t, err)
}

func TestHardeningADateWithoutAnOffsetIsRefused(t *testing.T) {
	client, _ := hardeningClient(t)
	_, err := client.Mutations.CreateUser(ctx, hUser("2026-04-01T10:00:00"))
	hRefused(t, err)
	equal(t, 3, count(t, client, nil))
}

func TestHardeningATextThatIsNoDateIsRefused(t *testing.T) {
	client, _ := hardeningClient(t)
	_, err := client.Mutations.CreateUser(ctx, hUser("yesterday"))
	hRefused(t, err)
	equal(t, 3, count(t, client, nil))
}

func TestHardeningReadsADateBefore1970(t *testing.T) {
	client, database := hardeningClient(t)
	hInsert(t, database, hWith(hRaw("old"), "createdAt", bson.NewDateTimeFromTime(time.Date(1969, 7, 20, 20, 17, 0, 0, time.UTC))))
	equal(t, "1969-07-20T20:17:00Z", findUser(t, client, db.UserFilter{Name: p("old")}).CreatedAt)
}

func TestHardeningAMalformedIdIsRefused(t *testing.T) {
	client, _ := hardeningClient(t)
	_, err := client.Queries.FindUser(ctx, db.UserFilter{Id: p("not-an-id")}, nil)
	hRefused(t, err)
}

func TestHardeningUpsertsWithTheIdOfTheFilter(t *testing.T) {
	client, _ := hardeningClient(t)
	id := bson.NewObjectID().Hex()
	result := must[db.GlUpsertResult](t)(client.Mutations.SaveUser(ctx, db.UserFilter{Id: &id}, db.UserPatch{
		Name: p("zed"), Status: p(db.UserStatusTrial),
		CreatedAtUpdate: &db.GlDateTimeRequiredUpdate{SetOnInsert: p("2026-04-01T10:00:00Z")},
		TagsUpdate:      &db.GlStringListRequiredUpdate{SetOnInsert: []string{"new"}}}))
	if result.UpsertedId == nil || *result.UpsertedId != id {
		t.Fatalf("expected %s, got %v", id, result.UpsertedId)
	}
	equal(t, "zed", *findUser(t, client, db.UserFilter{Id: &id}).Name)
}

func TestHardeningAnUpsertThatInsertsADocumentItCannotReadBackIsRefused(t *testing.T) {
	client, _ := hardeningClient(t)
	_, err := client.Mutations.SaveUser(ctx, db.UserFilter{Name: p("zed")}, db.UserPatch{Name: p("zed")})
	hRefused(t, err)
	equal(t, 3, count(t, client, nil))
}

func TestHardeningAFailedBatchReportsTheIdsItWrote(t *testing.T) {
	_, database := hardeningClient(t)
	complex := complexdb.NewGraphLinkDataClient(complexdb.NewGLMongoAdapter(database))
	cup := complexdb.ProductInput{Sku: "cup", Title: "Cup", Price: "1.00", Stock: 1}
	pen := complexdb.ProductInput{Sku: "pen", Title: "Pen", Price: "1.00", Stock: 1}
	_, err := complex.Mutations.CreateProducts(ctx, []complexdb.ProductInput{pen, cup, cup})
	var failed *complexdb.GLDbError
	if !errors.As(err, &failed) {
		t.Fatalf("expected a GLDbError, got %v", err)
	}
	if len(failed.Written) != 2 || failed.Written[0] != "pen" || failed.Written[1] != "cup" {
		t.Fatalf("expected the ids pen and cup, got %v", failed.Written)
	}
	equal(t, 2, len(must[[]complexdb.Product](t)(complex.Queries.FindProducts(ctx, nil, nil))))
}

func TestHardeningPopReturnsNullWhenNothingMatches(t *testing.T) {
	client, _ := hardeningClient(t)
	if must[*db.User](t)(client.Mutations.PopUser(ctx, db.UserFilter{Name: p("nobody")}, nil)) != nil {
		t.Fatal("expected nil")
	}
	equal(t, 3, count(t, client, nil))
}

func TestHardeningRenamingToTheSameValueStillReturnsTheDocument(t *testing.T) {
	client, _ := hardeningClient(t)
	bob := "65f100000000000000000001"
	renamed := must[*db.User](t)(client.Mutations.RenameUser(ctx, db.UserFilter{Id: &bob}, db.UserPatch{Name: p("bob")}, nil))
	if renamed == nil || *renamed.Name != "bob" {
		t.Fatalf("expected bob, got %v", renamed)
	}
}

func hSeedNames(t *testing.T, database *mongo.Database) {
	t.Helper()
	if _, err := database.Collection("users").DeleteMany(ctx, bson.M{}); err != nil {
		t.Fatal(err)
	}
	missing := hRaw("x")
	delete(missing, "user_name")
	hInsert(t, database, hRaw("bob"), hRaw("ann"), hRaw(nil), missing)
}

func TestHardeningIsNullCombinesWithNe(t *testing.T) {
	client, database := hardeningClient(t)
	hSeedNames(t, database)
	equalSlices(t, []string{"ann"}, userNames(t, client, db.UserFilter{NameFilter: &db.GlStringFilter{Ne: p("bob"), IsNull: p(false)}}))
}

func TestHardeningIsNullCombinesWithEq(t *testing.T) {
	client, database := hardeningClient(t)
	hSeedNames(t, database)
	equalSlices(t, []string{}, userNames(t, client, db.UserFilter{NameFilter: &db.GlStringFilter{Eq: p("bob"), IsNull: p(true)}}))
}

func TestHardeningAnUpdateWithIsNullAndNeLeavesTheExcludedDocument(t *testing.T) {
	client, database := hardeningClient(t)
	hSeedNames(t, database)
	must[db.GlUpdateResult](t)(client.Mutations.BanUsers(ctx,
		db.UserFilter{NameFilter: &db.GlStringFilter{Ne: p("bob"), IsNull: p(false)}}, db.UserPatch{Status: p(db.UserStatusBanned)}))
	equalSlices(t, []string{"ann"}, userNames(t, client, db.UserFilter{Status: p(db.UserStatusBanned)}))
}
