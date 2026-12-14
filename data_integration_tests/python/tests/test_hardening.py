import unittest
from datetime import datetime, timezone

from bson import ObjectId
from bson.int64 import Int64
from pymongo.errors import PyMongoError

from clients.complex.adapters.gl_mongo_adapter import GLMongoAdapter as ComplexAdapter
from clients.complex.client.graph_link_data_client import GraphLinkDataClient as ComplexClient
from clients.complex.client.graph_link_data import GLDbException as ComplexException
from clients.complex.inputs.product_input import ProductInput
from clients.users.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.users.client.graph_link_data_client import GraphLinkDataClient
from clients.users.enums.gl_sort_direction import GlSortDirection
from clients.users.enums.gl_user_sort_field import GlUserSortField
from clients.users.enums.user_status import UserStatus
from clients.users.inputs.address_filter import AddressFilter
from clients.users.inputs.gl_date_time_required_update import GlDateTimeRequiredUpdate
from clients.users.inputs.gl_find_users_options import GLFindUsersOptions
from clients.users.inputs.gl_float_filter import GlFloatFilter
from clients.users.inputs.gl_string_filter import GlStringFilter
from clients.users.inputs.gl_string_list_required_update import GlStringListRequiredUpdate
from clients.users.inputs.user_filter import UserFilter
from clients.users.inputs.user_input import UserInput
from clients.users.inputs.user_patch import UserPatch
from tests.mongo import connect, seed

BOB = "65f100000000000000000001"


def raw(name):
    return {"user_name": name, "status": "ACTIVE", "tags": [], "createdAt": datetime.fromtimestamp(0, timezone.utc)}


def user(created_at):
    return UserInput(name="zed", status=UserStatus.TRIAL, tags=[], created_at=created_at)


