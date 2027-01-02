import json
import os
import unittest
from typing import Any, Dict

from generated import AddressInput, CatalogFieldArgs, Color, ContactInput, DirectoryFieldArgs, GraphLinkClient, LookupInput, ProfileInput
from with_nulls import generated as with_nulls

URL = f"http://127.0.0.1:{os.environ.get('INCLUDE_NULLS_PORT', '9906')}/graphql"

ADDRESS = {"street": "missing", "city": "null"}


class ClientTestCase(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        self.client = GraphLinkClient.with_http(url=URL)
        self.nulls_client = with_nulls.GraphLinkClient.with_http(url=URL)

    async def profile(self, profile: ProfileInput) -> Dict[str, Any]:
        return json.loads((await self.client.mutations.save_profile(profile=profile)).save_profile)

    async def contact(self, contact: ContactInput) -> Dict[str, Any]:
        return json.loads((await self.client.mutations.save_contact(contact=contact)).save_contact)


class InputsTest(ClientTestCase):
    async def test_a_null_is_left_out_by_default_and_written_with_the_directive_on_the_field(self) -> None:
        self.assertEqual(await self.profile(ProfileInput()), {
            "name": "missing",
            "age": "missing",
            "color": "missing",
            "tags": "missing",
            "address": "missing",
            "nickname": "null",
            "score": "null",
            "mood": "null",
            "aliases": "null",
            "home": "null",
        })

    async def test_with_the_directive_on_the_input_every_null_is_written_but_the_opted_out_one(self) -> None:
        self.assertEqual(await self.contact(ContactInput(reference="r")), {
            "reference": "r",
            "email": "null",
            "phone": "null",
            "fax": "missing",
            "color": "null",
            "labels": "null",
            "address": "null",
        })

    async def test_a_nested_input_follows_its_own_directives(self) -> None:
        sent = await self.profile(ProfileInput(address=AddressInput(), home=AddressInput()))
        self.assertEqual(sent["address"], ADDRESS)
        self.assertEqual(sent["home"], ADDRESS)
        self.assertEqual((await self.contact(ContactInput(reference="r", address=AddressInput())))["address"], ADDRESS)

    async def test_values_are_sent_as_they_are(self) -> None:
        sent = await self.profile(ProfileInput(
            name="ann",
            age=3,
            color=Color.GREEN,
            tags=["a", "b"],
            address=AddressInput(street="s", city="c"),
            nickname="an",
            score=0,
            mood=Color.RED,
            aliases=[],
        ))
        self.assertEqual(sent, {
            "name": "ann",
            "age": 3,
            "color": "GREEN",
            "tags": ["a", "b"],
            "address": {"street": "s", "city": "c"},
            "nickname": "an",
            "score": 0,
            "mood": "RED",
            "aliases": [],
            "home": "null",
        })

    async def test_a_null_inside_a_list_is_written(self) -> None:
        sent = await self.contact(ContactInput(reference="r", labels=["a", None]))
        self.assertEqual(sent["labels"], ["a", None])

    async def test_a_one_of_input_leaves_nulls_out(self) -> None:
        sent = await self.client.mutations.lookup(by=LookupInput(email="e"))
        self.assertEqual(json.loads(sent.lookup), {"email": "e", "phone": "missing"})


class ArgumentsTest(ClientTestCase):
    async def test_a_null_argument_is_left_out_unless_the_schema_argument_carries_the_directive(self) -> None:
        sent = await self.client.queries.search_profiles(id="i")
        self.assertEqual(
            json.loads(sent.search_profiles),
            {"term": "missing", "limit": "null", "color": "missing", "tags": "null", "filter": "missing", "id": "i"},
        )

    async def test_argument_values_are_sent_as_they_are(self) -> None:
        sent = await self.client.queries.search_profiles(
            term="t", limit=2, color=Color.RED, tags=["x"], filter=AddressInput(street="s"), id="i",
        )
        self.assertEqual(json.loads(sent.search_profiles), {
            "term": "t",
            "limit": 2,
            "color": "RED",
            "tags": ["x"],
            "filter": {"street": "s", "city": "null"},
            "id": "i",
        })

    async def test_a_hand_written_operation_follows_the_config_only(self) -> None:
        sent = json.loads((await self.client.queries.search_by_hand(id="i")).search_profiles)
        self.assertEqual((sent["term"], sent["limit"]), ("missing", "missing"))

    async def test_a_cached_query_does_not_bring_a_left_out_variable_back(self) -> None:
        sent = await self.client.queries.cached_search(id="i")
        self.assertEqual(json.loads(sent.cached_search), {"term": "missing", "limit": "null", "id": "i"})

    async def test_arguments_grouped_into_an_input_keep_their_directive(self) -> None:
        absent = await self.client.queries.directory()
        self.assertEqual(json.loads(absent.directory.entries), {"entriesFilter": "missing", "entriesPage": "missing"})
        empty = await self.client.queries.directory(field_args=DirectoryFieldArgs())
        self.assertEqual(json.loads(empty.directory.entries), {"entriesFilter": "missing", "entriesPage": "null"})


class SameSchemaWithIncludeNullsTest(ClientTestCase):
    async def test_every_nullable_field_is_written(self) -> None:
        address = {"street": "null", "city": "null"}
        sent = await self.nulls_client.mutations.save_profile(
            profile=with_nulls.ProfileInput(address=with_nulls.AddressInput()),
        )
        self.assertEqual(json.loads(sent.save_profile), {
            "name": "null",
            "age": "null",
            "color": "null",
            "tags": "null",
            "address": address,
            "nickname": "null",
            "score": "null",
            "mood": "null",
            "aliases": "null",
            "home": "null",
        })

    async def test_a_field_with_if_false_is_still_left_out(self) -> None:
        sent = await self.nulls_client.mutations.save_contact(contact=with_nulls.ContactInput(reference="r"))
        report = json.loads(sent.save_contact)
        self.assertEqual((report["fax"], report["email"]), ("missing", "null"))

    async def test_a_one_of_input_still_leaves_nulls_out(self) -> None:
        sent = await self.nulls_client.mutations.lookup(by=with_nulls.LookupInput(phone="p"))
        self.assertEqual(json.loads(sent.lookup), {"email": "missing", "phone": "p"})

    async def test_every_nullable_argument_is_written(self) -> None:
        queries = self.nulls_client.queries
        nulls = {"term": "null", "limit": "null", "color": "null", "tags": "null", "filter": "null", "id": "i"}
        self.assertEqual(json.loads((await queries.search_profiles(id="i")).search_profiles), nulls)
        by_hand = json.loads((await queries.search_by_hand(id="i")).search_profiles)
        self.assertEqual((by_hand["term"], by_hand["limit"]), ("null", "null"))
        cached = json.loads((await queries.cached_search(id="i")).cached_search)
        self.assertEqual(cached, {"term": "null", "limit": "null", "id": "i"})
        entries = await queries.directory(field_args=with_nulls.DirectoryFieldArgs())
        self.assertEqual(json.loads(entries.directory.entries), {"entriesFilter": "null", "entriesPage": "null"})


class ArgumentsWithADefaultTest(ClientTestCase):
    async def test_a_null_is_sent_with_the_directive_and_means_the_default_without_it(self) -> None:
        sent = await self.client.queries.with_defaults(limit=None, plain=None, tags=None, plain_tags=None, id="i")
        self.assertEqual(
            json.loads(sent.with_defaults),
            {"limit": "null", "plain": "missing", "tags": "null", "plainTags": ["a"], "id": "i"},
        )
        grouped = await self.client.queries.catalog(field_args=CatalogFieldArgs(items_size=None))
        self.assertEqual(json.loads(grouped.catalog.items), {"itemsSize": "null"})

    async def test_an_argument_left_out_takes_its_default(self) -> None:
        sent = await self.client.queries.with_defaults(id="i")
        self.assertEqual(
            json.loads(sent.with_defaults),
            {"limit": 10, "plain": 10, "tags": ["a"], "plainTags": ["a"], "id": "i"},
        )


class VariablesOfAHandWrittenOperationTest(ClientTestCase):
    async def test_follow_their_own_directive(self) -> None:
        sent = await self.client.queries.search_with_directives(tags=None, id="i")
        self.assertEqual(
            json.loads(sent.search_profiles),
            {"term": "null", "limit": "missing", "color": "missing", "tags": "null", "filter": "null", "id": "i"},
        )
        values = await self.client.queries.search_with_directives(term="t", color=Color.RED, filter=AddressInput(), id="i")
        self.assertEqual(
            json.loads(values.search_profiles),
            {"term": "t", "limit": "missing", "color": "RED", "tags": ["a"], "filter": ADDRESS, "id": "i"},
        )

    async def test_follow_it_in_a_cached_query(self) -> None:
        sent = await self.client.queries.cached_with_directives(id="i")
        self.assertEqual(json.loads(sent.cached_search), {"term": "null", "limit": "missing", "id": "i"})

    async def test_opt_out_of_include_nulls(self) -> None:
        sent = await self.nulls_client.queries.search_with_directives(tags=None, id="i")
        self.assertEqual(
            json.loads(sent.search_profiles),
            {"term": "null", "limit": "null", "color": "missing", "tags": "null", "filter": "null", "id": "i"},
        )
