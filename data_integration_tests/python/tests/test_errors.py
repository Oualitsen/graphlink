import unittest

from pymongo import MongoClient
from pymongo.errors import DuplicateKeyError, PyMongoError

from clients.complex.adapters.gl_mongo_adapter import GLMongoAdapter as ComplexAdapter
from clients.complex.client.graph_link_data import GLDbException as ComplexException
from clients.complex.client.graph_link_data_client import GraphLinkDataClient as ComplexClient
from clients.complex.inputs.counter_input import CounterInput
from clients.users.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.users.client.graph_link_data import GLDbErrorKind, GLDbException
from clients.users.client.graph_link_data_client import GraphLinkDataClient
from clients.users.client.graph_link_store import GLStore
from clients.users.inputs.user_filter import UserFilter
from clients.users.inputs.user_patch import UserPatch
from tests.mongo import connect


class ErrorsTest(unittest.TestCase):
    """Every refusal and failure of the data layer is a GLDbException with a kind."""

    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_errors")
        cls.users = GraphLinkDataClient(GLMongoAdapter(cls.database))
        cls.complex = ComplexClient(ComplexAdapter(cls.database))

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
