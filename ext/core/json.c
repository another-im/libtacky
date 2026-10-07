/*
 * json.c - the JSON commands of the `tacky::core` package (the
 * tackycore extension): tacky-core's parser (tacky_json_*, tacky_core.h)
 * and the writer, which is only quoting and so is done here.
 *
 *   tacky::core::json::parse ?-null VALUE? TEXT  -> value  exactly one JSON value
 *   tacky::core::json::string S          -> text   S as a JSON string
 *   tacky::core::json::object ?KEY JSON ...?  -> text   {"KEY":JSON,...}
 *   tacky::core::json::array ?JSON ...?  -> text   [JSON,...]
 *
 * parse gives what tcllib's json::json2dict gave, which it replaces: an
 * object is a dict (a repeated key keeps its first place and its last
 * value), an array a list, a string its text, a number its text (an integer
 * as written; any other number the shortest text of the same double, so
 * 1.50 is 1.5), true, false and null the words themselves; a lone surrogate
 * escape (JSON.stringify's, for a string cut inside a pair) reads as U+FFFD.
 * Nesting past 128 levels and a number too large for a double are refused,
 * as anything that is not one JSON value with whitespace around it.
 * TEXT is a string, or a byte array with no string form (an HTTP body or a
 * file read as bytes), taken as UTF-8 as tacky::core::xml::parse takes one;
 * until 2026-10-08 such a byte array was read through its string form, each
 * byte one character (Latin-1), and non-ASCII text came out mangled.
 * With -null, every JSON null reads as VALUE instead of the word, so a
 * caller that must tell null from the string "null" (the wire's dispatch,
 * where null means "not given") passes a VALUE no JSON string can give:
 * a lone surrogate, since one in a string's escape reads as U+FFFD and the
 * text itself must be UTF-8. Without it null is the word, as json2dict had it.
 *
 * The writers replace tcllib's json::write with `indented` and `aligned`
 * off: string quotes S, escaping the quote, the backslash and the controls
 * (\b \f \n \r \t, the rest as \u00XX), U+0000 and a lone surrogate as
 * \uXXXX, everything else as it is; object and array join values that are
 * JSON already, with no space anywhere. A number, true, false or null is
 * written as its own text.
 *
 * Errors raise with -errorcode {TACKY tacky::core <code> <NAME>}: ARG (1)
 * for text that is not JSON, PANIC (4), OTHER for a code this file does not
 * know, as tacky::core::xml does.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../common.h"
#include "core.h"

#define PKG "tacky::core"

/* Tcl 9 registers no "bytearray" type to look up: its pointer is taken
 * from a byte array made at init, as xml.c does. */
static const Tcl_ObjType *byteArrayType;

static int
json_fail(Tcl_Interp *interp, int rc)
{
    switch (rc) {
    case TACKY_STREAM_E_ARG:
        return atcl_error(interp, PKG, 1, "ARG", tacky_stream_last_error());
    case TACKY_STREAM_E_PANIC:
        return atcl_error(interp, PKG, 4, "PANIC", tacky_stream_last_error());
    default:
        return atcl_error(interp, PKG, rc, "OTHER", tacky_stream_last_error());
    }
}

/* A string of the view as a Tcl value. Tcl keeps U+0000 as the two bytes
 * C0 80, so a string holding a NUL byte goes through the utf-8 encoding;
 * any other UTF-8 is already Tcl's. */
static Tcl_Obj *
json_str(tacky_str_t s)
{
    Tcl_DString ds;
    Tcl_Encoding utf8;
    if (s.p == NULL || s.len == 0) return Tcl_NewObj();
    if (memchr(s.p, 0, s.len) == NULL) return Tcl_NewStringObj(s.p, (Tcl_Size) s.len);
    utf8 = Tcl_GetEncoding(NULL, "utf-8");
    Tcl_ExternalToUtfDString(utf8, s.p, (Tcl_Size) s.len, &ds);
    Tcl_FreeEncoding(utf8);
    return Tcl_DStringToObj(&ds);
}

/* A node as a Tcl value, json2dict's way, a null as NUL when that is not
 * NULL. The core bounds the depth. */
static Tcl_Obj *
json_value(const tacky_json_node_t *n, Tcl_Obj *nul)
{
    Tcl_Obj *o;
    size_t i;
    switch (n->kind) {
    case TACKY_JSON_NULL:   return nul ? nul : Tcl_NewStringObj("null", 4);
    case TACKY_JSON_FALSE:  return Tcl_NewStringObj("false", 5);
    case TACKY_JSON_TRUE:   return Tcl_NewStringObj("true", 4);
    case TACKY_JSON_NUMBER:
    case TACKY_JSON_STRING: return json_str(n->text);
    case TACKY_JSON_ARRAY:
        o = Tcl_NewListObj(0, NULL);
        for (i = 0; i < n->n_children; i++) {
            Tcl_ListObjAppendElement(NULL, o, json_value(&n->children[i], nul));
        }
        return o;
    default:
        o = Tcl_NewDictObj();
        for (i = 0; i < n->n_children; i++) {
            Tcl_DictObjPut(NULL, o, json_str(n->children[i].key), json_value(&n->children[i], nul));
        }
        return o;
    }
}

