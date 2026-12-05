import 'package:graphlink/src/model/gl_interface_definition.dart';
import 'package:graphlink/src/exceptions/parse_exception.dart';
import 'package:graphlink/src/model/built_in_dirctive_definitions.dart';
import 'package:graphlink/src/model/gl_enum_definition.dart';
import 'package:graphlink/src/model/gl_field.dart';
import 'package:graphlink/src/model/gl_type_definition.dart';
import 'package:graphlink/src/model/new_parser/gl_parser.dart';
import 'package:graphlink/src/parser_extensions/gl_grammar_resolved_extension.dart';

/// A value the store holds in a type JSON lacks: `toStore` writes it as an Extended JSON tag.
enum GLStoreTag {
  objectId('oid', 'readOid'),
  dateTime('date', 'readDate'),
  date('day', 'readDay'),
  decimal('decimal', 'readDecimal');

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

  /// The interfaces the store types and their projections implement, and the ones those extend.
  Set<GLInterfaceDefinition> get storeInterfaces {
    final found = <GLInterfaceDefinition>{};
    final pending = [for (final type in [...storeTypes, ...projectedStoreTypes]) ...type.interfaces];
    while (pending.isNotEmpty) {
      final next = pending.removeLast();
      if (found.add(next)) pending.addAll(next.interfaces);
    }
    return found;
  }

  /// The enums reachable from the store types.
  Set<GLEnumDefinition> get storeEnums => {
        for (final type in storeTypes)
          for (final field in storedFieldsOf(type))
            if (enums.containsKey(field.type.firstType.token)) enums[field.type.firstType.token]!,
      };

  /// Whether [def] gets `toStore` / `fromStore`, which accept only the values the schema declares.
  bool hasStoreForm(GLEnumDefinition def) => storeEnums.contains(def);

  /// The tag of [field]'s values (of its elements, for a list), or null when they are stored as their JSON value.
  GLStoreTag? storeTagOf(GLField field) {
    final token = field.type.firstType.token;
    if (field.hasDirective(glId) && token == 'ID') return GLStoreTag.objectId;
    final db = scalarCodecs[token]?.db;
    if (db != null) return _tagsByStore[db.store];
    return scalars.containsKey(token) ? _builtInTags[token] : null;
  }

  Set<GLStoreTag> storeTagsOf(GLTypeDefinition type) => {
        for (final field in storedFieldsOf(type))
          if (storeTagOf(field) != null) storeTagOf(field)!,
      };

  void validateStoreCodec(GLTypeDefinition type, GLField field) {
    final token = field.type.firstType.token;
    if (!scalars.containsKey(token)) return;
    final path = '${type.token}.${field.name.token}';
    final codec = scalarCodecs[token];
    if (codec != null && !codec.isAlias && !(codec.canDecode && codec.canEncode)) {
      throw ParseException('$path: typeMappings["$token"] needs both "fromJson" and "toJson" to be stored', info: field.name);
    }
    final tag = storeTagOf(field);
    final required = codec?.db == null ? (tag == null ? null : 'String') : _jsonTypeByStore[codec!.db!.store];
    if (required == null) return;
    final actual = _jsonTypeOf(token);
    final untaggedAndUnknown = tag == null && actual == null;
    if (actual == required || untaggedAndUnknown) return;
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
