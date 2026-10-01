/*
 * atcl_json.h - the node tree and JSON conversions the Tcl extensions share.
 *
 * Header-only (every function static inline), so each extension that
 * includes it carries its own copy and the static archive merges no
 * duplicate symbols. Three users: tackyxml.c (tacky::xml::parse and
 * tacky::xml::write), tackytls.c (tacky::tls::status's JSON) and tackycore.c
 * (tacky::core tree, decode and settings), which is how the core's frames
 * reach and leave the Tcl side.
 *
 *   node dict   {tag ns attrs children body tail}, attrs a dict whose key is
 *               a name or the two-element list {namespace name}: xmpprw's
 *               shape, what every module builds and reads
 *   tree        the same element as JSON: {"tag","ns","attrs":[[name,value]
 *               | [ns,name,value], ...],"body","tail","children":[...]}
 *               (tacky-core's src/tree.rs)
 *   json_parse  object -> dict, array -> list, string -> string, number ->
 *               string, true/false -> boolean, null -> ""
 *
 * Needs another_tcl.h's includes (tcl.h, stdio.h, string.h) before it.
 */
#ifndef ATCL_JSON_H
#define ATCL_JSON_H

#include <stdint.h>
#include <stdio.h>
#include <string.h>

/* ------------------------------------------------------------------------- */
/* JSON out: a node dict to the tree                                          */

static inline void
json_string(Tcl_DString *out, Tcl_Obj *obj)
{
    Tcl_Size len, i;
    const char *s = Tcl_GetStringFromObj(obj, &len);
    char buf[8];
    Tcl_DStringAppend(out, "\"", 1);
    for (i = 0; i < len; i++) {
        unsigned char c = (unsigned char) s[i];
        switch (c) {
        case '"':  Tcl_DStringAppend(out, "\\\"", 2); break;
        case '\\': Tcl_DStringAppend(out, "\\\\", 2); break;
        case '\n': Tcl_DStringAppend(out, "\\n", 2); break;
        case '\r': Tcl_DStringAppend(out, "\\r", 2); break;
        case '\t': Tcl_DStringAppend(out, "\\t", 2); break;
        case 0xC0:
            /* Tcl keeps U+0000 as the two bytes C0 80; copied through, they
             * reach the far side as a raw NUL inside the JSON string, and
             * serde refuses the whole frame. */
            if (i + 1 < len && (unsigned char) s[i + 1] == 0x80) {
                Tcl_DStringAppend(out, "\\u0000", 6);
                i++;
                break;
            }
            Tcl_DStringAppend(out, (const char *) &s[i], 1);
            break;
        default:
            if (c < 0x20) {
                snprintf(buf, sizeof buf, "\\u%04x", c);
                Tcl_DStringAppend(out, buf, 6);
            } else {
                Tcl_DStringAppend(out, (const char *) &s[i], 1);
            }
        }
    }
    Tcl_DStringAppend(out, "\"", 1);
}

static inline int
dict_get_or_empty(Tcl_Interp *interp, Tcl_Obj *dict, const char *key, Tcl_Obj **out)
{
    Tcl_Obj *k = Tcl_NewStringObj(key, -1);
    Tcl_Obj *v = NULL;
    int rc;
    Tcl_IncrRefCount(k);
    rc = Tcl_DictObjGet(interp, dict, k, &v);
    Tcl_DecrRefCount(k);
    if (rc != TCL_OK) return TCL_ERROR;
    *out = v;   /* NULL when absent */
    return TCL_OK;
}

