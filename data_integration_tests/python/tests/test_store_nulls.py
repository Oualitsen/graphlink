import json
import unittest

from clients.nulls import Appointment, Customer

from .test_store_serialization import wire

MODELS = {"Customer": Customer, "Appointment": Appointment}

with open("../fixtures/store_nulls_cases.json", encoding="utf-8") as file:
    TABLE = json.load(file)


class StoreNullsTest(unittest.TestCase):
    def test_to_store_writes_the_nulls_to_json_leaves_out(self):
        for case in TABLE["cases"]:
            with self.subTest(case["name"]):
                value = MODELS[case["type"]].from_store(case["store"])
                self.assertEqual(case["toStore"], wire(value.to_store()), "to_store")
                self.assertEqual(case["toJson"], wire(value.to_json()), "to_json")
