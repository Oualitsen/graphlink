package tests

import (
	"bytes"
	"encoding/json"
	"errors"
	"math/big"
	"os"
	"reflect"
	"testing"

	"graphlink.dev/storetests/generated"
)

type doc = map[string]any

type value interface {
	ToStore() (generated.JsonObject, error)
	ToJson() (generated.JsonObject, error)
}

type model struct {
	fromStore func(doc) (value, error)
	fromJson  func(doc) (value, error)
}

func decoder[T value](from func(doc) (T, error)) func(doc) (value, error) {
	return func(m doc) (value, error) { return from(m) }
}

var models = map[string]model{
	"Customer":    {decoder(generated.CustomerFromStore), decoder(generated.CustomerFromJson)},
	"Appointment": {decoder(generated.AppointmentFromStore), decoder(generated.AppointmentFromJson)},
	"Counter":     {decoder(generated.CounterFromStore), decoder(generated.CounterFromJson)},
}

type testCase struct {
	Name    string `json:"name"`
	Type    string `json:"type"`
	Store   doc    `json:"store"`
	ToStore doc    `json:"toStore"`
	Json    doc    `json:"json"`
}

type table struct {
	Cases      []testCase `json:"cases"`
	Invalid    []testCase `json:"invalid"`
	Unwritable []testCase `json:"unwritable"`
	Writable   []testCase `json:"writable"`
}

func parse(t *testing.T, data []byte, target any) {
	t.Helper()
	d := json.NewDecoder(bytes.NewReader(data))
	d.UseNumber()
	if err := d.Decode(target); err != nil {
		t.Fatal(err)
	}
}

func load(t *testing.T) table {
	t.Helper()
	path := os.Getenv("FIXTURES")
	if path == "" {
		path = "../../fixtures/store_cases.json"
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	var result table
	parse(t, data, &result)
	if len(result.Cases) == 0 || len(result.Invalid) == 0 || len(result.Unwritable) == 0 {
		t.Fatal("empty case table")
	}
	return result
}

// Through JSON text, as an adapter or an API would see the map.
func written(t *testing.T, write func() (generated.JsonObject, error)) doc {
	t.Helper()
	object, err := write()
	if err != nil {
		t.Fatal(err)
	}
	data, err := object.MarshalJSON()
	if err != nil {
		t.Fatal(err)
	}
	var result doc
	parse(t, data, &result)
	return result
}

func wire(t *testing.T, write func() (generated.JsonObject, error)) doc {
	t.Helper()
	return untagLong(written(t, write)).(doc)
}

func untagLong(v any) any {
	switch x := v.(type) {
	case map[string]any:
		for _, tag := range []string{"$numberLong", "$numberInt", "$numberDouble"} {
			if text, ok := x[tag].(string); ok && len(x) == 1 {
				return json.Number(text)
			}
		}
		out := doc{}
		for key, item := range x {
			out[key] = untagLong(item)
		}
		return out
	case []any:
		out := make([]any, len(x))
		for i, item := range x {
			out[i] = untagLong(item)
		}
		return out
	}
	return v
}

// A missing key equals a null one, and numbers compare by value.
func normalize(v any) any {
	switch x := v.(type) {
	case doc:
		out := doc{}
		for key, item := range x {
			if item != nil {
				out[key] = normalize(item)
			}
		}
		return out
	case []any:
		out := make([]any, len(x))
		for i, item := range x {
			out[i] = normalize(item)
		}
		return out
	case json.Number:
		if r, ok := new(big.Rat).SetString(x.String()); ok {
			f, _ := r.Float64()
			if r.IsInt() {
				return "number " + r.RatString()
			}
			return f
		}
	}
	return v
}

func assertSame(t *testing.T, expected, actual doc, message string) {
	t.Helper()
	if !reflect.DeepEqual(normalize(expected), normalize(actual)) {
		e, _ := json.Marshal(expected)
		a, _ := json.Marshal(actual)
		t.Errorf("%s\nexpected %s\nactual   %s", message, e, a)
	}
}

func decode(t *testing.T, from func(doc) (value, error), m doc) value {
	t.Helper()
	v, err := from(m)
	if err != nil {
		t.Fatal(err)
	}
	return v
}

func TestDocumentsRoundTrip(t *testing.T) {
	for _, c := range load(t).Cases {
		t.Run(c.Name, func(t *testing.T) {
			m := models[c.Type]
			expected := c.ToStore
			if expected == nil {
				expected = c.Store
			}
			v := decode(t, m.fromStore, c.Store)
			assertSame(t, expected, wire(t, v.ToStore), "ToStore")
			assertSame(t, c.Json, wire(t, v.ToJson), "ToJson")
			again := decode(t, m.fromStore, written(t, v.ToStore))
			assertSame(t, expected, wire(t, again.ToStore), "ToStore twice")
			fromJson := decode(t, m.fromJson, wire(t, v.ToJson))
			assertSame(t, expected, wire(t, fromJson.ToStore), "ToStore after FromJson")
		})
	}
}

func TestUnknownEnumValuesFromTheApiCannotBeStored(t *testing.T) {
	for _, c := range load(t).Unwritable {
		t.Run(c.Name, func(t *testing.T) {
			v := decode(t, models[c.Type].fromJson, c.Json)
			_, err := v.ToStore()
			expectKind(t, err, generated.GLDbInvalidArgument)
		})
	}
}

func TestEdgeValuesCanBeStored(t *testing.T) {
	for _, c := range load(t).Writable {
		t.Run(c.Name, func(t *testing.T) {
			v := decode(t, models[c.Type].fromJson, c.Json)
			if _, err := v.ToStore(); err != nil {
				t.Errorf("expected ToStore to succeed: %v", err)
			}
		})
	}
}

func expectKind(t *testing.T, err error, kind generated.GLDbErrorKind) {
	t.Helper()
	var failure *generated.GLDbError
	if !errors.As(err, &failure) {
		t.Errorf("expected a *GLDbError, got %T: %v", err, err)
		return
	}
	if failure.Kind != kind {
		t.Errorf("expected kind %s, got %s: %v", kind, failure.Kind, err)
	}
}

func TestInvalidDocumentsAreRejected(t *testing.T) {
	for _, c := range load(t).Invalid {
		t.Run(c.Name, func(t *testing.T) {
			_, err := models[c.Type].fromStore(c.Store)
			expectKind(t, err, generated.GLDbDecode)
		})
	}
}
