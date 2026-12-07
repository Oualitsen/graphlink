package tests

import (
	"context"
	"os"
	"testing"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"
)

var ctx = context.Background()

type contextType = context.Context

func p[T any](v T) *T { return &v }

// connect opens a client on its own, emptied database, closed when the test ends.
func connect(t *testing.T, name string) *mongo.Database {
	t.Helper()
	uri := os.Getenv("MONGO_URI")
	if uri == "" {
		uri = "mongodb://127.0.0.1:27917"
	}
	client, err := mongo.Connect(options.Client().ApplyURI(uri))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = client.Disconnect(ctx) })
	database := client.Database(name)
	if err := database.Drop(ctx); err != nil {
		t.Fatal(err)
	}
	return database
}

// seed holds the documents the command contract seeds, by collection.
func seed(t *testing.T) map[string][]bson.M {
	t.Helper()
	data, err := os.ReadFile("../../cases/binder_cases.json")
	if err != nil {
		t.Fatal(err)
	}
	var cases struct {
		Seed map[string][]bson.M `bson:"seed"`
	}
	if err := bson.UnmarshalExtJSON(data, false, &cases); err != nil {
		t.Fatal(err)
	}
	return cases.Seed
}

func must[T any](t *testing.T) func(T, error) T {
	return func(value T, err error) T {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
		return value
	}
}

func fails[T any](t *testing.T, contains string) func(T, error) {
	return func(_ T, err error) {
		t.Helper()
		if err == nil || !containsText(err.Error(), contains) {
			t.Fatalf("expected an error with %q, got %v", contains, err)
		}
	}
}

func containsText(text, part string) bool {
	return len(part) == 0 || (len(text) >= len(part) && indexOf(text, part) >= 0)
}

func indexOf(text, part string) int {
	for i := 0; i+len(part) <= len(text); i++ {
		if text[i:i+len(part)] == part {
			return i
		}
	}
	return -1
}

func equal[T comparable](t *testing.T, expected, actual T) {
	t.Helper()
	if expected != actual {
		t.Fatalf("expected %v, got %v", expected, actual)
	}
}

func equalSlices[T comparable](t *testing.T, expected, actual []T) {
	t.Helper()
	if len(expected) != len(actual) {
		t.Fatalf("expected %v, got %v", expected, actual)
	}
	for i := range expected {
		if expected[i] != actual[i] {
			t.Fatalf("expected %v, got %v", expected, actual)
		}
	}
}
