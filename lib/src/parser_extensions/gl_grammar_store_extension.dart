import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_native_extension.dart';

/// A value the store holds in a type JSON lacks: `toStore` writes it as a GraphLink value tag.
enum GLStoreTag {
  objectId('oid', 'readOid'),
  dateTime('date', 'readDate'),
  date('day', 'readDay'),
  decimal('decimal', 'readDecimal'),
  real('real', 'readReal'),
  whole('whole', 'readWhole'),
  wide('wide', 'readWide');

  /// Names of the functions of the generated store runtime.
  final String write;
  final String read;

  const GLStoreTag(this.write, this.read);
}

const _builtInTags = {'DateTime': GLStoreTag.dateTime, 'BigDecimal': GLStoreTag.decimal};

const _tagsByStore = {
  'objectId': GLStoreTag.objectId,
  'dateTime': GLStoreTag.dateTime,
  'date': GLStoreTag.date,
  'decimal': GLStoreTag.decimal,
  'double': GLStoreTag.real,
  'int': GLStoreTag.whole,
  'long': GLStoreTag.wide,
};

const _numericTags = {GLStoreTag.real, GLStoreTag.whole, GLStoreTag.wide};

/// What a value is in the store, whatever the scalar or built-in type that holds it.
enum GLValueKind {
  int32,
  int64,
  real,
  decimal,
  dateTime,
  isoDate,
  objectId,
  text,
  boolean,
  document,
  list;

  bool get isNumber => this == int32 || this == int64 || this == real || this == decimal;
}

const _kindsByBuiltIn = {
  'Int': GLValueKind.int32,
  'Long': GLValueKind.int64,
  'Float': GLValueKind.real,
  'BigDecimal': GLValueKind.decimal,
  'DateTime': GLValueKind.dateTime,
  'Date': GLValueKind.isoDate,
  'String': GLValueKind.text,
  'ID': GLValueKind.text,
  'Boolean': GLValueKind.boolean,
};

const _kindsByStore = {
  'int': GLValueKind.int32,
  'long': GLValueKind.int64,
  'double': GLValueKind.real,
  'decimal': GLValueKind.decimal,
  'dateTime': GLValueKind.dateTime,
  'date': GLValueKind.isoDate,
  'objectId': GLValueKind.objectId,
  'string': GLValueKind.text,
  'bool': GLValueKind.boolean,
  'document': GLValueKind.document,
  'array': GLValueKind.list,
};

const _kindsByJsonType = {
  'Int': GLValueKind.int64,
  'Double': GLValueKind.real,
  'String': GLValueKind.text,
  'Bool': GLValueKind.boolean,
  'Map': GLValueKind.document,
  'List': GLValueKind.list,
};

const _tagsByKind = {
  GLValueKind.int32: GLStoreTag.whole,
  GLValueKind.int64: GLStoreTag.wide,
  GLValueKind.real: GLStoreTag.real,
};

const _jsonTypeByStore = {
  'string': 'String',
  'int': 'Int',
  'long': 'Int',
  'double': 'Double',
  'bool': 'Bool',
  'document': 'Map',
  'array': 'List',
  'decimal': 'String',
  'date': 'String',
  'dateTime': 'String',
  'objectId': 'String',
};

const _stringTypes = {'String', 'string', 'str'};

extension GLGrammarStoreExtension on GLParser {
  /// Entities, embedded types, and the projected types that stand for part of them.
  bool isStoreType(GLTypeDefinition type) => storeTypes.contains(type) || projectedStoreTypes.contains(type);

  /// The interfaces [generated] implement, and the ones those extend.
  Set<GLInterfaceDefinition> interfacesOf(Iterable<GLTypeDefinition> generated) {
    final found = <GLInterfaceDefinition>{};
    final pending = [for (final type in generated) ...type.interfaces];
    while (pending.isNotEmpty) {
      final next = pending.removeLast();
      if (found.add(next)) pending.addAll(next.interfaces);
    }
    return found;
  }

