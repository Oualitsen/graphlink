package tests

import (
	"context"
	"encoding/json"
	"reflect"
	"testing"

	gl "graphlink.dev/includenullstests/generated"
	withnulls "graphlink.dev/includenullstests/with_nulls/generated"
)

const url = "http://127.0.0.1:9907/graphql"

type object = map[string]any

var ctx = context.Background()

var address = object{"street": "missing", "city": "null"}

func newClient(t *testing.T) *gl.GraphLinkClient {
	t.Helper()
	client, err := gl.NewGraphLinkClientWithHttp(gl.GraphLinkHttpOptions{URL: url})
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	return client
}

func newNullsClient(t *testing.T) *withnulls.GraphLinkClient {
	t.Helper()
	client, err := withnulls.NewGraphLinkClientWithHttp(withnulls.GraphLinkHttpOptions{URL: url})
	if err != nil {
		t.Fatalf("client: %v", err)
	}
	return client
}

func report(t *testing.T, text string, err error) object {
	t.Helper()
	if err != nil {
		t.Fatalf("request: %v", err)
	}
	var result object
	if err := json.Unmarshal([]byte(text), &result); err != nil {
		t.Fatalf("report %q: %v", text, err)
	}
	return result
}

func expect(t *testing.T, actual, expected any) {
	t.Helper()
	if !reflect.DeepEqual(actual, expected) {
		t.Errorf("got %#v, want %#v", actual, expected)
	}
}

func profile(t *testing.T, input gl.ProfileInput) object {
	t.Helper()
	response, err := newClient(t).Mutations.SaveProfile(ctx, input)
	return report(t, response.SaveProfile, err)
}

func contact(t *testing.T, input gl.ContactInput) object {
	t.Helper()
	response, err := newClient(t).Mutations.SaveContact(ctx, input)
	return report(t, response.SaveContact, err)
}

func TestNullIsLeftOutByDefaultAndWrittenWithTheDirective(t *testing.T) {
	expect(t, profile(t, gl.ProfileInput{}), object{
		"name": "missing", "age": "missing", "color": "missing", "tags": "missing", "address": "missing",
		"nickname": "null", "score": "null", "mood": "null", "aliases": "null", "home": "null",
	})
}

func TestDirectiveOnTheInputWritesEveryNullButTheOptedOutOne(t *testing.T) {
	expect(t, contact(t, gl.ContactInput{Reference: "r"}), object{
		"reference": "r", "email": "null", "phone": "null", "fax": "missing",
		"color": "null", "labels": "null", "address": "null",
	})
}

func TestNestedInputFollowsItsOwnDirectives(t *testing.T) {
	sent := profile(t, gl.ProfileInput{Address: &gl.AddressInput{}, Home: &gl.AddressInput{}})
	expect(t, sent["address"], address)
	expect(t, sent["home"], address)
	expect(t, contact(t, gl.ContactInput{Reference: "r", Address: &gl.AddressInput{}})["address"], address)
}

func TestValuesAreSentAsTheyAre(t *testing.T) {
	sent := profile(t, gl.ProfileInput{
		Name:     gl.Ptr("ann"),
		Age:      gl.Ptr(3),
		Color:    gl.Ptr(gl.ColorGreen),
		Tags:     []string{"a", "b"},
		Address:  &gl.AddressInput{Street: gl.Ptr("s"), City: gl.Ptr("c")},
		Nickname: gl.Ptr("an"),
		Score:    gl.Ptr(0),
		Mood:     gl.Ptr(gl.ColorRed),
		Aliases:  []string{},
	})
	expect(t, sent, object{
		"name": "ann", "age": 3.0, "color": "GREEN", "tags": []any{"a", "b"},
		"address":  object{"street": "s", "city": "c"},
		"nickname": "an", "score": 0.0, "mood": "RED", "aliases": []any{}, "home": "null",
	})
}

func TestNullInsideAListIsWritten(t *testing.T) {
	sent := contact(t, gl.ContactInput{Reference: "r", Labels: []*string{gl.Ptr("a"), nil}})
	expect(t, sent["labels"], []any{"a", nil})
}

func TestOneOfInputLeavesNullsOut(t *testing.T) {
	response, err := newClient(t).Mutations.Lookup(ctx, gl.LookupInput{Email: gl.Ptr("e")})
	expect(t, report(t, response.Lookup, err), object{"email": "e", "phone": "missing"})
}

func TestNullArgumentIsLeftOutUnlessTheSchemaArgumentCarriesTheDirective(t *testing.T) {
	response, err := newClient(t).Queries.SearchProfiles(ctx, "i")
	expect(t, report(t, response.SearchProfiles, err),
		object{"term": "missing", "limit": "null", "color": "missing", "tags": "null", "filter": "missing", "id": "i"})
}

func TestArgumentValuesAreSentAsTheyAre(t *testing.T) {
	response, err := newClient(t).Queries.SearchProfiles(ctx, "i", gl.SearchProfilesOptions{
		Term:   gl.Ptr("t"),
		Limit:  gl.Ptr(2),
		Color:  gl.Ptr(gl.ColorRed),
		Tags:   []string{"x"},
		Filter: &gl.AddressInput{Street: gl.Ptr("s")},
	})
	expect(t, report(t, response.SearchProfiles, err), object{
		"term": "t", "limit": 2.0, "color": "RED", "tags": []any{"x"},
		"filter": object{"street": "s", "city": "null"}, "id": "i",
	})
}

