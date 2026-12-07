import unittest

from bson import ObjectId

from clients.complex.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.complex.client.graph_link_data_client import GraphLinkDataClient
from clients.complex.enums.gl_booking_sort_field import GlBookingSortField
from clients.complex.enums.gl_pop_from import GlPopFrom
from clients.complex.enums.gl_sort_direction import GlSortDirection
from clients.complex.inputs.booking_filter import BookingFilter
from clients.complex.inputs.booking_input import BookingInput
from clients.complex.inputs.booking_patch import BookingPatch
from clients.complex.inputs.booking_replace import BookingReplace
from clients.complex.inputs.gl_find_bookings_options import GLFindBookingsOptions
from tests.mongo import connect


def booking(label, code, floor, bed, nurse):
    return BookingInput.model_validate({
        "label": label, "ward": {"code": code, "floor": floor, "bed": None if bed is None else {"number": bed}}, "nurse": nurse})


def patch(value):
    return BookingPatch.model_validate(value)


def replace(value):
    return BookingReplace.model_validate(value)


def by_id(id_):
    return BookingFilter(id=id_)


class ColumnsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_columns")
        cls.client = GraphLinkDataClient(GLMongoAdapter(cls.database))

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)

    def create(self, *args):
        return self.client.mutations.create_booking(booking(*args))

    def stored(self, id_):
        return self.database["bookings"].find_one({"_id": ObjectId(id_)})

    def found(self, id_):
        return self.client.queries.find_bookings(by_id(id_))[0]

    def rooms(self, id_):
        return [stay.room for stay in self.found(id_).stays]

    def assertSubset(self, expected, actual):
        self.assertEqual(expected, {key: actual.get(key) for key in expected})

    def test_insert_writes_the_columns_of_the_parent(self):
        document = self.stored(self.create("a", "W1", 2, 7, {"name": "Ann", "shift": "night"}))
        self.assertSubset({"ward_c": "W1", "ward_floor": 2, "ward_bed_number": 7, "rn_name": "Ann", "rn_shift": "night"}, document)
        self.assertNotIn("ward", document)
        self.assertNotIn("nurse", document)

    def test_an_absent_optional_object_writes_nothing(self):
        id_ = self.create("a", "W1", None, None, None)
        document = self.stored(id_)
        self.assertFalse(any(key.startswith("rn_") for key in document))
        self.assertNotIn("ward_bed_number", document)
        read = self.found(id_)
        self.assertIsNone(read.nurse)
        self.assertIsNone(read.ward.bed)
        self.assertEqual("W1", read.ward.code)

    def test_reads_the_columns_back(self):
        read = self.found(self.create("a", "W1", 2, 7, {"name": "Ann"}))
        self.assertEqual(2, read.ward.floor)
        self.assertEqual(7, read.ward.bed.number)
        self.assertEqual("Ann", read.nurse.name)
        self.assertIsNone(read.nurse.shift)

    def test_filters_on_the_columns(self):
        self.create("a", "W1", 2, 7, {"name": "Ann"})
        self.create("b", "W2", 3, 8, None)
        find = self.client.queries.find_bookings
        self.assertEqual(1, len(find(BookingFilter.model_validate({"ward": {"code": "W2"}}))))
        self.assertEqual("a", find(BookingFilter.model_validate({"nurse": {"name": "Ann"}}))[0].label)
        self.assertEqual("b", find(BookingFilter.model_validate({"ward": {"bed": {"number": 8}}}))[0].label)

    def test_patches_the_columns(self):
        id_ = self.create("a", "W1", 2, 7, None)
        self.client.mutations.update_bookings(
            by_id(id_), patch({"ward": {"floor": 5, "bed": {"number": 9}}, "nurse": {"name": "Joy", "shift": "day"}}))
        self.assertSubset({"ward_floor": 5, "ward_bed_number": 9, "rn_shift": "day", "ward_c": "W1"}, self.stored(id_))

    def test_replaces_the_columns(self):
        id_ = self.create("a", "W1", 2, 7, {"name": "Ann", "shift": "night"})
        self.client.mutations.replace_bookings(by_id(id_), replace({"ward": {"code": "W9"}, "nurse": {"name": "Joy"}}))
        document = self.stored(id_)
        self.assertSubset({"ward_c": "W9", "rn_name": "Joy"}, document)
        for key in ["ward_floor", "ward_bed_number", "rn_shift"]:
            self.assertNotIn(key, document)
        read = self.found(id_)
        self.assertIsNone(read.ward.bed)
        self.assertEqual("Joy", read.nurse.name)

    def test_unsets_the_columns(self):
        id_ = self.create("a", "W1", 2, 7, {"name": "Ann", "shift": "night"})
        self.client.mutations.update_bookings(by_id(id_), patch({"nurseUpdate": {"unset": True}}))
        document = self.stored(id_)
        self.assertNotIn("rn_name", document)
        self.assertNotIn("rn_shift", document)
        self.assertEqual("W1", document["ward_c"])
        self.assertIsNone(self.found(id_).nurse)

    def test_sets_empties_and_unsets_a_list_of_embedded_documents(self):
        id_ = self.create("a", "W1", 2, 7, None)
        self.client.mutations.replace_bookings(by_id(id_), replace({"stays": [{"room": "1", "nights": 2}, {"room": "2"}]}))
        self.assertEqual(2, len(self.found(id_).stays))
        self.client.mutations.replace_bookings(by_id(id_), replace({"stays": []}))
        self.assertEqual([], self.found(id_).stays)
        self.assertIn("stays", self.stored(id_))
        self.client.mutations.update_bookings(by_id(id_), patch({"staysUpdate": {"unset": True}}))
        self.assertNotIn("stays", self.stored(id_))
        self.assertIsNone(self.found(id_).stays)

    def test_changes_a_list_of_embedded_documents_element_by_element(self):
        id_ = self.create("a", "W1", 2, 7, None)
        update = self.client.mutations.update_bookings
        update(by_id(id_), patch({"staysUpdate": {"push": {"room": "1", "nights": 2}}}))
        update(by_id(id_), patch({"staysUpdate": {"pushAll": [{"room": "2"}, {"room": "3", "nights": 1}]}}))
        self.assertEqual(["1", "2", "3"], self.rooms(id_))
        update(by_id(id_), patch({"staysUpdate": {"pop": GlPopFrom.FIRST}}))
        self.assertEqual(["2", "3"], self.rooms(id_))
        update(by_id(id_), patch({"staysUpdate": {"pull": {"nights": 1}}}))
        self.assertEqual(["2"], self.rooms(id_))
        update(by_id(id_), patch({"staysUpdate": {"pullAll": [{"room": "2"}]}}))
        self.assertEqual([], self.rooms(id_))

    def test_sorts_on_the_columns(self):
        self.create("a", "W2", 1, None, None)
        self.create("b", "W1", 1, None, None)
        sorted_ = self.client.queries.find_bookings(
            None, GLFindBookingsOptions().sort(GlBookingSortField.WARD_CODE, GlSortDirection.ASC))
        self.assertEqual(["b", "a"], [b.label for b in sorted_])
