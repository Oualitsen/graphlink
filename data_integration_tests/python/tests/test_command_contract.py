import json
import os
import unittest
from datetime import datetime, timezone
from decimal import Decimal

from bson import Decimal128, Int64, ObjectId, json_util
from pymongo import MongoClient

from clients.users.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.users.client.graph_link_data import GLDbBinder, GLDbException
from tests.mongo import CASES

ANY = "*"


def comparable(value):
    """Numbers by value, and every BSON type in the Extended JSON form of the table."""
    if isinstance(value, bool) or value is None or isinstance(value, str):
        return value
    if isinstance(value, (int, float, Int64)):
        return Decimal(str(value)).normalize()
    if isinstance(value, ObjectId):
        return {"$oid": str(value)}
    if isinstance(value, datetime):
        utc = value.replace(tzinfo=timezone.utc) if value.tzinfo is None else value.astimezone(timezone.utc)
        return {"$date": utc.strftime("%Y-%m-%dT%H:%M:%S") + (
            f".{value.microsecond // 1000:03d}" if value.microsecond // 1000 else "") + "Z"}
    if isinstance(value, Decimal128):
        return {"$numberDecimal": str(value)}
    if isinstance(value, list):
        return [comparable(item) for item in value]
    if isinstance(value, dict):
        if set(value) == {"$numberLong"}:
            return Decimal(value["$numberLong"]).normalize()
        return {key: comparable(item) for key, item in value.items()}
    return value


class CommandContractTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo = MongoClient(os.environ.get("MONGO_URI", "mongodb://127.0.0.1:27917"))
        cls.database = cls.mongo["graphlink_py_command_contract"]
        cls.cases = json_util.loads(CASES.read_text())
        cls.raw = json.loads(CASES.read_text())

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def seeded(self):
        self.mongo.drop_database(self.database.name)
        for collection, documents in self.cases["seed"].items():
            self.database[collection].insert_many(documents)

    def test_expected_commands_behave_on_a_real_database(self):
        for case in self.cases["commands"]:
            with self.subTest(case["name"]):
                self.seeded()
                if "error" in case:
                    with self.assertRaises(GLDbException) as raised:
                        GLMongoAdapter(self.database).execute(case["command"])
                    self.assertEqual(case["error"], raised.exception.kind.value)
                    continue
                expected = case["result"]
                actual = GLMongoAdapter(self.database).execute(case["command"])
                for key in ("upsertedId", "insertedId"):
                    if expected.get(key) == ANY:
                        self.assertIsNotNone(actual.get(key))
                        actual[key] = ANY
                self.assertEqual(comparable(expected), comparable(actual))
                collection = case.get("collection", "users")
                if "after" in case:
                    stored = list(self.database[collection].find().sort("_id", 1))
                    self.assertEqual(comparable(case["after"]), comparable(stored))
                for path, kind in case.get("types", {}).get(collection, {}).items():
                    wrong = self.database[collection].count_documents(
                        {path: {"$exists": True, "$not": {"$type": kind}}})
                    self.assertEqual(0, wrong, f"{collection}.{path} is not of type {kind}")

    def test_plan_and_vars_bind_to_the_command(self):
        for case in self.raw["commands"]:
            with self.subTest(case["name"]):
                self.assertEqual(case["command"], GLDbBinder.bind(case["plan"], case["vars"]))
