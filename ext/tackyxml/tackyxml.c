/*
 * tackyxml.c - Tcl 9 extension: the XML boundary of tacky-core.
 *
 *   tacky::xml::parse TEXT     -> node   XML a stanza carries (an OMEMO SCE
 *                                        envelope, a bookmark's extension
 *                                        blob, a decrypted push payload),
 *                                        parsed by the same minidom the wire
 *                                        uses
 *   tacky::xml::write NODE     -> text   the other way
 *
 * A node is the {tag ns attrs children body tail} dict xmpprw defines; the
 * conversions to and from the JSON tree the FFI speaks are
 * ../common/atcl_json.h's, shared with tackycore.c. Until 2026-09-29 these
 * two commands were half of the `axs` extension, whose other half became
 * tackyhttp (and that, the same day, Tcl in lib/tackyhttp).
 *
 * Errors raise with -errorcode {ATCL tackyxml <code> <NAME>}: ARG, CLOSED,
 * IO, PANIC.
 *
 * Built with -DUSE_TCL_STUBS against the Tcl 9 stub library (ROBOTS.md §7.1).
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "another_tcl.h"
#include "atcl_json.h"
#include "tackyxml.h"

#define PKG "tackyxml"
#define PKG_VERSION "0.1"

static const char *
xml_code_name(int rc)
{
    switch (rc) {
    case AXS_E_ARG:    return "ARG";
    case AXS_E_CLOSED: return "CLOSED";
    case AXS_E_IO:     return "IO";
    case AXS_E_PANIC:  return "PANIC";
    default:           return "OTHER";
    }
}

static int
xml_fail(Tcl_Interp *interp, int rc)
{
    return atcl_error(interp, PKG, rc, xml_code_name(rc), axs_last_error());
}

/* ------------------------------------------------------------------------- */
/* The XML boundary                                                           */

/* tacky::xml::parse TEXT -> node
 *
 * The XML boundary, and the only one left in the tree. The stream belongs to
 * tacky-xmpp, so a stanza arrives as a node and leaves as a node;
 * what still arrives as text is the XML a stanza *carries* -- an OMEMO SCE
 * envelope out of a decrypted payload, a bookmark's <extensions/> blob kept
 * for another client. Tcl used to parse those with expat and write them with
 * its own serialiser; both now go through the same minidom the wire does. */
static int
XmlParseCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    uint8_t *out = NULL;
    size_t outLen = 0;
    const char *text;
    Tcl_Size textLen;
    Tcl_Obj *tree, *node;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "xml");
    text = Tcl_GetStringFromObj(objv[1], &textLen);
    rc = axs_parse_element((const uint8_t *) text, (size_t) textLen, &out, &outLen);
    if (rc != AXS_OK) return xml_fail(interp, rc);
    tree = json_parse(interp, out, outLen);
    axs_free(out, outLen);
    if (tree == NULL) return TCL_ERROR;
    Tcl_IncrRefCount(tree);
    node = tree_to_node(interp, tree);
    Tcl_DecrRefCount(tree);
    if (node == NULL) return TCL_ERROR;
    Tcl_SetObjResult(interp, node);
    return TCL_OK;
}

/* tacky::xml::write NODE -> text */
static int
XmlWriteCmd(void *cd, Tcl_Interp *interp, Tcl_Size objc, Tcl_Obj *const objv[])
{
    Tcl_DString ds;
    uint8_t *out = NULL;
    size_t outLen = 0;
    int rc;
    (void) cd;
    if (objc != 2) return atcl_wrong_args(interp, 1, objv, "node");
    Tcl_DStringInit(&ds);
    if (node_to_json(interp, objv[1], &ds, 0) != TCL_OK) {
        Tcl_DStringFree(&ds);
        return TCL_ERROR;
    }
    rc = axs_write_element((const uint8_t *) Tcl_DStringValue(&ds),
                           (size_t) Tcl_DStringLength(&ds), &out, &outLen);
    Tcl_DStringFree(&ds);
    if (rc != AXS_OK) return xml_fail(interp, rc);
    Tcl_SetObjResult(interp, Tcl_NewStringObj((const char *) out, (Tcl_Size) outLen));
    axs_free(out, outLen);
    return TCL_OK;
}

#ifdef _WIN32
#define TACKYXML_EXPORT __declspec(dllexport)
#else
#define TACKYXML_EXPORT __attribute__((visibility("default")))
#endif

TACKYXML_EXPORT int
Tackyxml_Init(Tcl_Interp *interp)
{
    ATCL_INIT_STUBS(interp, "9.0");
    Tcl_CreateObjCommand2(interp, "::tacky::xml::parse", XmlParseCmd, NULL, NULL);
    Tcl_CreateObjCommand2(interp, "::tacky::xml::write", XmlWriteCmd, NULL, NULL);
    return Tcl_PkgProvide(interp, PKG, PKG_VERSION);
}
