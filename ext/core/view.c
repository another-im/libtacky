/*
 * view.c - the element view and the stream core's reports as Tcl values
 * (view.h): what crosses tacky-core's tacky_core.h, the XML
 * fragments of tacky_xml_* and tacky_net_tls_info's certificate. No text crosses
 * between the two sides: an inbound element is read out of the core's view
 * into a node dict in one walk, and an outbound node dict is walked into a
 * view whose strings are the Tcl values' own, in one walk to count and one
 * to fill a single allocation. Until 2026-10-07 the same crossing took two
 * conversions each way, node dict to JSON text and JSON text through a
 * generic tree to a node dict (../common/atcl_json.h, gone with them).
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "../common.h"
#include "core.h"
#include "view.h"

static const char XML_NS[] = "http://www.w3.org/XML/1998/namespace";
static const tacky_str_t EMPTY = {"", 0};

/* A NUL is valid UTF-8 and a certificate's names can carry one (certtrust's
 * string_of keeps it), but in a Tcl value it is an embedded NUL that a
 * consumer reading a C string stops at ("CN=bank.example\0.attacker" shown
 * as CN=bank.example): each becomes U+FFFD. Nothing else the core reports
 * holds one; the XML reader refuses it. */
Tcl_Obj *
view_str(tacky_str_t s)
{
    static const char FFFD[] = "\xef\xbf\xbd";
    Tcl_Obj *o;
    const char *p, *end, *nul;
    if (s.p == NULL || s.len == 0) return Tcl_NewObj();
    if (memchr(s.p, 0, s.len) == NULL) return Tcl_NewStringObj(s.p, (Tcl_Size) s.len);
    o = Tcl_NewObj();
    for (p = s.p, end = s.p + s.len; p < end; p = nul + 1) {
        nul = memchr(p, 0, (size_t) (end - p));
        if (nul == NULL) nul = end;
        Tcl_AppendToObj(o, p, (Tcl_Size) (nul - p));
        if (nul < end) Tcl_AppendToObj(o, FFFD, 3);
    }
    return o;
}

/* The six keys of a node dict, made once per conversion. */
typedef struct {
    Tcl_Obj *tag, *ns, *body, *tail, *attrs, *children;
} node_keys;

static void
keys_init(node_keys *k)
{
    k->tag = Tcl_NewStringObj("tag", 3);
    k->ns = Tcl_NewStringObj("ns", 2);
    k->body = Tcl_NewStringObj("body", 4);
    k->tail = Tcl_NewStringObj("tail", 4);
    k->attrs = Tcl_NewStringObj("attrs", 5);
    k->children = Tcl_NewStringObj("children", 8);
    Tcl_IncrRefCount(k->tag); Tcl_IncrRefCount(k->ns); Tcl_IncrRefCount(k->body);
    Tcl_IncrRefCount(k->tail); Tcl_IncrRefCount(k->attrs); Tcl_IncrRefCount(k->children);
}

static void
keys_free(node_keys *k)
{
    Tcl_DecrRefCount(k->tag); Tcl_DecrRefCount(k->ns); Tcl_DecrRefCount(k->body);
    Tcl_DecrRefCount(k->tail); Tcl_DecrRefCount(k->attrs); Tcl_DecrRefCount(k->children);
}

/* ------------------------------------------------------------------------- */
/* view -> node dict                                                          */

static Tcl_Obj *
node_out(const node_keys *k, const tacky_xml_node_t *n)
{
    Tcl_Obj *d = Tcl_NewDictObj(), *attrs = Tcl_NewDictObj(), *children;
    size_t i;
    Tcl_DictObjPut(NULL, d, k->tag, view_str(n->tag));
    Tcl_DictObjPut(NULL, d, k->ns, view_str(n->ns));
    Tcl_DictObjPut(NULL, d, k->body, view_str(n->body));
    Tcl_DictObjPut(NULL, d, k->tail, view_str(n->tail));
    for (i = 0; i < n->n_attrs; i++) {
        const tacky_xml_attr_t *a = &n->attrs[i];
        Tcl_Obj *key;
        if (a->ns.len == 0) {
            key = view_str(a->name);
        } else {
            Tcl_Obj *pair[2];
            pair[0] = view_str(a->ns);
            pair[1] = view_str(a->name);
            key = Tcl_NewListObj(2, pair);
        }
        Tcl_DictObjPut(NULL, attrs, key, view_str(a->value));
    }
    Tcl_DictObjPut(NULL, d, k->attrs, attrs);
    children = Tcl_NewListObj((Tcl_Size) n->n_children, NULL);
    for (i = 0; i < n->n_children; i++) {
        Tcl_ListObjAppendElement(NULL, children, node_out(k, &n->children[i]));
    }
    Tcl_DictObjPut(NULL, d, k->children, children);
    return d;
}