/* tacky::core::json::parse ?-null VALUE? TEXT -> value */
static int
JsonParseCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_json_doc_t *doc = NULL;
    const tacky_json_node_t *root;
    Tcl_Obj *nul = NULL;
    const char *text;
    Tcl_Size textLen;
    int rc;
    (void) cd;
    if (objc == 4 && strcmp(Tcl_GetString(objv[1]), "-null") == 0) {
        nul = objv[2];
    } else if (objc != 2) {
        return atcl_wrong_args(interp, 1, objv, "?-null value? json");
    }
    if (objv[objc - 1]->bytes == NULL && byteArrayType != NULL
            && objv[objc - 1]->typePtr == byteArrayType) {
        text = (const char *) Tcl_GetBytesFromObj(interp, objv[objc - 1], &textLen);
        if (text == NULL) return TCL_ERROR;
    } else {
        text = Tcl_GetStringFromObj(objv[objc - 1], &textLen);
    }
    rc = tacky_json_parse((const uint8_t *) text, (size_t) textLen, &doc);
    if (rc != TACKY_STREAM_OK) return json_fail(interp, rc);
    root = tacky_json_root(doc);
    Tcl_SetObjResult(interp, json_value(root, nul));
    tacky_json_free(doc);
    return TCL_OK;
}

/* Append S, quoted, to DS. S is Tcl's internal UTF-8: U+0000 is C0 80, and
 * a lone surrogate (a supplementary character is four bytes in Tcl 9) the
 * three bytes ED A0..BF xx. */
static void
json_quote(Tcl_DString *ds, const char *s, Tcl_Size len)
{
    static const char hex[] = "0123456789abcdef";
    const unsigned char *p = (const unsigned char *) s, *end = p + len, *run = p;
    char esc[7];
    Tcl_DStringAppend(ds, "\"", 1);
    while (p < end) {
        unsigned c = *p;
        int skip = 1;
        unsigned u = 0x110000;
        const char *short_esc = NULL;
        if (c == '"') short_esc = "\\\"";
        else if (c == '\\') short_esc = "\\\\";
        else if (c == '\n') short_esc = "\\n";
        else if (c == '\r') short_esc = "\\r";
        else if (c == '\t') short_esc = "\\t";
        else if (c == '\b') short_esc = "\\b";
        else if (c == '\f') short_esc = "\\f";
        else if (c < 0x20) u = c;
        else if (c == 0xC0 && p + 1 < end && p[1] == 0x80) { u = 0; skip = 2; }
        else if (c == 0xED && p + 2 < end && (p[1] & 0xE0) == 0xA0) {
            u = 0xD000 | ((unsigned) (p[1] & 0x3F) << 6) | (p[2] & 0x3F);
            skip = 3;
        }
        if (short_esc == NULL && u == 0x110000) { p++; continue; }
        Tcl_DStringAppend(ds, (const char *) run, (Tcl_Size) (p - run));
        if (short_esc) {
            Tcl_DStringAppend(ds, short_esc, 2);
        } else {
            esc[0] = '\\'; esc[1] = 'u';
            esc[2] = hex[(u >> 12) & 15]; esc[3] = hex[(u >> 8) & 15];
            esc[4] = hex[(u >> 4) & 15];  esc[5] = hex[u & 15];
            Tcl_DStringAppend(ds, esc, 6);
        }
        p += skip;
        run = p;
    }
    Tcl_DStringAppend(ds, (const char *) run, (Tcl_Size) (p - run));
    Tcl_DStringAppend(ds, "\"", 1);
}

/* tacky::core::json::string S -> text */
static int
JsonStringCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_DString ds;
    const char *s;
    Tcl_Size len;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "string");
    s = Tcl_GetStringFromObj(objv[1], &len);
    Tcl_DStringInit(&ds);
    json_quote(&ds, s, len);
    Tcl_DStringResult(interp, &ds);
    return TCL_OK;
}

/* tacky::core::json::object ?KEY JSON ...? -> text */
static int
JsonObjectCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_DString ds;
    const char *s;
    Tcl_Size i, len;
    (void) cd;
    if (objc % 2 != 1) return atcl_wrong_args(interp, 1, objv, "?key json ...?");
    Tcl_DStringInit(&ds);
    Tcl_DStringAppend(&ds, "{", 1);
    for (i = 1; i < objc; i += 2) {
        if (i > 1) Tcl_DStringAppend(&ds, ",", 1);
        s = Tcl_GetStringFromObj(objv[i], &len);
        json_quote(&ds, s, len);
        Tcl_DStringAppend(&ds, ":", 1);
        s = Tcl_GetStringFromObj(objv[i + 1], &len);
        Tcl_DStringAppend(&ds, s, len);
    }
    Tcl_DStringAppend(&ds, "}", 1);
    Tcl_DStringResult(interp, &ds);
    return TCL_OK;
}

/* tacky::core::json::array ?JSON ...? -> text */
static int
JsonArrayCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_DString ds;
    const char *s;
    Tcl_Size i, len;
    (void) cd;
    Tcl_DStringInit(&ds);
    Tcl_DStringAppend(&ds, "[", 1);
    for (i = 1; i < objc; i++) {
        if (i > 1) Tcl_DStringAppend(&ds, ",", 1);
        s = Tcl_GetStringFromObj(objv[i], &len);
        Tcl_DStringAppend(&ds, s, len);
    }
    Tcl_DStringAppend(&ds, "]", 1);
    Tcl_DStringResult(interp, &ds);
    return TCL_OK;
}

int
tackyjson_init(Tcl_Interp *interp)
{
    if (byteArrayType == NULL) {
        Tcl_Obj *b = Tcl_NewByteArrayObj(NULL, 0);
        byteArrayType = b->typePtr;
        Tcl_DecrRefCount(b);
    }
    Tcl_CreateObjCommand2(interp, "::tacky::core::json::parse",  JsonParseCmd,  NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::json::string", JsonStringCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::json::object", JsonObjectCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::json::array",  JsonArrayCmd,  NULL, NULL);
    return TCL_OK;
}
