import unittest
from datetime import datetime, timezone

from pymongo import MongoClient
from pymongo.errors import DuplicateKeyError, PyMongoError

from clients.complex.adapters.gl_mongo_adapter import GLMongoAdapter as ComplexAdapter
from clients.complex.client.graph_link_data import GLDbException as ComplexException
from clients.complex.client.graph_link_data_client import GraphLinkDataClient as ComplexClient
from clients.complex.inputs.counter_input import CounterInput
from clients.complex.inputs.order_filter import OrderFilter
from clients.complex.inputs.order_input import OrderInput
from clients.complex.inputs.order_patch import OrderPatch
from clients.users.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.users.client.graph_link_data import GLDbErrorKind, GLDbException
from clients.users.client.graph_link_data_client import GraphLinkDataClient
from clients.users.client.graph_link_store import GLStore
from clients.users.inputs.gl_float_update import GlFloatUpdate
from clients.users.inputs.user_filter import UserFilter
from clients.users.inputs.user_patch import UserPatch
from clients.native.adapters.gl_mongo_adapter import GLMongoAdapter as NativeQueryAdapter
from clients.native.client.graph_link_data import GLDbException as NativeQueryException
from clients.native.client.graph_link_data_client import GraphLinkDataClient as NativeQueryClient
from clients.users.inputs.gl_string_filter import GlStringFilter
from clients.nativew.adapters.gl_mongo_adapter import GLMongoAdapter as NativeAdapter
from clients.nativew.client.graph_link_data import GLDbException as NativeException
from clients.nativew.client.graph_link_data_client import GraphLinkDataClient as NativeClient
from tests.mongo import connect