Tcl_Obj *
view_node(const tacky_xml_node_t *n)
{
    node_keys k;
    Tcl_Obj *d;
    keys_init(&k);
    d = node_out(&k, n);
    keys_free(&k);
    return d;
}

/* ------------------------------------------------------------------------- */
/* node dict -> view                                                          */

typedef struct {
    Tcl_Interp *interp;
    node_keys k;
    size_t nn, na;                 /* counted: nodes and attributes */
    tacky_xml_node_t *nodes;       /* filled */
    tacky_xml_attr_t *attrs;
    size_t next_node, next_attr;
    Tcl_Obj **pins;                /* every value a string is taken from */
    size_t npins;
} walk;

/* The string of `o`, which is held (pinned) until view_buf_free: a value the
 * walk reads may be shimmered later in the same walk (a literal shared as a
 * node and as an attribute key), and a list or dict representation that
 * goes frees the elements it held -- the string's owner must not go with it.
 * A string representation itself lives as long as its value. */
static tacky_str_t
pin_str(walk *w, Tcl_Obj *o)
{
    tacky_str_t s;
    Tcl_Size n;
    if (o == NULL) return EMPTY;
    Tcl_IncrRefCount(o);
    w->pins[w->npins++] = o;
    s.p = Tcl_GetStringFromObj(o, &n);
    s.len = (size_t) n;
    return s;
}

static int
get(walk *w, Tcl_Obj *node, Tcl_Obj *key, Tcl_Obj **out)
{
    *out = NULL;
    return Tcl_DictObjGet(w->interp, node, key, out);
}

/* The first walk: check the shape and count, so the second can fill
 * without failing. */
static int
count(walk *w, Tcl_Obj *node, int depth)
{
    Tcl_Obj *tag, *attrs, *children;
    Tcl_Size n, i;
    Tcl_Obj **elems;
    if (depth > VIEW_MAX_DEPTH) {
        Tcl_SetObjResult(w->interp, Tcl_NewStringObj("stanza tree too deep", -1));
        return TCL_ERROR;
    }
    if (get(w, node, w->k.tag, &tag) != TCL_OK) return TCL_ERROR;
    if (tag == NULL || Tcl_GetCharLength(tag) == 0) {
        Tcl_SetObjResult(w->interp, Tcl_NewStringObj("node has no tag", -1));
        return TCL_ERROR;
    }
    if (get(w, node, w->k.attrs, &attrs) != TCL_OK) return TCL_ERROR;
    if (attrs != NULL) {
        if (Tcl_DictObjSize(w->interp, attrs, &n) != TCL_OK) return TCL_ERROR;
        w->na += (size_t) n;
        /* The same for attributes: one shared dict of many, under every
         * node, would otherwise size the block in gigabytes. */
        if (w->na > VIEW_MAX_ATTRS) {
            Tcl_SetObjResult(w->interp, Tcl_NewStringObj("stanza tree too large", -1));
            return TCL_ERROR;
        }
    }
    if (get(w, node, w->k.children, &children) != TCL_OK) return TCL_ERROR;
    if (children != NULL) {
        if (Tcl_ListObjGetElements(w->interp, children, &n, &elems) != TCL_OK) return TCL_ERROR;
        w->nn += (size_t) n;
        /* A tree of shared values can be small in memory and huge to
         * walk; the walk stops once it is past what the core takes. */
        if (w->nn > VIEW_MAX_NODES) {
            Tcl_SetObjResult(w->interp, Tcl_NewStringObj("stanza tree too large", -1));
            return TCL_ERROR;
        }
        for (i = 0; i < n; i++) {
            if (count(w, elems[i], depth + 1) != TCL_OK) return TCL_ERROR;
        }
    }
    return TCL_OK;
}

/* An attribute's key: {ns name}, a name, or xml:NAME (the `j` builder
 * cannot spell a list key, so modules write -xml:lang; xml is the one
 * prefix every parser knows). */
static void
attr_key(walk *w, Tcl_Obj *key, tacky_xml_attr_t *a)
{
    Tcl_Size kn;
    Tcl_Obj **parts;
    const char *s;
    if (Tcl_ListObjGetElements(NULL, key, &kn, &parts) == TCL_OK && kn == 2) {
        a->ns = pin_str(w, parts[0]);
        a->name = pin_str(w, parts[1]);
        return;
    }
    a->name = pin_str(w, key);
    s = a->name.p;
    if (a->name.len > 4 && strncmp(s, "xml:", 4) == 0) {
        a->ns.p = XML_NS;
        a->ns.len = sizeof XML_NS - 1;
        a->name.p = s + 4;
        a->name.len -= 4;
    } else {
        a->ns = EMPTY;
    }
}

