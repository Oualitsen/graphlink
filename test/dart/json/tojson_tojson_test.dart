import 'package:graphlink/src/serializers/dart/dart_serializer.dart';
import 'package:test/test.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';

void main() {
  test("Dart enum to json", () {
    final GLParser g = GLParser();

    g.parse('''
  enum Gender {male, female}
''');

    var gender = g.enums["Gender"]!;
    var serializer = DartSerializer(g, importPrefix: "");
    var genderSerial = serializer.serializeEnumDefinition(gender);
    print(genderSerial);
    expect(
        genderSerial.split("\n").map((e) => e.trim()),
        containsAllInOrder([
          "String toJson() {",
          'switch(this) {',
          'case male:',
          'return "male";',
          'case female:',
          'return "female";',
          '}',
        ]));
  });

  test("Dart enum from json", () {
    final GLParser g = GLParser();

    g.parse('''
  enum Gender {male, female}
''');

    var gender = g.enums["Gender"]!;
    var serializer = DartSerializer(g, importPrefix: "");
    var genderSerial = serializer.serializeEnumDefinition(gender);
    expect(
        genderSerial.split("\n").map((e) => e.trim()),
        containsAllInOrder([
          "static Gender fromJson(String value) {",
          'switch(value) {',
          'case "male":',
          'return Gender.male;',
          'case "female":',
          'return Gender.female;',
          'default:',
          'throw ArgumentError("Invalid Gender: \$value");',
          '}',
          '}',
        ]));
  });

  test("input tojson", () {
    final GLParser g = GLParser();

    g.parse('''
  scalar Long
  enum Gender {male, female}
  input CityInput @glJson(toJson: true, fromJson: true) {
    name: String!
  }
  input UserInput @glJson(toJson: true, fromJson: true) {
    id: ID
    name: String!
    names: [String!]!
    middleName: String
    dateOfBirth: Long
    gender: Gender
    gender2: Gender!
    genders1: [Gender]
    genders2: [Gender!]!
    genders3: [Gender]!
    city: CityInput
    cities: [CityInput]
  }
''');

    var userInput = g.inputs["UserInput"]!;
    var serializer = DartSerializer(g, importPrefix: "");
    var toJsonSerial =
        serializer.codec.toMethod(userInput.getSerializableFields(g.mode));
    expect(
      toJsonSerial.split("\n").map((e) => e.trim()),
      containsAllInOrder([
        "Map<String, dynamic> toJson() {",
        "return {",
        "if (id != null) 'id': id,",
        "'name': name,",
        "if (middleName != null) 'middleName': middleName,",
        "if (dateOfBirth != null) 'dateOfBirth': dateOfBirth,",
        "if (gender != null) 'gender': gender?.toJson(),",
        "'gender2': gender2.toJson(),",
        "if (genders1 != null) 'genders1': genders1?.map((e0) => e0?.toJson()).toList(),",
        "'genders2': genders2.map((e0) => e0.toJson()).toList(),",
        "'genders3': genders3.map((e0) => e0?.toJson()).toList(),",
        "if (city != null) 'city': city?.toJson(),",
        "if (cities != null) 'cities': cities?.map((e0) => e0?.toJson()).toList(),",
        "};",
        "}"
      ]),
    );
  });

  test("input tojson list of lists", () {
    final GLParser g = GLParser();

    g.parse('''
  scalar Long
  enum Gender {male, female}
  
  input UserInput @glJson(toJson: true, fromJson: true) {
    genders: [[Gender]]
  }
''');

    var userInput = g.inputs["UserInput"]!;
    var serializer = DartSerializer(g, importPrefix: "");
    var toJsonSerial =
        serializer.codec.toMethod(userInput.getSerializableFields(g.mode));

    expect(
        toJsonSerial.split("\n").map((e) => e.trim()),
        containsAllInOrder([
          "Map<String, dynamic> toJson() {",
          'return {',
          "if (genders != null) 'genders': genders?.map((e0) => e0?.map((e1) => e1?.toJson()).toList()).toList(),",
          '};',
        ]));
  });

  test("type tojson", () {
    final GLParser g = GLParser();

    g.parse('''
  scalar Long
  enum Gender {male, female}
  type City @glJson(toJson: true, fromJson: true) {
    name: String!
  }
  type User @glJson(toJson: true, fromJson: true) {
    id: ID
    name: String!
    middleName: String
    dateOfBirth: Long
    gender: Gender
    gender2: Gender!
    genders1: [Gender]
    genders2: [Gender!]!
    genders3: [Gender]!
    city: City
    cities: [City]
  }
''');

    var useer = g.types["User"]!;
    var serializer = DartSerializer(g, importPrefix: "");
    var toJsonSerial =
        serializer.codec.toMethod(useer.getSerializableFields(g.mode));
    expect(
      toJsonSerial.split("\n").map((e) => e.trim()),
      containsAllInOrder([
        "Map<String, dynamic> toJson() {",
        "if (id != null) 'id': id,",
        "'name': name,",
        "if (middleName != null) 'middleName': middleName,",
        "if (dateOfBirth != null) 'dateOfBirth': dateOfBirth,",
        "if (gender != null) 'gender': gender?.toJson(),",
        "'gender2': gender2.toJson(),",
        "if (genders1 != null) 'genders1': genders1?.map((e0) => e0?.toJson()).toList(),",
        "'genders2': genders2.map((e0) => e0.toJson()).toList(),",
        "'genders3': genders3.map((e0) => e0?.toJson()).toList(),",
        "if (city != null) 'city': city?.toJson(),",
        "if (cities != null) 'cities': cities?.map((e0) => e0?.toJson()).toList(),",
        "};",
        "}"
      ]),
    );
  });

  test("input fromJson", () {
    final GLParser g = GLParser();

    g.parse('''
  scalar Long
  enum Gender {male, female}
  input CityInput @glJson(toJson: true, fromJson: true) {
    name: String!
  }
  input UserInput @glJson(toJson: true, fromJson: true) {
    id: ID
    name: String!
    middleName: String
    dateOfBirth: Long
    price: Float
    gender: Gender
    gender2: Gender!
    genders1: [Gender]
    genders2: [Gender!]!
    genders3: [Gender]!
    city: CityInput
    cities: [CityInput]
    doubleCities: [[CityInput]]
  }
''');

    var userInput = g.inputs["UserInput"]!;
    var serializer = DartSerializer(g, importPrefix: "");
    var inputSerial = serializer.codec.fromMethod(
        userInput.getSerializableFields(g.mode), userInput.token);
    expect(
      inputSerial.split("\n").map((e) => e.trim()),
      containsAllInOrder([
        "static UserInput fromJson(Map<String, dynamic> json) {",
        "return UserInput(",
        "id: json['id'] as String?,",
        "name: json['name'] as String,",
        "middleName: json['middleName'] as String?,",
        "dateOfBirth: json['dateOfBirth'] as int?,",
        "price: (json['price'] as num?)?.toDouble(),",
        "gender: json['gender'] == null ? null : Gender.fromJson(json['gender'] as String),",
        "gender2: Gender.fromJson(json['gender2'] as String),",
        "genders1: (json['genders1'] as List<dynamic>?)?.map((e0) => e0 == null ? null : Gender.fromJson(e0 as String)).toList(),",
        "genders2: (json['genders2'] as List<dynamic>).map((e0) => Gender.fromJson(e0 as String)).toList(),",
        "genders3: (json['genders3'] as List<dynamic>).map((e0) => e0 == null ? null : Gender.fromJson(e0 as String)).toList(),",
        "city: json['city'] == null ? null : CityInput.fromJson(json['city'] as Map<String, dynamic>),",
        "cities: (json['cities'] as List<dynamic>?)?.map((e0) => e0 == null ? null : CityInput.fromJson(e0 as Map<String, dynamic>)).toList(),",
        "doubleCities: (json['doubleCities'] as List<dynamic>?)?.map((e0) => (e0 as List<dynamic>?)?.map((e1) => e1 == null ? null : CityInput.fromJson(e1 as Map<String, dynamic>)).toList()).toList(),",
        ");",
        "}"
      ]),
    );
  });

  test("type fromJson", () {
    final GLParser g = GLParser();

    g.parse('''
  scalar Long
  enum Gender {male, female}
  type City @glJson(toJson: true, fromJson: true) {
    name: String!
  }
  type User @glJson(toJson: true, fromJson: true) {
    id: ID
    name: String!
    middleName: String
    dateOfBirth: Long
    price: Float
    gender: Gender
    gender2: Gender!
    genders1: [Gender]
    genders2: [Gender!]!
    genders3: [Gender]!
    city: City
    cities: [City]
    doubleCities: [[City]]
  }
''');

    var user = g.types["User"]!;
    var serializer = DartSerializer(g, importPrefix: "");
    var userSerial = serializer.codec.fromMethod(
        user.getSerializableFields(g.mode), user.token);
    expect(
      userSerial.split("\n").map((e) => e.trim()),
      containsAllInOrder([
        "static User fromJson(Map<String, dynamic> json) {",
        "return User(",
        "id: json['id'] as String?,",
        "name: json['name'] as String,",
        "middleName: json['middleName'] as String?,",
        "dateOfBirth: json['dateOfBirth'] as int?,",
        "price: (json['price'] as num?)?.toDouble(),",
        "gender: json['gender'] == null ? null : Gender.fromJson(json['gender'] as String),",
        "gender2: Gender.fromJson(json['gender2'] as String),",
        "genders1: (json['genders1'] as List<dynamic>?)?.map((e0) => e0 == null ? null : Gender.fromJson(e0 as String)).toList(),",
        "genders2: (json['genders2'] as List<dynamic>).map((e0) => Gender.fromJson(e0 as String)).toList(),",
        "genders3: (json['genders3'] as List<dynamic>).map((e0) => e0 == null ? null : Gender.fromJson(e0 as String)).toList(),",
        "city: json['city'] == null ? null : City.fromJson(json['city'] as Map<String, dynamic>),",
        "cities: (json['cities'] as List<dynamic>?)?.map((e0) => e0 == null ? null : City.fromJson(e0 as Map<String, dynamic>)).toList(),",
        "doubleCities: (json['doubleCities'] as List<dynamic>?)?.map((e0) => (e0 as List<dynamic>?)?.map((e1) => e1 == null ? null : City.fromJson(e1 as Map<String, dynamic>)).toList()).toList(),",
        ");",
        "}"
      ]),
    );
  });

  test("interface fromJson", () {
    final GLParser g = GLParser();

    g.parse('''
  interface BasicEntity @glJson(toJson: true, fromJson: true) {
    id: ID!
  }

  type User implements BasicEntity  @glJson(toJson: true, fromJson: true) {
    id: ID!
    name: String!
  }

  type Animal implements BasicEntity  @glJson(toJson: true, fromJson: true) {
    id: ID!
    name: String!
    ownerId: ID!
  }
''');

    var user = g.interfaces["BasicEntity"]!;
    var serializer = DartSerializer(g, importPrefix: "");
    var userSerial = serializer.serializeInterface(user);
    print(userSerial);

    expect(
      userSerial.split('\n').map((e) => e.trim()),
      containsAllInOrder([
        'abstract class BasicEntity {',
        'String get id;',
        'Map<String, dynamic> toJson();',
        'static BasicEntity fromJson(Map<String, dynamic> json) {',
        "var typename = json['__typename'] as String;",
        'switch(typename) {',
        "case 'User':",
        "return User.fromJson(json);",
        "case 'Animal':",
        "return Animal.fromJson(json);",
        'default:',
        'throw ArgumentError("Invalid type \$typename. \$typename does not implement BasicEntity or not defined");',
        '}',
        '}',
        '}'
      ]),
    );
  });
}