static inline int
node_to_json(Tcl_Interp *interp, Tcl_Obj *node, Tcl_DString *out, int depth)
{
    Tcl_Obj *tag, *ns, *attrs, *body, *tail, *children;
    Tcl_Size n, i;
    Tcl_Obj **elems;

    if (depth > 200) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("stanza tree too deep", -1));
        return TCL_ERROR;
    }
    if (dict_get_or_empty(interp, node, "tag", &tag) != TCL_OK) return TCL_ERROR;
    if (tag == NULL || Tcl_GetCharLength(tag) == 0) {
        Tcl_SetObjResult(interp, Tcl_NewStringObj("node has no tag", -1));
        return TCL_ERROR;
    }
    if (dict_get_or_empty(interp, node, "ns", &ns) != TCL_OK) return TCL_ERROR;
    if (dict_get_or_empty(interp, node, "attrs", &attrs) != TCL_OK) return TCL_ERROR;
    if (dict_get_or_empty(interp, node, "body", &body) != TCL_OK) return TCL_ERROR;
    if (dict_get_or_empty(interp, node, "tail", &tail) != TCL_OK) return TCL_ERROR;
    if (dict_get_or_empty(interp, node, "children", &children) != TCL_OK) return TCL_ERROR;

    Tcl_DStringAppend(out, "{\"tag\":", -1);
    json_string(out, tag);
    Tcl_DStringAppend(out, ",\"ns\":", -1);
    if (ns) json_string(out, ns); else Tcl_DStringAppend(out, "\"\"", 2);

    Tcl_DStringAppend(out, ",\"attrs\":[", -1);
    if (attrs) {
        Tcl_DictSearch search;
        Tcl_Obj *k, *v;
        int done, first = 1;
        if (Tcl_DictObjFirst(interp, attrs, &search, &k, &v, &done) != TCL_OK) {
            return TCL_ERROR;
        }
        for (; !done; Tcl_DictObjNext(&search, &k, &v, &done)) {
            Tcl_Size kn;
            Tcl_Obj **kparts;
            if (!first) Tcl_DStringAppend(out, ",", 1);
            first = 0;
            Tcl_DStringAppend(out, "[", 1);
            /* A namespaced attribute is keyed by the two-element list
             * {namespace name}, which is how expat-mode xmpprw stores it. A
             * plain name is one element. */
            if (Tcl_ListObjGetElements(NULL, k, &kn, &kparts) == TCL_OK && kn == 2) {
                json_string(out, kparts[0]);
                Tcl_DStringAppend(out, ",", 1);
                json_string(out, kparts[1]);
            } else if (strncmp(Tcl_GetString(k), "xml:", 4) == 0) {
                /* The `j` builder cannot spell a list key, so modules write
                 * `-xml:lang`; jwrite emitted that prefix raw. It is the one
                 * prefix every parser knows, so it maps to its namespace. */
                Tcl_Obj *local = Tcl_NewStringObj(Tcl_GetString(k) + 4, -1);
                Tcl_IncrRefCount(local);
                Tcl_DStringAppend(out, "\"http://www.w3.org/XML/1998/namespace\",", -1);
                json_string(out, local);
                Tcl_DecrRefCount(local);
            } else {
                json_string(out, k);
            }
            Tcl_DStringAppend(out, ",", 1);
            json_string(out, v);
            Tcl_DStringAppend(out, "]", 1);
        }
        Tcl_DictObjDone(&search);
    }
    Tcl_DStringAppend(out, "]", 1);

    Tcl_DStringAppend(out, ",\"body\":", -1);
    if (body) json_string(out, body); else Tcl_DStringAppend(out, "\"\"", 2);
    Tcl_DStringAppend(out, ",\"tail\":", -1);
    if (tail) json_string(out, tail); else Tcl_DStringAppend(out, "\"\"", 2);

    Tcl_DStringAppend(out, ",\"children\":[", -1);
    if (children) {
        if (Tcl_ListObjGetElements(interp, children, &n, &elems) != TCL_OK) {
            return TCL_ERROR;
        }
        for (i = 0; i < n; i++) {
            if (i) Tcl_DStringAppend(out, ",", 1);
            if (node_to_json(interp, elems[i], out, depth + 1) != TCL_OK) {
                return TCL_ERROR;
            }
        }
    }
    Tcl_DStringAppend(out, "]}", 2);
    return TCL_OK;
}

/* ------------------------------------------------------------------------- */
/* JSON in: a small parser to Tcl values                                      */
/*   object -> dict, array -> list, string -> string, number -> string,       */
/*   true/false -> boolean, null -> "".                                       */

typedef struct {
    const char *start;
    const char *p;
    const char *end;
    Tcl_Interp *interp;
} jparser;

static inline Tcl_Obj *jp_value(jparser *j, int depth);

static inline void
jp_ws(jparser *j)
{
    while (j->p < j->end && (*j->p == ' ' || *j->p == '\n' || *j->p == '\r' || *j->p == '\t')) {
        j->p++;
    }
}

static inline Tcl_Obj *
jp_error(jparser *j, const char *msg)
{
    char buf[128];
    snprintf(buf, sizeof buf, "json: %s at offset %ld", msg, (long) (j->p - j->start));
    Tcl_SetObjResult(j->interp, Tcl_NewStringObj(buf, -1));
    return NULL;
}

static inline int
jp_hex4(const char *p, int *out)
{
    int i, v = 0;
    for (i = 0; i < 4; i++) {
        char c = p[i];
        v <<= 4;
        if (c >= '0' && c <= '9') v |= c - '0';
        else if (c >= 'a' && c <= 'f') v |= c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') v |= c - 'A' + 10;
        else return 0;
    }
    *out = v;
    return 1;
}

