import unittest
from datetime import datetime, timezone

from bson import ObjectId

from clients.native.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.native.client.graph_link_data import GLDbErrorKind, GLDbException
from clients.native.client.graph_link_data_client import GraphLinkDataClient
from clients.native.enums.order_status import OrderStatus
from tests.mongo import connect


def order(id_, customer_id, status, amount, paid_at):
    paid = None if paid_at is None else datetime.fromisoformat(paid_at).replace(tzinfo=timezone.utc)
    return {"_id": id_, "customerId": customer_id, "status": status, "amount": amount, "paidAt": paid}


def snake(name):
    return "".join("_" + c.lower() if c.isupper() else c for c in name)


class NativeQueriesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_native")
        cls.client = GraphLinkDataClient(GLMongoAdapter(cls.database))

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)
        self.first = ObjectId()
        self.database["orders"].insert_many([
            order(self.first, "c1", "PAID", 10.5, "2026-01-10T00:00:00"),
            order(ObjectId(), "c1", "PAID", 30.5, "2026-03-10T00:00:00"),
            order(ObjectId(), "c1", "NEW", 5.5, None),
            order(ObjectId(), "c2", "SHIPPED", 7.5, "2026-02-10T00:00:00"),
        ])

    def test_finds_with_arguments_and_drops_an_empty_slot(self):
        queries = self.client.queries
        self.assertEqual([30.5, 10.5], [o.total for o in queries.paid_since("c1", "2026-01-01T00:00:00Z")])
        self.assertEqual([30.5], [o.total for o in queries.paid_since("c1", "2026-02-01T00:00:00Z")])
        self.assertEqual(3, len(queries.paid_since("c1", None)))

    def test_decodes_a_projected_object_type(self):
        self.assertEqual([7.5], [o.total for o in self.client.queries.order_summaries("c2")])

    def test_aggregates_from_a_file(self):
        revenue = self.client.queries.revenue_by_customer("2026-01-01T00:00:00Z")
        self.assertEqual(2, len(revenue))
        self.assertEqual(("c1", 41, 2), (revenue[0].customer_id, revenue[0].total, revenue[0].orders))
        self.assertEqual(1, len(self.client.queries.revenue_by_customer("2026-03-01T00:00:00Z")))

    def test_distinct_returns_enums(self):
        self.assertEqual({OrderStatus.NEW, OrderStatus.PAID, OrderStatus.SHIPPED}, set(self.client.queries.used_statuses()))

    def test_counts(self):
        self.assertEqual(3, self.client.queries.paid_count("2026-01-01T00:00:00Z"))
        self.assertEqual(1, self.client.queries.paid_count("2026-03-01T00:00:00Z"))

    def test_an_id_argument_is_an_object_id(self):
        self.assertEqual(10.5, self.client.queries.order_by_id(str(self.first)).total)
        self.assertIsNone(self.client.queries.order_by_id(str(ObjectId())))

    def test_a_single_result_throws_when_there_are_many(self):
        with self.assertRaisesRegex(ValueError, "more than one result"):
            self.client.queries.any_order_of("c1")
        self.assertIsNotNone(self.client.queries.any_order_of("c2"))

    def test_enum_arguments_and_null_filters(self):
        self.assertEqual(2, len(self.client.queries.orders_with_status(OrderStatus.PAID)))
        self.assertEqual(4, len(self.client.queries.orders_with_status(None)))

    def test_an_empty_pipeline_stage_is_dropped(self):
        self.assertEqual(3, len(self.client.queries.paid_or_new([OrderStatus.PAID, OrderStatus.NEW])))
        self.assertEqual(4, len(self.client.queries.paid_or_new(None)))

    def test_a_literal_null_in_a_native_filter_is_kept(self):
        self.assertEqual([5.5], [o.total for o in self.client.queries.unpaid_of("c1")])
        self.assertEqual([5.5], [o.total for o in self.client.queries.unpaid()])

    def test_a_native_date_literal_in_milliseconds_runs(self):
        self.assertEqual([30.5, 7.5], sorted([o.total for o in self.client.queries.paid_from_february()], reverse=True))

    def test_a_distinct_value_of_the_wrong_type_is_decode(self):
        for query, field, bad in (("usedCustomers", "customerId", 5), ("usedCustomers", "customerId", None),
                                  ("usedStatuses", "status", 5)):
            stored = ObjectId()
            self.database["orders"].insert_one(order(stored, "c9", "PAID", 1.0, None) | {field: bad})
            with self.assertRaises(GLDbException) as raised:
                getattr(self.client.queries, snake(query))()
            self.assertEqual(GLDbErrorKind.DECODE, raised.exception.kind)
            self.assertIn(query, str(raised.exception))
            self.database["orders"].delete_one({"_id": stored})

    def test_a_native_command_holds_an_integer_literal_beyond_32_bits(self):
        self.assertEqual(4, self.client.queries.small_order_count())

    def test_arguments_named_like_generated_code_are_passed_as_given(self):
        self.assertEqual(3, len(self.client.queries.orders_of_customer("c1")))
        self.assertEqual(3, self.client.queries.count_of_customer("c1"))
        self.assertEqual(4, self.client.queries.orders_matching("c1", "c2", "zz"))
        self.assertEqual(3, len(self.client.queries.doc_list("c1")))
        self.assertEqual(3, len(self.client.queries.doc_found("c1")))
        self.assertIsNotNone(self.client.queries.doc_one("c1"))
        self.assertEqual(3, self.client.queries.doc_count("c1"))
        self.assertEqual(["c1"], self.client.queries.doc_distinct("c1"))
        self.assertEqual(2, len(self.client.queries.doc_aggregate("c1")))
