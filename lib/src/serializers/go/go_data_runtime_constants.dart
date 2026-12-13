/// `graph_link_data.go`: the runtime of the Go database client. `GLQuery` writes MongoDB filters.
const goDataRuntime = r'''
import (
	"context"
	"fmt"
	"reflect"
	"strings"
)

// GLDbAdapter runs a command and returns its result. Values that JSON lacks are Extended JSON tags, such as
// {"$oid": "..."}. A command written in the schema arrives as {"native": <command>} in MongoDB's own words; an adapter you write must
// handle it too. find and aggregate return {"documents": [...]}, distinct {"values": [...]}, count {"n": ...}, update
// {"matched", "modified", "upsertedId"}, delete {"deleted"} and findAndModify {"document"}. Inside a native command,
// an object of several keys is a JsonObject, which keeps their order.
type GLDbAdapter interface {
	Execute(ctx context.Context, command map[string]any) (map[string]any, error)
}

// GLRequireResolver panics when a resolver is nil, a typed nil pointer included, which a plain comparison misses.
func GLRequireResolver(name string, resolver any) {
	if resolver != nil {
		v := reflect.ValueOf(resolver)
		switch v.Kind() {
		case reflect.Pointer, reflect.Map, reflect.Slice, reflect.Func, reflect.Interface, reflect.Chan:
			if !v.IsNil() {
				return
			}
		default:
			return
		}
	}
	panic("GraphLinkDataClient: " + name + " is missing")
}

const glDbSlot = "$gl"
const glDbLiteral = "$glLiteral"

type glDbAbsentMarker struct{}

var glDbAbsent = glDbAbsentMarker{}

// GLDbBind fills the slots of a command template. A slot bound to nil removes its key, and a parent left empty with it.
func GLDbBind(template map[string]any, variables map[string]any) map[string]any {
	command := map[string]any{}
	for key, value := range template {
		if resolved := glDbResolveSlot(value, variables); resolved != glDbAbsent {
			command[key] = resolved
		}
	}
	return command
}

// GLDbOptions refuses a negative limit or skip and an empty time zone. A sort, or a page without one, ends with
// tieBreakers: equal sort keys have no order of their own, so pages would overlap.
func GLDbOptions(store map[string]any, tieBreakers []any) (map[string]any, error) {
	if store == nil {
		return nil, nil
	}
	for _, name := range []string{"limit", "skip"} {
		if value, ok := store[name].(int); ok && value < 0 {
			return nil, &GLDbError{Kind: GLDbInvalidArgument, Message: "options." + name + " cannot be negative"}
		}
	}
	if zone, ok := store["timezone"].(string); ok && zone == "" {
		return nil, &GLDbError{Kind: GLDbInvalidArgument, Message: "options.timezone cannot be empty"}
	}
	sorts, _ := store["sort"].([]any)
	if len(sorts) == 0 && store["limit"] == nil && store["skip"] == nil {
		return store, nil
	}
	ordered := append([]any{}, sorts...)
	used := map[any]bool{}
	for _, pair := range ordered {
		if entry, _ := pair.([]any); len(entry) == 2 {
			used[entry[0]] = true
		}
	}
	for _, tie := range tieBreakers {
		if entry, _ := tie.([]any); len(entry) == 2 && !used[entry[0]] {
			ordered = append(ordered, tie)
		}
	}
	result := make(map[string]any, len(store)+1)
	for key, value := range store {
		result[key] = value
	}
	result["sort"] = ordered
	return result, nil
}

// GLDbNoRows is true when the options ask for no row at all.
func GLDbNoRows(store map[string]any) bool {
	limit, ok := store["limit"].(int)
	return ok && limit == 0
}

// GLDbRequireInsertable refuses an upsert that may insert a document without a required path, which no read could
// decode. A path is held when the update writes it or a path under it, or the filter says it equals a value.
func GLDbRequireInsertable(filter any, update any, required []string, operation string) error {
	written := map[string]bool{}
	glDbEqualities(filter, written)
	changes, _ := GLDbPlain(glDbUnordered(update)).(map[string]any)
	for operator, fields := range changes {
		switch operator {
		case "$unset", "$pull", "$pullAll", "$pop":
			continue
		}
		if document, ok := GLDbPlain(fields).(map[string]any); ok {
			for key := range document {
				written[key] = true
			}
		}
	}
	var missing []string
	for _, path := range required {
		held := false
		for key := range written {
			if key == path || strings.HasPrefix(key, path+".") {
				held = true
				break
			}
		}
		if !held {
			missing = append(missing, path)
		}
	}
	if len(missing) > 0 {
		return &GLDbError{Kind: GLDbInvalidArgument, Message: operation + ": an inserted document would miss " + strings.Join(missing, ", ")}
	}
	return nil
}

func glDbEqualities(filter any, out map[string]bool) {
	document, _ := GLDbPlain(glDbUnordered(filter)).(map[string]any)
	for key, value := range document {
		if key == "$and" {
			parts, _ := GLDbPlain(value).([]any)
			for _, part := range parts {
				glDbEqualities(part, out)
			}
			continue
		}
		if strings.HasPrefix(key, "$") {
			continue
		}
		operators, isDocument := GLDbPlain(value).(map[string]any)
		onlyOperators := isDocument && len(operators) > 0
		if isDocument && len(operators) == 1 {
			for name := range operators {
				if name == "$oid" || name == "$date" || name == "$numberDecimal" || name == "$numberLong" || name == "$numberInt" || name == "$numberDouble" {
					onlyOperators = false
				}
			}
		}
		for name := range operators {
			if !strings.HasPrefix(name, "$") {
				onlyOperators = false
			}
		}
		if !onlyOperators || operators["$eq"] != nil {
			out[key] = true
		}
	}
}

// GLDbSortDocument is the [field, direction] pairs of the options of an operation, as the ordered document a sort stage takes.
func GLDbSortDocument(pairs any) any {
	items, _ := GLDbPlain(pairs).([]any)
	sorted := NewJsonObject()
	for _, pair := range items {
		entry, _ := GLDbPlain(pair).([]any)
		if len(entry) != 2 {
			continue
		}
		if key, ok := entry[0].(string); ok {
			sorted.Set(key, entry[1])
		}
	}
	if len(sorted.Keys()) == 0 {
		return nil
	}
	return sorted
}

// glDbOrdered is an object of a native command, with its keys in the order written.
func glDbOrdered(pairs ...any) JsonObject {
	object := NewJsonObject()
	for i := 0; i+1 < len(pairs); i += 2 {
		key, _ := pairs[i].(string)
		object.Set(key, pairs[i+1])
	}
	return object
}

// glDbUnordered is value with every JsonObject as a map, for the checks that read it.
func glDbUnordered(value any) any {
	switch v := value.(type) {
	case JsonObject:
		return glDbUnordered(v.Map())
	case map[string]any:
		out := make(map[string]any, len(v))
		for key, item := range v {
			out[key] = glDbUnordered(item)
		}
		return out
	case []any:
		out := make([]any, len(v))
		for i, item := range v {
			out[i] = glDbUnordered(item)
		}
		return out
	}
	return value
}

func glDbResolveSlot(value any, variables map[string]any) any {
	switch v := value.(type) {
	case JsonObject:
		if path, ok := v.Get(glDbSlot).(string); ok {
			found := glDbLookup(variables, path)
			if found == nil {
				return glDbAbsent
			}
			if v.Get(glDbLiteral) != nil {
				return map[string]any{"$literal": found}
			}
			return found
		}
		bound := NewJsonObject()
		for _, key := range v.Keys() {
			if resolved := glDbResolveSlot(v.Get(key), variables); resolved != glDbAbsent {
				bound.Set(key, resolved)
			}
		}
		if len(bound.Keys()) == 0 && len(v.Keys()) > 0 {
			return glDbAbsent
		}
		return bound
	case map[string]any:
		if path, ok := v[glDbSlot].(string); ok {
			found := glDbLookup(variables, path)
			if found == nil {
				return glDbAbsent
			}
			if _, literal := v[glDbLiteral]; literal {
				return map[string]any{"$literal": found}
			}
			return found
		}
		bound := GLDbBind(v, variables)
		if len(bound) == 0 && len(v) > 0 {
			return glDbAbsent
		}
		return bound
	case []any:
		items := []any{}
		for _, item := range v {
			if resolved := glDbResolveSlot(item, variables); resolved != glDbAbsent {
				items = append(items, resolved)
			}
		}
		if len(items) == 0 && len(v) > 0 {
			return glDbAbsent
		}
		return items
	}
	return value
}

func glDbLookup(variables map[string]any, path string) any {
	var value any = variables
	for _, part := range strings.Split(path, ".") {
		switch m := GLDbPlain(value).(type) {
		case map[string]any:
			value = m[part]
		case JsonObject:
			value = m.Get(part)
		default:
			return nil
		}
	}
	return GLDbPlain(value)
}

// GLDbPlain is value without its pointers; nil for a nil pointer, slice or map.
func GLDbPlain(value any) any {
	if value == nil {
		return nil
	}
	v := reflect.ValueOf(value)
	for v.Kind() == reflect.Pointer || v.Kind() == reflect.Interface {
		if v.IsNil() {
			return nil
		}
		v = v.Elem()
	}
	switch v.Kind() {
	case reflect.Slice, reflect.Map:
		if v.IsNil() {
			return nil
		}
	}
	return v.Interface()
}

// GLDbPart is a part of a write: in its one statement under statements, or in the command itself when statements is "".
func GLDbPart(command map[string]any, statements string, key string) any {
	if statements == "" {
		return command[key]
	}
	list, _ := GLDbPlain(command[statements]).([]any)
	if len(list) == 0 {
		return nil
	}
	statement, _ := list[0].(map[string]any)
	return statement[key]
}

func GLDbRequireFilter(filter any, operation string) error {
	if where, ok := GLDbPlain(glDbUnordered(filter)).(map[string]any); ok && !GLQueryMatchesAll(where) {
		return nil
	}
	return glInvalid("%s: the filter is empty or matches every document", operation)
}

// GLDbRequireUpdate refuses no update at all, no stage, or only operators without a field.
func GLDbRequireUpdate(update any, operation string) error {
	empty := false
	switch v := GLDbPlain(glDbUnordered(update)).(type) {
	case nil:
		empty = true
	case []any:
		empty = len(v) == 0
	case map[string]any:
		empty = true
		for _, value := range v {
			if fields, ok := GLDbPlain(value).(map[string]any); !ok || len(fields) > 0 {
				empty = false
			}
		}
	}
	if empty {
		return glInvalid("%s: the update changes nothing", operation)
	}
	return nil
}

func GLDbDocument(result map[string]any) map[string]any {
	document, _ := result["document"].(map[string]any)
	return document
}

func GLDbDocuments(result map[string]any) []map[string]any {
	switch documents := result["documents"].(type) {
	case []map[string]any:
		return documents
	case []any:
		out := make([]map[string]any, 0, len(documents))
		for _, document := range documents {
			if m, ok := document.(map[string]any); ok {
				out = append(out, m)
			}
		}
		return out
	}
	return nil
}

func GLDbDecodeAll[T any](documents []map[string]any, decode func(map[string]any) (T, error)) ([]T, error) {
	out := make([]T, len(documents))
	for i, document := range documents {
		value, err := decode(document)
		if err != nil {
			return nil, err
		}
		out[i] = value
	}
	return out, nil
}

// GLDbValues reads the values of a distinct; a value of the wrong type is a DECODE error naming the operation.
func GLDbValues[T any](operation string, decode func(any) (T, error)) func(any) (T, error) {
	return func(values any) (T, error) {
		value, err := decode(values)
		if err != nil {
			var zero T
			return zero, glDecodeErr(fmt.Errorf("%s: %w", operation, err))
		}
		return value, nil
	}
}

// GLDbDecodeOne decodes the only document; nil when there is none, an error with tooMany when there are several.
func GLDbDecodeOne[T any](documents []map[string]any, decode func(map[string]any) (T, error), tooMany string) (*T, error) {
	if len(documents) > 1 {
		return nil, glDecode("%s", tooMany)
	}
	if len(documents) == 0 {
		return nil, nil
	}
	value, err := decode(documents[0])
	if err != nil {
		return nil, err
	}
	return &value, nil
}

// GLDbFlat writes the columns of the objects stored as columns into the document itself.
func GLDbFlat(m JsonObject) JsonObject {
	out := NewJsonObject()
	for _, key := range m.Keys() {
		if !strings.HasPrefix(key, ".columns.") {
			out.Set(key, m.Get(key))
			continue
		}
		GLStoreSetColumns(&out, key[len(".columns."):], m.Get(key))
	}
	return out
}

func glDbEncFilter[T interface{ ToStore() (map[string]any, error) }](v T) (any, error) {
	m, err := v.ToStore()
	if err != nil {
		return nil, err
	}
	return m, nil
}

// GLDbFilters is the stored form of each filter of an and or an or.
func GLDbFilters[T interface{ ToStoreAt(string) (map[string]any, error) }](query *GLQuery, filters []T, prefix string) []map[string]any {
	out := make([]map[string]any, len(filters))
	for i, filter := range filters {
		out[i] = query.Doc(filter.ToStoreAt(prefix))
	}
	return out
}

// GLQuery collects the conditions of a filter, and the first error met while encoding them.
type GLQuery struct {
	conditions map[string]any
	keys       []string
	all        []map[string]any
	nor        []map[string]any
	err        error
}

func NewGLQuery() *GLQuery {
	return &GLQuery{conditions: map[string]any{}}
}

// Value keeps value, or the error that encoding it returned.
func (q *GLQuery) Value(value any, err error) any {
	if err != nil && q.err == nil {
		q.err = err
	}
	return GLDbPlain(value)
}

// Doc keeps a stored filter, or the error that building it returned.
func (q *GLQuery) Doc(value map[string]any, err error) map[string]any {
	if err != nil && q.err == nil {
		q.err = err
	}
	return value
}

// Field adds an equality, operators on the same field, or both, which are AND-ed.
func (q *GLQuery) Field(key string, equal any, operators map[string]any) {
	if operators == nil {
		if equal != nil {
			q.put(key, equal)
		}
		return
	}
	if equal == nil {
		q.put(key, operators)
		return
	}
	if _, found := operators["$eq"]; found {
		q.put(key, operators)
		q.all = append(q.all, map[string]any{key: equal})
		return
	}
	combined := map[string]any{"$eq": equal}
	for operator, operand := range operators {
		combined[operator] = operand
	}
	q.put(key, combined)
}

func (q *GLQuery) ElementMatch(key, operator string, filter map[string]any) {
	if len(filter) > 0 {
		q.put(key, map[string]any{operator: filter})
	}
}

func (q *GLQuery) And(filters []map[string]any) {
	for _, filter := range filters {
		if len(filter) > 0 {
			q.all = append(q.all, filter)
		}
	}
}

// Or with no alternative matches nothing; an alternative without conditions matches everything, so nothing is added.
func (q *GLQuery) Or(filters []map[string]any) {
	for _, filter := range filters {
		if len(filter) == 0 {
			return
		}
	}
	if len(filters) == 0 {
		q.all = append(q.all, map[string]any{"_id": map[string]any{"$in": []any{}}})
		return
	}
	alternatives := make([]any, len(filters))
	for i, filter := range filters {
		alternatives[i] = filter
	}
	q.all = append(q.all, map[string]any{"$or": alternatives})
}

func (q *GLQuery) Not(filter map[string]any) {
	q.nor = append(q.nor, filter)
}

func (q *GLQuery) put(key string, value any) {
	if _, found := q.conditions[key]; found {
		q.all = append(q.all, map[string]any{key: value})
		return
	}
	q.conditions[key] = value
	q.keys = append(q.keys, key)
}

func (q *GLQuery) ToMap() (map[string]any, error) {
	if q.err != nil {
		return nil, q.err
	}
	query := map[string]any{}
	for key, value := range q.conditions {
		query[key] = value
	}
	rest := []any{}
	for _, condition := range q.all {
		if or, found := condition["$or"]; found && len(condition) == 1 && query["$or"] == nil {
			query["$or"] = or
		} else {
			rest = append(rest, condition)
		}
	}
	if len(rest) > 0 {
		query["$and"] = rest
	}
	if len(q.nor) > 0 {
		nor := make([]any, len(q.nor))
		for i, filter := range q.nor {
			nor[i] = filter
		}
		query["$nor"] = nor
	}
	return query, nil
}

// GLQueryMatchesAll is true when the conditions alone show that every document matches: none at all, or such as
// {"$nin": []}.
func GLQueryMatchesAll(filter map[string]any) bool {
	for key, value := range filter {
		if !glDbAlwaysTrue(key, value) {
			return false
		}
	}
	return true
}

func glDbFilterList(value any) []map[string]any {
	items, _ := value.([]any)
	out := make([]map[string]any, 0, len(items))
	for _, item := range items {
		if m, ok := item.(map[string]any); ok {
			out = append(out, m)
		}
	}
	return out
}

func glDbMatchesNone(filter map[string]any) bool {
	for key, value := range filter {
		if glDbAlwaysFalse(key, value) {
			return true
		}
	}
	return false
}

func glDbAlwaysTrue(key string, value any) bool {
	switch key {
	case "$and":
		for _, filter := range glDbFilterList(value) {
			if !GLQueryMatchesAll(filter) {
				return false
			}
		}
		return true
	case "$or":
		for _, filter := range glDbFilterList(value) {
			if GLQueryMatchesAll(filter) {
				return true
			}
		}
		return false
	case "$nor":
		for _, filter := range glDbFilterList(value) {
			if !glDbMatchesNone(filter) {
				return false
			}
		}
		return true
	}
	operators, ok := value.(map[string]any)
	if !ok || len(operators) == 0 {
		return false
	}
	for operator, operand := range operators {
		if operator != "$nin" || !glDbIsEmptyList(operand) {
			return false
		}
	}
	return true
}

func glDbAlwaysFalse(key string, value any) bool {
	switch key {
	case "$and":
		for _, filter := range glDbFilterList(value) {
			if glDbMatchesNone(filter) {
				return true
			}
		}
		return false
	case "$or":
		for _, filter := range glDbFilterList(value) {
			if !glDbMatchesNone(filter) {
				return false
			}
		}
		return true
	case "$nor":
		for _, filter := range glDbFilterList(value) {
			if GLQueryMatchesAll(filter) {
				return true
			}
		}
		return false
	}
	operators, ok := value.(map[string]any)
	if !ok {
		return false
	}
	return glDbIsEmptyList(operators["$in"]) || glDbIsEmptyList(operators["$all"])
}

func glDbIsEmptyList(value any) bool {
	value = GLDbPlain(value)
	if value == nil {
		return false
	}
	v := reflect.ValueOf(value)
	return v.Kind() == reflect.Slice && v.Len() == 0
}

// GLUpdate collects the changes of a patch. One patch changes a field once.
type GLUpdate struct {
	operators map[string]map[string]any
	paths     map[string]bool
	filters   []any
	lists     []string
	edited    string
	elements  int
	changes   int
	err       error
}

func NewGLUpdate() *GLUpdate {
	return &GLUpdate{operators: map[string]map[string]any{}, paths: map[string]bool{}}
}

// Value keeps value, or the error that encoding it returned.
func (u *GLUpdate) Value(value any, err error) any {
	if err != nil && u.err == nil {
		u.err = err
	}
	return GLDbPlain(value)
}

func (u *GLUpdate) Add(operator, path string, value any) {
	if u.elements > 0 && operator == "$setOnInsert" {
		u.fail("setOnInsert cannot change an element of '%s'", path)
		return
	}
	if !u.claim(path) {
		return
	}
	u.changes++
	if u.operators[operator] == nil {
		u.operators[operator] = map[string]any{}
	}
	u.operators[operator][path] = value
}

func (u *GLUpdate) fail(format string, args ...any) {
	if u.err == nil {
		u.err = glInvalid(format, args...)
	}
}

func (u *GLUpdate) claim(path string) bool {
	if u.paths[path] {
		u.fail("the patch changes '%s' twice", path)
		return false
	}
	u.paths[path] = true
	return true
}

// Edit changes the elements of the list at path that match filter.
func (u *GLUpdate) Edit(path string, filter any, patch func(prefix string)) {
	where, _ := GLDbPlain(glDbUnordered(filter)).(map[string]any)
	if GLQueryMatchesAll(where) {
		u.fail("the element filter of '%s' is empty or matches every element: use updateAll", path)
		return
	}
	if !u.claim(path) {
		return
	}
	u.markEdited(path)
	identifier := fmt.Sprintf("e%d", len(u.filters))
	u.filters = append(u.filters, glDbPrefixed(where, identifier+"."))
	u.element(path, path+".$["+identifier+"].", patch)
}

// EditAll changes every element of the list at path.
func (u *GLUpdate) EditAll(path string, patch func(prefix string)) {
	if !u.claim(path) {
		return
	}
	u.markEdited(path)
	identifier := fmt.Sprintf("e%d", len(u.filters))
	u.filters = append(u.filters, map[string]any{identifier: map[string]any{"$type": "object"}})
	u.element(path, path+".$["+identifier+"].", patch)
}

func (u *GLUpdate) markEdited(path string) {
	if u.edited == "" {
		u.edited = path
	}
}

// RefuseInsert fails an upsert that edits elements: an insert has none to change.
func (u *GLUpdate) RefuseInsert(operation string) {
	if u.edited != "" {
		u.fail("%s: an element edit cannot be inserted; use an update for '%s'", operation, u.edited)
	}
}

// RequireList says the list at path is optional: a document or an element without it has nothing to change, and is not matched.
func (u *GLUpdate) RequireList(path string) {
	at := strings.LastIndex(path, ".$[")
	if at < 0 {
		u.lists = append(u.lists, path)
		return
	}
	end := at + strings.Index(path[at:], "]")
	identifier := path[at+3 : end]
	var index int
	fmt.Sscanf(identifier[1:], "%d", &index)
	condition := map[string]any{identifier + "." + path[end+2:]: map[string]any{"$type": "array"}}
	u.filters[index] = map[string]any{"$and": []any{u.filters[index], condition}}
}

// Guard is the filter of the document, with the lists it must hold.
func (u *GLUpdate) Guard(filter map[string]any) map[string]any {
	parts := []any{}
	if len(filter) > 0 {
		parts = append(parts, filter)
	}
	for _, list := range u.lists {
		parts = append(parts, map[string]any{list: map[string]any{"$type": "array"}})
	}
	switch len(parts) {
	case 0:
		return filter
	case 1:
		return parts[0].(map[string]any)
	}
	return map[string]any{"$and": parts}
}

func (u *GLUpdate) element(path, prefix string, patch func(prefix string)) {
	before := u.changes
	u.elements++
	patch(prefix)
	u.elements--
	if u.changes == before {
		u.fail("the element patch of '%s' changes nothing", path)
	}
}

// ArrayFilters is one filter per edit, in the order of their identifiers; nil when there is none.
func (u *GLUpdate) ArrayFilters() any {
	if len(u.filters) == 0 {
		return nil
	}
	return u.filters
}

// The keys of a filter name fields of the element; the logical operators hold more filters.
func glDbPrefixed(filter map[string]any, prefix string) map[string]any {
	out := make(map[string]any, len(filter))
	for key, value := range filter {
		if !strings.HasPrefix(key, "$") {
			out[prefix+key] = value
			continue
		}
		children, _ := value.([]any)
		prefixed := make([]any, len(children))
		for i, child := range children {
			where, _ := child.(map[string]any)
			prefixed[i] = glDbPrefixed(where, prefix)
		}
		out[key] = prefixed
	}
	return out
}

// Replace writes the columns of an object: the ones the document holds are set, the others are removed.
func (u *GLUpdate) Replace(set, unset, prefix string, document any, columns []string) {
	stored, _ := document.(JsonObject)
	present := map[string]bool{}
	for _, key := range stored.Keys() {
		present[key] = true
	}
	for _, column := range columns {
		if present[column] {
			u.Add(set, prefix+column, stored.Get(column))
		} else {
			u.Add(unset, prefix+column, "")
		}
	}
}

func (u *GLUpdate) AddEach(operator, path string, values any) {
	u.Add(operator, path, map[string]any{"$each": values})
}

func (u *GLUpdate) ToMap() (map[string]any, error) {
	if u.err != nil {
		return nil, u.err
	}
	if len(u.operators) == 0 {
		return nil, glInvalid("the patch changes nothing")
	}
	out := map[string]any{}
	for operator, fields := range u.operators {
		out[operator] = fields
	}
	return out, nil
}

''';

