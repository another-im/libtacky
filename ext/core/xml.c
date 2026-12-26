/*
 * xml.c - the XML commands of the `tacky::core` package (the tackycore
 * extension): the fragments of tacky-core (tacky_xml_*, tacky_core.h).
 *
 *   tacky::core::xml::parse TEXT     -> node   XML a stanza carries (an OMEMO SCE
 *                                        envelope, a bookmark's extension
 *                                        blob, a decrypted push payload),
 *                                        parsed under the stream reader's
 *                                        bounds
 *   tacky::core::xml::write NODE     -> text   the other way
 *   tacky::core::xml::find NODE ?ARG ..?       what `xsearch` answers
 *                                        (tacky/xmpp/base/xsearch.tcl, which
 *                                        puts it in its own place): the
 *                                        five shapes nearly every call has
 *                                        are looked up here, any other is
 *                                        handed to ::xsearch_general
 *   tacky::core::xml::over NODE BYTES ELEMENTS   0, or the size found (in
 *                                        bytes, at least 1) once NODE is over
 *                                        either bound: names, values and text
 *                                        as UTF-8, never more than the same
 *                                        element has on the wire
 *                                        (tacky/xmpp/base/msglimit.tcl)
 *   tacky::core::text::saslprep STRING -> string  RFC 4013 SASLprep, as a
 *                                        query (tacky_saslprep): a SCRAM
 *                                        password or username before it is
 *                                        hashed or sent
 *
 * and, since 1.3.0, the text preparation of tacky-core (tacky_text_*,
 * tacky_ffi.h), for names Tcl 9 cannot prepare without Unicode tables:
 *
 *   tacky::core::text::normalize nfc|nfkc STRING     -> STRING in that form
 *   tacky::core::text::precis identifier|freeform STRING
 *                                    -> "" when every code point is valid
 *                                       in that PRECIS class (RFC 8264),
 *                                       else why the first one is not
 *                                       ("U+2603 is a symbol"); the string
 *                                       is checked as given
 *
 * TEXT is a string; or a byte array with no string form (what `encoding
 * convertto`, a decryption or a binary read hands over), which is taken as
 * UTF-8, the bytes going to the parser as they are; a byte array that
 * also has a string form is read as that string.
 *
 * A node is the {tag ns attrs children body tail} dict tacky/xmpp's node.tcl
 * defines; it crosses as the element view, read and built by view.c, with
 * no text between.
 *
 * Errors raise with -errorcode {TACKY tacky::core <code> <NAME>}: ARG (1) for
 * XML or a node the core refuses, PANIC (4), OTHER for a code this file
 * does not know, kept for the scripts that match them. A node that is not
 * one (no tag, attrs not a dict, children not a list, deeper or larger
 * than view.h's guards) is Tcl's error.
 *
 * Part of the one package `tacky::core` Tackycore_Init provides (core.c).
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "../common.h"
#include "core.h"
#include "view.h"

#define PKG "tacky::core"

/* Tcl 9 registers no "bytearray" type to look up: its pointer is taken
 * from a byte array made at init. */
static const Tcl_ObjType *byteArrayType;

static int
xml_fail(Tcl_Interp *interp, int rc)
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

/* tacky::core::xml::parse TEXT -> node */
static int
XmlParseCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    tacky_xml_doc_t *doc = NULL;
    const tacky_xml_node_t *root;
    const char *text;
    Tcl_Size textLen;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "xml");
    if (objv[1]->bytes == NULL && byteArrayType != NULL && objv[1]->typePtr == byteArrayType) {
        text = (const char *) Tcl_GetBytesFromObj(interp, objv[1], &textLen);
        if (text == NULL) return TCL_ERROR;
    } else {
        text = Tcl_GetStringFromObj(objv[1], &textLen);
    }
    rc = tacky_xml_parse((const uint8_t *) text, (size_t) textLen, &doc);
    if (rc != TACKY_STREAM_OK) return xml_fail(interp, rc);
    root = tacky_xml_root(doc);
    Tcl_SetObjResult(interp, root ? view_node(root) : Tcl_NewDictObj());
    tacky_xml_free(doc);
    return TCL_OK;
}

/* tacky::core::xml::write NODE -> text */
static int
XmlWriteCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    view_buf vb;
    uint8_t *out = NULL;
    size_t outLen = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "node");
    if (view_from_node(interp, objv[1], &vb) != TCL_OK) return TCL_ERROR;
    rc = tacky_xml_write(vb.root, &out, &outLen);
    view_buf_free(&vb);
    if (rc != TACKY_STREAM_OK) return xml_fail(interp, rc);
    Tcl_SetObjResult(interp, Tcl_NewStringObj((const char *) out, (Tcl_Size) outLen));
    tacky_xml_bytes_free(out, outLen);
    return TCL_OK;
}