static inline Tcl_Obj *
jp_string(jparser *j)
{
    Tcl_DString ds;
    Tcl_Obj *res;
    if (j->p >= j->end || *j->p != '"') return jp_error(j, "expected string");
    j->p++;
    Tcl_DStringInit(&ds);
    while (j->p < j->end && *j->p != '"') {
        if (*j->p == '\\') {
            char buf[TCL_UTF_MAX + 1];
            int cp;
            Tcl_Size n;
            j->p++;
            if (j->p >= j->end) goto bad;
            switch (*j->p) {
            case '"':  Tcl_DStringAppend(&ds, "\"", 1); j->p++; break;
            case '\\': Tcl_DStringAppend(&ds, "\\", 1); j->p++; break;
            case '/':  Tcl_DStringAppend(&ds, "/", 1); j->p++; break;
            case 'b':  Tcl_DStringAppend(&ds, "\b", 1); j->p++; break;
            case 'f':  Tcl_DStringAppend(&ds, "\f", 1); j->p++; break;
            case 'n':  Tcl_DStringAppend(&ds, "\n", 1); j->p++; break;
            case 'r':  Tcl_DStringAppend(&ds, "\r", 1); j->p++; break;
            case 't':  Tcl_DStringAppend(&ds, "\t", 1); j->p++; break;
            case 'u':
                if (j->end - j->p < 5 || !jp_hex4(j->p + 1, &cp)) goto bad;
                j->p += 5;
                if (cp >= 0xD800 && cp <= 0xDBFF && j->end - j->p >= 6
                    && j->p[0] == '\\' && j->p[1] == 'u') {
                    int lo;
                    if (jp_hex4(j->p + 2, &lo) && lo >= 0xDC00 && lo <= 0xDFFF) {
                        cp = 0x10000 + ((cp - 0xD800) << 10) + (lo - 0xDC00);
                        j->p += 6;
                    }
                }
                n = Tcl_UniCharToUtf(cp, buf);
                Tcl_DStringAppend(&ds, buf, n);
                break;
            default:
                goto bad;
            }
        } else {
            /* Raw UTF-8 passes through; serde_json emits it unescaped. */
            const char *start = j->p;
            while (j->p < j->end && *j->p != '"' && *j->p != '\\') j->p++;
            Tcl_DStringAppend(&ds, start, (Tcl_Size) (j->p - start));
        }
    }
    if (j->p >= j->end) goto bad;
    j->p++; /* closing quote */
    res = Tcl_NewStringObj(Tcl_DStringValue(&ds), Tcl_DStringLength(&ds));
    Tcl_DStringFree(&ds);
    return res;
bad:
    Tcl_DStringFree(&ds);
    return jp_error(j, "bad string escape");
}

static inline Tcl_Obj *
jp_value(jparser *j, int depth)
{
    if (depth > 300) return jp_error(j, "nesting too deep");
    jp_ws(j);
    if (j->p >= j->end) return jp_error(j, "unexpected end");
    switch (*j->p) {
    case '{': {
        Tcl_Obj *d = Tcl_NewDictObj();
        j->p++;
        jp_ws(j);
        if (j->p < j->end && *j->p == '}') { j->p++; return d; }
        for (;;) {
            Tcl_Obj *k, *v;
            jp_ws(j);
            k = jp_string(j);
            if (!k) { Tcl_DecrRefCount(d); return NULL; }
            jp_ws(j);
            if (j->p >= j->end || *j->p != ':') { Tcl_DecrRefCount(k); Tcl_DecrRefCount(d); return jp_error(j, "expected ':'"); }
            j->p++;
            v = jp_value(j, depth + 1);
            if (!v) { Tcl_DecrRefCount(k); Tcl_DecrRefCount(d); return NULL; }
            Tcl_DictObjPut(NULL, d, k, v);
            jp_ws(j);
            if (j->p < j->end && *j->p == ',') { j->p++; continue; }
            if (j->p < j->end && *j->p == '}') { j->p++; return d; }
            Tcl_DecrRefCount(d);
            return jp_error(j, "expected ',' or '}'");
        }
    }
    case '[': {
        Tcl_Obj *l = Tcl_NewListObj(0, NULL);
        j->p++;
        jp_ws(j);
        if (j->p < j->end && *j->p == ']') { j->p++; return l; }
        for (;;) {
            Tcl_Obj *v = jp_value(j, depth + 1);
            if (!v) { Tcl_DecrRefCount(l); return NULL; }
            Tcl_ListObjAppendElement(NULL, l, v);
            jp_ws(j);
            if (j->p < j->end && *j->p == ',') { j->p++; continue; }
            if (j->p < j->end && *j->p == ']') { j->p++; return l; }
            Tcl_DecrRefCount(l);
            return jp_error(j, "expected ',' or ']'");
        }
    }
    case '"':
        return jp_string(j);
    case 't':
        if (j->end - j->p >= 4 && strncmp(j->p, "true", 4) == 0) { j->p += 4; return Tcl_NewBooleanObj(1); }
        break;
    case 'f':
        if (j->end - j->p >= 5 && strncmp(j->p, "false", 5) == 0) { j->p += 5; return Tcl_NewBooleanObj(0); }
        break;
    case 'n':
        if (j->end - j->p >= 4 && strncmp(j->p, "null", 4) == 0) { j->p += 4; return Tcl_NewStringObj("", 0); }
        break;
    default: {
        const char *start = j->p;
        /* strchr also finds the terminator, so a NUL byte would pass as part
         * of a number without the explicit check. */
        while (j->p < j->end && *j->p != '\0' && strchr("+-0123456789.eE", *j->p) != NULL) j->p++;
        if (j->p > start) return Tcl_NewStringObj(start, (Tcl_Size) (j->p - start));
    }
    }
    return jp_error(j, "unexpected character");
}

