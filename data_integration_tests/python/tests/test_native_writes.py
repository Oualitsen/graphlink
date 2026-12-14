import unittest
from datetime import datetime, timezone

from bson import ObjectId

from clients.nativew.adapters.gl_mongo_adapter import GLMongoAdapter
from clients.nativew.client.graph_link_data_client import GraphLinkDataClient
from clients.nativew.enums.job_status import JobStatus
from clients.nativew.enums.order_status import OrderStatus
from clients.nativew.enums.priority import Priority
from clients.nativew.inputs.item_note_input import ItemNoteInput
from clients.nativew.inputs.order_item_input import OrderItemInput
from tests.mongo import connect

AT = "2026-04-01T10:00:00Z"


def date(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00")).astimezone(timezone.utc).replace(tzinfo=None)


def order(id_, status, created_at):
    created = date(created_at)
    return {"_id": id_, "status": status, "total": 10.5, "createdAt": created,
            "items": [{"s": "a", "qty": 1, "addedAt": created}, {"s": "b", "qty": 2, "addedAt": created}]}


class Counting:
    def __init__(self, adapter):
        self.adapter = adapter
        self.sent = 0

    def execute(self, command):
        self.sent += 1
        return self.adapter.execute(command)


class NativeWritesTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mongo, cls.database = connect("graphlink_py_native_writes")

    @classmethod
    def tearDownClass(cls):
        cls.mongo.close()

    def setUp(self):
        self.database.client.drop_database(self.database.name)
        self.adapter = Counting(GLMongoAdapter(self.database))
        self.mutations = GraphLinkDataClient(self.adapter).mutations
        self.first = ObjectId()
        self.database["orders"].insert_many([
            order(self.first, "NEW", "2026-01-01T00:00:00Z"),
            order(ObjectId(), "NEW", "2026-02-01T00:00:00Z"),
            order(ObjectId(), "PAID", "2026-03-01T00:00:00Z"),
        ])
        self.database["jobs"].insert_many([
            {"status": "PENDING", "rank": 2},
            {"status": "PENDING", "rank": 1, "orderId": str(self.first)},
            {"status": "DONE", "rank": 0},
        ])

    def stored(self):
        return self.database["orders"].find_one({"_id": self.first})

    def count(self, status):
        return self.database["orders"].count_documents({"status": status})

    def test_updates_one(self):
        self.assertEqual(1, self.mutations.mark_paid(str(self.first), AT).modified)
        self.assertEqual("PAID", self.stored()["status"])
        self.assertEqual(date(AT), self.stored()["paidAt"])
        self.assertEqual(2, self.count("PAID"))

    def test_updates_every_match_with_multi(self):
        self.assertEqual(2, self.mutations.cancel_all(OrderStatus.NEW).matched)
        self.assertEqual(2, self.count("CANCELLED"))

    def test_edits_an_element_of_a_list(self):
        self.mutations.set_item_qty(str(self.first), "b", 9)
        self.assertEqual([1, 9], [item["qty"] for item in self.stored()["items"]])

    def test_pushes_an_input_under_its_stored_names(self):
        self.mutations.add_item(str(self.first), OrderItemInput(
            sku="c", qty=3, added_at=AT, priority=Priority.HIGH, note=ItemNoteInput(text="gift")))
        self.assertEqual({"s": "c", "qty": 3, "addedAt": date(AT), "priority": "HIGH", "note": {"t": "gift"}},
                         self.stored()["items"][2])
        self.assertEqual("gift", GraphLinkDataClient(self.adapter).queries.order_by_id(str(self.first)).items[2].note.text)

    def test_a_dotted_argument_reads_a_renamed_input_field(self):
        self.mutations.set_first_item(str(self.first), OrderItemInput(
            sku="z", qty=7, added_at=AT, note=ItemNoteInput(text="n")))
        self.assertEqual({"s": "z", "qty": 7, "addedAt": date(AT), "note": {"t": "n"}}, self.stored()["items"][0])
        self.assertEqual("z", GraphLinkDataClient(self.adapter).queries.order_by_id(str(self.first)).items[0].sku)

    def test_pushes_every_input_of_a_list(self):
        self.mutations.add_items(str(self.first), [
            OrderItemInput(sku="c", qty=3, added_at=AT), OrderItemInput(sku="d", qty=4, added_at=AT)])
        items = self.stored()["items"]
        self.assertEqual(4, len(items))
        self.assertEqual({"s": "d", "qty": 4, "addedAt": date(AT)}, items[3])

    def test_runs_a_pipeline_and_upserts(self):
        self.assertIsNone(self.mutations.save_totals(str(self.first), 25.5).upserted_id)
        self.assertEqual(25.5, self.stored()["total"])
        self.assertIsNotNone(self.stored()["paidAt"])
        missing = str(ObjectId())
        self.assertEqual(missing, self.mutations.save_totals(missing, 5.5).upserted_id)
        self.assertEqual(4, self.database["orders"].count_documents({}))

    def test_leaves_what_a_null_argument_names(self):
        self.mutations.rename(str(self.first), None, OrderStatus.PAID)
        self.assertEqual(10.5, self.stored()["total"])
        self.assertEqual("PAID", self.stored()["status"])

    def test_refuses_an_update_left_empty(self):
        with self.assertRaisesRegex(ValueError, "changes nothing"):
            self.mutations.rename(str(self.first), None, None)
        with self.assertRaisesRegex(ValueError, "changes nothing"):
            self.mutations.recompute(str(self.first), None)
        self.assertEqual(0, self.adapter.sent)

    def test_deletes_one_or_every_match(self):
        self.assertEqual(1, self.mutations.purge_one(OrderStatus.NEW).deleted)
        self.assertEqual(1, self.count("NEW"))
        self.assertEqual(2, self.mutations.purge_before("2027-01-01T00:00:00Z").deleted)

    def test_refuses_a_filter_left_empty(self):
        with self.assertRaisesRegex(ValueError, "the filter is empty"):
            self.mutations.purge_before(None)
        with self.assertRaisesRegex(ValueError, "the filter is empty"):
            self.mutations.cancel_all(None)
        self.assertEqual(0, self.adapter.sent)
        self.assertEqual(3, self.database["orders"].count_documents({}))

    def test_deletes_everything_when_the_field_allows_an_empty_filter(self):
        self.assertEqual(3, self.mutations.wipe(None).deleted)

    def test_returns_the_document_after_the_change_and_resolves_it(self):
        claimed = self.mutations.claim_next("w1")
        self.assertEqual((1, JobStatus.RUNNING, "w1", 10.5),
                         (claimed.rank, claimed.status, claimed.worker, claimed.order.total))

    def test_returns_the_document_before_the_change(self):
        self.assertIsNone(self.mutations.peek_next("w1").worker)
        self.assertEqual("w1", self.mutations.peek_next("w2").worker)

    def test_sorts_by_the_keys_in_the_order_they_are_written(self):
        client = GraphLinkDataClient(self.adapter)
        self.assertEqual([1, 2, 0], [job.rank for job in client.queries.jobs_by_state()])
        self.assertEqual(1, self.mutations.reserve_next("w1").rank)

    def test_removes_and_returns_the_document(self):
        self.assertEqual(JobStatus.DONE, self.mutations.take_job(JobStatus.DONE).status)
        self.assertIsNone(self.mutations.take_job(JobStatus.DONE))
        self.assertEqual(2, self.database["jobs"].count_documents({}))


    def test_a_literal_null_in_a_native_set_clears_the_field(self):
        job = self.database["jobs"].find_one({"rank": 1})
        self.database["jobs"].update_one({"_id": job["_id"]}, {"$set": {"worker": "w1"}})
        self.mutations.unassign(str(job["_id"]), JobStatus.DONE)
        stored = self.database["jobs"].find_one({"_id": job["_id"]})
        self.assertIn("worker", stored)
        self.assertIsNone(stored["worker"])
        self.assertEqual("DONE", stored["status"])

    def test_a_number_literal_on_a_scalar_stored_as_a_number_is_stored_in_its_declared_type(self):
        timers = self.database["timers"]
        timers.insert_one({})
        self.mutations.reset_deadlines()
        self.assertEqual(1, timers.count_documents({"deadline": {"$type": "long"}}))
        self.assertEqual(86400000, timers.find_one({})["deadline"])

    def test_a_native_delete_with_a_literal_null_deletes_only_the_matching_documents(self):
        self.database["orders"].update_one({"_id": self.first}, {"$set": {"paidAt": date(AT)}})
        self.assertEqual(1, self.mutations.purge_unpaid(OrderStatus.NEW).deleted)
        self.assertEqual(self.first, self.database["orders"].find_one({"status": "NEW"})["_id"])
        self.assertEqual(2, self.database["orders"].count_documents({}))

    def test_arguments_named_like_generated_code_are_passed_as_given_by_a_write(self):
        self.assertEqual(0, self.mutations.doc_update("nobody").matched)
        self.assertEqual(0, self.mutations.doc_delete("nobody").deleted)
        self.assertIsNone(self.mutations.doc_modify("nobody"))
        self.assertIsNotNone(self.mutations.doc_upsert("nobody", "someone").upserted_id)
