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

    def test_updates_one_or_every_match_with_multi(self):
        self.assertEqual(1, self.mutations.mark_paid(str(self.first), AT).modified)
        self.assertEqual(date(AT), self.stored()["paidAt"])
        self.assertEqual(2, self.count("PAID"))
        self.assertEqual(1, self.mutations.cancel_all(OrderStatus.NEW).matched)
        self.assertEqual(1, self.count("CANCELLED"))

    def test_edits_an_element_of_a_list(self):
        self.mutations.set_item_qty(str(self.first), "b", 9)
        self.assertEqual([1, 9], [item["qty"] for item in self.stored()["items"]])

    def test_pushes_inputs_under_their_stored_names(self):
        self.mutations.add_item(str(self.first), OrderItemInput(
            sku="c", qty=3, added_at=AT, priority=Priority.HIGH, note=ItemNoteInput(text="gift")))
        self.mutations.add_items(str(self.first), [
            OrderItemInput(sku="d", qty=4, added_at=AT), OrderItemInput(sku="e", qty=5, added_at=AT)])
        items = self.stored()["items"]
        self.assertEqual({"s": "c", "qty": 3, "addedAt": date(AT), "priority": "HIGH", "note": {"t": "gift"}}, items[2])
        self.assertEqual({"s": "d", "qty": 4, "addedAt": date(AT)}, items[3])
        self.assertEqual(5, len(items))

    def test_runs_a_pipeline_and_upserts(self):
        self.assertIsNone(self.mutations.save_totals(str(self.first), 25.5).upserted_id)
        self.assertEqual(25.5, self.stored()["total"])
        missing = str(ObjectId())
        self.assertEqual(missing, self.mutations.save_totals(missing, 5.5).upserted_id)
        self.assertEqual(4, self.database["orders"].count_documents({}))

    def test_leaves_what_a_null_argument_names_and_refuses_an_update_left_empty(self):
        self.mutations.rename(str(self.first), None, OrderStatus.PAID)
        self.assertEqual(10.5, self.stored()["total"])
        self.adapter.sent = 0
        with self.assertRaisesRegex(ValueError, "changes nothing"):
            self.mutations.rename(str(self.first), None, None)
        with self.assertRaisesRegex(ValueError, "changes nothing"):
            self.mutations.recompute(str(self.first), None)
        self.assertEqual(0, self.adapter.sent)

    def test_deletes_one_or_every_match(self):
        self.assertEqual(1, self.mutations.purge_one(OrderStatus.NEW).deleted)
        self.assertEqual(1, self.count("NEW"))
        self.assertEqual(2, self.mutations.purge_before("2027-01-01T00:00:00Z").deleted)

    def test_refuses_a_filter_left_empty_unless_the_field_allows_it(self):
        with self.assertRaisesRegex(ValueError, "the filter is empty"):
            self.mutations.purge_before(None)
        with self.assertRaisesRegex(ValueError, "the filter is empty"):
            self.mutations.cancel_all(None)
        self.assertEqual(0, self.adapter.sent)
        self.assertEqual(3, self.mutations.wipe(None).deleted)

    def test_find_and_modify_returns_the_document_after_the_change_resolved(self):
        claimed = self.mutations.claim_next("w1")
        self.assertEqual((1, JobStatus.RUNNING, "w1", 10.5),
                         (claimed.rank, claimed.status, claimed.worker, claimed.order.total))

    def test_sorts_by_the_keys_in_the_order_they_are_written(self):
        client = GraphLinkDataClient(self.adapter)
        self.assertEqual([1, 2, 0], [job.rank for job in client.queries.jobs_by_state()])
        self.assertEqual(1, self.mutations.reserve_next("w1").rank)

    def test_find_and_modify_returns_the_document_before_the_change_or_the_removed_one(self):
        self.assertIsNone(self.mutations.peek_next("w1").worker)
        self.assertEqual("w1", self.mutations.peek_next("w2").worker)
        self.assertEqual(JobStatus.DONE, self.mutations.take_job(JobStatus.DONE).status)
        self.assertIsNone(self.mutations.take_job(JobStatus.DONE))
        self.assertEqual(2, self.database["jobs"].count_documents({}))
