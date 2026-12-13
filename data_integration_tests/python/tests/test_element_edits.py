import unittest

from clients.complex.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.complex.client.graph_link_data_client import GraphLinkDataClient
from clients.complex.inputs.basket_filter import BasketFilter
from clients.complex.inputs.basket_patch import BasketPatch
from clients.complex.inputs.booking_filter import BookingFilter
from clients.complex.inputs.booking_input import BookingInput
from clients.complex.inputs.booking_patch import BookingPatch
from clients.complex.inputs.order_filter import OrderFilter
from clients.complex.inputs.order_input import OrderInput
from clients.complex.inputs.order_patch import OrderPatch
from tests.mongo import connect


def line(sku, qty, price):
    return {"sku": sku, "qty": qty, "price": price}


def edit(filter_, patch, **rest):
    return OrderPatch.model_validate({"lines": {"update": {"filter": filter_, "patch": patch}}, **rest})


class ElementEditsTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_element_edits")
        cls.client = GraphLinkDataClient(GLMongoAdapter(cls.database))

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)
        self.id = self.client.mutations.create_order(OrderInput.model_validate({
            "customerId": "65f100000000000000000001", "createdAt": "2026-01-01T10:00:00Z", "state": "DRAFT",
            "lines": [line("A1", 1, "10.00"), line("B2", 5, "20.00"), line("A1", 3, "30.00")]}))

    def update(self, patch):
        return self.client.mutations.update_orders(OrderFilter(id=self.id), patch)

    def order(self):
        return self.database["orders"].find_one({})

    def quantities(self):
        return [item["qty"] for item in self.order()["lines"]]

    def test_changes_one_matching_element(self):
        self.assertEqual(1, self.update(edit({"sku": "B2"}, {"qty": 9})).modified)
        self.assertEqual([1, 9, 3], self.quantities())

    def test_changes_every_matching_element(self):
        self.update(edit({"sku": "A1"}, {"qty": 9}))
        self.assertEqual([9, 5, 9], self.quantities())

    def test_changes_nothing_when_no_element_matches(self):
        result = self.update(edit({"sku": "ZZ"}, {"qty": 9}))
        self.assertEqual((1, 0), (result.matched, result.modified))
        self.assertEqual([1, 5, 3], self.quantities())

    def test_changes_every_element(self):
        self.update(OrderPatch.model_validate({"lines": {"updateAll": {"qty": 7}}}))
        self.assertEqual([7, 7, 7], self.quantities())

    def test_changes_the_parent_and_its_elements_in_one_write(self):
        self.update(edit({"sku": "B2"}, {"qty": 2}, state="PAID"))
        self.assertEqual([1, 2, 3], self.quantities())
        self.assertEqual("PAID", self.order()["state"])

    def test_increments_an_element(self):
        self.update(edit({"sku": "B2"}, {"price": {"inc": "1.50"}}))
        self.assertEqual(["10.00", "21.50", "30.00"], [str(l["price"]) for l in self.order()["lines"]])

    def test_the_element_filter_takes_operators_and_logic(self):
        self.update(edit({"qty": {"gt": 2}}, {"qty": 0}))
        self.assertEqual([1, 0, 0], self.quantities())
        self.update(edit({"or": [{"sku": "B2"}, {"qty": 1}]}, {"qty": 8}))
        self.assertEqual([8, 8, 0], self.quantities())

    def test_findandmodify_takes_an_element_edit(self):
        changed = self.client.mutations.update_order(OrderFilter(id=self.id), edit({"sku": "B2"}, {"qty": 6}))
        self.assertEqual(6, changed.lines[1].qty)

    def test_edits_nest_and_use_stored_names(self):
        booking = self.client.mutations.create_booking(BookingInput.model_validate({"label": "a", "ward": {"code": "W1"}}))
        self.client.mutations.update_bookings(BookingFilter(id=booking), BookingPatch.model_validate({"stays": [
            {"room": "r1", "guests": [{"name": "ann", "age": 30}, {"name": "bob", "age": 40}]},
            {"room": "r2", "guests": [{"name": "ann", "age": 50}]}]}))
        self.client.mutations.update_bookings(BookingFilter(id=booking), BookingPatch.model_validate({"stays": {"update": {
            "filter": {"room": "r1"},
            "patch": {"guests": {"update": {"filter": {"name": "ann"}, "patch": {"name": "amy", "age": 31}}}}}}}))
        stays = self.database["bookings"].find_one({})["stays"]
        self.assertEqual([["amy", "bob"], ["ann"]], [[guest["n"] for guest in stay["guests"]] for stay in stays])
        self.assertEqual({"n": "amy", "age": 31}, stays[0]["guests"][0])
        self.assertEqual({"n": "bob", "age": 40}, stays[0]["guests"][1])
        self.assertEqual({"n": "ann", "age": 50}, stays[1]["guests"][0])

    def refused(self, message, build):
        with self.assertRaisesRegex(ValueError, message):
            self.update(build())
        self.assertEqual([1, 5, 3], self.quantities())

    def test_an_empty_element_filter_is_refused(self):
        self.refused("element filter of 'lines' is empty", lambda: edit({}, {"qty": 9}))

    def test_an_empty_element_patch_is_refused(self):
        self.refused("element patch of 'lines' changes nothing", lambda: edit({"sku": "A1"}, {}))

    def test_one_operator_per_list(self):
        changed = {"filter": {"sku": "A1"}, "patch": {"qty": 9}}
        self.refused("changes 'lines' twice", lambda: OrderPatch.model_validate(
            {"lines": {"push": line("C3", 1, "1.00"), "update": changed}}))
        with self.assertRaises(ValueError):
            OrderPatch.model_validate({"lines": [line("C3", 1, "1.00")], "linesUpdate": {"update": changed}})
        self.assertEqual([1, 5, 3], self.quantities())

    def test_set_on_insert_cannot_change_an_element(self):
        self.refused("setOnInsert cannot change an element", lambda: edit({"sku": "A1"}, {"qty": {"setOnInsert": 1}}))

    def test_an_element_edit_on_an_optional_list_skips_a_document_without_it(self):
        baskets = self.database["baskets"]
        stored = lambda sku, qty: {"sku": sku, "qty": qty}
        baskets.insert_many([
            {"_id": 1, "owner": "o", "status": "NEW", "lines": [stored("A1", 1), stored("B2", 2)]},
            {"_id": 2, "owner": "o", "status": "NEW"},
            {"_id": 3, "owner": "o", "status": "NEW", "lines": None},
            {"_id": 4, "owner": "o", "status": "NEW", "lines": [stored("A1", 3)]},
        ])

        def quantities():
            return [None if b.get("lines") is None else [l["qty"] for l in b["lines"]] for b in baskets.find({})]

        everything = self.client.mutations.update_baskets(BasketFilter(owner="o"), BasketPatch.model_validate(
            {"status": "DONE", "lines": {"updateAll": {"qty": 7}}}))
        self.assertEqual((2, 2), (everything.matched, everything.modified))
        self.assertEqual([[7, 7], None, None, [7]], quantities())
        self.assertEqual(["DONE", "NEW", "NEW", "DONE"], [b["status"] for b in baskets.find({})])

        some = self.client.mutations.update_baskets(BasketFilter(owner="o"), BasketPatch.model_validate(
            {"lines": {"update": {"filter": {"sku": "A1"}, "patch": {"qty": 1}}}}))
        self.assertEqual((2, 2), (some.matched, some.modified))
        self.assertEqual([[1, 7], None, None, [1]], quantities())

    def test_an_upsert_refuses_an_element_edit(self):
        patch = BasketPatch.model_validate({"lines": {"updateAll": {"qty": 7}}})
        with self.assertRaisesRegex(ValueError, "save_baskets: an element edit cannot be inserted; use an update for 'lines'"):
            self.client.mutations.save_baskets(BasketFilter(owner="o"), patch)
        self.assertEqual(0, self.database["baskets"].count_documents({}))