static inline Tcl_Obj *
json_parse(Tcl_Interp *interp, const uint8_t *p, size_t len)
{
    jparser j;
    Tcl_Obj *v;
    j.start = (const char *) p;
    j.p = (const char *) p;
    j.end = (const char *) p + len;
    j.interp = interp;
    v = jp_value(&j, 0);
    return v;
}

/* The generic tree {tag ns attrs(list of lists) body tail children(list)}
 * into the xmpprw node dict {tag ns children attrs(dict) body tail}. */
static inline Tcl_Obj *
tree_to_node(Tcl_Interp *interp, Tcl_Obj *tree)
{
    Tcl_Obj *node = Tcl_NewDictObj();
    Tcl_Obj *v, *attrs, *children;
    Tcl_Size n, i;
    Tcl_Obj **elems;
    static const char *copy[] = { "tag", "ns", "body", "tail", NULL };
    const char **k;

    for (k = copy; *k; k++) {
        if (dict_get_or_empty(interp, tree, *k, &v) != TCL_OK) goto fail;
        Tcl_DictObjPut(NULL, node, Tcl_NewStringObj(*k, -1), v ? v : Tcl_NewStringObj("", 0));
    }

    /* attrs and children are not yet in node on their error paths, so each
     * is freed there itself. */
    attrs = Tcl_NewDictObj();
    if (dict_get_or_empty(interp, tree, "attrs", &v) != TCL_OK) {
        Tcl_DecrRefCount(attrs);
        goto fail;
    }
    if (v && Tcl_ListObjGetElements(interp, v, &n, &elems) == TCL_OK) {
        for (i = 0; i < n; i++) {
            Tcl_Size pn;
            Tcl_Obj **parts;
            if (Tcl_ListObjGetElements(interp, elems[i], &pn, &parts) != TCL_OK) {
                Tcl_DecrRefCount(attrs);
                goto fail;
            }
            if (pn == 2) {
                Tcl_DictObjPut(NULL, attrs, parts[0], parts[1]);
            } else if (pn == 3) {
                Tcl_Obj *key = Tcl_NewListObj(2, parts);
                Tcl_DictObjPut(NULL, attrs, key, parts[2]);
            }
        }
    }
    Tcl_DictObjPut(NULL, node, Tcl_NewStringObj("attrs", -1), attrs);

    children = Tcl_NewListObj(0, NULL);
    if (dict_get_or_empty(interp, tree, "children", &v) != TCL_OK) {
        Tcl_DecrRefCount(children);
        goto fail;
    }
    if (v && Tcl_ListObjGetElements(interp, v, &n, &elems) == TCL_OK) {
        for (i = 0; i < n; i++) {
            Tcl_Obj *child = tree_to_node(interp, elems[i]);
            if (!child) { Tcl_DecrRefCount(children); goto fail; }
            Tcl_ListObjAppendElement(NULL, children, child);
        }
    }
    Tcl_DictObjPut(NULL, node, Tcl_NewStringObj("children", -1), children);
    return node;
fail:
    Tcl_DecrRefCount(node);
    return NULL;
}

#endif /* ATCL_JSON_H */
