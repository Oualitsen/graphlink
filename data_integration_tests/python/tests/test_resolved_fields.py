import unittest
from datetime import datetime, timezone

from bson import ObjectId

from clients.resolved.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.resolved.client.graph_link_data_client import GraphLinkDataClient
from clients.resolved.client.graph_link_resolving import GLResolveException
from clients.resolved.enums.mood import Mood
from clients.resolved.enums.region import Region
from clients.resolved.inputs.user_filter import UserFilter
from clients.resolved.inputs.user_input import UserInput
from clients.resolved.inputs.user_patch import UserPatch
from clients.resolved.inputs.order_filter import OrderFilter
from clients.resolved.types.order_total_user_user_id import Order_TotalUserUserId
from clients.resolved.types.stats import Stats
from clients.resolved.types.stats_visits import Stats_Visits
from clients.resolved.types.user import User
from clients.resolved.types.user_name import User_Name
from tests.mongo import connect


class Resolvers:
    """Reads the orders through the client the context carries."""

    def __init__(self):
        self.calls = []
        self.ann = ""
        self.without_stats = False

    def orders_total_user_user_id(self, context, keys):
        self.calls.append(f"orders {len(keys)} {context.selection.store_paths()}")
        found = {}
        for key in keys:
            orders = context.client.queries.plain_orders(OrderFilter(user_id=key))
            if orders:
                found[key] = [Order_TotalUserUserId(user_id=key, total=o.total, user=User_Name(name=f"owner of {o.total}"))
                              for o in orders]
        return found

    def stats_visits(self, context, key):
        self.calls.append(f"stats {key.region.value} {context.selection.paths()}")
        return None if self.without_stats else Stats_Visits(visits=3 if key.id == self.ann else 0)

    def password(self, context, keys):
        self.calls.append(f"password {len(keys)}")
        return {self.ann: "secret"}

    def mood(self, context, keys):
        self.calls.append(f"mood {keys}")
        return {"a": Mood.GOOD}

    def rank(self, context, keys):
        self.calls.append(f"rank {[key.value for key in keys]}")
        return {region: 1 if region == Region.NORTH else 2 for region in keys}

    def orders(self, context, keys):
        self.calls.append("all orders")
        return {}

    def stats(self, context, key):
        self.calls.append("all stats")
        return Stats(visits=1)

    def user(self, context, keys):
        self.calls.append(f"user {len(keys)}")
        return {}


class ResolvedFieldsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_resolved")
        cls.resolvers = Resolvers()
        cls.client = GraphLinkDataClient(GLMongoAdapter(cls.database), cls.resolvers, cls.resolvers)

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def order(self, user_id, amount):
        self.database["orders"].insert_one({"userId": user_id, "amount": amount, "createdAt": datetime.now(timezone.utc)})

    def setUp(self):
        self.database.client.drop_database(self.database.name)
        self.resolvers.without_stats = False
        create = self.client.mutations.create_user
        self.ann = create(UserInput(name="ann", region=Region.NORTH, nickname="a"))
        self.bob = create(UserInput(name="bob", region=Region.NORTH))
        self.joe = create(UserInput(name="joe", region=Region.SOUTH, nickname="a"))
        self.resolvers.ann = self.ann
        self.order(self.ann, 10)
        self.order(self.ann, 20)
        self.order(self.joe, 5)
        self.resolvers.calls.clear()

    @property
    def calls(self):
        return self.resolvers.calls

    def test_resolves_only_what_is_selected_in_one_call(self):
        found = self.client.queries.user_orders()
        self.assertEqual(["orders 3 ['userId', 'amount']"], self.calls)
        first = next(u for u in found if u.id == self.ann)
        self.assertEqual(2, len(first.orders))
        self.assertEqual("owner of 10", first.orders[0].user.name)
        self.assertEqual([], next(u for u in found if u.id == self.bob).orders)

    def test_calls_nothing_when_nothing_resolved_is_selected(self):
        self.assertEqual(3, len(self.client.queries.user_names()))
        self.assertEqual([], self.calls)

    def test_calls_once_per_key_without_batching(self):
        found = self.client.queries.user_stats()
        self.assertEqual(3, next(u for u in found if u.name == "ann").stats.visits)
        self.assertEqual(["stats NORTH ['visits']", "stats NORTH ['visits']", "stats SOUTH ['visits']"], self.calls)

    def test_fails_when_a_non_null_field_has_no_value(self):
        self.resolvers.without_stats = True
        with self.assertRaises(GLResolveException):
            self.client.queries.user_stats()

    def test_shares_keys_and_skips_null_ones(self):
        found = self.client.queries.user_moods()
        self.assertEqual(["password 3", "mood ['a']", "rank ['NORTH', 'SOUTH']"], self.calls)
        for user in found:
            self.assertEqual("secret" if user.id == self.ann else None, user.password)
            self.assertEqual(None if user.id == self.bob else Mood.GOOD, user.mood)
            self.assertEqual(2 if user.id == self.joe else 1, user.rank)

    def test_does_not_ask_for_no_documents(self):
        self.assertEqual([], self.client.queries.user_orders(UserFilter(name="nobody")))
        self.assertIsNone(self.client.queries.find_user(UserFilter(name="nobody")))
        self.assertEqual([], self.calls)

    def test_resolves_a_whole_entity_and_the_document_of_a_write(self):
        user = self.client.queries.find_user(UserFilter(name="ann"))
        self.assertEqual("secret", user.password)
        self.assertEqual([], user.orders)
        self.calls.clear()
        self.assertEqual("anna", self.client.mutations.rename_user(UserFilter(id=self.ann), UserPatch(name="anna")).name)
        self.assertNotEqual([], self.calls)

    def test_never_stores_a_resolved_field(self):
        user = self.client.queries.find_user(UserFilter(id=self.ann))
        self.assertNotIn("password", User.to_store(user))
        self.assertNotIn("orders", User.to_store(user))
        self.assertEqual("ann", self.database["users"].find_one({"_id": ObjectId(self.ann)})["user_name"])
