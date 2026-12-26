if 0 {
    Reserved wire methods (0.9.9-alpha6).

    The wire API was frozen at 0.9.9-alpha6 with room for features that are
    not written yet: their methods, events, types and fields are in
    schema/tacky.schema.json and their modules are installed, but every such
    method answers this one error and does nothing else -- it sends no
    stanza, stores nothing, emits no event, and its module advertises no
    disco feature (a peer must never be told we do what we do not).

    A method raises it through the ordinary error path: a tackymethod body
    calling it reaches the caller's -onerror, or the wire's error reply on
    the frame's token (tacky/xmpp/client/installation.tcl tackymethod, tacky_call).
}

# Raise the reserved-method error: "not implemented: $what ($ref; reserved
# in the API at $at)". $what names the call (`polls send`), $ref the XEP it
# will follow (`XEP-0466`) or, for a feature no XEP covers, the namespace
# Tacky will speak it under (`https://ns.another.im/<name>/0`); $at the release that
# reserved it, 0.9.9-alpha6 unless a later one did (the skeletons of 1.1.6).
proc tacky_not_implemented {what ref {at 0.9.9-alpha6}} {
    return -code error -errorcode {TACKY NOT_IMPLEMENTED} \
        "not implemented: $what ($ref; reserved in the API at $at)"
}
