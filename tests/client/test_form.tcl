# Unit tests for ::tacky::forms (XEP-0004 data forms)
package require tcltest
namespace import ::tcltest::*
package require tacky::driver
package require tacky::xmpp::client

set ::form_x [::tacky::core::xml::parse {<x xmlns='jabber:x:data' type='form'>
 <title>Room config</title>
 <instructions>Configure</instructions>
 <field var='FORM_TYPE' type='hidden'><value>urn:example</value></field>
 <field var='name' type='text-single' label='Name'><required/><value>lobby</value></field>
 <field var='desc' type='fixed'><value>read only</value></field>
 <field var='langs' type='list-multi' label='Languages'>
  <value>en</value>
  <value>de</value>
  <option label='English'><value>en</value></option>
  <option label='German'><value>de</value></option>
 </field>
 <field var='ocr' type='text-single' label='Captcha'>
  <media xmlns='urn:xmpp:media-element'><uri type='image/png'>cid:abc@bob.xmpp.org</uri></media>
 </field>
</x>}]

proc form_vars {form} {
    lmap f [dict get $form fields] {dict get $f var}
}
proc form_field {form idx} {
    lindex [dict get $form fields] $idx
}

# -- parse -------------------------------------------------------------------

test form-parse-type {parse reads the form type} -body {
    dict get [::tacky::forms::parse $::form_x] type
} -result form

test form-parse-instructions {parse reads instructions} -body {
    string trim [dict get [::tacky::forms::parse $::form_x] instructions]
} -result Configure

test form-parse-field-order {fields keep document order, keyed by var} -body {
    form_vars [::tacky::forms::parse $::form_x]
} -result {FORM_TYPE name desc langs ocr}

test form-parse-single-value-is-list {a single value is a 1-element list} -body {
    dict get [form_field [::tacky::forms::parse $::form_x] 1] value
} -result lobby

test form-parse-multi-value {multi collects every <value> child} -body {
    dict get [form_field [::tacky::forms::parse $::form_x] 3] value
} -result {en de}

test form-parse-required {required flag is parsed} -body {
    dict get [form_field [::tacky::forms::parse $::form_x] 1] required
} -result 1

test form-parse-label-fallback {label falls back to var when absent} -body {
    dict get [form_field [::tacky::forms::parse $::form_x] 2] label
} -result desc

test form-parse-options {options are {label value} dicts} -body {
    dict get [form_field [::tacky::forms::parse $::form_x] 3] options
} -result {{label English value en} {label German value de}}

test form-parse-media {media is a {cid type} dict} -body {
    dict get [form_field [::tacky::forms::parse $::form_x] 4] media
} -result {cid abc@bob.xmpp.org type image/png}

# -- serialize ---------------------------------------------------------------

test form-serialize-submit-skips-fixed {serialize marks submit, drops fixed, keeps hidden} -body {
    set node [::tacky::forms::serialize [::tacky::forms::parse $::form_x]]
    list [xsearch $node -get @type] \
         [lmap f [xsearch $node field] {xsearch $f -get @var}]
} -result {submit {FORM_TYPE name langs ocr}}

test form-serialize-multi-values {serialize emits one <value> per element} -body {
    set node [::tacky::forms::serialize [::tacky::forms::parse $::form_x]]
    set out {}
    xsearch $node field -script fn {
        if {[xsearch $fn -get @var] eq "langs"} {
            set out [lmap v [xsearch $fn value] {string trim [xsearch $v -get body]}]
        }
    }
    set out
} -result {en de}

test form-roundtrip-multi {parse->serialize->parse preserves multi values} -body {
    set node [::tacky::forms::serialize [::tacky::forms::parse $::form_x]]
    dict get [form_field [::tacky::forms::parse $node] 2] value
} -result {en de}

test form-serialize-honors-type {serialize honors an explicit type} -body {
    set form [::tacky::forms::parse $::form_x]
    dict set form type cancel
    xsearch [::tacky::forms::serialize $form] -get @type
} -result cancel

# -- apply -------------------------------------------------------------------

