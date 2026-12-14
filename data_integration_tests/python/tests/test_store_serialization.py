import json
import os
import unittest

from generated import Appointment, Counter, Customer
from generated.client.graph_link_store import GLDbErrorKind, GLDbException

MODELS = {"Customer": Customer, "Counter": Counter, "Appointment": Appointment}

with open(os.environ.get("FIXTURES", "../fixtures/store_cases.json"), encoding="utf-8") as file:
    TABLE = json.load(file)


def _long(document):
    if len(document) == 1 and "$numberLong" in document:
        return int(document["$numberLong"])
    if len(document) == 1 and "$numberInt" in document:
        return int(document["$numberInt"])
    if len(document) == 1 and "$numberDouble" in document:
        return float(document["$numberDouble"])
    return document


def wire(value):
    """Through JSON text, as an adapter or an API would see the map; a number tag reads as its number, as the driver returns it."""
    return json.loads(json.dumps(value), object_hook=_long)


def normalize(value):
    """A missing key equals a null one."""
    if isinstance(value, list):
        return [normalize(item) for item in value]
    if isinstance(value, dict):
        return {k: normalize(v) for k, v in value.items() if v is not None}
    return value


class StoreSerializationTest(unittest.TestCase):
    def test_documents_round_trip(self):
        for case in TABLE["cases"]:
            with self.subTest(case["name"]):
                model = MODELS[case["type"]]
                value = model.from_store(case["store"])
                expected = normalize(case.get("toStore", case["store"]))
                self.assertEqual(expected, normalize(wire(value.to_store())), "to_store")
                self.assertEqual(normalize(case["json"]), normalize(wire(value.to_json())), "to_json")
                again = model.from_store(json.loads(json.dumps(value.to_store())))
                self.assertEqual(expected, normalize(wire(again.to_store())), "to_store twice")
                from_json = model.from_json(wire(value.to_json()))
                self.assertEqual(expected, normalize(wire(from_json.to_store())), "to_store after from_json")

    def test_unknown_enum_values_from_the_api_cannot_be_stored(self):
        for case in TABLE["unwritable"]:
            with self.subTest(case["name"]):
                value = MODELS[case["type"]].from_json(case["json"])
                with self.assertRaises(GLDbException) as raised:
                    value.to_store()
                self.assertEqual(GLDbErrorKind.INVALID_ARGUMENT, raised.exception.kind)

    def test_edge_values_can_be_stored(self):
        for case in TABLE["writable"]:
            with self.subTest(case["name"]):
                MODELS[case["type"]].from_json(case["json"]).to_store()

    def test_invalid_documents_are_rejected(self):
        for case in TABLE["invalid"]:
            with self.subTest(case["name"]):
                with self.assertRaises(GLDbException) as raised:
                    MODELS[case["type"]].from_store(case["store"])
                self.assertEqual(GLDbErrorKind.DECODE, raised.exception.kind)
