package dev.graphlink.includenulls;

import static org.junit.jupiter.api.Assertions.assertEquals;

import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.graphlink.includenulls.generated.client.GraphLinkClient;
import dev.graphlink.includenulls.generated.client.JacksonGraphLinkJsonCodec;
import dev.graphlink.includenulls.generated.enums.Color;
import dev.graphlink.includenulls.generated.inputs.AddressInput;
import dev.graphlink.includenulls.generated.inputs.CatalogFieldArgs;
import dev.graphlink.includenulls.generated.inputs.ContactInput;
import dev.graphlink.includenulls.generated.inputs.DirectoryFieldArgs;
import dev.graphlink.includenulls.generated.inputs.LookupInput;
import dev.graphlink.includenulls.generated.inputs.ProfileInput;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;
import java.util.Map;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Test;

class IncludeNullsTest {
    private static final String URL = "http://127.0.0.1:" + System.getProperty("includenulls.port", "9901") + "/graphql";
    private static final ObjectMapper MAPPER = new ObjectMapper();

    private GraphLinkClient client;
    private dev.graphlink.includenulls.withnulls.generated.client.GraphLinkClient nullsClient;

    @BeforeEach
    void setUp() {
        JacksonGraphLinkJsonCodec jackson = new JacksonGraphLinkJsonCodec();
        client = new GraphLinkClient(URL, jackson, jackson);
        dev.graphlink.includenulls.withnulls.generated.client.GsonGraphLinkJsonCodec gson =
                new dev.graphlink.includenulls.withnulls.generated.client.GsonGraphLinkJsonCodec();
        nullsClient = new dev.graphlink.includenulls.withnulls.generated.client.GraphLinkClient(URL, gson, gson);
    }

    private static Map<String, Object> report(String text) {
        try {
            return MAPPER.readValue(text, new TypeReference<Map<String, Object>>() {});
        } catch (Exception e) {
            throw new IllegalStateException(e);
        }
    }

    private static Map<String, Object> map(Object... kv) {
        Map<String, Object> out = new HashMap<>();
        for (int i = 0; i < kv.length; i += 2) {
            out.put((String) kv[i], kv[i + 1]);
        }
        return out;
    }

    private static final Map<String, Object> ADDRESS = map("street", "missing", "city", "null");

    private Map<String, Object> profile(ProfileInput input) {
        return report(client.mutations.saveProfile(input).getSaveProfile());
    }

    private Map<String, Object> contact(ContactInput input) {
        return report(client.mutations.saveContact(input).getSaveContact());
    }

    @Nested
    class Inputs {
        @Test
        void aNullIsLeftOutByDefaultAndWrittenWithTheDirectiveOnTheField() {
            assertEquals(
                    map("name", "missing", "age", "missing", "color", "missing", "tags", "missing", "address", "missing",
                            "nickname", "null", "score", "null", "mood", "null", "aliases", "null", "home", "null"),
                    profile(ProfileInput.builder().build()));
        }

        @Test
        void withTheDirectiveOnTheInputEveryNullIsWrittenButTheOptedOutOne() {
            assertEquals(
                    map("reference", "r", "email", "null", "phone", "null", "fax", "missing", "color", "null",
                            "labels", "null", "address", "null"),
                    contact(ContactInput.builder().reference("r").build()));
        }

        @Test
        void aNestedInputFollowsItsOwnDirectives() {
            AddressInput empty = AddressInput.builder().build();
            Map<String, Object> sent = profile(ProfileInput.builder().address(empty).home(empty).build());
            assertEquals(ADDRESS, sent.get("address"));
            assertEquals(ADDRESS, sent.get("home"));
            assertEquals(ADDRESS, contact(ContactInput.builder().reference("r").address(empty).build()).get("address"));
        }