/* The text commands: STRING as UTF-8 to the core, an ARG error when it is
 * not (Tcl's own encoding of a NUL, C0 80, is not UTF-8). */
static int
text_fail(Tcl_Interp *interp, int rc)
{
    if (rc == TACKY_TEXT_E_ARG) return atcl_error(interp, PKG, 1, "ARG", tacky_text_last_error());
    if (rc == TACKY_TEXT_E_PANIC) return atcl_error(interp, PKG, 4, "PANIC", tacky_text_last_error());
    return atcl_error(interp, PKG, rc, "OTHER", tacky_text_last_error());
}

/* tacky::core::text::normalize nfc|nfkc STRING -> string */
static int
TextNormalizeCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const forms[] = {"nfc", "nfkc", NULL};
    int idx, rc;
    const char *text;
    Tcl_Size len;
    uint8_t *out = NULL;
    size_t outLen = 0;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "nfc|nfkc string");
    if (Tcl_GetIndexFromObj(interp, objv[1], forms, "form", 0, &idx) != TCL_OK) return TCL_ERROR;
    text = Tcl_GetStringFromObj(objv[2], &len);
    rc = tacky_text_normalize(idx == 0 ? TACKY_TEXT_NFC : TACKY_TEXT_NFKC,
                              (const uint8_t *) text, (size_t) len, &out, &outLen);
    if (rc != TACKY_TEXT_OK) return text_fail(interp, rc);
    Tcl_SetObjResult(interp, Tcl_NewStringObj((const char *) out, (Tcl_Size) outLen));
    tacky_text_free(out, outLen);
    return TCL_OK;
}

/* tacky::core::text::precis identifier|freeform STRING -> "" or why */
static int
TextPrecisCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    static const char *const classes[] = {"identifier", "freeform", NULL};
    int idx, rc;
    const char *text;
    Tcl_Size len;
    uint8_t *why = NULL;
    size_t whyLen = 0;
    (void) cd;
    if (objc != 3) return atcl_wrong_args(interp, 1, objv, "identifier|freeform string");
    if (Tcl_GetIndexFromObj(interp, objv[1], classes, "class", 0, &idx) != TCL_OK) return TCL_ERROR;
    text = Tcl_GetStringFromObj(objv[2], &len);
    rc = tacky_text_precis(idx == 0 ? TACKY_TEXT_IDENTIFIER : TACKY_TEXT_FREEFORM,
                           (const uint8_t *) text, (size_t) len, &why, &whyLen);
    if (rc != TACKY_TEXT_OK) return text_fail(interp, rc);
    if (why != NULL) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj((const char *) why, (Tcl_Size) whyLen));
        tacky_text_free(why, whyLen);
    }
    return TCL_OK;
}

/* tacky::core::text::saslprep STRING -> string; ARG naming what tripped
 * for a string SASLprep refuses. */
static int
SaslprepCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint8_t *out = NULL;
    size_t outLen = 0;
    const char *text;
    Tcl_Size textLen;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "string");
    text = Tcl_GetStringFromObj(objv[1], &textLen);
    rc = tacky_saslprep((const uint8_t *) text, (size_t) textLen, &out, &outLen);
    if (rc != TACKY_STREAM_OK) return xml_fail(interp, rc);
    Tcl_SetObjResult(interp, Tcl_NewStringObj((const char *) out, (Tcl_Size) outLen));
    tacky_xml_bytes_free(out, outLen);
    return TCL_OK;
}

/* ---- xml::find: a node's child, by tag and namespace, or a field --------- */

/* The keys of a node, made once an interpreter. */
typedef struct {
    Tcl_Size users;
    Tcl_Obj *tag, *ns, *attrs, *children, *body, *tail;
    Tcl_Obj *general;
} FindKeys;

static void
find_deleted(void *cd)
{
    FindKeys *k = cd;
    if (--k->users > 0) return;
    Tcl_DecrRefCount(k->body);
    Tcl_DecrRefCount(k->tail);
    Tcl_DecrRefCount(k->tag);
    Tcl_DecrRefCount(k->ns);
    Tcl_DecrRefCount(k->attrs);
    Tcl_DecrRefCount(k->children);
    Tcl_DecrRefCount(k->general);
    Tcl_Free(k);
}

/* 1 for a name the general walk takes as a plain tag or field whatever
 * follows it: an ASCII letter, then letters, digits and - _ . : */
static int
find_plain(const char *s, Tcl_Size n)
{
    Tcl_Size i;
    if (n < 1) return 0;
    for (i = 0; i < n; i++) {
        char c = s[i];
        if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) continue;
        if (i > 0 && ((c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == ':')) continue;
        return 0;
    }
    return 1;
}

