import unittest
from datetime import datetime

from bson import ObjectId

from clients.users.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.users.client.graph_link_data_client import GraphLinkDataClient
from clients.users.enums.gl_pop_from import GlPopFrom
from clients.users.enums.gl_sort_direction import GlSortDirection
from clients.users.enums.gl_user_sort_field import GlUserSortField
from clients.users.enums.user_status import UserStatus
from clients.users.inputs.address_input import AddressInput
from clients.users.inputs.address_patch import AddressPatch
from clients.users.inputs.gl_date_time_required_update import GlDateTimeRequiredUpdate
from clients.users.inputs.gl_float_filter import GlFloatFilter
from clients.users.inputs.gl_float_update import GlFloatUpdate
from clients.users.inputs.gl_pop_user_options import GLPopUserOptions
from clients.users.inputs.gl_string_filter import GlStringFilter
from clients.users.inputs.gl_string_list_required_update import GlStringListRequiredUpdate
from clients.users.inputs.gl_string_update import GlStringUpdate
from clients.users.inputs.user_filter import UserFilter
from clients.users.inputs.user_input import UserInput
from clients.users.inputs.user_patch import UserPatch
from tests.mongo import connect, seed

BOB = "65f100000000000000000001"
DATE = "2026-04-01T10:00:00Z"


def named(name):
    return UserFilter(name=name)


def user_input(name):
    return UserInput(name=name, status=UserStatus.TRIAL, tags=["a"], created_at=DATE)


class GeneratedWritesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_writes")
        cls.client = GraphLinkDataClient(GLMongoAdapter(cls.database))
        cls.users = cls.database["users"]

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)
        self.users.insert_many(seed()["users"])

    def stored(self, name):
        return self.users.find_one({"user_name": name})

    def count(self, filter=None):
        return self.client.queries.count_users(filter)

    def test_creates_one(self):
        id_ = self.client.mutations.create_user(
            UserInput(name="zed", status=UserStatus.ACTIVE, tags=[], address=AddressInput(city="Nice"), created_at=DATE))
        found = self.client.queries.find_user(UserFilter(id=id_))
        self.assertEqual("zed", found.name)
        self.assertEqual("Nice", found.address.city)
        document = self.stored("zed")
        self.assertIsInstance(document["_id"], ObjectId)
        self.assertIsInstance(document["createdAt"], datetime)
        self.assertNotIn("age", document)
        self.assertNotIn("zip", document["address"])

    def test_creates_many(self):
        ids = self.client.mutations.create_users([user_input("x"), user_input("y")])
        self.assertEqual("y", self.client.queries.find_user(UserFilter(id=ids[1])).name)
        self.assertEqual([], self.client.mutations.create_users([]))
        self.assertEqual(5, self.count())

    def test_updates_many(self):
        result = self.client.mutations.ban_users(UserFilter(age=GlFloatFilter(gte=18)), UserPatch(
            status=UserStatus.BANNED,
            age=GlFloatUpdate(inc=1),
            tags=GlStringListRequiredUpdate(push_all=["x", "y"]),
            created_at=GlDateTimeRequiredUpdate(max="2027-01-01T00:00:00Z"),
            address=AddressPatch(zip="1000"),
        ))
        self.assertEqual(2, result.matched)
        self.assertEqual(2, result.modified)
        bob = self.client.queries.find_user(named("bob"))
        self.assertEqual(26, bob.age)
        self.assertEqual(UserStatus.BANNED, bob.status)
        self.assertEqual(["vip", "x", "y"], bob.tags)
        self.assertEqual("Paris", bob.address.city)
        self.assertEqual("1000", bob.address.zip)
        self.assertEqual("2027-01-01T00:00:00Z", bob.created_at)

    def test_removes_from_lists_and_unsets(self):
        self.client.mutations.ban_users(named("bob"), UserPatch(
            name=GlStringUpdate(unset=True), tags=GlStringListRequiredUpdate(pop=GlPopFrom.LAST)))
        bob = self.client.queries.find_user(UserFilter(id=BOB))
        self.assertIsNone(bob.name)
        self.assertEqual([], bob.tags)

    def test_upserts(self):
        patch = UserPatch(status=UserStatus.TRIAL, created_at=GlDateTimeRequiredUpdate(set_on_insert=DATE),
                          tags=GlStringListRequiredUpdate(set_on_insert=["new"]))
        inserted = self.client.mutations.save_user(named("zed"), patch)
        self.assertEqual(0, inserted.matched)
        self.assertEqual("zed", self.client.queries.find_user(UserFilter(id=inserted.upserted_id)).name)
        matched = self.client.mutations.save_user(named("zed"), patch)
        self.assertEqual(1, matched.matched)
        self.assertIsNone(matched.upserted_id)

    def test_refuses_unknown_members_instead_of_dropping_their_condition(self):
        before = self.users.count_documents({})
        for build in (
            lambda: UserFilter.model_validate({"name": "bob", "ageFilter": {"lt": 18}}),
            lambda: UserFilter.model_validate({"name": "bob", "age": {"gtt": 18}}),
            lambda: UserFilter.model_validate({"or": [{"nmae": "bob"}]}),
            lambda: UserPatch.model_validate({"agee": 3}),
        ):
            with self.assertRaises(ValueError):
                build()
        self.assertEqual(before, self.users.count_documents({}))

    def test_deletes(self):
        self.assertEqual(1, self.client.mutations.delete_users(named("joe")).deleted)
        self.assertEqual(2, self.count())

    def test_updates_and_returns_one(self):
        self.assertEqual("robert", self.client.mutations.rename_user(UserFilter(id=BOB), UserPatch(name="robert")).name)
        self.assertIsNone(self.client.mutations.rename_user(named("nobody"), UserPatch(name="x")))

    def test_pops_one_in_sort_order(self):
        popped = self.client.mutations.pop_user(UserFilter(age=GlFloatFilter(gt=0)),
                                                GLPopUserOptions().sort(GlUserSortField.AGE, GlSortDirection.DESC))
        self.assertEqual("ann", popped.name)
        self.assertEqual(2, self.count())

    def test_refuses_to_write_without_a_filter(self):
        for filter in [UserFilter(), UserFilter(name=None), UserFilter(and_=[]), UserFilter(and_=[UserFilter()]),
                       UserFilter(or_=[named("bob"), named(None)])]:
            with self.assertRaisesRegex(ValueError, "matches every document"):
                self.client.mutations.delete_users(filter)
        self.assertEqual(3, self.count())

    def test_refuses_to_write_with_a_filter_that_matches_every_document(self):
        excluding_none = UserFilter(name=GlStringFilter(nin=[]))
        nothing = UserFilter(name=GlStringFilter(in_=[]))
        for filter in [excluding_none, UserFilter(and_=[excluding_none]), UserFilter(or_=[named("bob"), excluding_none]),
                       UserFilter(not_=nothing), UserFilter(not_=UserFilter(or_=[]))]:
            with self.assertRaisesRegex(ValueError, "matches every document"):
                self.client.mutations.delete_users(filter)
        self.assertEqual(3, self.count())
        self.assertEqual(3, self.count(excluding_none))

    def test_writes_when_another_condition_narrows_the_filter(self):
        self.assertEqual(0, self.client.mutations.delete_users(
            UserFilter(not_=named("bob"), name=GlStringFilter(in_=[]))).deleted)
        self.assertEqual(0, self.client.mutations.delete_users(UserFilter(not_=UserFilter())).deleted)
        self.assertEqual(1, self.client.mutations.delete_users(
            UserFilter(name=GlStringFilter(eq="bob", nin=[]))).deleted)
        self.assertEqual(2, self.count())

    def test_refuses_a_patch_that_cannot_be_applied(self):
        with self.assertRaisesRegex(ValueError, "changes nothing"):
            self.client.mutations.ban_users(named("bob"), UserPatch())
        with self.assertRaisesRegex(ValueError, "only applies to an upsert"):
            self.client.mutations.ban_users(named("bob"), UserPatch(age=GlFloatUpdate(set_on_insert=1)))
        self.assertEqual(25, self.client.queries.find_user(named("bob")).age)
