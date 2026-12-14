import unittest
from datetime import datetime, timezone

from bson import ObjectId

from clients.aggregate.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.aggregate.client.graph_link_data_client import GraphLinkDataClient
from clients.aggregate.enums.channel import Channel
from clients.aggregate.enums.gl_by_customer_sort_field import GlByCustomerSortField
from clients.aggregate.enums.gl_sort_direction import GlSortDirection
from clients.aggregate.inputs.by_customer_filter import ByCustomerFilter
from clients.aggregate.inputs.gl_by_customer_options import GLByCustomerOptions
from clients.aggregate.inputs.gl_float_filter import GlFloatFilter
from clients.aggregate.inputs.gl_part_month_options import GLPartMonthOptions
from clients.aggregate.inputs.gl_trunc_month_options import GLTruncMonthOptions
from clients.aggregate.inputs.sale_filter import SaleFilter
from clients.aggregate.inputs.sale_times_patch import SaleTimesPatch
from tests.mongo import connect


def instant(iso):
    return datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone(timezone.utc)


def millis(iso):
    return int(instant(iso).timestamp() * 1000)


def seconds(iso):
    return int(instant(iso).timestamp())


MISSING = object()


def sale(customer, channel, amount, units, placed_at, note=MISSING, city="Paris", billing=MISSING):
    document = {
        "_id": ObjectId(),
        "channel": channel,
        "amount": amount,
        "units": units,
        "placedAt": instant(placed_at),
        "day": placed_at[:10],
        "stamp": millis(placed_at),
        "seconds": seconds(placed_at),
        "shipping": {"city": city},
    }
    if customer is not MISSING:
        document["customerId"] = customer
    if note is not MISSING:
        document["note"] = note
    if billing is not MISSING:
        document["billing"] = billing
    return document


def counts(rows, key, count):
    return {key(row): count(row) for row in rows}


class AggregateTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_aggregate")
        cls.queries = GraphLinkDataClient(GLMongoAdapter(cls.database)).queries

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)

    def seed(self):
        self.database["sales"].insert_many([
            sale("c1", "WEB", 10, 1, "2026-01-31T23:30:00Z", note="a", billing={"city": "Lyon", "zip": "69000"}),
            sale("c1", "SHOP", 20, 2, "2026-02-10T12:00:00Z", note="a", billing=None),
            sale("c1", "WEB", 30, 3, "2026-03-31T22:30:00Z", note=None, city="Lyon"),
            sale("c2", "WEB", 5, 1, "2026-03-15T08:15:00Z", billing={"city": "Nice"}),
            sale(MISSING, "SHOP", 100, 5, "2027-01-01T00:30:00Z", note="b", city="Lyon"),
            sale(None, "WEB", 1, 1, "2026-06-15T12:00:00Z", note="b"),
        ])

    def test_computes_every_function_per_customer_with_a_null_group_for_missing_and_null_keys(self):
        self.seed()
        rows = {row.customer_id: row for row in self.queries.by_customer()}
        self.assertEqual({"c1", "c2", None}, set(rows))
        c1 = rows["c1"]
        self.assertEqual([3, 60, 20, 10, 30, 6, 2],
                         [c1.orders, c1.total, c1.average, c1.smallest, c1.largest, c1.units, c1.channels])
        self.assertAlmostEqual(8.1649658, c1.spread_pop, places=6)
        self.assertAlmostEqual(10, c1.spread_samp, places=9)
        self.assertEqual("2026-03-31T22:30:00Z", c1.last)
        c2 = rows["c2"]
        self.assertEqual([1, 5, 0, None], [c2.orders, c2.total, c2.spread_pop, c2.spread_samp])
        none = rows[None]
        self.assertEqual([2, 101, 50.5, 6, 2], [none.orders, none.total, none.average, none.units, none.channels])

    def test_filters_before_and_after_the_grouping_sorts_skips_and_limits(self):
        self.seed()
        web = self.queries.by_customer(SaleFilter(channel=Channel.WEB))
        self.assertEqual({"c1": 2, "c2": 1, None: 1}, counts(web, lambda r: r.customer_id, lambda r: r.orders))

        big = self.queries.by_customer(None, ByCustomerFilter(total=GlFloatFilter(gt=50)))
        self.assertEqual({"c1", None}, {row.customer_id for row in big})
        self.assertEqual(1, len(self.queries.by_customer(None, ByCustomerFilter(orders=3))))

        sort = GLByCustomerOptions().sort(GlByCustomerSortField.TOTAL, GlSortDirection.DESC)
        self.assertEqual([101, 60, 5], [row.total for row in self.queries.by_customer(None, None, sort)])
        page = GLByCustomerOptions().sort(GlByCustomerSortField.TOTAL, GlSortDirection.DESC).skip(1).limit(1)
        self.assertEqual([60], [row.total for row in self.queries.by_customer(None, None, page)])

    def test_groups_by_a_path_into_an_embedded_object_and_by_several_keys(self):
        self.seed()
        cities = counts(self.queries.by_city(), lambda r: f"{r.city}/{r.billing_zip}", lambda r: r.orders)
        self.assertEqual({"Paris/69000": 1, "Paris/None": 3, "Lyon/None": 2}, cities)
        pairs = counts(self.queries.by_channel_and_customer(), lambda r: f"{r.channel.value}/{r.customer_id}", lambda r: r.orders)
        self.assertEqual({"WEB/c1": 2, "SHOP/c1": 1, "WEB/c2": 1, "SHOP/None": 1, "WEB/None": 1}, pairs)

    def test_counts_and_collects_what_has_a_value_whether_missing_or_null(self):
        self.seed()
        stats = self.queries.note_stats()
        self.assertEqual([4, 2], [stats.with_note, stats.notes])
        self.assertEqual(["a", "a", "b", "b"], sorted(stats.all))
        self.assertEqual(["a", "b"], sorted(stats.distinct))

    def test_keeps_missing_and_null_values_in_one_group(self):
        self.seed()
        self.assertEqual({"a": 2, "b": 2, None: 2}, counts(self.queries.by_note(), lambda r: r.note, lambda r: r.orders))

    def test_totals_of_every_document_are_one_row(self):
        self.seed()
        totals = self.queries.totals()
        self.assertEqual([6, 166, 166 / 6, 100], [totals.orders, totals.total, totals.average, totals.largest])
        self.assertEqual(["c1", "c2"], sorted(totals.customers))

    def test_a_single_row_is_zeros_empty_lists_and_nulls(self):
        totals = self.queries.totals()
        self.assertEqual([0, 0, None, None, []], [totals.orders, totals.total, totals.average, totals.largest, totals.customers])
        stats = self.queries.note_stats()
        self.assertEqual([0, 0, [], []], [stats.with_note, stats.notes, stats.all, stats.distinct])

    def test_grouped_results_are_empty_lists(self):
        self.assertEqual([], self.queries.by_customer())
        self.seed()
        self.assertEqual([], self.queries.by_customer(SaleFilter(customer_id="nobody")))

    def test_truncates_to_every_unit_in_utc(self):
        self.seed()

        def cut(rows):
            return counts(rows, lambda r: r.start, lambda r: r.orders)

        self.assertEqual({"2026-01-01T00:00:00Z": 5, "2027-01-01T00:00:00Z": 1}, cut(self.queries.trunc_year()))
        self.assertEqual({"2026-01-01T00:00:00Z": 4, "2026-04-01T00:00:00Z": 1, "2027-01-01T00:00:00Z": 1},
                         cut(self.queries.trunc_quarter()))
        self.assertEqual({"2026-01-01T00:00:00Z": 1, "2026-02-01T00:00:00Z": 1, "2026-03-01T00:00:00Z": 2,
                          "2026-06-01T00:00:00Z": 1, "2027-01-01T00:00:00Z": 1}, cut(self.queries.trunc_month()))
        self.assertEqual({"2026-01-26T00:00:00Z": 1, "2026-02-09T00:00:00Z": 1, "2026-03-30T00:00:00Z": 1,
                          "2026-03-09T00:00:00Z": 1, "2026-06-15T00:00:00Z": 1, "2026-12-28T00:00:00Z": 1},
                         cut(self.queries.trunc_week()))
        for rows in (self.queries.trunc_day(), self.queries.trunc_hour(), self.queries.trunc_minute()):
            self.assertEqual(6, len(rows))

    def test_cuts_the_parts_of_a_date(self):
        self.seed()

        def part(rows):
            return counts(rows, lambda r: r.value, lambda r: r.orders)

        self.assertEqual({2026: 5, 2027: 1}, part(self.queries.part_year()))
        self.assertEqual({2026: 6}, part(self.queries.part_iso_week_year()))
        self.assertEqual({5: 1, 7: 1, 14: 1, 11: 1, 25: 1, 53: 1}, part(self.queries.part_iso_week()))
        self.assertEqual({1: 5, 2: 1}, part(self.queries.part_quarter()))
        self.assertEqual({1: 2, 2: 1, 3: 2, 6: 1}, part(self.queries.part_month()))
        self.assertEqual({31: 2, 10: 1, 15: 2, 1: 1}, part(self.queries.part_day_of_month()))
        self.assertTrue(all(1 <= row.value <= 7 for row in self.queries.part_day_of_week()))
        self.assertEqual(6, len(self.queries.part_day_of_year()))
        self.assertEqual({23: 1, 12: 2, 22: 1, 8: 1, 0: 1}, part(self.queries.part_hour()))

    def test_cuts_a_date_and_a_long_that_holds_milliseconds_or_seconds_written_back_as_stored(self):
        self.seed()
        self.assertEqual({"2026-01-01": 1, "2026-02-01": 1, "2026-03-01": 2, "2026-06-01": 1, "2027-01-01": 1},
                         counts(self.queries.by_day(), lambda r: r.start, lambda r: r.orders))
        self.assertTrue(all(row.start % 86400000 == 0 for row in self.queries.by_stamp()))
        by_seconds = self.queries.by_seconds()
        self.assertTrue(all(row.start % 86400 == 0 for row in by_seconds))
        self.assertEqual({1, 2, 3, 6}, {row.month for row in by_seconds})

    def test_cuts_in_the_time_zone_of_the_options(self):
        self.seed()
        months = self.queries.trunc_month(None, GLTruncMonthOptions().timezone("Europe/Paris"))
        self.assertEqual({"2026-01-31T23:00:00Z": 2, "2026-02-28T23:00:00Z": 1, "2026-03-31T22:00:00Z": 1,
                          "2026-05-31T22:00:00Z": 1, "2026-12-31T23:00:00Z": 1},
                         counts(months, lambda r: r.start, lambda r: r.orders))
        parts = self.queries.part_month(None, GLPartMonthOptions().timezone("Europe/Paris"))
        self.assertEqual({2: 2, 3: 1, 4: 1, 6: 1, 1: 1}, counts(parts, lambda r: r.value, lambda r: r.orders))
        with self.assertRaises(Exception):
            self.queries.trunc_month(None, GLTruncMonthOptions().timezone("Not/AZone"))

    def test_a_number_scalar_is_stored_in_its_declared_type(self):
        self.database["sales"].insert_one(sale("c1", "WEB", 10, 1, "2026-01-31T23:30:00Z"))
        mutations = GraphLinkDataClient(GLMongoAdapter(self.database)).mutations
        mutations.retime_sales(SaleFilter(customer_id="c1"), SaleTimesPatch(stamp=86400000, seconds=86400))
        types = self.database["sales"].find_one({}, {"stamp": {"$type": "$stamp"}, "seconds": {"$type": "$seconds"}})
        self.assertEqual(("long", "long"), (types["stamp"], types["seconds"]))

    def test_cuts_a_day_from_an_epoch_stored_as_int32(self):
        document = sale("c1", "WEB", 10, 1, "1970-01-02T10:00:00Z")
        document["stamp"], document["seconds"] = 122400000, 122400  # pymongo writes an int that fits 32 bits as int32
        self.database["sales"].insert_one(document)
        self.assertEqual([86400000], [row.start for row in self.queries.by_stamp()])
        self.assertEqual([(86400, 1)], [(row.start, row.month) for row in self.queries.by_seconds()])


if __name__ == "__main__":
    unittest.main()
