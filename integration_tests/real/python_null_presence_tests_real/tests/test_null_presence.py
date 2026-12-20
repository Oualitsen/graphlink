import json
import unittest
from typing import Any, Dict

from generated import AddressInput, Color, GraphLinkClient, ProfileInput

MISSING = {"name": "missing", "age": "missing", "color": "missing", "tags": "missing", "address": "missing"}


class NullPresenceTest(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        self.client = GraphLinkClient.with_http(url="http://127.0.0.1:9938/graphql")

    async def received(self, profile: ProfileInput) -> Dict[str, Any]:
        response = await self.client.mutations.save_profile(profile=profile)
        return json.loads(response.save_profile)

    async def test_omitted_fields_are_not_sent(self) -> None:
        self.assertEqual(await self.received(ProfileInput()), MISSING)

    async def test_explicit_nulls_of_every_field_kind_are_sent_as_null(self) -> None:
        sent = await self.received(ProfileInput(name=None, age=None, color=None, tags=None, address=None))
        self.assertEqual(sent, {"name": "null", "age": "null", "color": "null", "tags": "null", "address": "null"})

    async def test_values_are_sent_as_they_are(self) -> None:
        sent = await self.received(
            ProfileInput(name="ann", age=3, color=Color.GREEN, tags=["a", "b"], address=AddressInput(street="s"))
        )
        self.assertEqual(sent["name"], "ann")
        self.assertEqual(sent["age"], 3)
        self.assertEqual(sent["color"], "GREEN")
        self.assertEqual(sent["tags"], ["a", "b"])
        self.assertEqual(sent["address"], {"street": "s", "city": "missing"})

    async def test_a_null_and_an_omitted_field_can_sit_in_the_same_input(self) -> None:
        sent = await self.received(ProfileInput(name=None, age=7))
        self.assertEqual(sent["name"], "null")
        self.assertEqual(sent["age"], 7)
        self.assertEqual(sent["color"], "missing")
        self.assertEqual(sent["tags"], "missing")

    async def test_a_nested_input_tells_omitted_from_null_as_well(self) -> None:
        sent = await self.received(ProfileInput(address=AddressInput(street=None)))
        self.assertEqual(sent["address"], {"street": "null", "city": "missing"})

    async def test_a_field_set_to_none_after_construction_is_sent_as_null(self) -> None:
        profile = ProfileInput().model_copy(update={"name": None})
        sent = await self.received(profile)
        self.assertEqual(sent["name"], "null")
        self.assertEqual(sent["age"], "missing")
