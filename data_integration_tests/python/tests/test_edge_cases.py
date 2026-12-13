import unittest
from datetime import datetime, timezone
from decimal import Decimal

from bson import ObjectId
from bson.decimal128 import Decimal128
from bson.int64 import Int64
from pymongo.errors import PyMongoError

from clients.complex.adapters.gl_mongo_adapter import GLMongoAdapter as ComplexAdapter
from clients.complex.client.graph_link_data_client import GraphLinkDataClient as ComplexClient
from clients.complex.client.graph_link_data import GLDbErrorKind as ComplexKind, GLDbException as ComplexException
from clients.complex.client.graph_link_store import GLStore as ComplexStore
from clients.complex.inputs.counter_filter import CounterFilter
from clients.complex.inputs.counter_input import CounterInput
from clients.complex.inputs.counter_patch import CounterPatch
from clients.complex.inputs.customer_filter import CustomerFilter
from clients.complex.inputs.customer_input import CustomerInput
from clients.complex.inputs.customer_patch import CustomerPatch
from clients.complex.inputs.product_filter import ProductFilter
from clients.native.adapters.gl_mongo_adapter import GLMongoAdapter as QueryAdapter
from clients.native.client.graph_link_data_client import GraphLinkDataClient as QueryClient
from clients.nativew.adapters.gl_mongo_adapter import GLMongoAdapter as NativeAdapter
from clients.nativew.client.graph_link_data_client import GraphLinkDataClient as NativeClient
from clients.users.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.users.client.graph_link_data_client import GraphLinkDataClient
from clients.users.enums.gl_sort_direction import GlSortDirection
from clients.users.enums.gl_user_sort_field import GlUserSortField
from clients.users.enums.user_status import UserStatus
from clients.users.inputs.gl_find_users_options import GLFindUsersOptions
from clients.users.inputs.user_filter import UserFilter
from clients.users.inputs.user_input import UserInput
from clients.users.inputs.user_patch import UserPatch
from tests.mongo import connect, seed

ANN = "65f100000000000000000002"


def user(name, created_at="2026-04-01T10:00:00Z"):
    return UserInput(name=name, status=UserStatus.TRIAL, tags=[], created_at=created_at)


def raw_user(name):
    return {"user_name": name, "status": "ACTIVE", "tags": [], "createdAt": datetime.fromtimestamp(0, timezone.utc)}


def customer(name, born="1990-05-06"):
    return CustomerInput.model_validate({
        "fullName": name, "ratio": 0.5, "balance": "1.00", "since": "2025-01-01T00:00:00Z", "refs": [], "amounts": [],
        "status": "CLOSED", "priorities": [], "nicknames": [], "profile": {"first": name, "last": "z", "born": born},
        "addresses": []})


