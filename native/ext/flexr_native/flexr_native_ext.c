#include "ruby.h"
#include "ruby/encoding.h"
#include <stdint.h>
#include <string.h>

#define MISSING UINT32_MAX
#define BYTE_CLASSES 256

typedef struct {
    uint32_t classes;
    uint32_t start;
    uint32_t byte_classes[BYTE_CLASSES];
    uint32_t *entries;
    size_t rows;
    size_t cells;
} flexr_table;

static void
table_free(void *pointer)
{
    flexr_table *table = pointer;
    ruby_xfree(table->entries);
    ruby_xfree(table);
}

static size_t
table_size(const void *pointer)
{
    const flexr_table *table = pointer;
    return sizeof(*table) + ((table->cells + table->rows) * sizeof(uint32_t));
}

static const rb_data_type_t table_type = {
    .wrap_struct_name = "Flexr::Native::Table",
    .function = { .dfree = table_free, .dsize = table_size },
    .flags = RUBY_TYPED_FREE_IMMEDIATELY | RUBY_TYPED_FROZEN_SHAREABLE,
};

static VALUE
table_alloc(VALUE klass)
{
    flexr_table *table;
    return TypedData_Make_Struct(klass, flexr_table, &table_type, table);
}

static uint32_t
read_word(const unsigned char *source)
{
    return (uint32_t)source[0] |
        ((uint32_t)source[1] << 8) |
        ((uint32_t)source[2] << 16) |
        ((uint32_t)source[3] << 24);
}

static const unsigned char *
read_blob(VALUE blob, size_t words)
{
    if (words > SIZE_MAX / sizeof(uint32_t) ||
        (size_t)RSTRING_LEN(blob) != words * sizeof(uint32_t)) {
        rb_raise(rb_eArgError, "incorrect DFA blob length");
    }
    return (const unsigned char *)RSTRING_PTR(blob);
}

static long
integer(VALUE value)
{
    if (!RB_INTEGER_TYPE_P(value)) {
        rb_raise(rb_eTypeError, "expected an Integer");
    }
    return NUM2LONG(value);
}

static VALUE
table_init(VALUE self, VALUE row_count, VALUE class_count, VALUE initial,
           VALUE byte_classes, VALUE transitions, VALUE winners)
{
    flexr_table *table;
    rb_check_frozen(self);
    TypedData_Get_Struct(self, flexr_table, &table_type, table);

    long rows = integer(row_count);
    long classes = integer(class_count);
    long start = integer(initial);
    if (rows <= 0 || (unsigned long)rows >= MISSING ||
        classes <= 0 || classes > BYTE_CLASSES || start < 0 || start >= rows) {
        rb_raise(rb_eArgError, "invalid DFA dimensions or start state");
    }
    if ((size_t)rows > (SIZE_MAX - sizeof(*table)) / sizeof(uint32_t) / ((size_t)classes + 1)) {
        rb_raise(rb_eArgError, "DFA dimensions overflow");
    }
    size_t cells = (size_t)rows * (size_t)classes;
    Check_Type(byte_classes, T_STRING);
    Check_Type(transitions, T_STRING);
    Check_Type(winners, T_STRING);
    byte_classes = rb_str_new_frozen(byte_classes);
    transitions = rb_str_new_frozen(transitions);
    winners = rb_str_new_frozen(winners);
    const unsigned char *classes_src = read_blob(byte_classes, BYTE_CLASSES);
    const unsigned char *edges = read_blob(transitions, cells);
    const unsigned char *labels = read_blob(winners, (size_t)rows);

    for (size_t byte = 0; byte < BYTE_CLASSES; byte++) {
        if (read_word(classes_src + byte * 4) >= (uint32_t)classes) {
            rb_raise(rb_eArgError, "invalid DFA byte class");
        }
    }
    for (size_t cell = 0; cell < cells; cell++) {
        uint32_t target = read_word(edges + cell * 4);
        if (target != MISSING && target >= (uint32_t)rows) {
            rb_raise(rb_eArgError, "invalid DFA transition target");
        }
    }

    table->entries = ALLOC_N(uint32_t, cells + (size_t)rows);
    /* Allocation can compact the Ruby strings. Take their addresses again. */
    classes_src = (const unsigned char *)RSTRING_PTR(byte_classes);
    edges = (const unsigned char *)RSTRING_PTR(transitions);
    labels = (const unsigned char *)RSTRING_PTR(winners);
    table->rows = (size_t)rows;
    table->cells = cells;
    table->classes = (uint32_t)classes;
    table->start = (uint32_t)start;
    for (size_t byte = 0; byte < BYTE_CLASSES; byte++) {
        table->byte_classes[byte] = read_word(classes_src + byte * 4);
    }
    for (size_t cell = 0; cell < cells; cell++) {
        table->entries[cell] = read_word(edges + cell * 4);
    }
    for (size_t state = 0; state < (size_t)rows; state++) {
        table->entries[cells + state] = read_word(labels + state * 4);
    }
    return rb_obj_freeze(self);
}

static size_t
source_length(VALUE source)
{
    Check_Type(source, T_STRING);
    if (!RB_OBJ_FROZEN(source)) {
        rb_raise(rb_eArgError, "the DFA source must be frozen");
    }
    size_t length = (size_t)RSTRING_LEN(source);
    if (length > UINT32_MAX) {
        rb_raise(rb_eArgError, "invalid DFA source range");
    }
    return length;
}

