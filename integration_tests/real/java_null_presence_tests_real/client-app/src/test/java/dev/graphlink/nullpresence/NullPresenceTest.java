package dev.graphlink.nullpresence;

import static org.junit.jupiter.api.Assertions.assertEquals;

import com.fasterxml.jackson.core.type.TypeReference;
import com.fasterxml.jackson.databind.ObjectMapper;
import dev.graphlink.nullpresence.generated.client.GraphLinkClient;
import dev.graphlink.nullpresence.generated.client.JacksonGraphLinkJsonCodec;
import dev.graphlink.nullpresence.generated.enums.Color;
import dev.graphlink.nullpresence.generated.inputs.AddressInput;
import dev.graphlink.nullpresence.generated.inputs.ProfileInput;
import java.util.Arrays;
import java.util.HashMap;
import java.util.Map;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class NullPresenceTest {
    private static final String URL = "http://127.0.0.1:" + System.getProperty("nullpresence.port", "9933") + "/graphql";
    private static final ObjectMapper MAPPER = new ObjectMapper();
    private static final JacksonGraphLinkJsonCodec CODEC = new JacksonGraphLinkJsonCodec();

    private GraphLinkClient client;

    @BeforeEach
    void setUp() {
        client = new GraphLinkClient(URL, CODEC, CODEC);
    }

    private Map<String, Object> received(ProfileInput profile) throws Exception {
        String text = client.mutations.saveProfile(profile).getSaveProfile();
        return MAPPER.readValue(text, new TypeReference<Map<String, Object>>() {});
    }

    private static Map<String, Object> map(Object... kv) {
        Map<String, Object> out = new HashMap<>();
        for (int i = 0; i < kv.length; i += 2) {
            out.put((String) kv[i], kv[i + 1]);
        }
        return out;
    }

    @Test
    void omittedFieldsAreNotSent() throws Exception {
        Map<String, Object> sent = received(ProfileInput.builder().build());
        assertEquals(map("name", "missing", "age", "missing", "color", "missing", "tags", "missing", "address", "missing"), sent);
    }

    @Test
    void explicitNullsOfEveryFieldKindAreSentAsNull() throws Exception {
        Map<String, Object> sent = received(ProfileInput.builder().name(null).age(null).color(null).tags(null).address(null).build());
        assertEquals(map("name", "null", "age", "null", "color", "null", "tags", "null", "address", "null"), sent);
    }

    @Test
    void valuesAreSentAsTheyAre() throws Exception {
        Map<String, Object> sent = received(ProfileInput.builder()
                .name("ann")
                .age(3)
                .color(Color.GREEN)
                .tags(Arrays.asList("a", "b"))
                .address(AddressInput.builder().street("s").build())
                .build());
        assertEquals("ann", sent.get("name"));
        assertEquals(3, sent.get("age"));
        assertEquals("GREEN", sent.get("color"));
        assertEquals(Arrays.asList("a", "b"), sent.get("tags"));
        assertEquals(map("street", "s", "city", "missing"), sent.get("address"));
    }

    @Test
    void aNullAndAnOmittedFieldCanSitInTheSameInput() throws Exception {
        Map<String, Object> sent = received(ProfileInput.builder().name(null).age(7).build());
        assertEquals("null", sent.get("name"));
        assertEquals(7, sent.get("age"));
        assertEquals("missing", sent.get("color"));
        assertEquals("missing", sent.get("tags"));
    }

    @Test
    void aNestedInputTellsOmittedFromNullAsWell() throws Exception {
        Map<String, Object> sent = received(ProfileInput.builder().address(AddressInput.builder().street(null).build()).build());
        assertEquals(map("street", "null", "city", "missing"), sent.get("address"));
    }

    @Test
    void theLastBuilderCallWins() throws Exception {
        assertEquals("null", received(ProfileInput.builder().name("a").name(null).build()).get("name"));
        assertEquals("a", received(ProfileInput.builder().name(null).name("a").build()).get("name"));
    }

    @Test
    void toBuilderKeepsTheDifference() throws Exception {
        Map<String, Object> sent = received(ProfileInput.builder().name(null).age(4).build().toBuilder().build());
        assertEquals("null", sent.get("name"));
        assertEquals(4, sent.get("age"));
        assertEquals("missing", sent.get("tags"));
    }

    @Test
    void thePublicConstructorSendsEveryNullArgument() throws Exception {
        Map<String, Object> sent = received(new ProfileInput("ann", null, null, null, null));
        assertEquals(map("name", "ann", "age", "null", "color", "null", "tags", "null", "address", "null"), sent);
    }
}
