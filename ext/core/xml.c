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
 *   tacky::core::text::saslprep STRING -> string  RFC 4013 SASLprep, as a
 *                                        query (tacky_saslprep): a SCRAM
 *                                        password or username before it is
 *                                        hashed or sent (since 2026-11-20)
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
 * UTF-8, the bytes going to the parser as they are. Until 2026-10-07 such a
 * byte array was read through its string form, each byte one character
 * (Latin-1), and non-ASCII text came out mangled; a byte array that also
 * has a string form is still read as that string.
 *
 * A node is the {tag ns attrs children body tail} dict tacky/xmpp's node.tcl
 * defines; it crosses as the element view, read and built by view.c, with
 * no text between (until 2026-10-07 it crossed as JSON, through
 * ../common/atcl_json.h). Until 2026-09-29 these two commands were half of
 * the `axs` extension, whose other half became tacky::https (tackyhttp
 * until 2026-10-07; the same day as this split, Tcl in tacky/https).
 *
 * Errors raise with -errorcode {TACKY tacky::core <code> <NAME>}: ARG (1) for
 * XML or a node the core refuses, PANIC (4), OTHER for a code this file
 * does not know -- the codes these calls had before 2026-10-07, kept for
 * the scripts that match them. A node that is not one (no tag, attrs not a dict, children
 * not a list, deeper or larger than view.h's guards) is Tcl's error, as it always was.
 *
 * Its own extension until 2026-10-07, then the package `tackyxml` beside
 * `tackycore` from the same Init, with the commands ::tacky::xml::* and the
 * errorcode {ATCL tackyxml ...}, until the rename later that day; now part
 * of the one package `tacky::core` Tackycore_Init provides (core.c).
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

int
tackyxml_init(Tcl_Interp *interp)
{
    if (byteArrayType == NULL) {
        Tcl_Obj *b = Tcl_NewByteArrayObj(NULL, 0);
        byteArrayType = b->typePtr;
        Tcl_DecrRefCount(b);
    }
    Tcl_CreateObjCommand2(interp, "::tacky::core::xml::parse", XmlParseCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::xml::write", XmlWriteCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::text::normalize", TextNormalizeCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::text::precis", TextPrecisCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::core::text::saslprep", SaslprepCmd, NULL, NULL);
    return TCL_OK;
}