class HardeningTest(unittest.TestCase):
    """Edge cases of reads and writes that the feature tests do not reach."""

    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_hardening")
        cls.client = GraphLinkDataClient(GLMongoAdapter(cls.database))
        cls.users = cls.database["users"]

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)
        self.users.insert_many(seed()["users"])

    def names(self, filter=None):
        options = GLFindUsersOptions().sort(GlUserSortField.NAME, GlSortDirection.ASC)
        return [u.name for u in self.client.queries.find_users(filter, options)]

    def count(self):
        return self.client.queries.count_users()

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

    def test_a_limit_of_zero_returns_no_row(self):
        self.assertEqual([], self.client.queries.find_users(None, GLFindUsersOptions().limit(0)))

    def test_a_negative_limit_or_skip_is_refused_before_the_database(self):
        self.refused(lambda: self.client.queries.find_users(None, GLFindUsersOptions().limit(-1)))
        self.refused(lambda: self.client.queries.find_users(None, GLFindUsersOptions().skip(-1)))

    def test_pages_sorted_on_equal_values_cover_every_document_once(self):
        self.database.client.drop_database(self.database.name)
        self.users.insert_many([raw(f"u{i}") for i in range(50)])
        seen = set()
        for page in range(10):
            options = GLFindUsersOptions().sort(GlUserSortField.STATUS, GlSortDirection.ASC).skip(page * 5).limit(5)
            seen.update(u.name for u in self.client.queries.find_users(None, options))
        self.assertEqual(50, len(seen))

    def test_sorts_by_several_fields_in_call_order(self):
        self.users.insert_one({**raw("bob"), "age": 99.0})
        options = GLFindUsersOptions().sort(GlUserSortField.NAME, GlSortDirection.ASC).sort(GlUserSortField.AGE, GlSortDirection.DESC)
        self.assertEqual([99.0, 25.0], [u.age for u in self.client.queries.find_users(UserFilter(name="bob"), options)])

    def test_an_empty_embedded_filter_is_no_condition(self):
        self.assertEqual(["ann", "bob", "joe"], self.names(UserFilter(address=AddressFilter())))
        self.refused(lambda: self.client.mutations.delete_users(UserFilter(address=AddressFilter())))

    def test_an_empty_operator_filter_is_no_condition(self):
        self.assertEqual(["ann", "bob", "joe"], self.names(UserFilter(name=GlStringFilter())))
        self.refused(lambda: self.client.mutations.delete_users(UserFilter(name=GlStringFilter())))

    def test_an_empty_string_is_a_value_not_a_missing_condition(self):
        self.users.insert_one(raw(""))
        self.assertEqual([""], self.names(UserFilter(name="")))
        self.assertEqual(1, self.client.mutations.delete_users(UserFilter(name="")).deleted)
        self.assertEqual(3, self.count())

    def test_values_that_look_like_operators_are_compared(self):
        self.users.insert_many([raw("$gt"), raw("a.b")])
        self.assertEqual(["$gt"], self.names(UserFilter(name="$gt")))
        self.assertEqual(["a.b"], self.names(UserFilter(name=GlStringFilter(in_=["a.b"]))))
        self.client.mutations.ban_users(UserFilter(name="$gt"), UserPatch(name="$set"))
        self.assertEqual(["$set"], self.names(UserFilter(name="$set")))

    def test_regex_options_without_a_regex_are_refused_before_the_database(self):
        self.refused(lambda: self.names(UserFilter(name=GlStringFilter(regex_options="i"))))

    def test_reads_an_explicit_null_like_a_missing_field(self):
        self.users.insert_one({**raw("nil"), "age": None, "address": None})
        nil = self.client.queries.find_user(UserFilter(name="nil"))
        self.assertIsNone(nil.age)
        self.assertIsNone(nil.address)

    def test_is_null_also_finds_an_explicit_null(self):
        self.users.insert_one({**raw("nil"), "age": None})
        self.assertIn("nil", self.names(UserFilter(age=GlFloatFilter(is_null=True))))

    def test_ignores_fields_the_schema_does_not_declare(self):
        self.users.insert_one({**raw("old"), "legacy": {"x": 1}, "address": {"city": "Nice", "street": "x"}})
        self.assertEqual("Nice", self.client.queries.find_user(UserFilter(name="old")).address.city)

    def test_reads_a_float_stored_as_an_integer(self):
        self.users.insert_many([{**raw("int"), "age": 30}, {**raw("long"), "age": Int64(31)}])
        self.assertEqual(30.0, self.client.queries.find_user(UserFilter(name="int")).age)
        self.assertEqual(31.0, self.client.queries.find_user(UserFilter(name="long")).age)

    def test_a_value_of_the_wrong_type_names_the_field(self):
        self.users.insert_one(raw(42))
        with self.assertRaises(Exception) as caught:
            self.client.queries.find_users()
        self.assertIn("name", str(caught.exception))

    def test_a_missing_required_field_names_the_field(self):
        self.users.insert_one({"user_name": "broken", "tags": [], "createdAt": datetime.fromtimestamp(0, timezone.utc)})
        self.assertIn("status", str(self.refused(lambda: self.client.queries.find_user(UserFilter(name="broken")))))

    def test_an_unknown_enum_value_names_the_value(self):
        self.users.insert_one({**raw("enum"), "status": "DELETED"})
        self.assertIn("DELETED", str(self.refused(lambda: self.client.queries.find_user(UserFilter(name="enum")))))

    def test_writes_a_date_with_an_offset_as_the_same_instant(self):
        id_ = self.client.mutations.create_user(user("2026-04-01T12:00:00+02:00"))
        self.assertEqual("2026-04-01T10:00:00Z", self.client.queries.find_user(UserFilter(id=id_)).created_at)

    def test_keeps_the_milliseconds_of_a_date(self):
        id_ = self.client.mutations.create_user(user("2026-04-01T10:00:00.123Z"))
        self.assertEqual("2026-04-01T10:00:00.123Z", self.client.queries.find_user(UserFilter(id=id_)).created_at)

    def test_a_date_below_the_millisecond_is_refused_not_truncated(self):
        self.refused(lambda: self.client.mutations.create_user(user("2026-04-01T10:00:00.123456Z")))

    def test_a_date_without_an_offset_is_refused(self):
        self.refused(lambda: self.client.mutations.create_user(user("2026-04-01T10:00:00")))
        self.assertEqual(3, self.count())

    def test_a_text_that_is_no_date_is_refused(self):
        self.refused(lambda: self.client.mutations.create_user(user("yesterday")))
        self.assertEqual(3, self.count())

    def test_reads_a_date_before_1970(self):
        self.users.insert_one({**raw("old"), "createdAt": datetime(1969, 7, 20, 20, 17, tzinfo=timezone.utc)})
        self.assertEqual("1969-07-20T20:17:00Z", self.client.queries.find_user(UserFilter(name="old")).created_at)

    def test_a_malformed_id_is_refused(self):
        self.refused(lambda: self.client.queries.find_user(UserFilter(id="not-an-id")))

    def test_upserts_with_the_id_of_the_filter(self):
        id_ = str(ObjectId())
        result = self.client.mutations.save_user(UserFilter(id=id_), UserPatch(
            name="zed", status=UserStatus.TRIAL, created_at=GlDateTimeRequiredUpdate(set_on_insert="2026-04-01T10:00:00Z"),
            tags=GlStringListRequiredUpdate(set_on_insert=["new"])))
        self.assertEqual(id_, result.upserted_id)
        self.assertEqual("zed", self.client.queries.find_user(UserFilter(id=id_)).name)

    def test_an_upsert_that_inserts_a_document_it_cannot_read_back_is_refused(self):
        self.refused(lambda: self.client.mutations.save_user(UserFilter(name="zed"), UserPatch(name="zed")))
        self.assertEqual(3, self.count())

    def test_a_failed_batch_reports_the_ids_it_wrote(self):
        complex_client = ComplexClient(ComplexAdapter(self.database))
        cup = ProductInput(sku="cup", title="Cup", price="1.00", stock=1)
        pen = ProductInput(sku="pen", title="Pen", price="1.00", stock=1)
        with self.assertRaises(ComplexException) as raised:
            complex_client.mutations.create_products([pen, cup, cup])
        self.assertEqual(["pen", "cup"], raised.exception.written)
        self.assertEqual(["cup", "pen"], sorted(p.sku for p in complex_client.queries.find_products()))

    def test_pop_returns_null_when_nothing_matches(self):
        self.assertIsNone(self.client.mutations.pop_user(UserFilter(name="nobody")))
        self.assertEqual(3, self.count())

    def test_renaming_to_the_same_value_still_returns_the_document(self):
        self.assertEqual("bob", self.client.mutations.rename_user(UserFilter(id=BOB), UserPatch(name="bob")).name)


    def seed_names(self):
        self.users.delete_many({})
        missing = raw("x")
        del missing["user_name"]
        self.users.insert_many([raw("bob"), raw("ann"), raw(None), missing])

    def test_is_null_combines_with_ne(self):
        self.seed_names()
        self.assertEqual(["ann"], self.names(UserFilter(name=GlStringFilter(ne="bob", is_null=False))))

    def test_is_null_combines_with_eq(self):
        self.seed_names()
        self.assertEqual([], self.names(UserFilter(name=GlStringFilter(eq="bob", is_null=True))))

    def test_an_update_with_is_null_and_ne_leaves_the_excluded_document(self):
        self.seed_names()
        self.client.mutations.ban_users(UserFilter(name=GlStringFilter(ne="bob", is_null=False)), UserPatch(status=UserStatus.BANNED))
        self.assertEqual(["ann"], self.names(UserFilter(status=UserStatus.BANNED)))


if __name__ == "__main__":
    unittest.main()