/* The second walk: `node` into `slot`, its attributes and children into the
 * next free runs of the two arrays (a node's children are contiguous). */
static void
fill(walk *w, Tcl_Obj *node, tacky_xml_node_t *slot)
{
    Tcl_Obj *v, *attrs, *children;
    Tcl_Size n, i;
    Tcl_Obj **elems;

    (void) get(w, node, w->k.tag, &v);
    slot->tag = pin_str(w, v);
    (void) get(w, node, w->k.ns, &v);
    slot->ns = pin_str(w, v);
    (void) get(w, node, w->k.body, &v);
    slot->body = pin_str(w, v);
    (void) get(w, node, w->k.tail, &v);
    slot->tail = pin_str(w, v);

    slot->attrs = NULL;
    slot->n_attrs = 0;
    (void) get(w, node, w->k.attrs, &attrs);
    if (attrs != NULL) {
        Tcl_DictSearch search;
        Tcl_Obj *key, *val;
        int done;
        tacky_xml_attr_t *run = w->attrs + w->next_attr;
        size_t k = 0;
        if (Tcl_DictObjFirst(NULL, attrs, &search, &key, &val, &done) == TCL_OK) {
            for (; !done; Tcl_DictObjNext(&search, &key, &val, &done)) {
                attr_key(w, key, &run[k]);
                run[k].value = pin_str(w, val);
                k++;
            }
            Tcl_DictObjDone(&search);
        }
        w->next_attr += k;
        slot->attrs = k ? run : NULL;
        slot->n_attrs = k;
    }

    slot->children = NULL;
    slot->n_children = 0;
    (void) get(w, node, w->k.children, &children);
    if (children != NULL && Tcl_ListObjGetElements(NULL, children, &n, &elems) == TCL_OK && n > 0) {
        tacky_xml_node_t *run = w->nodes + w->next_node;
        w->next_node += (size_t) n;
        slot->children = run;
        slot->n_children = (size_t) n;
        for (i = 0; i < n; i++) fill(w, elems[i], &run[i]);
    }
}

int
view_from_node(Tcl_Interp *interp, Tcl_Obj *node, view_buf *vb)
{
    walk w;
    size_t bytes, npins;
    char *block;
    int rc;
    memset(&w, 0, sizeof w);
    w.interp = interp;
    w.nn = 1;
    vb->root = NULL;
    vb->pins = NULL;
    vb->npins = 0;
    keys_init(&w.k);
    rc = count(&w, node, 0);
    if (rc == TCL_OK) {
        /* Nodes, attributes, then the pins (four strings a node, at most
         * three an attribute): all pointer-aligned. */
        if (w.nn > (SIZE_MAX / 8) / sizeof(tacky_xml_node_t) ||
            w.na > (SIZE_MAX / 8) / sizeof(tacky_xml_attr_t)) {
            block = NULL;
        } else {
            npins = 4 * w.nn + 3 * w.na;
            bytes = w.nn * sizeof(tacky_xml_node_t) + w.na * sizeof(tacky_xml_attr_t)
                  + npins * sizeof(Tcl_Obj *);
            block = Tcl_AttemptAlloc(bytes);
        }
        if (block == NULL) {
            Tcl_SetObjResult(interp, Tcl_NewStringObj("stanza tree too large", -1));
            rc = TCL_ERROR;
        } else {
            w.nodes = (tacky_xml_node_t *) block;
            w.attrs = (tacky_xml_attr_t *) (block + w.nn * sizeof(tacky_xml_node_t));
            w.pins = (Tcl_Obj **) (block + w.nn * sizeof(tacky_xml_node_t)
                                   + w.na * sizeof(tacky_xml_attr_t));
            w.next_node = 1;
            fill(&w, node, &w.nodes[0]);
            vb->root = w.nodes;
            vb->pins = w.pins;
            vb->npins = w.npins;
        }
    }
    keys_free(&w.k);
    return rc;
}

void
view_buf_free(view_buf *vb)
{
    size_t i;
    for (i = 0; i < vb->npins; i++) Tcl_DecrRefCount(vb->pins[i]);
    if (vb->root != NULL) Tcl_Free((char *) vb->root);
    vb->root = NULL;
    vb->pins = NULL;
    vb->npins = 0;
}