static uint32_t
scan_last(const flexr_table *table, const unsigned char *bytes,
          size_t offset, size_t length, size_t *ending)
{
    const uint32_t *winners = table->entries + table->cells;
    uint32_t state = table->start;
    uint32_t winner = MISSING;
    for (size_t cursor = offset; cursor < length; cursor++) {
        uint32_t next = table->entries[(size_t)state * table->classes + table->byte_classes[bytes[cursor]]];
        if (next == MISSING) {
            break;
        }
        state = next;
        if (winners[state] != MISSING) {
            winner = winners[state];
            *ending = cursor + 1;
        }
    }
    return winner;
}

static VALUE
table_scan(VALUE self, VALUE source, VALUE position)
{
    flexr_table *table;
    TypedData_Get_Struct(self, flexr_table, &table_type, table);
    if (!table->entries) {
        rb_raise(rb_eArgError, "uninitialized DFA table");
    }
    size_t length = source_length(source);
    long offset = integer(position);
    if (offset < 0 || (size_t)offset > length) {
        rb_raise(rb_eArgError, "invalid DFA source range");
    }

    size_t ending = 0;
    uint32_t winner = scan_last(table, (const unsigned char *)RSTRING_PTR(source), (size_t)offset, length, &ending);
    RB_GC_GUARD(source);
    if (winner == MISSING) {
        return Qnil;
    }
    return ULL2NUM(((uint64_t)ending << 32) | winner);
}

enum action_kind { ACTION_SKIP, ACTION_TEXT, ACTION_LITERAL, ACTION_FLOAT, ACTION_INTERIOR };

typedef struct {
    enum action_kind kind;
    VALUE type;
    VALUE literal;
} flexr_action;

#define MAX_ACTIONS 64

static size_t
read_actions(VALUE program, flexr_action *actions)
{
    Check_Type(program, T_ARRAY);
    size_t count = (size_t)RARRAY_LEN(program);
    if (count > MAX_ACTIONS) {
        rb_raise(rb_eArgError, "too many native actions");
    }
    for (size_t index = 0; index < count; index++) {
        VALUE row = RARRAY_AREF(program, (long)index);
        Check_Type(row, T_ARRAY);
        if (RARRAY_LEN(row) != 3) {
            rb_raise(rb_eArgError, "invalid native action row");
        }
        long opcode = integer(RARRAY_AREF(row, 0));
        VALUE type = RARRAY_AREF(row, 1);
        VALUE literal = RARRAY_AREF(row, 2);
        if (opcode < ACTION_SKIP || opcode > ACTION_INTERIOR ||
            (opcode != ACTION_SKIP && !SYMBOL_P(type)) ||
            (literal != Qnil && literal != Qtrue && literal != Qfalse)) {
            rb_raise(rb_eArgError, "invalid native action");
        }
        actions[index] = (flexr_action){ (enum action_kind)opcode, type, literal };
    }
    return count;
}

static VALUE
float_value(VALUE source, size_t offset, size_t length, bool ascii_compatible)
{
    char text[64];
    if (ascii_compatible && length < sizeof(text)) {
        memcpy(text, RSTRING_PTR(source) + offset, length);
        text[length] = '\0';
        return rb_float_new(rb_cstr_to_dbl(text, 0));
    }
    return rb_float_new(rb_str_to_dbl(rb_str_subseq(source, (long)offset, (long)length), 0));
}

static VALUE
table_materialize(VALUE self, VALUE source, VALUE program)
{
    flexr_table *table;
    TypedData_Get_Struct(self, flexr_table, &table_type, table);
    if (!table->entries) {
        rb_raise(rb_eArgError, "uninitialized DFA table");
    }
    size_t length = source_length(source);
    flexr_action actions[MAX_ACTIONS];
    size_t count = read_actions(program, actions);
    bool ascii_compatible = rb_enc_asciicompat(rb_enc_get(source));
    VALUE tokens = rb_ary_new();
    size_t offset = 0;
    size_t last_start = 0;
    enum action_kind last_action = ACTION_SKIP;
    while (offset < length) {
        size_t ending = 0;
        uint32_t winner = scan_last(table, (const unsigned char *)RSTRING_PTR(source), offset, length, &ending);
        if (winner == MISSING || winner >= count) {
            return Qnil;
        }

        const flexr_action *action = &actions[winner];
        last_start = offset;
        last_action = action->kind;
        VALUE value;
        switch (action->kind) {
        case ACTION_SKIP:
            offset = ending;
            continue;
        case ACTION_LITERAL:
            value = action->literal;
            break;
        case ACTION_FLOAT:
            value = float_value(source, offset, ending - offset, ascii_compatible);
            break;
        case ACTION_INTERIOR:
            if (ending - offset < 2) {
                return Qnil;
            }
            value = rb_str_subseq(source, (long)offset + 1, (long)(ending - offset - 2));
            break;
        case ACTION_TEXT:
            value = rb_str_subseq(source, (long)offset, (long)(ending - offset));
            break;
        default:
            return Qnil;
        }
        rb_ary_push(tokens, rb_assoc_new(action->type, value));
        offset = ending;
    }
    RB_GC_GUARD(source);
    return rb_ary_new_from_args(3, tokens, SIZET2NUM(last_start), last_action == ACTION_TEXT ? Qtrue : Qfalse);
}

void
Init_flexr_native_ext(void)
{
    rb_ext_ractor_safe(true);
    VALUE flexr = rb_define_module("Flexr");
    VALUE native = rb_define_module_under(flexr, "Native");
    VALUE table = rb_define_class_under(native, "Table", rb_cObject);
    rb_define_alloc_func(table, table_alloc);
    rb_define_method(table, "initialize", table_init, 6);
    rb_define_method(table, "scan", table_scan, 2);
    rb_define_method(table, "materialize", table_materialize, 2);
}
