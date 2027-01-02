package tests

import (
	"encoding/json"
	"os"
	"reflect"
	"testing"

	"graphlink.dev/storetests/clients/nulls"
)

type nullsValue interface {
	ToStore() (nulls.JsonObject, error)
	ToJson() (nulls.JsonObject, error)
}

func TestStoreNulls(t *testing.T) {
	data, err := os.ReadFile("../../fixtures/store_nulls_cases.json")
	if err != nil {
		t.Fatal(err)
	}
	var table struct {
		Cases []struct {
			Name    string `json:"name"`
			Type    string `json:"type"`
			Store   doc    `json:"store"`
			ToStore doc    `json:"toStore"`
			ToJson  doc    `json:"toJson"`
		} `json:"cases"`
	}
	parse(t, data, &table)
	for _, c := range table.Cases {
		t.Run(c.Name, func(t *testing.T) {
			var value nullsValue
			var err error
			if c.Type == "Customer" {
				value, err = nulls.CustomerFromStore(c.Store)
			} else {
				value, err = nulls.AppointmentFromStore(c.Store)
			}
			if err != nil {
				t.Fatal(err)
			}
			for name, side := range map[string]struct {
				expected doc
				write    func() (nulls.JsonObject, error)
			}{"ToStore": {c.ToStore, value.ToStore}, "ToJson": {c.ToJson, value.ToJson}} {
				actual, err := side.write()
				if err != nil {
					t.Fatal(err)
				}
				data, err := json.Marshal(actual)
				if err != nil {
					t.Fatal(err)
				}
				var decoded doc
				parse(t, data, &decoded)
				if !reflect.DeepEqual(any(side.expected), untagLong(decoded)) {
					t.Errorf("%s: expected %v, got %s", name, side.expected, data)
				}
			}
		})
	}
}