class EdgeCasesTest(unittest.TestCase):
    """Values a caller or another program can get wrong, on the users, complex and native-writes schemas."""

    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_edge_cases")
        cls.users = GraphLinkDataClient(GLMongoAdapter(cls.database))
        cls.complex = ComplexClient(ComplexAdapter(cls.database))
        cls.nativew = NativeClient(NativeAdapter(cls.database))
        cls.native = QueryClient(QueryAdapter(cls.database))

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)
        self.database["users"].insert_many(seed()["users"])

    def refused(self, call):
        """Refused by the generated code with a ValueError, not by the server."""
        try:
            call()
        except PyMongoError as error:
            self.fail(f"refused by the server, not by the client: {error!r}")
        except ValueError as error:
            if getattr(error, "kind", None) in ("DATABASE", "DUPLICATE_KEY"):
                self.fail(f"refused by the server, not by the client: {error!r}")
            return error
        except Exception as error:
            self.fail(f"refused with {type(error).__name__}, not ValueError: {error!r}")
        self.fail("expected a refusal")

    def fails_naming(self, field, call):
        try:
            result = call()
        except Exception as error:
            self.assertIn(field, str(error), repr(error))
            return
        self.fail(f"expected an error naming {field}, read {result!r}")

    def stored(self, collection, id):
        return self.database[collection].find_one({"_id": id})

    def user_count(self):
        return self.database["users"].count_documents({})

    # Users

    def test_sorts_by_id_descending_across_pages(self):
        self.database["users"].insert_many([raw_user("same") for _ in range(20)])
        expected = sorted((str(d["_id"]) for d in self.database["users"].find()), reverse=True)
        seen = []
        for page in range(5):
            options = GLFindUsersOptions().sort(GlUserSortField.ID, GlSortDirection.DESC).skip(page * 5).limit(5)
            seen += [u.id for u in self.users.queries.find_users(None, options)]
        self.assertEqual(expected, seen)

    def test_an_empty_batch_creates_nothing(self):
        self.assertEqual([], self.users.mutations.create_users([]))
        self.assertEqual(3, self.user_count())

    def test_impossible_calendar_dates_are_refused(self):
        for date in ["2026-02-30T10:00:00Z", "2026-04-31T10:00:00Z", "2026-13-01T10:00:00Z",
                     "2026-04-01T24:00:00Z", "2026-04-01T10:60:00Z", "2026-04-01T10:00:00+0200"]:
            with self.subTest(date=date):
                self.refused(lambda: self.users.mutations.create_user(user("zed", date)))
        self.assertEqual(3, self.user_count())

    def test_a_bad_date_in_a_patch_is_refused_before_the_database(self):
        before = self.stored("users", ObjectId(ANN))
        for date in ["yesterday", "2026-02-30T10:00:00Z"]:
            with self.subTest(date=date):
                self.refused(lambda: self.users.mutations.ban_users(
                    UserFilter(name="ann"), UserPatch.model_validate({"createdAt": date})))
        self.assertEqual(before, self.stored("users", ObjectId(ANN)))

    def test_a_malformed_id_in_a_filter_is_refused(self):
        self.refused(lambda: self.users.queries.find_users(UserFilter(id="bad")))
        self.refused(lambda: self.users.queries.find_users(UserFilter.model_validate({"id": {"in": ["bad"]}})))
        self.refused(lambda: self.users.mutations.delete_users(UserFilter.model_validate({"id": {"nin": ["bad"]}})))
        self.assertEqual(3, self.user_count())

    def test_a_date_stored_as_text_names_the_field(self):
        self.database["users"].insert_one({**raw_user("texted"), "createdAt": "2026-01-01T00:00:00Z"})
        self.fails_naming("createdAt", lambda: self.users.queries.find_user(UserFilter(name="texted")))

    def test_a_list_stored_as_a_value_names_the_field(self):
        self.database["users"].insert_one({**raw_user("flat"), "tags": "vip"})
        self.fails_naming("tags", lambda: self.users.queries.find_user(UserFilter(name="flat")))

    def test_an_embedded_document_stored_as_a_value_names_the_field(self):
        self.database["users"].insert_one({**raw_user("flat"), "address": "Paris"})
        self.fails_naming("address", lambda: self.users.queries.find_user(UserFilter(name="flat")))

    def test_an_upsert_counts_only_the_equalities_of_its_filter(self):
        patch = UserPatch.model_validate({"tags": [], "createdAt": "2026-04-01T10:00:00Z"})
        self.users.mutations.save_user(UserFilter.model_validate({"and": [{"name": "new"}, {"status": "TRIAL"}]}), patch)
        self.assertEqual(UserStatus.TRIAL, self.users.queries.find_user(UserFilter(name="new")).status)
        error = self.refused(lambda: self.users.mutations.save_user(
            UserFilter.model_validate({"name": "other", "status": {"in": ["TRIAL"]}}), patch))
        self.assertIn("status", str(error))
        self.assertEqual(0, self.database["users"].count_documents({"user_name": "other"}))

    # Complex: dates, references and decimals in filters and patches

    def test_bad_values_in_a_filter_are_refused(self):
        self.complex.mutations.create_customer(customer("ann"))
        for filter in [{"since": "yesterday"}, {"ownerRef": "bad"}, {"balance": "abc"},
                       {"since": {"gt": "2026-02-30T00:00:00Z"}}]:
            with self.subTest(filter=filter):
                self.refused(lambda: self.complex.queries.find_customers(CustomerFilter.model_validate(filter)))

    def test_bad_values_in_a_patch_are_refused_before_the_database(self):
        id = self.complex.mutations.create_customer(customer("ann"))
        before = self.stored("customers", ObjectId(id))
        for patch in [{"since": "yesterday"}, {"balance": "abc"}, {"balance": "1.2.3"}, {"ownerRef": "bad"},
                      {"profile": {"born": "1990-02-30"}}]:
            with self.subTest(patch=patch):
                self.refused(lambda: self.complex.mutations.update_customers(
                    CustomerFilter(id=id), CustomerPatch.model_validate(patch)))
        self.assertEqual(before, self.stored("customers", ObjectId(id)))

    def test_bad_birthdays_are_refused(self):
        for born in ["1990-02-30", "1990-13-01", "06/05/1990", "1990-05-06T00:00:00Z"]:
            with self.subTest(born=born):
                self.refused(lambda: self.complex.mutations.create_customer(customer("zed", born)))
        self.assertEqual(0, self.database["customers"].count_documents({}))

    def test_a_long_beyond_the_double_precision_reads_exactly_or_names_the_field(self):
        self.database["counters"].insert_one({"_id": 1, "hits": Int64(9007199254740993)})
        try:
            hits = self.complex.queries.find_counter(CounterFilter(id=1)).hits
        except Exception as error:
            self.assertIn("hits", str(error), repr(error))
            return
        self.assertEqual(9007199254740993, hits)

    def test_a_long_is_stored_as_a_64_bit_integer(self):
        self.complex.mutations.create_counter(CounterInput(id=2, hits=9000000000))
        self.assertEqual(1, self.database["counters"].count_documents({"_id": 2, "hits": {"$type": "long"}}))

    def test_a_small_long_is_stored_as_a_64_bit_integer(self):
        self.complex.mutations.create_counter(CounterInput(id=3, hits=5))
        self.complex.mutations.save_counter(CounterFilter(id=4), CounterPatch(hits=7))
        self.assertEqual(1, self.database["counters"].count_documents({"_id": 3, "hits": {"$type": "long"}}))
        self.assertEqual(1, self.database["counters"].count_documents({"_id": 4, "hits": {"$type": "long"}}))

    def test_a_long_written_in_a_native_command_is_stored_as_a_64_bit_integer(self):
        self.complex.mutations.create_counter(CounterInput(id=3, hits=1))
        self.complex.mutations.set_counter_hits(3)
        self.assertEqual(1, self.database["counters"].count_documents({"_id": 3, "hits": {"$type": "long", "$eq": 5}}))

    def test_a_long_literal_in_a_native_command_is_stored_as_a_64_bit_integer(self):
        counters = self.database["counters"]
        self.complex.mutations.create_counter(CounterInput(id=3, hits=1))
        self.complex.mutations.create_counter(CounterInput(id=4, hits=1))
        counters.insert_one({"_id": 5})
        self.complex.mutations.set_counter_hits_literal(3)
        self.complex.mutations.set_counter_hits_to(4, 6)
        self.complex.mutations.inc_counter_hits_literal(5)
        self.complex.mutations.upsert_counter_hits_literal(6)
        for id, hits in ((3, 5), (4, 6), (5, 2), (6, 7)):
            self.assertEqual(1, counters.count_documents({"_id": id, "hits": {"$type": "long", "$eq": hits}}), id)

    def test_a_whole_number_float_is_stored_as_a_double(self):
        self.complex.mutations.create_customer(CustomerInput.model_validate({**customer("ann").model_dump(by_alias=True), "ratio": 2}))
        self.assertEqual(1, self.database["customers"].count_documents({"ratio": {"$type": "double"}}))

    def test_an_int_is_stored_as_a_32_bit_integer(self):
        self.complex.mutations.create_counter(CounterInput(id=7, hits=1))
        self.assertEqual(1, self.database["counters"].count_documents({"_id": {"$type": "int"}}))

    def test_an_int_beyond_32_bits_is_refused(self):
        for value in (3000000000, -2147483649):
            with self.assertRaises(ComplexException) as raised:
                ComplexStore.whole(value)
            self.assertEqual(ComplexKind.INVALID_ARGUMENT, raised.exception.kind)

    def test_a_long_written_from_an_int_argument_is_stored_as_a_64_bit_integer(self):
        self.complex.mutations.create_counter(CounterInput(id=3, hits=1))
        self.complex.mutations.add_counter_hits(3, 4)
        self.assertEqual(1, self.database["counters"].count_documents({"_id": 3, "hits": {"$type": "long", "$eq": 5}}))

    def test_an_upserted_long_from_the_filter_is_stored_as_a_64_bit_integer(self):
        self.complex.mutations.upsert_counter_by_hits(8)
        self.assertEqual(1, self.database["counters"].count_documents({"_id": 8, "hits": {"$type": "long", "$eq": 5}}))

    def test_an_int_beyond_32_bits_reads_exactly_or_names_the_field(self):
        self.database["Product"].insert_one({"_id": "p", "title": "t", "price": Decimal128("1.00"), "stock": Int64(3000000000)})
        try:
            stock = self.complex.queries.find_product(ProductFilter(sku="p")).stock
        except Exception as error:
            self.assertIn("stock", str(error), repr(error))
            return
        self.assertEqual(3000000000, stock)

    def test_a_decimal_stored_as_a_double_reads_or_names_the_field(self):
        self.database["Product"].insert_one({"_id": "p", "title": "t", "price": 1.5, "stock": 1})
        try:
            price = self.complex.queries.find_product(ProductFilter(sku="p")).price
        except Exception as error:
            self.assertIn("price", str(error), repr(error))
            return
        self.assertEqual(Decimal("1.5"), Decimal(price))

    # Native writes

    def test_a_string_argument_of_a_pipeline_update_is_a_literal(self):
        job = ObjectId()
        self.database["jobs"].insert_one({"_id": job, "status": "PENDING", "rank": 1})
        for worker in ["$status", "$$ROOT", "$$NOW"]:
            with self.subTest(worker=worker):
                self.nativew.mutations.assign_worker(str(job), worker)
                stored = self.stored("jobs", job).get("worker")
                self.assertEqual(worker, stored, f'"{worker}" was evaluated by the pipeline and stored {stored!r}')


    # Native queries

    def orders(self):
        self.database["orders"].insert_many([
            {"_id": ObjectId(), "customerId": "c1", "status": "PAID", "amount": 7.5},
            {"_id": ObjectId(), "customerId": "c2", "status": "NEW", "amount": 15.0}])

    def test_a_string_argument_of_any_aggregation_stage_is_a_literal(self):
        self.orders()
        evaluated = []

        def check(stage, read, expected):
            try:
                got = read()
            except Exception as error:
                got = f"error {error}"
            if got != expected:
                evaluated.append(f"{stage} {got}")

        for s in ["$status", "$$ROOT"]:
            check(f"$facet {s}", lambda: [e.x for r in self.native.queries.echo_facet(s) for e in r.a], [s, s])
            check(f"$lookup let {s}", lambda: [e.x for r in self.native.queries.echo_lookup(s) for e in r.o], [s, s, s, s])
            check(f"$setWindowFields {s}", lambda: [e.x for e in self.native.queries.echo_window(s)], [s, s])
            check(f"$unionWith {s}", lambda: [e.x for e in self.native.queries.echo_union(s)], [s, s])
            check(f"$sortByCount {s}", lambda: [(c.key, c.count) for c in self.native.queries.count_by(s)], [(s, 2)])
        self.assertEqual([], evaluated, "arguments read as field paths")

    def test_a_list_argument_is_the_boundaries_of_a_bucket_stage(self):
        self.orders()
        buckets = self.native.queries.amount_buckets([0.0, 10.0, 20.0])
        self.assertEqual([(0.0, 1), (10.0, 1)], [(b.low, b.count) for b in buckets])

    # Numbers

    def test_an_int_with_a_fraction_is_refused_before_the_database(self):
        def with_score(**extra):
            return CustomerInput.model_validate({**customer("ann").model_dump(by_alias=True), **extra})
        self.refused(lambda: self.complex.mutations.create_customer(with_score(score=1.5)))
        self.refused(lambda: self.complex.mutations.create_customer(with_score(matrix=[[1, 2.5]])))
        self.assertEqual(0, self.database["customers"].count_documents({}))
        id = self.complex.mutations.create_customer(customer("ann"))
        before = self.stored("customers", ObjectId(id))
        self.refused(lambda: self.complex.mutations.update_customers(CustomerFilter(id=id), CustomerPatch.model_validate({"score": 2.5})))
        self.assertEqual(before, self.stored("customers", ObjectId(id)))

    def test_nan_and_infinities_are_refused_before_the_database(self):
        bad = [float("nan"), float("inf"), float("-inf")]
        for ratio in bad:
            self.refused(lambda: self.complex.mutations.create_customer(
                CustomerInput.model_validate({**customer("ann").model_dump(by_alias=True), "ratio": ratio})))
        self.assertEqual(0, self.database["customers"].count_documents({}))
        id = self.complex.mutations.create_customer(customer("ann"))
        before = self.stored("customers", ObjectId(id))
        for ratio in bad:
            self.refused(lambda: self.complex.mutations.update_customers(CustomerFilter(id=id), CustomerPatch(ratio=ratio)))
        self.assertEqual(before, self.stored("customers", ObjectId(id)))


if __name__ == "__main__":
    unittest.main()