/// `graph_link_resolving.go`: written only when the client calls resolvers.
const goResolverRuntime = r'''
import (
	"fmt"
	"reflect"
	"strings"
)

// GLSelection holds the selected paths, each with its stored path: nil for what is not stored with the target.
type GLSelection struct {
	paths  []string
	stored map[string]any
}

func NewGLSelection(paths []string, stored map[string]any) GLSelection {
	return GLSelection{paths: paths, stored: stored}
}

func (s GLSelection) Paths() []string {
	return append([]string(nil), s.paths...)
}

func (s GLSelection) StorePaths() []string {
	out := []string{}
	for _, path := range s.paths {
		if name, ok := s.stored[path].(string); ok {
			out = append(out, name)
		}
	}
	return out
}

func (s GLSelection) StoreName(path string) (string, bool) {
	name, ok := s.stored[path].(string)
	return name, ok
}

func (s GLSelection) Contains(path string) bool {
	_, found := s.stored[path]
	return found
}

// GLResolveError reports a resolved field that could not be filled.
type GLResolveError struct {
	Message string
}

func (e *GLResolveError) Error() string { return e.Message }

type glResolutionStep struct {
	field string
	keys  []any
	held  map[any]bool
}

// GLResolutionPath is the resolved fields being filled above a read, with their keys.
type GLResolutionPath struct {
	steps []glResolutionStep
}

func (p GLResolutionPath) extend(field string, keys []any) GLResolutionPath {
	held := make(map[any]bool, len(keys))
	for _, key := range keys {
		held[key] = true
	}
	steps := append(append([]glResolutionStep(nil), p.steps...), glResolutionStep{field: field, keys: keys, held: held})
	return GLResolutionPath{steps: steps}
}

// check fails when one of the keys is already being resolved above: a resolver read it through the client.
func (p GLResolutionPath) check(field string, keys []any) error {
	for _, step := range p.steps {
		if step.field != field {
			continue
		}
		for _, key := range keys {
			if step.held[key] {
				return &GLResolveError{Message: fmt.Sprintf(
					"%s resolves back into itself for key %v: %s. Read with context.rows.", field, key, p.describe(key))}
			}
		}
	}
	return nil
}

func (p GLResolutionPath) describe(key any) string {
	parts := make([]string, len(p.steps))
	for i, step := range p.steps {
		shown := key
		if !step.held[key] && len(step.keys) > 0 {
			shown = step.keys[0]
		}
		parts[i] = fmt.Sprintf("%s[%v]", step.field, shown)
	}
	return strings.Join(parts, " → ")
}

func GLResolvingCopies(documents []map[string]any) []map[string]any {
	out := make([]map[string]any, len(documents))
	for i, document := range documents {
		copied := make(map[string]any, len(document))
		for key, value := range document {
			copied[key] = value
		}
		out[i] = copied
	}
	return out
}

// GLDbKey reads a key stored under name in a document of owner; not found when it is null. A value of the wrong type
// is a DECODE error naming both.
func GLDbKey[K comparable](owner, name string, decode func(any) (K, error)) func(map[string]any) (K, bool, error) {
	return func(document map[string]any) (K, bool, error) {
		return GLDbKeyPart(document, owner, name, decode)
	}
}

func GLDbKeyPart[K any](document map[string]any, owner, name string, decode func(any) (K, error)) (K, bool, error) {
	var zero K
	if document[name] == nil {
		return zero, false, nil
	}
	value, err := decode(document[name])
	if err != nil {
		return zero, false, glStoreFieldError(owner, name, err)
	}
	return value, true, nil
}

// GLResolve fills a resolved field into stored documents: one call with every distinct key. It returns the resolution
// path below the field.
func GLResolve[K comparable](
	documents []map[string]any,
	field string,
	name string,
	inherited GLResolutionPath,
	above GLResolutionPath,
	key func(map[string]any) (K, bool, error),
	resolver func([]K, GLResolutionPath) (map[K]any, error),
	missing func(found bool, key any) (any, error),
) (GLResolutionPath, error) {
	keys := make([]K, len(documents))
	present := make([]bool, len(documents))
	distinct := []K{}
	asked := []any{}
	seen := map[K]bool{}
	for i, document := range documents {
		value, found, err := key(document)
		if err != nil {
			return above, err
		}
		keys[i], present[i] = value, found
		if found && !seen[value] {
			seen[value] = true
			distinct = append(distinct, value)
			asked = append(asked, value)
		}
	}
	if err := inherited.check(name, asked); err != nil {
		return above, err
	}
	below := above.extend(name, asked)
	found := map[K]any{}
	if len(distinct) > 0 {
		var err error
		if found, err = resolver(distinct, below); err != nil {
			return above, err
		}
	}
	for i, document := range documents {
		if present[i] {
			if value, ok := found[keys[i]]; ok && !glDbIsNil(value) {
				document[field] = value
				continue
			}
		}
		value, err := missing(present[i], keys[i])
		if err != nil {
			return above, err
		}
		document[field] = value
	}
	return below, nil
}

// GLResolvingDocuments is the documents a resolved field holds, in whatever lists.
func GLResolvingDocuments(parents []map[string]any, field string) []map[string]any {
	found := []map[string]any{}
	var add func(value any)
	add = func(value any) {
		switch typed := value.(type) {
		case []any:
			for _, element := range typed {
				add(element)
			}
		case map[string]any:
			found = append(found, typed)
		}
	}
	for _, parent := range parents {
		add(parent[field])
	}
	return found
}

// GLResolveStored converts what a resolver returned to the form of stored documents.
func GLResolveStored[K comparable, V any](found map[K]V, store func(V) (any, error)) (map[K]any, error) {
	stored := make(map[K]any, len(found))
	for key, value := range found {
		if glDbIsNil(value) {
			continue
		}
		encoded, err := store(value)
		if err != nil {
			return nil, err
		}
		stored[key] = glDbPlain(encoded)
	}
	return stored, nil
}

func glDbPlain(value any) any {
	switch typed := value.(type) {
	case JsonObject:
		return glDbPlain(typed.Map())
	case map[string]any:
		out := make(map[string]any, len(typed))
		for key, element := range typed {
			out[key] = glDbPlain(element)
		}
		return out
	case []any:
		out := make([]any, len(typed))
		for i, element := range typed {
			out[i] = glDbPlain(element)
		}
		return out
	}
	// ToStore keeps what needs no conversion as it is: a pointer for a nullable value, a typed slice for a list.
	switch v := reflect.ValueOf(value); v.Kind() {
	case reflect.Pointer:
		if v.IsNil() {
			return nil
		}
		return glDbPlain(v.Elem().Interface())
	case reflect.Slice:
		if v.Type().Elem().Kind() != reflect.Uint8 {
			out := make([]any, v.Len())
			for i := range out {
				out[i] = glDbPlain(v.Index(i).Interface())
			}
			return out
		}
	}
	return value
}

func GLResolveGroupMany[K comparable](rows []map[string]any, key func(map[string]any) (K, bool, error)) (map[K]any, error) {
	found := map[K]any{}
	for _, row := range rows {
		value, ok, err := key(row)
		if err != nil {
			return nil, err
		}
		if !ok {
			continue
		}
		group, _ := found[value].([]any)
		found[value] = append(group, row)
	}
	return found, nil
}

func GLResolveGroupOne[K comparable](
	rows []map[string]any, field string, key func(map[string]any) (K, bool, error),
) (map[K]any, error) {
	found := map[K]any{}
	for _, row := range rows {
		value, ok, err := key(row)
		if err != nil {
			return nil, err
		}
		if !ok {
			continue
		}
		if _, exists := found[value]; exists {
			return nil, &GLResolveError{Message: fmt.Sprintf("%s has more than one value for %v", field, value)}
		}
		found[value] = row
	}
	return found, nil
}

// GLResolveEach calls a resolver of one key per key.
func GLResolveEach[K comparable, V any](keys []K, resolver func(K) (V, bool, error)) (map[K]V, error) {
	found := map[K]V{}
	for _, key := range keys {
		value, ok, err := resolver(key)
		if err != nil {
			return nil, err
		}
		if ok {
			found[key] = value
		}
	}
	return found, nil
}

func GLResolveNull(bool, any) (any, error) { return nil, nil }

func GLResolveEmpty(empty any) func(bool, any) (any, error) {
	return func(bool, any) (any, error) { return empty, nil }
}

func GLResolveRequired(field string) func(bool, any) (any, error) {
	return func(found bool, key any) (any, error) {
		if !found {
			return nil, &GLResolveError{Message: field + " has a null key"}
		}
		return nil, &GLResolveError{Message: fmt.Sprintf("%s has no value for %v", field, key)}
	}
}

func glDbIsNil(value any) bool {
	if value == nil {
		return true
	}
	v := reflect.ValueOf(value)
	switch v.Kind() {
	case reflect.Pointer, reflect.Map, reflect.Slice, reflect.Interface:
		return v.IsNil()
	}
	return false
}
''';

