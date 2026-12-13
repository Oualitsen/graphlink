import unittest
from datetime import datetime, timezone

from bson.int64 import Int64
from pymongo.errors import PyMongoError

from clients.aggregate.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.aggregate.client.graph_link_data_client import GraphLinkDataClient
from clients.aggregate.enums.gl_by_customer_sort_field import GlByCustomerSortField
from clients.aggregate.enums.gl_sort_direction import GlSortDirection
from clients.aggregate.inputs.by_customer_filter import ByCustomerFilter
from clients.aggregate.inputs.gl_by_customer_options import GLByCustomerOptions
from clients.aggregate.inputs.gl_float_filter import GlFloatFilter
from clients.aggregate.inputs.gl_long_filter import GlLongFilter
from clients.aggregate.inputs.gl_part_hour_options import GLPartHourOptions
from clients.aggregate.inputs.gl_trunc_month_options import GLTruncMonthOptions
from tests.mongo import connect


def sale(customer, amount, units, placed_at):
    at = datetime.fromisoformat(placed_at.replace("Z", "+00:00"))
    return {"customerId": customer, "channel": "WEB", "amount": amount, "units": units, "placedAt": at,
            "day": placed_at[:10], "stamp": Int64(int(at.timestamp() * 1000)), "seconds": Int64(int(at.timestamp())),
            "shipping": {"city": "Paris"}}