        @Test
        void valuesAreSentAsTheyAre() {
            Map<String, Object> sent = profile(ProfileInput.builder()
                    .name("ann")
                    .age(3)
                    .color(Color.GREEN)
                    .tags(Arrays.asList("a", "b"))
                    .address(AddressInput.builder().street("s").city("c").build())
                    .nickname("an")
                    .score(0)
                    .mood(Color.RED)
                    .aliases(Collections.emptyList())
                    .build());
            assertEquals(
                    map("name", "ann", "age", 3, "color", "GREEN", "tags", Arrays.asList("a", "b"),
                            "address", map("street", "s", "city", "c"), "nickname", "an", "score", 0, "mood", "RED",
                            "aliases", Collections.emptyList(), "home", "null"),
                    sent);
        }

        @Test
        void aNullInsideAListIsWritten() {
            ContactInput input = ContactInput.builder().reference("r").labels(Arrays.asList("a", null)).build();
            assertEquals(Arrays.asList("a", null), contact(input).get("labels"));
        }

        @Test
        void aOneOfInputLeavesNullsOut() {
            String sent = client.mutations.lookup(LookupInput.builder().email("e").build()).getLookup();
            assertEquals(map("email", "e", "phone", "missing"), report(sent));
        }
    }

    @Nested
    class Arguments {
        @Test
        void aNullArgumentIsLeftOutUnlessTheSchemaArgumentCarriesTheDirective() {
            String sent = client.queries.searchProfiles(null, null, null, null, null, "i").getSearchProfiles();
            assertEquals(
                    map("term", "missing", "limit", "null", "color", "missing", "tags", "null", "filter", "missing", "id", "i"),
                    report(sent));
        }

        @Test
        void argumentValuesAreSentAsTheyAre() {
            String sent = client.queries.searchProfiles("t", 2, Color.RED, Collections.singletonList("x"),
                    AddressInput.builder().street("s").build(), "i").getSearchProfiles();
            assertEquals(
                    map("term", "t", "limit", 2, "color", "RED", "tags", Collections.singletonList("x"),
                            "filter", map("street", "s", "city", "null"), "id", "i"),
                    report(sent));
        }

        @Test
        void aHandWrittenOperationFollowsTheConfigOnly() {
            Map<String, Object> sent = report(client.queries.searchByHand(null, null, "i").getSearchProfiles());
            assertEquals("missing", sent.get("term"));
            assertEquals("missing", sent.get("limit"));
        }

        @Test
        void aCachedQueryDoesNotBringALeftOutVariableBack() {
            String sent = client.queries.cachedSearch(null, null, "i").getCachedSearch();
            assertEquals(map("term", "missing", "limit", "null", "id", "i"), report(sent));
        }

        @Test
        void argumentsGroupedIntoAnInputKeepTheirDirective() {
            String absent = client.queries.directory(null).getDirectory().getEntries();
            assertEquals(map("entriesFilter", "missing", "entriesPage", "missing"), report(absent));
            String empty = client.queries.directory(DirectoryFieldArgs.builder().build()).getDirectory().getEntries();
            assertEquals(map("entriesFilter", "missing", "entriesPage", "null"), report(empty));
        }
    }

    @Nested
    class TheSameSchemaWithIncludeNulls {
        @Test
        void everyNullableFieldIsWritten() {
            String sent = nullsClient.mutations.saveProfile(
                    dev.graphlink.includenulls.withnulls.generated.inputs.ProfileInput.builder()
                            .address(dev.graphlink.includenulls.withnulls.generated.inputs.AddressInput.builder().build())
                            .build())
                    .getSaveProfile();
            assertEquals(
                    map("name", "null", "age", "null", "color", "null", "tags", "null",
                            "address", map("street", "null", "city", "null"),
                            "nickname", "null", "score", "null", "mood", "null", "aliases", "null", "home", "null"),
                    report(sent));
        }

