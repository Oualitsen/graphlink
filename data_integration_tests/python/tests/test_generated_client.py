import unittest

from clients.users.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.users.client.graph_link_data_client import GraphLinkDataClient
from clients.users.enums.gl_sort_direction import GlSortDirection
from clients.users.enums.gl_user_sort_field import GlUserSortField
from clients.users.enums.user_status import UserStatus
from clients.users.inputs.address_filter import AddressFilter
from clients.users.inputs.gl_find_user_options import GLFindUserOptions
from clients.users.inputs.gl_find_users_options import GLFindUsersOptions
from clients.users.inputs.gl_float_filter import GlFloatFilter
from clients.users.inputs.gl_string_filter import GlStringFilter
from clients.users.inputs.gl_string_list_filter import GlStringListFilter
from clients.users.inputs.gl_user_status_filter import GlUserStatusFilter
from clients.users.inputs.glid_filter import GlidFilter
from clients.users.inputs.user_filter import UserFilter
from tests.mongo import connect, seed

BOB = "65f100000000000000000001"


class GeneratedClientTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_client")
        cls.database.client.drop_database(cls.database.name)
        cls.database["users"].insert_many(seed()["users"])
        cls.client = GraphLinkDataClient(GLMongoAdapter(cls.database))

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def names(self, filter):
        sorted_ = GLFindUsersOptions().sort(GlUserSortField.NAME, GlSortDirection.ASC)
        return [user.name for user in self.client.queries.find_users(filter, sorted_)]

    def test_finds_everything_decoded(self):
        users = self.client.queries.find_users()
        self.assertEqual(3, len(users))
        bob = next(user for user in users if user.id == BOB)
        self.assertEqual("bob", bob.name)
        self.assertEqual(UserStatus.ACTIVE, bob.status)
        self.assertEqual("Paris", bob.address.city)
        self.assertEqual("2026-01-01T10:00:00Z", bob.created_at)

    def test_filters_by_equality_and_id(self):
        self.assertEqual(["ann"], self.names(UserFilter(name="ann")))
        self.assertEqual(["bob"], self.names(UserFilter(id=BOB)))
        self.assertEqual(["ann", "joe"], self.names(UserFilter(id_filter=GlidFilter(ne=BOB))))

    def test_filters_with_operators(self):
        self.assertEqual(["bob"], self.names(UserFilter(
            status_filter=GlUserStatusFilter(in_=[UserStatus.ACTIVE, UserStatus.TRIAL]), age_filter=GlFloatFilter(gte=18, lt=30))))
        self.assertEqual(["bob"], self.names(UserFilter(age=25, age_filter=GlFloatFilter(gt=10))))
        self.assertEqual(["ann"], self.names(UserFilter(name_filter=GlStringFilter(regex="^an"))))
        self.assertEqual([], self.names(UserFilter(status_filter=GlUserStatusFilter(in_=[]))))

    def test_filters_lists_and_embedded_documents(self):
        self.assertEqual(["bob"], self.names(UserFilter(tags="vip")))
        self.assertEqual(["ann"], self.names(UserFilter(tags_filter=GlStringListFilter(size=0))))
        self.assertEqual(["ann"], self.names(UserFilter(address=AddressFilter(city="Lyon"))))

    def test_combines_filters(self):
        vip = UserFilter(tags="vip")
        in_lyon = UserFilter(address=AddressFilter(city="Lyon"))
        self.assertEqual(["ann", "bob"], self.names(UserFilter(or_=[vip, in_lyon])))
        self.assertEqual(["joe"], self.names(UserFilter(not_=UserFilter(or_=[vip, in_lyon]))))
        self.assertEqual([], self.names(UserFilter(and_=[vip, in_lyon])))
        self.assertEqual([], self.names(UserFilter(or_=[])))

    def test_pages(self):
        page = self.client.queries.find_users(
            None, GLFindUsersOptions().sort(GlUserSortField.CREATED_AT, GlSortDirection.DESC).limit(1).skip(1))
        self.assertEqual(["ann"], [user.name for user in page])

    def test_finds_one(self):
        self.assertEqual("bob", self.client.queries.find_user(UserFilter(name="bob")).name)
        self.assertIsNone(self.client.queries.find_user(UserFilter(name="nobody")))
        with self.assertRaisesRegex(ValueError, "more than one match"):
            self.client.queries.find_user(UserFilter())
        youngest = self.client.queries.find_user(UserFilter(), GLFindUserOptions().sort(GlUserSortField.AGE, GlSortDirection.ASC))
        self.assertEqual("joe", youngest.name)

    def test_counts_and_checks(self):
        self.assertEqual(3, self.client.queries.count_users())
        self.assertEqual(1, self.client.queries.count_users(UserFilter(status=UserStatus.BANNED)))
        self.assertTrue(self.client.queries.has_user(UserFilter(name="bob")))

    def test_fetches_only_the_selection(self):
        self.assertEqual("bob", self.client.queries.user_names(UserFilter(id=BOB))[0].name)