func TestHandWrittenOperationFollowsTheConfigOnly(t *testing.T) {
	response, err := newClient(t).Queries.SearchByHand(ctx, "i")
	sent := report(t, response.SearchProfiles, err)
	expect(t, sent["term"], "missing")
	expect(t, sent["limit"], "missing")
}

func TestCachedQueryDoesNotBringALeftOutVariableBack(t *testing.T) {
	response, err := newClient(t).Queries.CachedSearch(ctx, "i")
	expect(t, report(t, response.CachedSearch, err), object{"term": "missing", "limit": "null", "id": "i"})
}

func TestArgumentsGroupedIntoAnInputKeepTheirDirective(t *testing.T) {
	client := newClient(t)
	absent, err := client.Queries.Directory(ctx)
	expect(t, report(t, absent.Directory.Entries, err), object{"entriesFilter": "missing", "entriesPage": "missing"})
	empty, err := client.Queries.Directory(ctx, gl.DirectoryOptions{FieldArgs: &gl.DirectoryFieldArgs{}})
	expect(t, report(t, empty.Directory.Entries, err), object{"entriesFilter": "missing", "entriesPage": "null"})
}

func TestIncludeNullsWritesEveryNullableField(t *testing.T) {
	response, err := newNullsClient(t).Mutations.SaveProfile(ctx, withnulls.ProfileInput{Address: &withnulls.AddressInput{}})
	expect(t, report(t, response.SaveProfile, err), object{
		"name": "null", "age": "null", "color": "null", "tags": "null",
		"address":  object{"street": "null", "city": "null"},
		"nickname": "null", "score": "null", "mood": "null", "aliases": "null", "home": "null",
	})
}

func TestIncludeNullsStillLeavesOutAFieldWithIfFalse(t *testing.T) {
	response, err := newNullsClient(t).Mutations.SaveContact(ctx, withnulls.ContactInput{Reference: "r"})
	sent := report(t, response.SaveContact, err)
	expect(t, sent["fax"], "missing")
	expect(t, sent["email"], "null")
}

func TestIncludeNullsStillLeavesNullsOutOfAOneOfInput(t *testing.T) {
	response, err := newNullsClient(t).Mutations.Lookup(ctx, withnulls.LookupInput{Phone: withnulls.Ptr("p")})
	expect(t, report(t, response.Lookup, err), object{"email": "missing", "phone": "p"})
}

func TestIncludeNullsWritesEveryNullableArgument(t *testing.T) {
	client := newNullsClient(t)
	nulls := object{"term": "null", "limit": "null", "color": "null", "tags": "null", "filter": "null", "id": "i"}
	search, err := client.Queries.SearchProfiles(ctx, "i")
	expect(t, report(t, search.SearchProfiles, err), nulls)
	byHand, err := client.Queries.SearchByHand(ctx, "i")
	sent := report(t, byHand.SearchProfiles, err)
	expect(t, sent["term"], "null")
	expect(t, sent["limit"], "null")
	cached, err := client.Queries.CachedSearch(ctx, "i")
	expect(t, report(t, cached.CachedSearch, err), object{"term": "null", "limit": "null", "id": "i"})
	entries, err := client.Queries.Directory(ctx, withnulls.DirectoryOptions{FieldArgs: &withnulls.DirectoryFieldArgs{}})
	expect(t, report(t, entries.Directory.Entries, err), object{"entriesFilter": "null", "entriesPage": "null"})
}

func TestNullOfAnArgumentWithADefaultIsSentWithTheDirective(t *testing.T) {
	client := newClient(t)
	response, err := client.Queries.WithDefaults(ctx, "i")
	expect(t, report(t, response.WithDefaults, err), object{
		"limit": "null", "plain": 10.0, "tags": "null", "plainTags": []any{"a"}, "id": "i",
	})
	grouped, err := client.Queries.Catalog(ctx, gl.CatalogOptions{FieldArgs: &gl.CatalogFieldArgs{}})
	expect(t, report(t, grouped.Catalog.Items, err), object{"itemsSize": "null"})
}

func TestHandWrittenVariablesFollowTheirOwnDirective(t *testing.T) {
	client := newClient(t)
	response, err := client.Queries.SearchWithDirectives(ctx, "i")
	expect(t, report(t, response.SearchProfiles, err), object{
		"term": "null", "limit": "missing", "color": "missing", "tags": "null", "filter": "null", "id": "i",
	})
	term, color := "t", gl.ColorRed
	values, err := client.Queries.SearchWithDirectives(ctx, "i", gl.SearchWithDirectivesOptions{
		Term: &term, Color: &color, Tags: []string{"b"}, Filter: &gl.AddressInput{},
	})
	expect(t, report(t, values.SearchProfiles, err), object{
		"term": "t", "limit": "missing", "color": "RED", "tags": []any{"b"}, "filter": address, "id": "i",
	})
}

func TestHandWrittenVariablesFollowTheirDirectiveInACachedQuery(t *testing.T) {
	response, err := newClient(t).Queries.CachedWithDirectives(ctx, "i")
	expect(t, report(t, response.CachedSearch, err), object{"term": "null", "limit": "missing", "id": "i"})
}

func TestHandWrittenVariablesOptOutOfIncludeNulls(t *testing.T) {
	response, err := newNullsClient(t).Queries.SearchWithDirectives(ctx, "i")
	expect(t, report(t, response.SearchProfiles, err), object{
		"term": "null", "limit": "null", "color": "missing", "tags": "null", "filter": "null", "id": "i",
	})
}
