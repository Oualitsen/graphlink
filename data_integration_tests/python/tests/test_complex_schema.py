import unittest
from datetime import datetime

from bson import Decimal128, ObjectId

from clients.complex.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.complex.client.graph_link_data_client import GraphLinkDataClient
from clients.complex.enums.gl_customer_sort_field import GlCustomerSortField
from clients.complex.enums.gl_sort_direction import GlSortDirection
from clients.complex.enums.order_state import OrderState
from clients.complex.enums.phone_kind import PhoneKind
from clients.complex.enums.priority import Priority
from clients.complex.inputs.counter_filter import CounterFilter
from clients.complex.inputs.counter_input import CounterInput
from clients.complex.inputs.counter_patch import CounterPatch
from clients.complex.inputs.customer_filter import CustomerFilter
from clients.complex.inputs.customer_input import CustomerInput
from clients.complex.inputs.customer_patch import CustomerPatch
from clients.complex.inputs.customer_replace import CustomerReplace
from clients.complex.inputs.document_filter import DocumentFilter
from clients.complex.inputs.document_input import DocumentInput
from clients.complex.inputs.document_patch import DocumentPatch
from clients.complex.inputs.gl_find_customers_options import GLFindCustomersOptions
from clients.complex.inputs.order_filter import OrderFilter
from clients.complex.inputs.order_input import OrderInput
from clients.complex.inputs.order_patch import OrderPatch
from clients.complex.inputs.product_filter import ProductFilter
from clients.complex.inputs.product_input import ProductInput
from clients.complex.inputs.product_patch import ProductPatch
from tests.mongo import connect

REF_1 = "65f100000000000000000101"
REF_2 = "65f100000000000000000102"
REF_3 = "65f100000000000000000103"
SINCE = "2026-04-01T10:00:00Z"
AWKWARD = ["class", "query", "prefix", "update", "tag", "value", "key", "filter", "options", "result", "operators",
           "document", "variables", "adapter", "sort"]


def minimal(name):
    return {"fullName": name, "ratio": 0.5, "balance": "1.00", "since": "2025-01-01T00:00:00Z", "refs": [], "amounts": [],
            "status": "CLOSED", "priorities": [], "nicknames": [], "profile": {"first": name, "last": "z"}, "addresses": []}


def ann_input():
    return {
        **minimal("ann"),
        **{field: f"{field}-v" for field in AWKWARD},
        "default": True, "new": 7, "limit": 3, "skip": 4,
        "score": 10, "big": 9000000000, "ratio": 1.5, "balance": "12.50", "cents": 150, "day": "2026-03-15", "since": SINCE,
        "ownerRef": REF_1, "refs": [REF_1, REF_2], "friendIds": ["f1", "f2"], "amounts": ["1.5", "2.25"],
        "days": ["2026-01-01", "2026-02-01"], "status": "ACTIVE", "maybeStatus": "SUSPENDED", "priorities": ["LOW", "HIGH"],
        "nicknames": ["a", None], "matrix": [[1, 2], [3]], "shapes": [[{"x": 1, "y": 2}]],
        "profile": {"first": "Ann", "last": "Lee", "born": "1990-05-06", "contact": {
            "email": "ann@example.com", "phones": [{"number": "1", "kind": "MOBILE"}, {"number": "2", "kind": "HOME"}]}},
        "previous": {"city": "Nice", "geo": {"lat": 43.7, "lng": 7.2}},
        "addresses": [{"city": "Paris", "zip": "75"}, {"city": "Lyon", "zip": "69", "labels": ["work"]}],
        "tree": {"label": "root", "children": [{"label": "child", "children": [{"label": "leaf"}]}]},
    }


def where(value):
    return CustomerFilter.model_validate(value)


def change(value):
    return CustomerPatch.model_validate(value)


class ComplexSchemaTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_complex")
        cls.client = GraphLinkDataClient(GLMongoAdapter(cls.database))

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)
        self.ann = self.client.mutations.create_customer(CustomerInput.model_validate(ann_input()))
        self.bob = self.client.mutations.create_customer(CustomerInput.model_validate(minimal("bob")))

    def customer(self, id_):
        return self.client.queries.find_customer(CustomerFilter(id=id_))

    def dumped(self, id_):
        return self.customer(id_).model_dump(by_alias=True)

    def stored(self, id_):
        return self.database["customers"].find_one({"_id": ObjectId(id_)})

    def names(self, value):
        options = GLFindCustomersOptions().sort(GlCustomerSortField.NAME, GlSortDirection.ASC)
        return [c.name for c in self.client.queries.find_customers(where(value), options)]

    def matches_ann(self, value):
        self.assertEqual(["ann"], self.names(value), where(value).to_store())

    def assertSubset(self, expected, actual):
        self.assertEqual(expected, {key: actual.get(key) for key in expected})

    def test_stores_every_type_as_its_own_bson_type(self):
        document = self.stored(self.ann)
        self.assertEqual("ann", document["full_name"])
        self.assertEqual(ObjectId(REF_1), document["ownerRef"])
        self.assertEqual([ObjectId(REF_1), ObjectId(REF_2)], document["refs"])
        self.assertEqual(Decimal128("12.50"), document["balance"])
        self.assertEqual(Decimal128("150"), document["cents"])
        self.assertIsInstance(document["since"], datetime)
        self.assertEqual("2026-03-15", document["day"])
        self.assertIsInstance(document["profile"]["born"], datetime)
        self.assertEqual("Lee", document["profile"]["last_name"])
        self.assertEqual("Nice", document["previous"]["town"])
        self.assertEqual(9000000000, document["big"])

    def test_stores_fields_with_awkward_names(self):
        document = self.stored(self.ann)
        for field in AWKWARD:
            self.assertEqual(f"{field}-v", document[field], field)

    def test_reads_back_what_was_written(self):
        found = self.dumped(self.ann)
        self.assertSubset({
            "class": "class-v", "document": "document-v", "prefix": "prefix-v", "default": True, "new": 7, "big": 9000000000,
            "balance": "12.50", "cents": 150, "day": "2026-03-15", "since": SINCE, "ownerRef": REF_1, "refs": [REF_1, REF_2],
            "amounts": ["1.5", "2.25"], "nicknames": ["a", None], "matrix": [[1, 2], [3]],
        }, found)
        customer = self.customer(self.ann)
        self.assertEqual(2, customer.shapes[0][0].y)
        self.assertEqual("1990-05-06", customer.profile.born)
        self.assertEqual(PhoneKind.HOME, customer.profile.contact.phones[1].kind)
        self.assertEqual("leaf", customer.tree.children[0].children[0].label)

    def test_filters_fields_with_awkward_names(self):
        for field in ["class", "query", "prefix", "update", "tag", "value", "key", "filter", "options", "operators", "document", "sort"]:
            self.matches_ann({field: f"{field}-v"})
        self.matches_ann({"default": True, "new": 7, "limit": 3, "skip": 4})
        self.matches_ann({"prefixFilter": {"regex": "^prefix"}})
        self.matches_ann({"or": [{"query": "query-v"}, {"query": "none"}]})

    def test_filters_tagged_values(self):
        for value in [
            {"since": SINCE}, {"sinceFilter": {"gt": "2026-01-01T00:00:00Z"}}, {"balance": "12.50"}, {"balanceFilter": {"gt": "2"}},
            {"centsFilter": {"in": [150, 151]}}, {"day": "2026-03-15"}, {"dayFilter": {"lte": "2026-03-15"}}, {"ownerRef": REF_1},
            {"ownerRefFilter": {"in": [REF_1, REF_3]}}, {"refs": REF_2}, {"refsFilter": {"all": [REF_1, REF_2]}},
            {"friendIds": "f2"}, {"amounts": "2.25"}, {"days": "2026-02-01"}, {"bigFilter": {"gt": 8000000000}},
            {"prioritiesFilter": {"all": ["LOW", "HIGH"]}}, {"maybeStatusFilter": {"exists": True}},
        ]:
            self.matches_ann(value)

    def test_filters_embedded_documents(self):
        self.matches_ann({"profile": {"last": "Lee", "born": "1990-05-06"}})
        self.matches_ann({"previous": {"geo": {"lat": 43.7}}})
        self.matches_ann({"addresses": {"city": "Lyon", "zip": "69"}})
        self.assertEqual([], self.names({"addresses": {"city": "Lyon", "zip": "75"}}))
        self.matches_ann({"addresses": {"labels": "work"}})
        self.matches_ann({"profile": {"contact": {"phones": {"number": "2", "kind": "HOME"}}}})
        self.assertEqual([], self.names({"profile": {"contact": {"phones": {"number": "2", "kind": "MOBILE"}}}}))
        self.matches_ann({"tree": {"children": {"label": "child"}}})
        self.matches_ann({"tree": {"children": {"children": {"label": "leaf"}}}})
        self.matches_ann({"addresses": {"or": [{"city": "Paris"}, {"city": "none"}]}})

    def test_sorts_by_nested_and_tagged_paths(self):
        for field in GlCustomerSortField:
            options = GLFindCustomersOptions().sort(field, GlSortDirection.ASC)
            self.assertEqual(2, len(self.client.queries.find_customers(None, options)))
        options = GLFindCustomersOptions().sort(GlCustomerSortField.SINCE, GlSortDirection.DESC)
        self.assertEqual("ann", self.client.queries.find_customers(None, options)[0].name)

    def test_sets_fields_with_awkward_names(self):
        values = {"class": "c", "query": "q", "prefix": "p", "update": "u", "tag": "t", "value": "v", "key": "k", "filter": "f",
                  "options": "o", "result": "r", "operators": "op", "document": "d", "variables": "va", "adapter": "a", "sort": "s"}
        self.client.mutations.update_customers(CustomerFilter(id=self.bob), change({**values, "default": False, "new": 1}))
        self.assertSubset(values, self.dumped(self.bob))

    def test_patches_tagged_values_and_lists(self):
        self.client.mutations.update_customers(CustomerFilter(id=self.ann), change({
            "balanceUpdate": {"inc": "0.25"}, "centsUpdate": {"inc": 5}, "dayUpdate": {"max": "2027-01-01"}, "bigUpdate": {"inc": 1},
            "refsUpdate": {"addToSet": REF_3}, "amounts": ["9.99"], "days": ["2030-01-01"], "friendIdsUpdate": {"pull": "f1"},
            "prioritiesUpdate": {"pullAll": ["LOW"]}, "ownerRef": REF_2, "matrix": [[9]], "nicknames": [None, "b"],
        }))
        self.assertSubset({
            "balance": "12.75", "cents": 155, "day": "2027-01-01", "big": 9000000001, "refs": [REF_1, REF_2, REF_3],
            "amounts": ["9.99"], "days": ["2030-01-01"], "friendIds": ["f2"], "priorities": [Priority.HIGH], "ownerRef": REF_2,
            "matrix": [[9]], "nicknames": [None, "b"],
        }, self.dumped(self.ann))
        self.client.mutations.update_customers(CustomerFilter(id=self.ann), change({"refsUpdate": {"pull": REF_1}}))
        self.client.mutations.update_customers(CustomerFilter(id=self.ann), change({"refsUpdate": {"pullAll": [REF_2]}}))
        self.assertEqual([REF_3], self.customer(self.ann).refs)

    def test_patches_embedded_documents(self):
        self.client.mutations.update_customers(CustomerFilter(id=self.ann), change({
            "profile": {"born": "2000-01-01", "contact": {"email": "new@example.com"}}, "previous": {"geo": {"lat": 1}}}))
        found = self.customer(self.ann)
        self.assertEqual(("2000-01-01", "Lee"), (found.profile.born, found.profile.last))
        self.assertEqual("new@example.com", found.profile.contact.email)
        self.assertEqual(2, len(found.profile.contact.phones))
        self.assertEqual((1, 7.2), (found.previous.geo.lat, found.previous.geo.lng))

    def test_replaces_and_unsets_embedded_documents(self):
        self.client.mutations.replace_customers(CustomerFilter(id=self.ann), CustomerReplace.model_validate({"previous": {"city": "Lyon"}}))
        previous = self.customer(self.ann).previous
        self.assertEqual(("Lyon", None, None), (previous.city, previous.zip, previous.geo))
        self.client.mutations.update_customers(CustomerFilter(id=self.ann), change({"previousUpdate": {"unset": True}}))
        self.assertIsNone(self.customer(self.ann).previous)
        self.assertNotIn("previous", self.stored(self.ann))

    def test_guards_all_but_the_mutation_that_allows_an_empty_filter(self):
        with self.assertRaisesRegex(ValueError, "matches every document"):
            self.client.mutations.update_customers(CustomerFilter(), change({"tag": "all"}))
        self.assertEqual(2, self.client.mutations.update_all_customers(None, change({"tag": "all"})).matched)

    def test_returns_the_document_it_updates_or_deletes(self):
        self.assertEqual("x", self.client.mutations.update_customer(CustomerFilter(id=self.bob), change({"tag": "x"})).tag)
        self.assertEqual("bob", self.client.mutations.delete_customer(CustomerFilter(id=self.bob)).name)
        self.assertEqual(1, self.client.queries.count_customers())

    def test_projects(self):
        card = self.client.queries.customer_cards(CustomerFilter(id=self.ann))[0]
        self.assertEqual("class-v", card.class_)
        self.assertEqual("Lee", card.profile.last)
        self.assertEqual("2", card.profile.contact.phones[1].number)
        places = self.client.queries.customer_places(CustomerFilter(id=self.ann))
        self.assertEqual("Nice", places.previous.city)
        self.assertEqual("69", places.addresses[1].zip)
        self.assertEqual(1, places.shapes[0][0].x)
        self.assertEqual("child", places.tree.children[0].label)
        renamed = self.client.mutations.rename(change({"name": "anna"}), CustomerFilter(id=self.ann))
        self.assertEqual(("anna", "12.50", SINCE), (renamed.name, renamed.balance, renamed.since))

    def test_works_with_a_string_id(self):
        mutations = self.client.mutations
        self.assertEqual("pen", mutations.create_product(ProductInput(sku="pen", title="Pen", price="1.20", stock=5)))
        self.assertEqual(["cup"], mutations.create_products([ProductInput(sku="cup", title="Cup", price="3", stock=1)]))
        self.assertEqual("Pen", self.client.queries.find_product(ProductFilter(sku="pen")).title)
        inserted = mutations.save_product(ProductFilter(sku="ink"), ProductPatch.model_validate(
            {"title": "Ink", "priceUpdate": {"setOnInsert": "2"}, "stockUpdate": {"inc": 4}}))
        self.assertEqual("ink", inserted.upserted_id)
        self.assertEqual(4, self.client.queries.find_product(ProductFilter(sku="ink")).stock)

    def test_works_with_an_int_id(self):
        mutations = self.client.mutations
        self.assertEqual(5, mutations.create_counter(CounterInput(id=5, hits=1)))
        self.assertEqual(3, mutations.hit(CounterFilter(id=5), CounterPatch.model_validate({"hitsUpdate": {"inc": 2}})).hits)
        self.assertEqual("6", mutations.save_counter(CounterFilter(id=6), CounterPatch(hits=1)).upserted_id)
        self.assertEqual(6, self.client.queries.find_counter(CounterFilter(id=6)).id)

    def test_works_with_an_entity_that_implements_an_interface(self):
        id_ = self.client.mutations.create_order(OrderInput.model_validate({
            "customerId": self.ann, "createdAt": SINCE, "state": "DRAFT",
            "lines": [{"sku": "pen", "qty": 2, "price": "1.20"}, {"sku": "cup", "qty": 1, "price": "3"}]}))
        expensive = OrderFilter.model_validate({"lines": {"sku": "cup", "priceFilter": {"gte": "3"}}})
        self.assertEqual(id_, self.client.queries.find_orders(expensive)[0].id)
        self.assertIsNotNone(self.client.queries.order_lines(expensive)[0].lines[1].price)
        self.assertEqual(OrderState.PAID, self.client.mutations.update_order(OrderFilter(id=id_), OrderPatch(state=OrderState.PAID)).state)

    def test_works_with_an_entity_named_document(self):
        id_ = self.client.mutations.create_document(DocumentInput(list=["a"], map="m"))
        self.assertEqual("m", self.client.queries.find_documents(DocumentFilter(id=id_, list="a"))[0].map)
        self.assertIsNone(self.client.mutations.update_document(DocumentFilter(map="none"), DocumentPatch(map="x")))
        self.assertEqual(1, self.client.mutations.delete_documents(DocumentFilter(id=id_)).deleted)
        self.assertEqual([], self.client.queries.find_documents())