static int
find_is(Tcl_Obj *o, const char *s, Tcl_Size n)
{
    Tcl_Size len;
    const char *have = Tcl_GetStringFromObj(o, &len);
    return len == n && memcmp(have, s, (size_t) n) == 0;
}

/* FIELD (`@attr` or a node key) of NODE as the result: 1, or 0 when NODE is
 * no node (the general walk then says what is wrong). */
static int
find_field(Tcl_Interp *interp, const FindKeys *k, Tcl_Obj *node, Tcl_Obj *field)
{
    Tcl_Size len;
    const char *f = Tcl_GetStringFromObj(field, &len);
    Tcl_Obj *at = node, *key = field, *val = NULL;
    if (*f == '@') {
        if (Tcl_DictObjGet(NULL, node, k->attrs, &at) != TCL_OK || at == NULL) return 0;
        key = Tcl_NewStringObj(f + 1, len - 1);
    } else if (len == 4 && memcmp(f, "node", 4) == 0) {
        Tcl_SetObjResult(interp, node);
        return 1;
    }
    Tcl_IncrRefCount(key);
    if (Tcl_DictObjGet(NULL, at, key, &val) != TCL_OK) {
        Tcl_DecrRefCount(key);
        return 0;
    }
    if (val != NULL) Tcl_SetObjResult(interp, val);
    Tcl_DecrRefCount(key);
    return 1;
}

static int
XmlFindCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    const FindKeys *k = cd;
    Tcl_Obj *tag = NULL, *ns = NULL, *field = NULL, *kids, *out = NULL;
    Tcl_Obj **kid, **words;
    Tcl_Size n, i, tagLen = 0, nsLen = 0, len;
    const char *t = NULL, *nsText = NULL, *f;
    int rc;

    if (objc < 2) return atcl_wrong_args(interp, 1, objv, "node ?arg ...?");
    switch (objc) {
    case 3: tag = objv[2]; break;
    case 4:
        if (!find_is(objv[2], "-get", 4)) goto general;
        field = objv[3];
        break;
    case 5:
        tag = objv[2];
        if (find_is(objv[3], "-ns", 3)) ns = objv[4];
        else if (find_is(objv[3], "-get", 4)) field = objv[4];
        else goto general;
        break;
    case 7:
        if (!find_is(objv[3], "-ns", 3) || !find_is(objv[5], "-get", 4)) goto general;
        tag = objv[2]; ns = objv[4]; field = objv[6];
        break;
    default: goto general;
    }
    if (field != NULL) {
        f = Tcl_GetStringFromObj(field, &len);
        if (*f == '@') { f++; len--; }
        if (!find_plain(f, len)) goto general;
    }
    Tcl_ResetResult(interp);
    if (tag == NULL) {
        if (find_field(interp, k, objv[1], field)) return TCL_OK;
        goto general;
    }
    t = Tcl_GetStringFromObj(tag, &tagLen);
    if (!find_plain(t, tagLen)) goto general;
    if (ns != NULL) nsText = Tcl_GetStringFromObj(ns, &nsLen);
    if (Tcl_DictObjGet(NULL, objv[1], k->children, &kids) != TCL_OK || kids == NULL
            || Tcl_ListObjGetElements(NULL, kids, &n, &kid) != TCL_OK) goto general;
    for (i = 0; i < n; i++) {
        Tcl_Obj *have;
        if (Tcl_DictObjGet(NULL, kid[i], k->tag, &have) != TCL_OK || have == NULL) goto general;
        if (!find_is(have, t, tagLen)) continue;
        if (ns != NULL) {
            if (Tcl_DictObjGet(NULL, kid[i], k->ns, &have) != TCL_OK) goto general;
            if (have == NULL || !find_is(have, nsText, nsLen)) continue;
        }
        if (field != NULL) {
            if (find_field(interp, k, kid[i], field)) return TCL_OK;
            goto general;
        }
        if (out == NULL) out = Tcl_NewListObj(0, NULL);
        Tcl_ListObjAppendElement(NULL, out, kid[i]);
    }
    if (out != NULL) Tcl_SetObjResult(interp, out);
    return TCL_OK;

general:
    /* A C command has no frame of its own, so a -script's variables are the
     * caller's, as they are when Tcl's xsearch tailcalls it. */
    if (out != NULL) { Tcl_IncrRefCount(out); Tcl_DecrRefCount(out); }
    words = (Tcl_Obj **) Tcl_Alloc((size_t) objc * sizeof(Tcl_Obj *));
    words[0] = k->general;
    for (i = 1; i < objc; i++) words[i] = objv[i];
    rc = Tcl_EvalObjv(interp, objc, words, 0);
    Tcl_Free(words);
    return rc;
}

/* ---- xml::over: a node's size against two bounds -------------------------- */

typedef struct {
    const FindKeys *k;
    Tcl_WideInt size, maxSize, count, maxCount;
} Over;

