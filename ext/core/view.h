/*
 * view.h - the element view (tacky_stream.h's tacky_xml_node_t) and the
 * stream core's report structs as Tcl values, both ways where both are
 * needed; view.c holds them, for core.c's tacky::core::stream commands,
 * xml.c and tls.c. Needs ext/common.h and core.h first.
 */
#ifndef TACKYCORE_VIEW_H
#define TACKYCORE_VIEW_H

/* A tacky_str_t as a Tcl string (UTF-8 in, "" for an empty or NULL one). */
Tcl_Obj *view_str(tacky_str_t s);

/* An element view as the node dict {tag ns body tail attrs children}: an
 * attribute with namespace "" is keyed by its name, any other by the list
 * {ns name}. */
Tcl_Obj *view_node(const tacky_xml_node_t *n);

/* A node dict as a view, in one allocation: `root` is the element, and every
 * tacky_str_t in it points straight at the string representation of a Tcl
 * value inside `node`, so the view is valid only while `node` is held and
 * unchanged -- for the call that takes it. A missing ns, body or tail is ""
 * (an ns "" inherits the parent's), missing attrs or children none; a key
 * spelled xml:NAME (the `j` builder's -xml:lang) is NAME in the XML
 * namespace. TCL_ERROR with the interp's result set: a node without a tag,
 * attrs that are not a dict, children that are not a list, a tree deeper
 * than VIEW_MAX_DEPTH (the C stack's guard; the core's caps are lower), or
 * one of more than VIEW_MAX_NODES elements, counted before anything is
 * allocated ("stanza tree too large": a tree of shared values, small in
 * memory, could otherwise take for ever to walk). Both guards sit above the
 * core's own caps (100 levels, 65,536 elements), so every tree the core
 * could judge still reaches it and is refused there as ARG; these are Tcl's
 * errors, with no TACKY errorcode, as they always were. */
#define VIEW_MAX_DEPTH 200
#define VIEW_MAX_NODES (4 * 65536)
typedef struct {
    tacky_xml_node_t *root;     /* one Tcl_Alloc'd block: nodes, attrs, pins */
    Tcl_Obj **pins;             /* the values the strings are taken from, held */
    size_t npins;
} view_buf;
int  view_from_node(Tcl_Interp *interp, Tcl_Obj *node, view_buf *vb);
void view_buf_free(view_buf *vb);

/* A stream header from an attribute dict: a childless node of the tag
 * `stream` whose attributes are ATTRS (`xmlns` among them, the one view that
 * carries it). Valid as view_from_node's. */
int  view_header(Tcl_Interp *interp, Tcl_Obj *attrs, view_buf *vb);

/* A refused certificate: {host reason detail sha256 subject issuer
 * not_before not_after}, sha256 as 32 colon-separated upper-case hex pairs,
 * an unknown time 0. */
Tcl_Obj *view_cert(const tacky_cert_report_t *r);

/* A link (tacky_stream_info, the OPEN event): {transport host port
 * endpoint_source direct_tls encrypted tls_version cipher exception pinned
 * opened certificate}, certificate a view_cert dict or "" when there is
 * none; opened 1 when the core already opened the stream in the clear (TLS
 * prefer, no <starttls/>). */
Tcl_Obj *view_link(const tacky_stream_link_t *l);

/* {bytes_in bytes_out last_read_ms queued_out} */
Tcl_Obj *view_stats(const tacky_stream_stats_t *st);

#endif /* TACKYCORE_VIEW_H */