/// Appended to the resolving file when there are hand-written resolvers.
const goResolverContext = r'''
// GLDbContext is what a resolver gets besides the keys. Read with Rows, which resolves nothing. Client is for a value
// computed from resolved fields. Selection says what the operation selects under the field.
type GLDbContext struct {
	Client    *GraphLinkDataClient
	Rows      *GraphLinkDataRows
	Selection GLSelection
}
''';

/// `gl_mongo_adapter.go`: the adapter on the official driver (`go.mongodb.org/mongo-driver/v2`).
const goMongoAdapter = r'''
import (
	"context"
	"errors"
	"fmt"
	"math"
	"reflect"
	"sort"
	"strconv"
	"time"

	"go.mongodb.org/mongo-driver/v2/bson"
	"go.mongodb.org/mongo-driver/v2/mongo"
	"go.mongodb.org/mongo-driver/v2/mongo/options"
)

// GLMongoAdapter runs the commands with the official driver.
type GLMongoAdapter struct {
	database *mongo.Database
}

func NewGLMongoAdapter(database *mongo.Database) *GLMongoAdapter {
	return &GLMongoAdapter{database: database}
}

func (a *GLMongoAdapter) Execute(ctx context.Context, command map[string]any) (map[string]any, error) {
	result, err := a.execute(ctx, command)
	return result, glMongoError(err)
}

// glMongoError turns a driver error into a GLDbError: DUPLICATE_KEY for a unique key, DATABASE for the rest.
func glMongoError(err error) error {
	var existing *GLDbError
	if err == nil || errors.As(err, &existing) {
		return err
	}
	return &GLDbError{Kind: glMongoKind(err), Message: err.Error(), Cause: err}
}

func glMongoKind(err error) GLDbErrorKind {
	if mongo.IsDuplicateKeyError(err) {
		return GLDbDuplicateKey
	}
	return GLDbDatabase
}

func (a *GLMongoAdapter) execute(ctx context.Context, command map[string]any) (map[string]any, error) {
	if err := glMongoCheck(command); err != nil {
		return nil, err
	}
	if native, ok := command["native"].(map[string]any); ok {
		return a.native(ctx, native)
	}
	switch {
	case command["find"] != nil:
		find := options.Find()
		if projection := command["projection"]; projection != nil {
			find.SetProjection(glMongoBson(projection))
		}
		if sort := glMongoSort(command["sort"]); sort != nil {
			find.SetSort(sort)
		}
		if limit, ok := glMongoInt(command["limit"]); ok {
			find.SetLimit(limit)
		}
		if skip, ok := glMongoInt(command["skip"]); ok {
			find.SetSkip(skip)
		}
		cursor, err := a.collection(command, "find").Find(ctx, glMongoFilter(command["filter"]), find)
		if err != nil {
			return nil, err
		}
		return glMongoRows(ctx, cursor)
	case command["count"] != nil:
		n, err := a.collection(command, "count").CountDocuments(ctx, glMongoFilter(command["filter"]))
		if err != nil {
			return nil, err
		}
		return map[string]any{"n": n}, nil
	case command["insertOne"] != nil:
		inserted, err := a.collection(command, "insertOne").InsertOne(ctx, glMongoBson(command["document"]))
		if err != nil {
			return nil, err
		}
		return map[string]any{"insertedId": glMongoPlain(inserted.InsertedID)}, nil
	case command["insertMany"] != nil:
		documents, _ := GLDbPlain(command["documents"]).([]any)
		items := make([]any, len(documents))
		ids := make([]any, len(documents))
		for i, document := range documents {
			items[i], ids[i] = glMongoWithId(glMongoBson(document))
		}
		inserted, err := a.collection(command, "insertMany").InsertMany(ctx, items)
		if err != nil {
			var bulk mongo.BulkWriteException
			if errors.As(err, &bulk) && len(bulk.WriteErrors) > 0 {
				written := bulk.WriteErrors[0].Index
				for _, failed := range bulk.WriteErrors {
					written = min(written, failed.Index)
				}
				return nil, &GLDbError{
					Kind:    glMongoKind(err),
					Message: fmt.Sprintf("insertMany failed after %d of %d documents: %v", written, len(documents), err),
					Written: ids[:written],
					Cause:   err,
				}
			}
			return nil, err
		}
		insertedIds := make([]any, len(inserted.InsertedIDs))
		for i, id := range inserted.InsertedIDs {
			insertedIds[i] = glMongoPlain(id)
		}
		return map[string]any{"insertedIds": insertedIds}, nil
	case command["updateMany"] != nil:
		upsert := command["upsert"] == true
		many := options.UpdateMany().SetUpsert(upsert)
		if arrayFilters, ok := glMongoBson(command["arrayFilters"]).(bson.A); ok {
			many.SetArrayFilters(arrayFilters)
		}
		updated, err := a.collection(command, "updateMany").UpdateMany(ctx, glMongoFilter(command["filter"]),
			glMongoBson(command["update"]), many)
		if err != nil {
			return nil, err
		}
		return glMongoUpdated(updated), nil
	case command["deleteMany"] != nil:
		deleted, err := a.collection(command, "deleteMany").DeleteMany(ctx, glMongoFilter(command["filter"]))
		if err != nil {
			return nil, err
		}
		return map[string]any{"deleted": deleted.DeletedCount}, nil
	case command["findOneAndUpdate"] != nil:
		update := options.FindOneAndUpdate().SetReturnDocument(options.After)
		if arrayFilters, ok := glMongoBson(command["arrayFilters"]).(bson.A); ok {
			update.SetArrayFilters(arrayFilters)
		}
		if projection := command["projection"]; projection != nil {
			update.SetProjection(glMongoBson(projection))
		}
		if sort := glMongoSort(command["sort"]); sort != nil {
			update.SetSort(sort)
		}
		found := a.collection(command, "findOneAndUpdate").FindOneAndUpdate(ctx, glMongoFilter(command["filter"]),
			glMongoBson(command["update"]), update)
		return glMongoOne(found)
	case command["findOneAndDelete"] != nil:
		remove := options.FindOneAndDelete()
		if projection := command["projection"]; projection != nil {
			remove.SetProjection(glMongoBson(projection))
		}
		if sort := glMongoSort(command["sort"]); sort != nil {
			remove.SetSort(sort)
		}
		return glMongoOne(a.collection(command, "findOneAndDelete").FindOneAndDelete(ctx, glMongoFilter(command["filter"]), remove))
	}
	return nil, glInvalid("unknown command: %v", command)
}

func (a *GLMongoAdapter) native(ctx context.Context, command map[string]any) (map[string]any, error) {
	switch {
	case command["findAndModify"] != nil:
		return a.findAndModify(ctx, command)
	case command["update"] != nil:
		return a.nativeUpdate(ctx, command)
	case command["delete"] != nil:
		statement := glMongoStatement(command["deletes"])
		collection := a.collection(command, "delete")
		filter := glMongoFilter(statement["q"])
		var deleted *mongo.DeleteResult
		var err error
		if limit, _ := glMongoInt(statement["limit"]); limit == 1 {
			deleted, err = collection.DeleteOne(ctx, filter)
		} else {
			deleted, err = collection.DeleteMany(ctx, filter)
		}
		if err != nil {
			return nil, err
		}
		return map[string]any{"deleted": deleted.DeletedCount}, nil
	case command["find"] != nil:
		find := options.Find()
		if projection := command["projection"]; projection != nil {
			find.SetProjection(glMongoBson(projection))
		}
		if sort := command["sort"]; sort != nil {
			find.SetSort(glMongoBson(sort))
		}
		if limit, ok := glMongoInt(command["limit"]); ok {
			find.SetLimit(limit)
		}
		if skip, ok := glMongoInt(command["skip"]); ok {
			find.SetSkip(skip)
		}
		cursor, err := a.collection(command, "find").Find(ctx, glMongoFilter(command["filter"]), find)
		if err != nil {
			return nil, err
		}
		return glMongoRows(ctx, cursor)
	case command["aggregate"] != nil:
		stages, _ := GLDbPlain(command["pipeline"]).([]any)
		pipeline := bson.A{}
		for _, stage := range stages {
			pipeline = append(pipeline, glMongoBson(stage))
		}
		aggregate := options.Aggregate()
		if command["allowDiskUse"] == true {
			aggregate.SetAllowDiskUse(true)
		}
		cursor, err := a.collection(command, "aggregate").Aggregate(ctx, pipeline, aggregate)
		if err != nil {
			return nil, err
		}
		return glMongoRows(ctx, cursor)
	case command["distinct"] != nil:
		key, _ := command["key"].(string)
		distinct := a.collection(command, "distinct").Distinct(ctx, key, glMongoFilter(command["query"]))
		if err := distinct.Err(); err != nil {
			return nil, err
		}
		raw, err := distinct.Raw()
		if err != nil {
			return nil, err
		}
		elements, err := raw.Values()
		if err != nil {
			return nil, err
		}
		values := make([]any, len(elements))
		for i, element := range elements {
			var value any
			if err := element.Unmarshal(&value); err != nil {
				return nil, err
			}
			values[i] = glMongoPlain(value)
		}
		return map[string]any{"values": values}, nil
	case command["count"] != nil:
		count := options.Count()
		if limit, ok := glMongoInt(command["limit"]); ok {
			count.SetLimit(limit)
		}
		if skip, ok := glMongoInt(command["skip"]); ok {
			count.SetSkip(skip)
		}
		n, err := a.collection(command, "count").CountDocuments(ctx, glMongoFilter(command["query"]), count)
		if err != nil {
			return nil, err
		}
		return map[string]any{"n": n}, nil
	}
	return nil, glInvalid("unknown native command: %v", command)
}

func (a *GLMongoAdapter) nativeUpdate(ctx context.Context, command map[string]any) (map[string]any, error) {
	statement := glMongoStatement(command["updates"])
	collection := a.collection(command, "update")
	filter := glMongoFilter(statement["q"])
	update := glMongoUpdate(statement["u"])
	upsert := statement["upsert"] == true
	arrayFilters, _ := glMongoBson(statement["arrayFilters"]).(bson.A)
	var updated *mongo.UpdateResult
	var err error
	if statement["multi"] == true {
		many := options.UpdateMany().SetUpsert(upsert)
		if arrayFilters != nil {
			many.SetArrayFilters(arrayFilters)
		}
		updated, err = collection.UpdateMany(ctx, filter, update, many)
	} else {
		one := options.UpdateOne().SetUpsert(upsert)
		if arrayFilters != nil {
			one.SetArrayFilters(arrayFilters)
		}
		updated, err = collection.UpdateOne(ctx, filter, update, one)
	}
	if err != nil {
		return nil, err
	}
	return glMongoUpdated(updated), nil
}

func (a *GLMongoAdapter) findAndModify(ctx context.Context, command map[string]any) (map[string]any, error) {
	collection := a.collection(command, "findAndModify")
	filter := glMongoFilter(command["query"])
	if command["remove"] == true {
		remove := options.FindOneAndDelete()
		if sort := command["sort"]; sort != nil {
			remove.SetSort(glMongoBson(sort))
		}
		if fields := command["fields"]; fields != nil {
			remove.SetProjection(glMongoBson(fields))
		}
		return glMongoOne(collection.FindOneAndDelete(ctx, filter, remove))
	}
	update := options.FindOneAndUpdate().SetUpsert(command["upsert"] == true).SetReturnDocument(options.Before)
	if command["new"] == true {
		update.SetReturnDocument(options.After)
	}
	if sort := command["sort"]; sort != nil {
		update.SetSort(glMongoBson(sort))
	}
	if fields := command["fields"]; fields != nil {
		update.SetProjection(glMongoBson(fields))
	}
	if arrayFilters, ok := glMongoBson(command["arrayFilters"]).(bson.A); ok {
		update.SetArrayFilters(arrayFilters)
	}
	return glMongoOne(collection.FindOneAndUpdate(ctx, filter, glMongoUpdate(command["update"]), update))
}

func glMongoStatement(statements any) map[string]any {
	list, _ := GLDbPlain(statements).([]any)
	if len(list) == 0 {
		return map[string]any{}
	}
	statement, _ := list[0].(map[string]any)
	return statement
}

// glMongoUpdate is an update document, or the stages of a pipeline.
func glMongoUpdate(value any) any {
	if stages, ok := GLDbPlain(value).([]any); ok {
		pipeline := bson.A{}
		for _, stage := range stages {
			pipeline = append(pipeline, glMongoBson(stage))
		}
		return pipeline
	}
	return glMongoFilter(value)
}

func glMongoUpdated(updated *mongo.UpdateResult) map[string]any {
	result := map[string]any{"matched": updated.MatchedCount, "modified": updated.ModifiedCount}
	if updated.UpsertedID != nil {
		result["upsertedId"] = glMongoPlain(updated.UpsertedID)
	}
	return result
}

func (a *GLMongoAdapter) collection(command map[string]any, name string) *mongo.Collection {
	collection, _ := command[name].(string)
	return a.database.Collection(collection)
}

func glMongoOne(found *mongo.SingleResult) (map[string]any, error) {
	var document bson.D
	if err := found.Decode(&document); err != nil {
		if errors.Is(err, mongo.ErrNoDocuments) {
			return map[string]any{"document": nil}, nil
		}
		return nil, err
	}
	return map[string]any{"document": glMongoPlain(document)}, nil
}

func glMongoRows(ctx context.Context, cursor *mongo.Cursor) (map[string]any, error) {
	var documents []bson.D
	if err := cursor.All(ctx, &documents); err != nil {
		return nil, err
	}
	rows := make([]any, len(documents))
	for i, document := range documents {
		rows[i] = glMongoPlain(document)
	}
	return map[string]any{"documents": rows}, nil
}

func glMongoInt(value any) (int64, bool) {
	switch n := GLDbPlain(value).(type) {
	case int:
		return int64(n), true
	case int32:
		return int64(n), true
	case int64:
		return n, true
	case float64:
		return int64(n), true
	}
	return 0, false
}

func glMongoFilter(value any) any {
	if GLDbPlain(value) == nil {
		return bson.D{}
	}
	return glMongoBson(value)
}

func glMongoSort(value any) any {
	pairs, ok := GLDbPlain(value).([]any)
	if !ok || len(pairs) == 0 {
		return nil
	}
	sorted := bson.D{}
	for _, pair := range pairs {
		items, _ := GLDbPlain(pair).([]any)
		if len(items) != 2 {
			continue
		}
		key, _ := items[0].(string)
		direction, _ := glMongoInt(items[1])
		sorted = append(sorted, bson.E{Key: key, Value: direction})
	}
	return sorted
}

// glMongoWithId gives a document an _id when it has none, and returns it with the plain form of its id.
func glMongoWithId(document any) (any, any) {
	fields, ok := document.(bson.D)
	if !ok {
		return document, nil
	}
	for _, field := range fields {
		if field.Key == "_id" {
			return fields, glMongoPlain(field.Value)
		}
	}
	id := bson.NewObjectID()
	return append(fields, bson.E{Key: "_id", Value: id}), glMongoPlain(id)
}

// glMongoCheck refuses a tag that holds something other than its type: {"$date": "yesterday"} is no date, and must not
// be written as a document.
func glMongoCheck(value any) error {
	switch v := GLDbPlain(value).(type) {
	case JsonObject:
		for _, key := range v.Keys() {
			if err := glMongoCheck(v.Get(key)); err != nil {
				return err
			}
		}
	case map[string]any:
		if len(v) == 1 {
			for tag, content := range v {
				switch tag {
				case "$oid":
					if _, err := bson.ObjectIDFromHex(fmt.Sprint(content)); err != nil {
						return &GLDbError{Kind: GLDbInvalidArgument, Message: fmt.Sprintf("expected an id of 24 hexadecimal digits, got %q", content)}
					}
					return nil
				case "$date":
					if text, ok := content.(string); !ok {
						return &GLDbError{Kind: GLDbInvalidArgument, Message: fmt.Sprintf("expected a date as RFC 3339 with an offset, got %v", content)}
					} else if _, err := time.Parse(time.RFC3339Nano, text); err != nil {
						return &GLDbError{Kind: GLDbInvalidArgument, Message: fmt.Sprintf("expected a date as RFC 3339 with an offset, got %q", text)}
					}
					return nil
				case "$numberDecimal":
					if _, err := bson.ParseDecimal128(fmt.Sprint(content)); err != nil {
						return &GLDbError{Kind: GLDbInvalidArgument, Message: fmt.Sprintf("expected a decimal number, got %v", content)}
					}
					return nil
				case "$numberLong":
					if _, err := strconv.ParseInt(fmt.Sprint(content), 10, 64); err != nil {
						return &GLDbError{Kind: GLDbInvalidArgument, Message: fmt.Sprintf("expected a 64-bit integer, got %v", content)}
					}
					return nil
				case "$numberInt":
					if _, err := strconv.ParseInt(fmt.Sprint(content), 10, 32); err != nil {
						return &GLDbError{Kind: GLDbInvalidArgument, Message: fmt.Sprintf("expected a 32-bit integer, got %v", content)}
					}
					return nil
				case "$numberDouble":
					if number, err := strconv.ParseFloat(fmt.Sprint(content), 64); err != nil || math.IsInf(number, 0) || math.IsNaN(number) {
						return &GLDbError{Kind: GLDbInvalidArgument, Message: fmt.Sprintf("expected a finite number, got %v", content)}
					}
					return nil
				}
			}
		}
		for _, item := range v {
			if err := glMongoCheck(item); err != nil {
				return err
			}
		}
	case []any:
		for _, item := range v {
			if err := glMongoCheck(item); err != nil {
				return err
			}
		}
	}
	return nil
}

// glMongoBson turns the values of a command into BSON: tags into their types, objects into documents.
func glMongoBson(value any) any {
	value = GLDbPlain(value)
	switch v := value.(type) {
	case nil:
		return nil
	case JsonObject:
		out := bson.D{}
		for _, key := range v.Keys() {
			out = append(out, bson.E{Key: key, Value: glMongoBson(v.Get(key))})
		}
		return out
	case map[string]any:
		if len(v) == 1 {
			for tag, content := range v {
				if text, ok := content.(string); ok {
					switch tag {
					case "$oid":
						if id, err := bson.ObjectIDFromHex(text); err == nil {
							return id
						}
					case "$date":
						if date, err := time.Parse(time.RFC3339Nano, text); err == nil {
							return bson.NewDateTimeFromTime(date)
						}
					case "$numberDecimal":
						if decimal, err := bson.ParseDecimal128(text); err == nil {
							return decimal
						}
					case "$numberLong":
						if long, err := strconv.ParseInt(text, 10, 64); err == nil {
							return long
						}
					case "$numberInt":
						if integer, err := strconv.ParseInt(text, 10, 32); err == nil {
							return int32(integer)
						}
					case "$numberDouble":
						if number, err := strconv.ParseFloat(text, 64); err == nil {
							return number
						}
					}
				}
			}
		}
		keys := make([]string, 0, len(v))
		for key := range v {
			keys = append(keys, key)
		}
		sort.Strings(keys)
		out := bson.D{}
		for _, key := range keys {
			out = append(out, bson.E{Key: key, Value: glMongoBson(v[key])})
		}
		return out
	case []any:
		out := bson.A{}
		for _, item := range v {
			out = append(out, glMongoBson(item))
		}
		return out
	case string, bool, int, int32, int64, float64:
		return v
	}
	reflected := reflect.ValueOf(value)
	switch reflected.Kind() {
	case reflect.Slice, reflect.Array:
		out := bson.A{}
		for i := 0; i < reflected.Len(); i++ {
			out = append(out, glMongoBson(reflected.Index(i).Interface()))
		}
		return out
	case reflect.String:
		return reflected.String()
	case reflect.Int, reflect.Int8, reflect.Int16, reflect.Int32, reflect.Int64:
		return reflected.Int()
	}
	return value
}

// glMongoPlain turns what the driver returns into maps, lists and Extended JSON tags.
func glMongoPlain(value any) any {
	switch v := value.(type) {
	case bson.D:
		out := make(map[string]any, len(v))
		for _, element := range v {
			out[element.Key] = glMongoPlain(element.Value)
		}
		return out
	case bson.M:
		out := make(map[string]any, len(v))
		for key, item := range v {
			out[key] = glMongoPlain(item)
		}
		return out
	case map[string]any:
		out := make(map[string]any, len(v))
		for key, item := range v {
			out[key] = glMongoPlain(item)
		}
		return out
	case bson.A:
		out := make([]any, len(v))
		for i, item := range v {
			out[i] = glMongoPlain(item)
		}
		return out
	case []any:
		out := make([]any, len(v))
		for i, item := range v {
			out[i] = glMongoPlain(item)
		}
		return out
	case bson.ObjectID:
		return map[string]any{"$oid": v.Hex()}
	case bson.DateTime:
		return map[string]any{"$date": glMongoIso(v.Time())}
	case bson.Decimal128:
		return map[string]any{"$numberDecimal": v.String()}
	case int32:
		return int64(v)
	}
	return value
}

// glMongoIso writes UTC with milliseconds only when there are some.
func glMongoIso(date time.Time) string {
	date = date.UTC()
	if date.Nanosecond()/int(time.Millisecond) == 0 {
		return date.Format("2006-01-02T15:04:05Z")
	}
	return date.Format("2006-01-02T15:04:05.000Z")
}
''';