test form-apply-single-keeps-spaces {a single value with spaces stays one element} -body {
    set form [::tacky::forms::apply [::tacky::forms::parse $::form_x] {name {new name}}]
    list [dict get $form type] [dict get [form_field $form 1] value]
} -result {submit {{new name}}}

test form-apply-multi-splits {a multi value is treated as a list} -body {
    set form [::tacky::forms::apply [::tacky::forms::parse $::form_x] {langs {en fr}}]
    dict get [form_field $form 3] value
} -result {en fr}

# -- restore -----------------------------------------------------------------

test form-restore-preserves-empty {restore fills a new empty field from the old form} -body {
    set old [::tacky::forms::apply [::tacky::forms::parse $::form_x] {ocr typed}]
    set new [::tacky::forms::parse $::form_x]
    dict get [form_field [::tacky::forms::restore $old $new] 4] value
} -result typed

test form-restore-no-clobber {restore never overwrites a value already in the new form} -body {
    set old [::tacky::forms::apply [::tacky::forms::parse $::form_x] {name old}]
    set new [::tacky::forms::apply [::tacky::forms::parse $::form_x] {name new}]
    dict get [form_field [::tacky::forms::restore $old $new] 1] value
} -result new

# -- mediaMap ----------------------------------------------------------------

test form-mediamap {mediaMap returns a cid->var lookup} -body {
    ::tacky::forms::mediaMap [::tacky::forms::parse $::form_x]
} -result {abc@bob.xmpp.org ocr}

# -- result tables, desc, and media that is not ours ------------------------

set ::result_x [::tacky::core::xml::parse {<x xmlns='jabber:x:data' type='result'>
 <reported>
  <field var='jid' type='jid-single' label='Jabber ID'/>
  <field var='fn' label='Full Name'/>
 </reported>
 <item>
  <field var='jid'><value>alice@example.org</value></field>
  <field var='fn'><value>Alice</value></field>
 </item>
 <item>
  <field var='jid'><value>bob@example.org</value></field>
  <field var='fn'><value>Bob</value></field>
 </item>
</x>}]

set ::media_x [::tacky::core::xml::parse {<x xmlns='jabber:x:data' type='form'>
 <field var='ocr' type='text-single' label='Captcha'>
  <desc>Type the letters you see</desc>
  <media xmlns='urn:xmpp:media-element'>
   <uri type='audio/x-wav'>https://captcha.example.org/ocr.wav</uri>
   <uri type='image/png'>cid:sha1+abc@bob.xmpp.org</uri>
  </media>
 </field>
 <field var='audio' type='text-single' label='Spoken'>
  <media xmlns='urn:xmpp:media-element'>
   <uri type='audio/x-wav'>https://captcha.example.org/ocr.wav</uri>
  </media>
 </field>
</x>}]