class AggregateHardeningTest(unittest.TestCase):
    """Edge cases of declared aggregations that the feature tests do not reach."""

    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_aggregate_hardening")
        cls.queries = GraphLinkDataClient(GLMongoAdapter(cls.database)).queries
        cls.sales = cls.database["sales"]

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)

    def three_customers(self):
        self.sales.insert_many([sale("c1", 10.0, 1, "2026-01-10T10:00:00Z"), sale("c1", 20.0, 1, "2026-01-11T10:00:00Z"),
                                sale("c2", 5.0, 1, "2026-01-12T10:00:00Z"), sale("c3", 100.0, 1, "2026-01-13T10:00:00Z")])

    def fifty_customers(self):
        self.sales.insert_many([sale(f"c{i}", 1.0, 1, "2026-01-10T10:00:00Z") for i in range(50)])

    def refused(self, call):
        try:
            call()
        except PyMongoError as error:
            self.fail(f"refused by the server, not by the client: {error!r}")
        except ValueError as error:
            if getattr(error, "kind", None) in ("DATABASE", "DUPLICATE_KEY"):
                self.fail(f"refused by the server, not by the client: {error!r}")
            return
        self.fail("expected a refusal")

    @staticmethod
    def customers(rows):
        return [r.customer_id for r in rows]

    def test_a_limit_of_zero_returns_no_row(self):
        self.three_customers()
        self.assertEqual([], self.queries.by_customer(None, None, GLByCustomerOptions().limit(0)))

    def test_a_negative_limit_or_skip_is_refused_before_the_database(self):
        self.three_customers()
        self.refused(lambda: self.queries.by_customer(None, None, GLByCustomerOptions().limit(-1)))
        self.refused(lambda: self.queries.by_customer(None, None, GLByCustomerOptions().skip(-1)))

    def test_pages_without_a_sort_cover_every_group_once(self):
        self.fifty_customers()
        seen = set()
        for page in range(10):
            seen.update(self.customers(self.queries.by_customer(None, None, GLByCustomerOptions().skip(page * 5).limit(5))))
        self.assertEqual(50, len(seen))

    def test_pages_sorted_on_equal_values_cover_every_group_once(self):
        self.fifty_customers()
        seen = set()
        for page in range(10):
            options = GLByCustomerOptions().sort(GlByCustomerSortField.ORDERS, GlSortDirection.DESC).skip(page * 5).limit(5)
            seen.update(self.customers(self.queries.by_customer(None, None, options)))
        self.assertEqual(50, len(seen))

    def test_combines_having_conditions(self):
        self.three_customers()

        def by_name():
            return GLByCustomerOptions().sort(GlByCustomerSortField.CUSTOMER_ID, GlSortDirection.ASC)

        two_orders = ByCustomerFilter(orders=2)
        big = ByCustomerFilter(total=GlFloatFilter(gt=50.0))
        self.assertEqual(["c1", "c3"], self.customers(self.queries.by_customer(None, ByCustomerFilter(or_=[two_orders, big]), by_name())))
        self.assertEqual(["c2", "c3"], self.customers(self.queries.by_customer(None, ByCustomerFilter(not_=two_orders), by_name())))
        self.assertEqual(["c1", "c2", "c3"], self.customers(self.queries.by_customer(None, ByCustomerFilter(), by_name())))
        self.assertEqual(["c1", "c2", "c3"],
                         self.customers(self.queries.by_customer(None, ByCustomerFilter(orders=GlLongFilter()), by_name())))

    def test_reads_amounts_stored_as_integers(self):
        self.sales.insert_many([sale("c1", 10, 1, "2026-01-10T10:00:00Z"), sale("c1", Int64(20), 1, "2026-01-11T10:00:00Z")])
        c1 = self.queries.by_customer()[0]
        self.assertEqual([30.0, 10.0, 20.0, 15.0], [c1.total, c1.smallest, c1.largest, c1.average])

    def test_sums_an_integer_field_stored_with_mixed_number_types(self):
        self.sales.insert_many([sale("c1", 1.0, 1, "2026-01-10T10:00:00Z"), sale("c1", 1.0, 2.0, "2026-01-11T10:00:00Z"),
                                sale("c1", 1.0, Int64(3), "2026-01-12T10:00:00Z")])
        self.assertEqual(6, self.queries.by_customer()[0].units)

    def test_sums_beyond_the_int_range(self):
        self.sales.insert_many([sale("c1", 1.0, 2147483647, "2026-01-10T10:00:00Z"), sale("c1", 1.0, 2147483647, "2026-01-11T10:00:00Z")])
        self.assertEqual(2 * 2147483647, self.queries.by_customer()[0].units)

    def test_totals_over_missing_amounts_are_zero_and_null(self):
        self.sales.insert_one({"customerId": "c1", "channel": "WEB", "units": 1,
                               "placedAt": datetime.fromtimestamp(0, timezone.utc), "shipping": {"city": "Paris"}})
        totals = self.queries.totals()
        self.assertEqual([1, 0.0, None, None], [totals.orders, totals.total, totals.average, totals.largest])

    def test_accepts_a_fixed_offset_as_the_time_zone(self):
        self.sales.insert_one(sale("c1", 1.0, 1, "2026-01-31T23:30:00Z"))
        self.assertEqual("2026-01-31T18:30:00Z", self.queries.trunc_month(None, GLTruncMonthOptions().timezone("+05:30"))[0].start)
        self.assertEqual(5, self.queries.part_hour(None, GLPartHourOptions().timezone("+05:30"))[0].value)

    def test_keeps_the_start_of_a_month_across_a_daylight_saving_change(self):
        self.sales.insert_many([sale("c1", 1.0, 1, "2026-03-31T10:00:00Z"), sale("c1", 1.0, 1, "2026-11-02T10:00:00Z")])
        rows = self.queries.trunc_month(None, GLTruncMonthOptions().timezone("America/New_York"))
        self.assertEqual(["2026-03-01T05:00:00Z", "2026-11-01T04:00:00Z"], sorted(r.start for r in rows))

    def test_an_empty_time_zone_is_refused_before_the_database(self):
        self.sales.insert_one(sale("c1", 1.0, 1, "2026-01-31T23:30:00Z"))
        self.refused(lambda: self.queries.trunc_month(None, GLTruncMonthOptions().timezone("")))


if __name__ == "__main__":
    unittest.main()