class ErrorsTest(unittest.TestCase):
    """Every refusal and failure of the data layer is a GLDbException with a kind."""

    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_errors")
        cls.users = GraphLinkDataClient(GLMongoAdapter(cls.database))
        cls.complex = ComplexClient(ComplexAdapter(cls.database))
        cls.natives = NativeClient(NativeAdapter(cls.database))

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.mongo.drop_database(self.database.name)

    def test_a_duplicate_key_is_duplicate_key_with_the_driver_error_as_cause(self):
        self.complex.mutations.create_counter(CounterInput(id=1, hits=1))
        with self.assertRaises(ComplexException) as raised:
            self.complex.mutations.create_counter(CounterInput(id=1, hits=2))
        self.assertEqual(GLDbErrorKind.DUPLICATE_KEY, raised.exception.kind)
        self.assertIsInstance(raised.exception.__cause__, DuplicateKeyError)

    def test_a_refused_argument_is_invalid_argument(self):
        with self.assertRaises(GLDbException) as emptied:
            self.users.mutations.ban_users(UserFilter(), UserPatch(name="x"))
        self.assertEqual(GLDbErrorKind.INVALID_ARGUMENT, emptied.exception.kind)
        with self.assertRaises(GLDbException) as bad:
            GLStore.oid("not an id")
        self.assertEqual(GLDbErrorKind.INVALID_ARGUMENT, bad.exception.kind)

    def test_an_undecodable_stored_document_is_decode(self):
        self.database["users"].insert_one({"user_name": "x", "tags": [], "createdAt": "2026-01-01T00:00:00Z"})
        with self.assertRaises(GLDbException) as raised:
            self.users.queries.find_users(None)
        self.assertEqual(GLDbErrorKind.DECODE, raised.exception.kind)
        with self.assertRaises(GLDbException) as read:
            GLStore.read_oid("not a tag")
        self.assertEqual(GLDbErrorKind.DECODE, read.exception.kind)

    def test_a_failure_of_the_database_is_database_with_the_driver_error_as_cause(self):
        unreachable = MongoClient("mongodb://127.0.0.1:1", serverSelectionTimeoutMS=200)
        try:
            users = GraphLinkDataClient(GLMongoAdapter(unreachable["x"]))
            with self.assertRaises(GLDbException) as raised:
                users.queries.find_users(None)
        finally:
            unreachable.close()
        self.assertEqual(GLDbErrorKind.DATABASE, raised.exception.kind)
        self.assertIsInstance(raised.exception.__cause__, PyMongoError)

    def test_every_refusal_is_a_gl_db_exception(self):
        with self.assertRaises(NativeException) as empty_filter:
            self.natives.mutations.purge_before(None)
        self.assertEqual(GLDbErrorKind.INVALID_ARGUMENT, empty_filter.exception.kind)

        order = self.complex.mutations.create_order(OrderInput.model_validate({
            "customerId": "65f100000000000000000001", "createdAt": "2026-01-01T10:00:00Z", "state": "DRAFT",
            "lines": [{"sku": "A1", "qty": 1, "price": "10.00"}]}))
        with self.assertRaises(ComplexException) as empty_patch:
            self.complex.mutations.update_orders(OrderFilter(id=order), OrderPatch.model_validate(
                {"lines": {"update": {"filter": {"sku": "A1"}, "patch": {}}}}))
        self.assertEqual(GLDbErrorKind.INVALID_ARGUMENT, empty_patch.exception.kind)

        self.database["users"].insert_many([{}, {}])
        with self.assertRaises(GLDbException) as two_results:
            self.users.queries.find_user(UserFilter())
        self.assertEqual(GLDbErrorKind.DECODE, two_results.exception.kind)

    def test_a_long_beyond_64_bits_is_refused(self):
        for value in (2**63, -(2**63) - 1):
            with self.assertRaises(GLDbException) as raised:
                GLStore.wide(value)
            self.assertEqual(GLDbErrorKind.INVALID_ARGUMENT, raised.exception.kind)

    def test_a_failed_native_write_is_database(self):
        self.database["counters"].insert_one({"_id": 1, "hits": "many"})
        with self.assertRaises(ComplexException) as raised:
            self.complex.mutations.inc_counter_hits_literal(1)
        self.assertEqual(GLDbErrorKind.DATABASE, raised.exception.kind)
        self.assertIsInstance(raised.exception.__cause__, PyMongoError)

    def test_a_decimal_beyond_34_digits_is_refused(self):
        for value in ("1.0000000000000000000000000000000000001", "12345678901234567890123456789012345", "1e7000", "1e-7000"):
            with self.assertRaises(GLDbException) as raised:
                GLStore.decimal(value)
            self.assertEqual(GLDbErrorKind.INVALID_ARGUMENT, raised.exception.kind)
        self.assertIsNotNone(GLStore.decimal("1.000000000000000000000000000000000"))

    def test_a_date_with_a_lowercase_t_or_z_is_refused(self):
        for value in ("2026-01-01t10:00:00Z", "2026-01-01T10:00:00z"):
            with self.assertRaises(GLDbException) as raised:
                GLStore.date(value)
            self.assertEqual(GLDbErrorKind.INVALID_ARGUMENT, raised.exception.kind)
            self.assertIn("T and Z", str(raised.exception))

    def test_a_malformed_tag_sent_to_the_adapter_is_an_invalid_argument(self):
        with self.assertRaises(GLDbException) as raised:
            GLMongoAdapter(self.database).execute({"find": "x", "filter": {"at": {"$glDate": {"x": 1}}}})
        self.assertEqual(GLDbErrorKind.INVALID_ARGUMENT, raised.exception.kind)

    def seed_taken(self):
        collection = self.database["users"]
        collection.create_index("user_name", unique=True)
        base = {"status": "ACTIVE", "tags": [], "createdAt": datetime.fromtimestamp(0, timezone.utc)}
        collection.insert_many([{**base, "user_name": "ann"}, {**base, "user_name": "bob", "age": "old"}])

    def test_a_duplicate_key_on_an_update_is_duplicate_key(self):
        self.seed_taken()
        with self.assertRaises(GLDbException) as raised:
            self.users.mutations.ban_users(UserFilter(name="ann"), UserPatch(name="bob"))
        self.assertEqual(GLDbErrorKind.DUPLICATE_KEY, raised.exception.kind)

    def test_a_duplicate_key_on_find_one_and_update_is_duplicate_key(self):
        self.seed_taken()
        with self.assertRaises(GLDbException) as raised:
            self.users.mutations.rename_user(UserFilter(name="ann"), UserPatch(name="bob"))
        self.assertEqual(GLDbErrorKind.DUPLICATE_KEY, raised.exception.kind)

    def test_a_refused_find_one_and_update_throws(self):
        self.seed_taken()
        with self.assertRaises(GLDbException) as raised:
            self.users.mutations.rename_user(UserFilter(name="bob"), UserPatch(age=GlFloatUpdate(inc=1.0)))
        self.assertEqual(GLDbErrorKind.DATABASE, raised.exception.kind)

    def test_a_refused_count_is_database(self):
        with self.assertRaises(GLDbException) as raised:
            self.users.queries.count_users(UserFilter(name=GlStringFilter(regex="(")))
        self.assertEqual(GLDbErrorKind.DATABASE, raised.exception.kind)

    def test_a_refused_native_distinct_is_database(self):
        client = NativeQueryClient(NativeQueryAdapter(self.database))
        with self.assertRaises(NativeQueryException) as raised:
            client.queries.customers_like("(")
        self.assertEqual(GLDbErrorKind.DATABASE.name, raised.exception.kind.name)

    def test_a_refused_find_is_database(self):
        with self.assertRaises(GLDbException) as raised:
            self.users.queries.find_users(UserFilter(name=GlStringFilter(regex="(")))
        self.assertEqual(GLDbErrorKind.DATABASE, raised.exception.kind)