  /// The enums written in their stored form: those of the store types and of what native operations take.
  Set<GLEnumDefinition> get storeEnums => {
        for (final type in storeTypes)
          for (final field in type.fields)
            if (enums.containsKey(field.type.firstType.token)) enums[field.type.firstType.token]!,
        if (storeSerialization) ...[
          ...nativeArgumentEnums,
          for (final shape in documentShapes.values.where((s) => s.target == null))
            for (final member in shape.members)
              if (enums.containsKey(member.field.type.firstType.token)) enums[member.field.type.firstType.token]!,
        ],
      };

  /// Whether [def] gets `toStore` / `fromStore`, which accept only the values the schema declares.
  bool hasStoreForm(GLEnumDefinition def) => storeEnums.contains(def);

  /// What a value of [token] is in the store: a custom scalar by its `db.store`, else its `jsonType`; built-ins by name.
  /// Null for an enum, an embedded type, or a scalar with neither.
  GLValueKind? valueKindOf(String token) {
    final codec = scalarCodecs[token];
    if (codec?.db != null) return _kindsByStore[codec!.db!.store];
    final builtIn = _kindsByBuiltIn[token];
    if (builtIn != null) return builtIn;
    if (!scalars.containsKey(token)) return null;
    return _kindsByJsonType[codec?.jsonType];
  }

  /// Whether range filters, sort and `min` / `max` apply to [token]: numbers, dates, and what `db.ordered` declares.
  bool isOrderedToken(String token) {
    final kind = valueKindOf(token);
    if (kind != null && (kind.isNumber || kind == GLValueKind.dateTime || kind == GLValueKind.isoDate)) return true;
    return scalarCodecs[token]?.db?.ordered ?? false;
  }

  /// The tag of [field]'s values (of its elements, for a list), or null when they are stored as their JSON value.
  GLStoreTag? storeTagOf(GLField field) {
    final token = field.type.firstType.token;
    if (field.hasDirective(glId) && token == 'ID') return GLStoreTag.objectId;
    final db = scalarCodecs[token]?.db;
    if (db != null) return _tagsByStore[db.store];
    final numeric = _tagsByKind[valueKindOf(token)];
    if (numeric != null) return numeric;
    return scalars.containsKey(token) ? _builtInTags[token] : null;
  }

  /// Resolved fields included: their values are decoded from the document like stored ones.
  Set<GLStoreTag> storeTagsOf(GLTypeDefinition type) => {
        for (final field in type.fields)
          if (storeTagOf(field) != null) storeTagOf(field)!,
      };

  void validateStoreCodec(String owner, GLField field) {
    final token = field.type.firstType.token;
    if (!scalars.containsKey(token)) return;
    final path = '$owner.${field.name.token}';
    final codec = scalarCodecs[token];
    if (codec != null && !codec.isAlias && !(codec.canDecode && codec.canEncode)) {
      throw ParseException('$path: typeMappings["$token"] needs both "fromJson" and "toJson" to be stored', info: field.name);
    }
    final tag = storeTagOf(field);
    final numeric = _numericTags.contains(tag);
    if (numeric && codec?.db == null) return;
    final required = codec?.db == null ? (tag == null ? null : 'String') : _jsonTypeByStore[codec!.db!.store];
    if (required == null) return;
    final actual = _jsonTypeOf(token);
    final unknownAndCheckedWhenWritten = actual == null && (tag == null || numeric);
    if (actual == required || unknownAndCheckedWhenWritten) return;
    throw ParseException(
        '$path: $token must be a $required in JSON to be stored this way: map it to a string type in typeMappings, '
        'or give its codec "jsonType": "$required"',
        info: field.name);
  }

  String? _jsonTypeOf(String token) {
    final codec = scalarCodecs[token];
    if (codec?.jsonType != null) return codec!.jsonType;
    if (codec == null) return token == 'ID' || token == 'String' ? 'String' : null;
    return codec.isAlias && _stringTypes.contains(codec.type) ? 'String' : null;
  }
}
