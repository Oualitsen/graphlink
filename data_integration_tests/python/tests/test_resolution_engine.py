import unittest

from clients.engine.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.engine.client.graph_link_data import GLDbErrorKind, GLDbException
from clients.engine.client.graph_link_data_client import GraphLinkDataClient
from clients.engine.client.graph_link_resolving import GLResolveException
from clients.engine.inputs.employee_filter import EmployeeFilter
from clients.engine.inputs.item_filter import ItemFilter
from clients.engine.inputs.order_filter import OrderFilter
from clients.engine.inputs.user_filter import UserFilter
from clients.engine.inputs.user_patch import UserPatch
from clients.engine.types.employee_row import EmployeeRow
from bson import ObjectId
from tests.mongo import connect


def grouped(rows, key):
    found = {}
    for row in rows:
        found.setdefault(key(row), []).append(row)
    return found


class Recording:
    def __init__(self, adapter):
        self.adapter = adapter
        self.commands = []

    def execute(self, command):
        self.commands.append(command.get("find") or command.get("findOneAndUpdate"))
        return self.adapter.execute(command)


class Resolvers:
    def __init__(self):
        self.calls = []
        self.through_client = False

    def items(self, context, keys):
        self.calls.append(f"items {len(keys)}")
        where = ItemFilter(order_id={"in": keys})
        if self.through_client:
            context.client.queries.find_items(where)
        return grouped(context.rows.find_items(where), lambda row: row.order_id)

    def order(self, context, keys):
        where = OrderFilter(id={"in": keys})
        if self.through_client:
            context.client.queries.find_orders(where)
        return {row.id: row for row in context.rows.find_orders(where)}

    def reports(self, context, keys):
        """Reads through the client on purpose: the recursion ends with the hierarchy."""
        found = context.client.queries.find_employees(EmployeeFilter(manager_id={"in": keys}))
        rows = [EmployeeRow(id=e.id, name=e.name, manager_id=e.manager_id) for e in found]
        return grouped(rows, lambda row: row.manager_id)


class ResolutionEngineTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_engine")

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def insert(self, collection, document):
        return str(self.database[collection].insert_one(document).inserted_id)

    def setUp(self):
        self.database.client.drop_database(self.database.name)
        self.resolvers = Resolvers()
        self.adapter = Recording(GLMongoAdapter(self.database))
        self.client = GraphLinkDataClient(self.adapter, self.resolvers, self.resolvers, self.resolvers)
        self.ann = self.insert("users", {"user_name": "ann"})
        self.insert("users", {"user_name": "bob"})
        for total, sku in ((10, "apple"), (20, "pear")):
            order = self.insert("orders", {"user_id": self.ann, "total": total})
            self.insert("items", {"orderId": order, "sku": sku})
        self.insert("profiles", {"userId": self.ann, "bio": "hi"})

    def test_runs_one_read_per_field_and_level(self):
        users = self.client.queries.user_orders()
        self.assertEqual(["users", "orders", "items"], self.adapter.commands)
        self.assertEqual(["items 2"], self.resolvers.calls)
        self.assertEqual("apple", users[0].orders[0].items[0].sku)
        self.assertEqual([], users[1].orders)

    def test_goes_as_deep_as_the_operation_selects(self):
        first = self.client.queries.user_deep()[0]
        self.assertEqual(["users", "orders", "users", "orders"], self.adapter.commands)
        self.assertEqual(2, len(first.orders[0].user.orders))

    def test_does_not_resolve_what_is_not_selected(self):
        self.assertEqual(2, len(self.client.queries.order_totals()))
        self.assertEqual(["orders"], self.adapter.commands)

    def test_sends_no_read_for_no_documents(self):
        self.assertEqual([], self.client.queries.find_users(UserFilter(name="nobody")))
        self.assertEqual(["users"], self.adapter.commands)

    def test_fails_on_a_second_value_for_a_single_field(self):
        users = self.client.queries.user_profiles()
        self.assertEqual("hi", users[0].profile.bio)
        self.assertIsNone(users[1].profile)
        self.insert("profiles", {"userId": self.ann, "bio": "again"})
        with self.assertRaisesRegex(GLResolveException, f"User.profile has more than one value for {self.ann}"):
            self.client.queries.user_profiles()

    def test_resolves_the_document_of_a_write(self):
        renamed = self.client.mutations.rename_user(UserFilter(id=self.ann), UserPatch(name="anna"))
        self.assertEqual(2, len(renamed.orders))

    def test_reads_rows_without_resolving(self):
        self.assertEqual(2, len(self.client.rows.find_orders()))
        self.assertEqual(["orders"], self.adapter.commands)
        self.assertEqual([], self.resolvers.calls)

    def test_fails_on_a_resolver_that_loops_through_the_client(self):
        self.assertEqual("ann", self.client.queries.find_orders()[0].user.name)
        self.resolvers.through_client = True
        with self.assertRaisesRegex(GLResolveException, "resolves back into itself.*Read with context.rows"):
            self.client.queries.find_items()

    def test_lets_a_recursion_that_ends_go_through(self):
        boss = self.insert("employees", {"name": "boss"})
        lead = self.insert("employees", {"name": "lead", "managerId": boss})
        self.insert("employees", {"name": "dev", "managerId": lead})
        found = self.client.queries.find_employees(EmployeeFilter(name="boss"))
        self.assertEqual("lead", found[0].reports[0].name)

    def test_a_stored_key_of_the_wrong_type_is_decode(self):
        self.database["orders"].delete_many({})
        for stored in (ObjectId(self.ann), 5, {"a": 1}, [1]):
            self.database["orders"].delete_many({})
            self.database["orders"].insert_one({"user_id": stored, "total": 1})
            with self.assertRaises(GLDbException) as raised:
                self.client.queries.order_users()
            self.assertEqual(GLDbErrorKind.DECODE, raised.exception.kind)
            self.assertIn("userId", str(raised.exception))
