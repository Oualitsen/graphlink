package tests

import (
	"bytes"
	"encoding/json"
	"errors"
	"math/big"
	"os"
	"reflect"
	"testing"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"

	db "graphlink.dev/storetests/clients/users"
)

type contractCase struct {
	Name       string                       `json:"name"`
	Plan       map[string]any               `json:"plan"`
	Vars       map[string]any               `json:"vars"`
	Command    map[string]any               `json:"command"`
	Result     map[string]any               `json:"result"`
	After      []any                        `json:"after"`
	Collection string                       `json:"collection"`
	Error      string                       `json:"error"`
	Types      map[string]map[string]string `json:"types"`
}

func contractCases(t *testing.T) []contractCase {
	t.Helper()
	data, err := os.ReadFile("../../cases/binder_cases.json")
	if err != nil {
		t.Fatal(err)
	}
	var file struct {
		Commands []contractCase `json:"commands"`
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.UseNumber()
	if err := decoder.Decode(&file); err != nil {
		t.Fatal(err)
	}
	return file.Commands
}

// native turns the numbers of the table into what a caller passes: whole ones as int, the others as float64.
func native(value any) any {
	switch v := value.(type) {
	case json.Number:
		if whole, err := v.Int64(); err == nil {
			return int(whole)
		}
		whole, _ := v.Float64()
		return whole
	case []any:
		out := make([]any, len(v))
		for i, item := range v {
			out[i] = native(item)
		}
		return out
	case map[string]any:
		out := map[string]any{}
		for key, item := range v {
			out[key] = native(item)
		}
		return out
	default:
		return value
	}
}

func decimal(text string) string {
	value, ok := new(big.Rat).SetString(text)
	if !ok {
		return text
	}
	return value.RatString()
}

// byValue puts numbers by value and every BSON type in the Extended JSON form of the table.
func byValue(value any) any {
	switch v := value.(type) {
	case json.Number:
		return decimal(v.String())
	case int:
		return decimal(big.NewInt(int64(v)).String())
	case int32:
		return decimal(big.NewInt(int64(v)).String())
	case int64:
		return decimal(big.NewInt(v).String())
	case float64:
		return decimal(new(big.Float).SetFloat64(v).Text('f', -1))
	case bson.ObjectID:
		return map[string]any{"$oid": v.Hex()}
	case bson.DateTime:
		return byValue(v.Time())
	case time.Time:
		text := v.UTC().Format("2006-01-02T15:04:05.000")
		if v.UTC().Nanosecond() == 0 || v.UTC().Nanosecond()/1e6 == 0 {
			text = v.UTC().Format("2006-01-02T15:04:05")
		}
		return map[string]any{"$date": text + "Z"}
	case bson.Decimal128:
		return map[string]any{"$numberDecimal": v.String()}
	case bson.D:
		out := map[string]any{}
		for _, element := range v {
			out[element.Key] = byValue(element.Value)
		}
		return out
	case bson.A:
		return byValue([]any(v))
	case []any:
		out := make([]any, len(v))
		for i, item := range v {
			out[i] = byValue(item)
		}
		return out
	case bson.M:
		return byValue(map[string]any(v))
	case map[string]any:
		if long, ok := v["$numberLong"]; ok && len(v) == 1 {
			return byValue(json.Number(long.(string)))
		}
		out := map[string]any{}
		for key, item := range v {
			out[key] = byValue(item)
		}
		return out
	default:
		return value
	}
}

func TestCommandContractExpectedCommandsBehaveOnARealDatabase(t *testing.T) {
	database := connect(t, "graphlink_go_command_contract")
	adapter := db.NewGLMongoAdapter(database)
	documents := seed(t)
	for _, c := range contractCases(t) {
		t.Run(c.Name, func(t *testing.T) {
			must[struct{}](t)(struct{}{}, database.Drop(ctx))
			for collection, rows := range documents {
				items := make([]any, len(rows))
				for i, row := range rows {
					items[i] = row
				}
				must[any](t)(database.Collection(collection).InsertMany(ctx, items))
			}
			if c.Error != "" {
				_, err := adapter.Execute(ctx, native(c.Command).(map[string]any))
				var failure *db.GLDbError
				if !errors.As(err, &failure) || string(failure.Kind) != c.Error {
					t.Fatalf("expected %s, got %v", c.Error, err)
				}
				return
			}
			actual := must[map[string]any](t)(adapter.Execute(ctx, native(c.Command).(map[string]any)))
			for _, key := range []string{"upsertedId", "insertedId"} {
				if c.Result[key] == "*" {
					if actual[key] == nil {
						t.Fatalf("%s is missing", key)
					}
					actual[key] = "*"
				}
			}
			if want, got := byValue(c.Result), byValue(actual); !reflect.DeepEqual(want, got) {
				t.Fatalf("result:\nwant %v\ngot  %v", want, got)
			}
			collection := c.Collection
			if collection == "" {
				collection = "users"
			}
			if c.After != nil {
				cursor := must[*mongo.Cursor](t)(database.Collection(collection).Find(ctx, bson.M{}, options.Find().SetSort(bson.D{{Key: "_id", Value: 1}})))
				var stored []bson.M
				if err := cursor.All(ctx, &stored); err != nil {
					t.Fatal(err)
				}
				stored2 := make([]any, len(stored))
				for i, row := range stored {
					stored2[i] = row
				}
				if want, got := byValue(c.After), byValue(stored2); !reflect.DeepEqual(want, got) {
					t.Fatalf("after:\nwant %v\ngot  %v", want, got)
				}
			}
			for path, kind := range c.Types[collection] {
				wrong := must[int64](t)(database.Collection(collection).CountDocuments(ctx,
					bson.M{path: bson.M{"$exists": true, "$not": bson.M{"$type": kind}}}))
				if wrong != 0 {
					t.Fatalf("%s.%s is not of type %s in %d documents", collection, path, kind, wrong)
				}
			}
		})
	}
}

func TestCommandContractPlanAndVarsBindToTheCommand(t *testing.T) {
	for _, c := range contractCases(t) {
		t.Run(c.Name, func(t *testing.T) {
			if want, got := byValue(c.Command), byValue(db.GLDbBind(c.Plan, c.Vars)); !reflect.DeepEqual(want, got) {
				t.Fatalf("want %v\ngot  %v", want, got)
			}
		})
	}
}