        @Test
        void aFieldWithIfFalseIsStillLeftOut() {
            Map<String, Object> sent = report(nullsClient.mutations.saveContact(
                    dev.graphlink.includenulls.withnulls.generated.inputs.ContactInput.builder().reference("r").build())
                    .getSaveContact());
            assertEquals("missing", sent.get("fax"));
            assertEquals("null", sent.get("email"));
        }

        @Test
        void aOneOfInputStillLeavesNullsOut() {
            String sent = nullsClient.mutations.lookup(
                    dev.graphlink.includenulls.withnulls.generated.inputs.LookupInput.builder().phone("p").build())
                    .getLookup();
            assertEquals(map("email", "missing", "phone", "p"), report(sent));
        }

        @Test
        void everyNullableArgumentIsWritten() {
            Map<String, Object> nulls =
                    map("term", "null", "limit", "null", "color", "null", "tags", "null", "filter", "null", "id", "i");
            assertEquals(nulls,
                    report(nullsClient.queries.searchProfiles(null, null, null, null, null, "i").getSearchProfiles()));
            Map<String, Object> byHand = report(nullsClient.queries.searchByHand(null, null, "i").getSearchProfiles());
            assertEquals("null", byHand.get("term"));
            assertEquals("null", byHand.get("limit"));
            assertEquals(map("term", "null", "limit", "null", "id", "i"),
                    report(nullsClient.queries.cachedSearch(null, null, "i").getCachedSearch()));
            String entries = nullsClient.queries
                    .directory(dev.graphlink.includenulls.withnulls.generated.inputs.DirectoryFieldArgs.builder().build())
                    .getDirectory()
                    .entries();
            assertEquals(map("entriesFilter", "null", "entriesPage", "null"), report(entries));
        }
    }

    @Nested
    class ArgumentsWithADefault {
        @Test
        void aNullIsSentWithTheDirectiveAndMeansTheDefaultWithoutIt() {
            String sent = client.queries.withDefaults(null, null, null, null, "i").getWithDefaults();
            assertEquals(
                    map("limit", "null", "plain", 10, "tags", "null", "plainTags", Collections.singletonList("a"), "id", "i"),
                    report(sent));
            String grouped = client.queries
                    .catalog(CatalogFieldArgs.builder().itemsSize(null).build())
                    .getCatalog()
                    .getItems();
            assertEquals(map("itemsSize", "null"), report(grouped));
        }

        @Test
        void aGroupedArgumentLeftOutTakesItsDefault() {
            String sent = client.queries.catalog(CatalogFieldArgs.builder().build()).getCatalog().getItems();
            assertEquals(map("itemsSize", 5), report(sent));
        }
    }

    @Nested
    class VariablesOfAHandWrittenOperation {
        @Test
        void followTheirOwnDirective() {
            String sent = client.queries.searchWithDirectives(null, null, null, null, null, "i").getSearchProfiles();
            assertEquals(
                    map("term", "null", "limit", "missing", "color", "missing", "tags", "null", "filter", "null", "id", "i"),
                    report(sent));
            String values = client.queries
                    .searchWithDirectives(
                            "t", null, Color.RED, Collections.singletonList("b"), AddressInput.builder().build(), "i")
                    .getSearchProfiles();
            assertEquals(
                    map("term", "t", "limit", "missing", "color", "RED", "tags", Collections.singletonList("b"),
                            "filter", ADDRESS, "id", "i"),
                    report(values));
        }

        @Test
        void followItInACachedQuery() {
            String sent = client.queries.cachedWithDirectives(null, null, "i").getCachedSearch();
            assertEquals(map("term", "null", "limit", "missing", "id", "i"), report(sent));
        }

        @Test
        void optOutOfIncludeNulls() {
            String sent = nullsClient.queries.searchWithDirectives(null, null, null, null, null, "i").getSearchProfiles();
            assertEquals(
                    map("term", "null", "limit", "null", "color", "missing", "tags", "null", "filter", "null", "id", "i"),
                    report(sent));
        }
    }
}