test form-parse-media-takes-the-first-cid {every <uri> is read: the first cid: one is the media's cid and type, an https: one its uri (XEP-0221, XEP-0231)} -body {
    dict get [form_field [::tacky::forms::parse $::media_x] 0] media
} -result {cid sha1+abc@bob.xmpp.org type image/png uri https://captcha.example.org/ocr.wav uri_type audio/x-wav uris {{type audio/x-wav uri https://captcha.example.org/ocr.wav}}}

test form-parse-media-keeps-https-uris {a <media> with only an https: uri is media by uri, for the host to fetch, with no cid} -body {
    set form [::tacky::forms::parse $::media_x]
    list [dict get [form_field $form 1] media] [form_vars $form] \
        [::tacky::forms::mediaMap $form]
} -result {{type audio/x-wav uri https://captcha.example.org/ocr.wav uri_type audio/x-wav uris {{type audio/x-wav uri https://captcha.example.org/ocr.wav}}} {ocr audio} {sha1+abc@bob.xmpp.org ocr}}

test form-parse-media-other-schemes-are-no-media {a <media> whose only uri is neither cid: nor http(s): gives no media and no error} -body {
    set form [::tacky::forms::parse [j x -ns jabber:x:data -type form {
        j field -var ocr -label Captcha {
            j media -ns urn:xmpp:media-element -width 120 { j uri -type image/png -body "javascript:alert(1)" }
        }
    }]]
    dict exists [form_field $form 0] media
} -result 0

test form-parse-desc {desc is the field's <desc> body, "" when absent} -body {
    set form [::tacky::forms::parse $::media_x]
    list [dict get [form_field $form 0] desc] [dict get [form_field $form 1] desc] \
        [dict get [form_field [::tacky::forms::parse $::form_x] 1] desc]
} -result {{Type the letters you see} {} {}}

test form-parse-reported {a result form's <reported> is the columns as {var type label}, type defaulting to text-single} -body {
    dict get [::tacky::forms::parse $::result_x] reported
} -result {{var jid type jid-single label {Jabber ID}} {var fn type text-single label {Full Name}}}

test form-parse-items {each <item> is a row of {var value} with value a list} -body {
    set form [::tacky::forms::parse $::result_x]
    list [dict get $form type] [llength [dict get $form fields]] [dict get $form items]
} -result {result 0 {{{var jid value alice@example.org} {var fn value Alice}} {{var jid value bob@example.org} {var fn value Bob}}}}

test form-parse-no-table-on-a-plain-form {a form without a table has empty reported and items} -body {
    set form [::tacky::forms::parse $::form_x]
    list [dict get $form reported] [dict get $form items]
} -result {{} {}}

test form-serialize-result-writes-the-table {serialize of a result form writes its <reported> columns and <item> rows too, not just fields (XEP-0004 3.4)} -body {
    set node [::tacky::forms::serialize [::tacky::forms::parse $::result_x]]
    set reported [lindex [xsearch $node reported] 0]
    list [xsearch $node -get @type] [llength [xsearch $node field]] \
         [lmap f [xsearch $reported field] {xsearch $f -get {@var @type @label}}] \
         [lmap it [xsearch $node item] {
             lmap f [xsearch $it field] {list [xsearch $f -get @var] [xsearch $f value -get body]}
         }]
} -result {result 0 {{jid jid-single {Jabber ID}} {fn text-single {Full Name}}} {{{jid alice@example.org} {fn Alice}} {{jid bob@example.org} {fn Bob}}}}

# -- what never goes up, and what is checked first (XEP-0004 3.1-3.3) -------

set ::form_loose [::tacky::core::xml::parse {<x xmlns='jabber:x:data' type='form'>
 <instructions>First line</instructions>
 <instructions>Second line</instructions>
 <field type='fixed'><value>Just prose</value></field>
 <field type='text-single' label='Nameless'><value>x</value></field>
 <field var='agree' type='boolean' label='Agree'><required/><value>true</value></field>
 <field var='nick' type='text-single' label='Nick'><required/></field>
</x>}]

test form-parse-keeps-every-instruction {every <instructions> is kept, one per line} -body {
    dict get [::tacky::forms::parse $::form_loose] instructions
} -result "First line\nSecond line"

test form-field-without-var-is-never-sent {a fixed field keeps its _fixed key, a non-fixed one without var has var "", and neither is serialized} -body {
    set form [::tacky::forms::parse $::form_loose]
    set node [::tacky::forms::serialize [::tacky::forms::apply $form {"" smuggled nick me}]]
    list [form_vars $form] [lmap f [xsearch $node field] {xsearch $f -get @var}] \
        [llength [xsearch $node field value -gather body]]
} -result {{_fixed1 {} agree nick} {agree nick} 2}

test form-cancel-carries-no-fields {a cancel is sent as an empty <x type='cancel'/>} -body {
    set form [::tacky::forms::parse $::form_x]
    dict set form type cancel
    set node [::tacky::forms::serialize $form]
    list [xsearch $node -get @type] [llength [dict get $node children]]
} -result {cancel 0}

test form-booleans-are-one-or-zero {a boolean reads as 1 or 0 whatever its spelling, and an answer of true or false goes up as 1 or 0} -body {
    set form [::tacky::forms::parse $::form_loose]
    set a [dict get [form_field $form 2] value]
    set b [dict get [form_field [::tacky::forms::apply $form {agree false}] 2] value]
    set c [dict get [form_field [::tacky::forms::apply $form {agree TRUE}] 2] value]
    list $a $b $c
} -result {1 0 1}

test form-validate-names-what-is-missing {validate names an empty required field and a bad boolean, and is empty for a good form} -body {
    set form [::tacky::forms::parse $::form_loose]
    list [::tacky::forms::validate [::tacky::forms::apply $form {agree maybe}]] \
         [::tacky::forms::validate [::tacky::forms::apply $form {agree 1 nick me}]]
} -result [list "Agree is not a yes or no\nNick is required" {}]

# XEP-0221's size and an https rendering beside the cid (the audit of
# 2026-09-30): kept for the host, never fetched here.
set ::media_sized [::tacky::core::xml::parse {<x xmlns='jabber:x:data' type='form'>
 <field var='ocr' type='text-single' label='Captcha'>
  <media xmlns='urn:xmpp:media-element' width='290' height='80'>
   <uri type='image/jpeg'>https://captcha.example.org/ocr.jpg</uri>
   <uri type='image/png'>cid:sha1+abc@bob.xmpp.org</uri>
  </media>
 </field>
 <field var='web' type='text-single' label='Web only'>
  <media xmlns='urn:xmpp:media-element' width='wide' height='-3'>
   <uri type='image/png'>http://captcha.example.org/plain.png</uri>
   <uri type='image/png'>HTTPS://captcha.example.org/ocr.png</uri>
  </media>
 </field>
</x>}]

test form-parse-media-size-and-https-uri {the <media>'s width and height and its first https rendering reach the field; nonsense sizes and plain http do not} -body {
    set form [::tacky::forms::parse $::media_sized]
    list [dict get [form_field $form 0] media] [dict get [form_field $form 1] media] \
        [::tacky::forms::mediaMap $form]
} -result {{cid sha1+abc@bob.xmpp.org type image/png uri https://captcha.example.org/ocr.jpg uri_type image/jpeg uris {{type image/jpeg uri https://captcha.example.org/ocr.jpg}} width 290 height 80} {type image/png uri HTTPS://captcha.example.org/ocr.png uri_type image/png uris {{type image/png uri HTTPS://captcha.example.org/ocr.png}}} {sha1+abc@bob.xmpp.org ocr}}

test form-parse-media-size-is-an-unsigned-short {a <media> width or height above 65535 (xs:unsignedShort, XEP-0221 §6), zero or not plain digits is not taken; 65535 is (interop #29 B7-5)} -body {
    set out {}
    foreach {w h} {65536 65535 0 100 0x10 +5 99999 1} {
        set x [::tacky::core::xml::parse "<x xmlns='jabber:x:data' type='form'><field var='ocr'><media xmlns='urn:xmpp:media-element' width='$w' height='$h'><uri type='image/png'>cid:a@bob.xmpp.org</uri></media></field></x>"]
        set m [dict get [form_field [::tacky::forms::parse $x] 0] media]
        lappend out [expr {[dict exists $m width] ? [dict get $m width] : "-"}] \
            [expr {[dict exists $m height] ? [dict get $m height] : "-"}]
    }
    set out
} -result {- 65535 - 100 - - - 1}

# -- offer: the form as an entity offers it (XEP-0050's use) ----------------

set ::offer_x [::tacky::core::xml::parse {<x xmlns='jabber:x:data' type='form'>
 <title>Room config</title>
 <instructions>Line one</instructions>
 <instructions>Line two</instructions>
 <field type='fixed'><value>Read only banner</value></field>
 <field var='access' type='list-single' label='Access'>
  <required/>
  <value>members</value>
  <option label='Members only'><value>members</value></option>
  <option label='Open'><value>open</value></option>
 </field>
 <field var='topic' type='text-single' label='Topic'>
  <desc>Shown at the top of the room</desc>
  <value>Welcome</value>
 </field>
</x>}]

test form-offer-writes-title-instructions-fixed-options-required-desc {offer writes the title, one <instructions> per line, every field including a fixed one (its synthetic var never on the wire), a label only when it differs from the var, <required/>, <desc> and one <option label=L><value>V</value></option> per option} -body {
    set form [::tacky::forms::parse $::offer_x]
    set node [::tacky::forms::offer $form]
    set fields [xsearch $node field]
    set fixed [lindex $fields 0]
    set access [lindex $fields 1]
    set topic [lindex $fields 2]
    list [xsearch $node -get @type] \
         [xsearch $node title -get body] \
         [xsearch $node instructions -gather body] \
         [xsearch $fixed -get {@type @var}] [xsearch $fixed value -get body] \
         [xsearch $access -get {@type @var @label}] [llength [xsearch $access required]] \
         [lmap o [xsearch $access option] {list [xsearch $o -get @label] [xsearch $o value -get body]}] \
         [xsearch $topic -get {@type @var @label}] [xsearch $topic desc -get body] [llength [xsearch $topic required]]
} -result [list form {Room config} [list {Line one} {Line two}] \
    [list fixed {}] {Read only banner} \
    [list list-single access Access] 1 \
    [list [list {Members only} members] [list Open open]] \
    [list text-single topic Topic] {Shown at the top of the room} 0]

test form-offer-type-defaults-to-form-and-keeps-result {offer keeps the type as given, "form" when absent} -body {
    list [xsearch [::tacky::forms::offer [dict create type {} fields {}]] -get @type] \
         [xsearch [::tacky::forms::offer [::tacky::forms::parse $::result_x]] -get @type]
} -result {form result}

test form-offer-takes-a-form-built-by-hand {offer takes a form built by hand, with no type and fields that name only a var (or a var and a type): such a field is a text-single with no label, desc or <required/>, and only a fixed field's synthetic _fixedN var is withheld} -body {
    set node [::tacky::forms::offer [dict create fields [list \
        [dict create var name] \
        [dict create var _fixed9 type text-single value {x}] \
        [dict create var mode type list-single options [list [dict create value a]]]]]]
    set fields [xsearch $node field]
    list [xsearch $node -get @type] \
         [dict get [lindex $fields 0] attrs] [llength [dict get [lindex $fields 0] children]] \
         [xsearch [lindex $fields 1] -get @var] \
         [dict get [lindex [xsearch [lindex $fields 2] option] 0] attrs]
} -result {form {type text-single var name} 0 _fixed9 {}}

test form-offer-keeps-a-fixed-field-built-without-var {offer writes a fixed field built by hand with no var (XEP-0004 3.2 lets it have none) with its text and no var attribute, and still leaves out any other field without one} -body {
    set node [::tacky::forms::offer [dict create fields [list \
        [dict create type fixed value {{Read this}}] \
        [dict create var "" type text-single] \
        [dict create var name]]]]
    set fields [xsearch $node field]
    list [llength $fields] [dict get [lindex $fields 0] attrs] [xsearch [lindex $fields 0] value -get body] \
        [xsearch [lindex $fields 1] -get @var]
} -result {2 {type fixed} {Read this} name}

test form-offer-takes-a-table-built-by-hand {offer takes a result form built by hand with only reported and items: a column without a type is text-single, one without a label (or an empty one) has no label attribute, and a row's field without a value has no <value/>} -body {
    set node [::tacky::forms::offer [dict create type result \
        reported [list [dict create var name] [dict create var age type text-single label ""] \
            [dict create var mail label Mail]] \
        items [list [list [dict create var name value {alice}] [dict create var age]]]]]
    set cols [xsearch $node reported field]
    set row [xsearch $node item field]
    list [lmap c $cols {dict get $c attrs}] [llength [xsearch $node field]] \
        [lmap f $row {list [xsearch $f -get @var] [xsearch $f value -gather body]}]
} -result {{{var name type text-single} {var age type text-single} {var mail type text-single label Mail}} 0 {{name alice} {age {}}}}

# -- offer: XEP-0221 media ------------------------------------------------------

proc media_node {x} { xsearch $x field media -get node }

test form-offer-writes-a-cid-media-after-desc-and-required {a field's media {cid type width height} is written as <media xmlns='urn:xmpp:media-element' width height> holding one <uri type>cid:..</uri>, after <desc> and <required/> and before the values} -body {
    set x [::tacky::forms::offer {type form fields {
        {var qr type fixed label "Scan" desc "the code" required 1 value {code}
         media {cid sha1+abc@bob.xmpp.org type image/png width 264 height 264}}
    }}]
    set m [media_node $x]
    list [dict get $m ns] [dict get $m attrs] \
        [lmap u [xsearch $m uri] {list [dict get $u attrs type] [dict get $u body]}] \
        [lmap c [dict get [xsearch $x field -get node] children] {dict get $c tag}]
} -result {urn:xmpp:media-element {width 264 height 264} {{image/png cid:sha1+abc@bob.xmpp.org}} {desc required media value}}

test form-offer-writes-every-uri-of-a-media-cid-first {media with a cid and https uris is written cid first, then every uris entry in order; width and height only when given} -body {
    set x [::tacky::forms::offer {fields {
        {var ocr media {cid c1@bob.xmpp.org type image/png
            uris {{type image/png uri https://a.example/1.png} {type image/jpeg uri https://a.example/1.jpg}}}}
    }}]
    set m [media_node $x]
    list [dict get $m attrs] [lmap u [xsearch $m uri] {list [dict get $u attrs type] [dict get $u body]}]
} -result {{} {{image/png cid:c1@bob.xmpp.org} {image/png https://a.example/1.png} {image/jpeg https://a.example/1.jpg}}}

test form-offer-writes-a-single-uri-media {media with only uri and uri_type (no uris list) is one <uri>} -body {
    set x [::tacky::forms::offer {fields {{var pic media {uri https://a.example/p.png uri_type image/png}}}}]
    lmap u [xsearch [media_node $x] uri] {list [dict get $u attrs type] [dict get $u body]}
} -result {{image/png https://a.example/p.png}}

test form-offer-media-roundtrips-through-parse {parse[offer[form]] keeps a field's media: cid, type, uris, width and height} -body {
    set f [::tacky::forms::parse $::media_x]
    set back [::tacky::forms::parse [::tacky::forms::offer $f]]
    expr {[lmap fl [dict get $back fields] {expr {[dict exists $fl media] ? [dict get $fl media] : ""}}]
        eq [lmap fl [dict get $f fields] {expr {[dict exists $fl media] ? [dict get $fl media] : ""}}]}
} -result 1

test form-offer-refuses-media-it-cannot-write {a media dict that names no rendering, or one without a type, or a width or height outside xs:unsignedShort's 1..65535 (XEP-0221 §6), is an error naming the field, not a <media/> no client can use} -body {
    list \
        [catch {::tacky::forms::offer {fields {{var a media {width 10}}}}} e1] $e1 \
        [catch {::tacky::forms::offer {fields {{var b media {cid x@bob.xmpp.org}}}}} e2] $e2 \
        [catch {::tacky::forms::offer {fields {{var c media {cid x@bob.xmpp.org type image/png width -1}}}}} e3] $e3 \
        [catch {::tacky::forms::offer {fields {{var d media {cid x@bob.xmpp.org type image/png height 65536}}}}} e4] $e4
} -result {1 {offer: field "a": its media names no cid, uri or uris} 1 {offer: field "b": media "cid:x@bob.xmpp.org" has no type} 1 {offer: field "c": media width must be an integer from 1 to 65535} 1 {offer: field "d": media height must be an integer from 1 to 65535}}

test form-offer-roundtrips-through-parse {parse[offer[form]] keeps the title, every instructions line, and each field's var, type, label, required, desc, value and options} -body {
    set back [::tacky::forms::parse [::tacky::forms::offer [::tacky::forms::parse $::offer_x]]]
    list [dict get $back title] [dict get $back instructions] [dict get $back fields]
} -result [list [dict get [::tacky::forms::parse $::offer_x] title] \
                 [dict get [::tacky::forms::parse $::offer_x] instructions] \
                 [dict get [::tacky::forms::parse $::offer_x] fields]]