int
view_header(Tcl_Interp *interp, Tcl_Obj *attrs, view_buf *vb)
{
    static const char STREAMS_NS[] = "http://etherx.jabber.org/streams";
    Tcl_Obj *node;
    Tcl_Size n;
    int rc;
    /* Checked first: a node built around a value that is no dict would
     * report the wrong thing. */
    if (Tcl_DictObjSize(interp, attrs, &n) != TCL_OK) return TCL_ERROR;
    node = Tcl_NewDictObj();
    Tcl_IncrRefCount(node);
    Tcl_DictObjPut(NULL, node, Tcl_NewStringObj("tag", 3), Tcl_NewStringObj("stream", 6));
    Tcl_DictObjPut(NULL, node, Tcl_NewStringObj("attrs", 5), attrs);
    rc = view_from_node(interp, node, vb);
    if (rc == TCL_OK) {
        /* The view's strings are attrs' own (the caller holds it) and, for
         * the tag, node's: pointed at static text instead, node can go. */
        vb->root->tag.p = "stream";
        vb->root->tag.len = 6;
        vb->root->ns.p = STREAMS_NS;
        vb->root->ns.len = sizeof STREAMS_NS - 1;
    }
    Tcl_DecrRefCount(node);
    return rc;
}

/* ------------------------------------------------------------------------- */
/* Reports                                                                    */

static void
put(Tcl_Obj *d, const char *key, Tcl_Obj *v)
{
    Tcl_DictObjPut(NULL, d, Tcl_NewStringObj(key, -1), v);
}

Tcl_Obj *
view_cert(const tacky_cert_report_t *r)
{
    static const char hex[] = "0123456789ABCDEF";
    char fp[32 * 3];
    Tcl_Obj *d = Tcl_NewDictObj();
    int i;
    for (i = 0; i < 32; i++) {
        fp[i * 3] = hex[r->sha256[i] >> 4];
        fp[i * 3 + 1] = hex[r->sha256[i] & 15];
        fp[i * 3 + 2] = ':';
    }
    put(d, "host", view_str(r->host));
    put(d, "reason", view_str(r->reason));
    put(d, "detail", view_str(r->detail));
    put(d, "sha256", Tcl_NewStringObj(fp, sizeof fp - 1));
    put(d, "subject", view_str(r->subject));
    put(d, "issuer", view_str(r->issuer));
    put(d, "not_before", Tcl_NewWideIntObj(r->not_before == INT64_MIN ? 0 : (Tcl_WideInt) r->not_before));
    put(d, "not_after", Tcl_NewWideIntObj(r->not_after == INT64_MIN ? 0 : (Tcl_WideInt) r->not_after));
    return d;
}

static int
cert_present(const tacky_cert_report_t *r)
{
    int i;
    for (i = 0; i < 32; i++) {
        if (r->sha256[i]) return 1;
    }
    return 0;
}

Tcl_Obj *
view_link(const tacky_stream_link_t *l)
{
    Tcl_Obj *d = Tcl_NewDictObj();
    put(d, "transport", view_str(l->transport));
    put(d, "host", view_str(l->host));
    put(d, "port", Tcl_NewIntObj(l->port));
    put(d, "endpoint_source", view_str(l->endpoint_source));
    put(d, "direct_tls", Tcl_NewBooleanObj(l->direct_tls));
    put(d, "encrypted", Tcl_NewBooleanObj(l->encrypted));
    put(d, "tls_version", view_str(l->tls_version));
    put(d, "cipher", view_str(l->cipher));
    put(d, "exception", Tcl_NewBooleanObj(l->exception));
    put(d, "pinned", Tcl_NewBooleanObj(l->pinned));
    put(d, "opened", Tcl_NewBooleanObj(l->opened));
    put(d, "certificate", cert_present(&l->certificate) ? view_cert(&l->certificate) : Tcl_NewObj());
    return d;
}

Tcl_Obj *
view_stats(const tacky_stream_stats_t *st)
{
    Tcl_Obj *d = Tcl_NewDictObj();
    put(d, "bytes_in", Tcl_NewWideIntObj((Tcl_WideInt) st->bytes_in));
    put(d, "bytes_out", Tcl_NewWideIntObj((Tcl_WideInt) st->bytes_out));
    put(d, "last_read_ms", Tcl_NewWideIntObj((Tcl_WideInt) st->last_read_ms));
    put(d, "queued_out", Tcl_NewWideIntObj((Tcl_WideInt) st->queued_out));
    return d;
}