/* 1 once NODE and what is below it pass a bound, 0 when they do not, -1 when
 * NODE is no node. The parser's own depth bound (tacky-core xml.rs) is under
 * OVER_DEPTH. */
#define OVER_DEPTH 2048

static int
over_walk(Over *o, Tcl_Obj *node, int depth)
{
    Tcl_Obj *v, *key, *val, **kid;
    Tcl_DictSearch search;
    Tcl_Size len, n, i;
    int done;

    if (depth > OVER_DEPTH) return 1;
    if (Tcl_DictObjGet(NULL, node, o->k->tag, &v) != TCL_OK || v == NULL) return -1;
    (void) Tcl_GetStringFromObj(v, &len);
    o->size += len;
    if (Tcl_DictObjGet(NULL, node, o->k->body, &v) == TCL_OK && v != NULL) {
        (void) Tcl_GetStringFromObj(v, &len);
        o->size += len;
    }
    if (Tcl_DictObjGet(NULL, node, o->k->tail, &v) == TCL_OK && v != NULL) {
        (void) Tcl_GetStringFromObj(v, &len);
        o->size += len;
    }
    if (Tcl_DictObjGet(NULL, node, o->k->attrs, &v) == TCL_OK && v != NULL) {
        if (Tcl_DictObjFirst(NULL, v, &search, &key, &val, &done) != TCL_OK) return -1;
        for (; !done; Tcl_DictObjNext(&search, &key, &val, &done)) {
            (void) Tcl_GetStringFromObj(key, &len);
            o->size += len;
            (void) Tcl_GetStringFromObj(val, &len);
            o->size += len;
        }
        Tcl_DictObjDone(&search);
    }
    if (++o->count > o->maxCount || o->size > o->maxSize) return 1;
    if (Tcl_DictObjGet(NULL, node, o->k->children, &v) != TCL_OK || v == NULL) return 0;
    if (Tcl_ListObjGetElements(NULL, v, &n, &kid) != TCL_OK) return -1;
    if (o->count + n > o->maxCount) return 1;
    for (i = 0; i < n; i++) {
        int rc = over_walk(o, kid[i], depth + 1);
        if (rc != 0) return rc;
    }
    return 0;
}

static int
XmlOverCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Over o;
    int rc;
    if (objc != 4) return atcl_wrong_args(interp, 1, objv, "node bytes elements");
    o.k = cd;
    o.size = o.count = 0;
    if (Tcl_GetWideIntFromObj(interp, objv[2], &o.maxSize) != TCL_OK
            || Tcl_GetWideIntFromObj(interp, objv[3], &o.maxCount) != TCL_OK) return TCL_ERROR;
    rc = over_walk(&o, objv[1], 0);
    if (rc < 0) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("not a node", -1));
        return TCL_ERROR;
    }
    Tcl_SetObjResult(interp, Tcl_NewWideIntObj(rc ? (o.size > 0 ? o.size : 1) : 0));
    return TCL_OK;
}

int
tackyxml_init(Tcl_Interp *interp)
{
    FindKeys *k;
    if (byteArrayType == NULL) {
        Tcl_Obj *b = Tcl_NewByteArrayObj(NULL, 0);
        byteArrayType = b->typePtr;
        Tcl_DecrRefCount(b);
    }
    Tcl_CreateObjCommand2(interp, "::tacky::core::xml::parse", XmlParseCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::xml::write", XmlWriteCmd, NULL, NULL);
    k = (FindKeys *) Tcl_Alloc(sizeof(FindKeys));
    k->tag = Tcl_NewStringObj("tag", -1);
    k->ns = Tcl_NewStringObj("ns", -1);
    k->attrs = Tcl_NewStringObj("attrs", -1);
    k->children = Tcl_NewStringObj("children", -1);
    k->general = Tcl_NewStringObj("::xsearch_general", -1);
    k->body = Tcl_NewStringObj("body", -1);
    k->tail = Tcl_NewStringObj("tail", -1);
    Tcl_IncrRefCount(k->body);
    Tcl_IncrRefCount(k->tail);
    k->users = 2;
    Tcl_IncrRefCount(k->tag);
    Tcl_IncrRefCount(k->ns);
    Tcl_IncrRefCount(k->attrs);
    Tcl_IncrRefCount(k->children);
    Tcl_IncrRefCount(k->general);
    Tcl_CreateObjCommand2(interp, "::tacky::core::xml::find", XmlFindCmd, k, find_deleted);
    Tcl_CreateObjCommand2(interp, "::tacky::core::xml::over", XmlOverCmd, k, find_deleted);
    Tcl_CreateObjCommand2(interp, "::tacky::core::text::normalize", TextNormalizeCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::text::precis", TextPrecisCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::text::saslprep", SaslprepCmd, NULL, NULL);
    return TCL_OK;
}
