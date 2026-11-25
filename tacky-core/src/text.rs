//! Text preparation a host's names need and its scripting language may
//! lack: Unicode normalisation (NFC, NFKC) and the PRECIS derived property
//! of RFC 8264 (section 8, with RFC 5892's exceptions and contextual
//! rules), over ICU4X's compiled tables. A host compares addresses by these
//! (RFC 7622's localpart is PRECIS IdentifierClass, its resourcepart
//! FreeformClass); this module says nothing of addresses itself.
//!
//! Not done here: PRECIS's width, case and additional mappings (a host maps
//! what it already maps before asking) and RFC 5893's directionality rule.

use icu_normalizer::ComposingNormalizerBorrowed;
use icu_properties::props::{
    CanonicalCombiningClass, DefaultIgnorableCodePoint, GeneralCategory, HangulSyllableType, NoncharacterCodePoint,
    Script,
};
use icu_properties::{CodePointMapData, CodePointSetData};

/// A Unicode normalisation form.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Form {
    /// Canonical composition: what PRECIS profiles normalise to.
    Nfc,
    /// Compatibility composition: what stringprep (nodeprep, resourceprep)
    /// normalised to, and what PRECIS's HasCompat category is defined by.
    Nfkc,
}

/// `s` in normalisation form `form`.
pub fn normalize(form: Form, s: &str) -> String {
    match form {
        Form::Nfc => ComposingNormalizerBorrowed::new_nfc().normalize(s).into_owned(),
        Form::Nfkc => ComposingNormalizerBorrowed::new_nfkc().normalize(s).into_owned(),
    }
}

/// A PRECIS string class (RFC 8264 section 4).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Class {
    /// IdentifierClass: letters and digits, and printable ASCII.
    Identifier,
    /// FreeformClass: also spaces, symbols, punctuation and compatibility
    /// forms.
    Freeform,
}

/// Why a code point is refused, or [`None`] when every code point of `s`
/// is valid in `class` (PVALID, or CONTEXTJ/CONTEXTO with its rule
/// satisfied). The reason names the first refused code point as U+XXXX
/// and its category.
pub fn precis_check(class: Class, s: &str) -> Option<String> {
    let cps: Vec<char> = s.chars().collect();
    for (i, &c) in cps.iter().enumerate() {
        let verdict = match property(c) {
            Prop::Pvalid => None,
            Prop::FreePval(why) => (class == Class::Identifier).then_some(why),
            Prop::Disallowed(why) => Some(why),
            Prop::ContextJ => (!context_j(&cps, i)).then_some("a joiner outside its context (RFC 5892 A.1, A.2)"),
            Prop::ContextO => (!context_o(&cps, i)).then_some("a character outside its context (RFC 5892 appendix A)"),
        };
        if let Some(why) = verdict {
            return Some(format!("U+{:04X} is {why}", c as u32));
        }
    }
    None
}

#[derive(Debug, PartialEq, Eq)]
enum Prop {
    Pvalid,
    /// PVALID in FreeformClass, DISALLOWED in IdentifierClass.
    FreePval(&'static str),
    Disallowed(&'static str),
    ContextJ,
    ContextO,
}

/// RFC 8264 section 8's derivation, in its order.
fn property(c: char) -> Prop {
    let cp = c as u32;
    // Exceptions (RFC 5892 2.6).
    match cp {
        0x00DF | 0x03C2 | 0x06FD | 0x06FE | 0x0F0B | 0x3007 => return Prop::Pvalid,
        0x00B7 | 0x0375 | 0x05F3 | 0x05F4 | 0x30FB | 0x0660..=0x0669 | 0x06F0..=0x06F9 => return Prop::ContextO,
        0x0640 | 0x07FA | 0x302E | 0x302F | 0x3031..=0x3035 | 0x303B => {
            return Prop::Disallowed("disallowed by RFC 5892's exceptions");
        }
        _ => {}
    }
    // BackwardCompatible (RFC 5892 2.7) is empty.
    let gc = CodePointMapData::<GeneralCategory>::new().get(c);
    if gc == GeneralCategory::Unassigned {
        return Prop::Disallowed("unassigned");
    }
    if (0x21..=0x7E).contains(&cp) {
        return Prop::Pvalid;
    }
    if cp == 0x200C || cp == 0x200D {
        return Prop::ContextJ;
    }
    if matches!(
        CodePointMapData::<HangulSyllableType>::new().get(c),
        HangulSyllableType::LeadingJamo | HangulSyllableType::VowelJamo | HangulSyllableType::TrailingJamo
    ) {
        return Prop::Disallowed("an unjoined Hangul jamo");
    }
    if CodePointSetData::new::<DefaultIgnorableCodePoint>().contains(c)
        || CodePointSetData::new::<NoncharacterCodePoint>().contains(c)
    {
        return Prop::Disallowed("a default-ignorable code point or a noncharacter");
    }
    if gc == GeneralCategory::Control {
        return Prop::Disallowed("a control character");
    }
    let mut buf = [0u8; 4];
    let one = c.encode_utf8(&mut buf);
    if ComposingNormalizerBorrowed::new_nfkc().normalize(one) != *one {
        return Prop::FreePval("a compatibility form (its NFKC differs)");
    }
    use GeneralCategory as G;
    match gc {
        G::LowercaseLetter
        | G::UppercaseLetter
        | G::OtherLetter
        | G::DecimalNumber
        | G::ModifierLetter
        | G::NonspacingMark
        | G::SpacingMark => Prop::Pvalid,
        G::TitlecaseLetter | G::LetterNumber | G::OtherNumber | G::EnclosingMark => {
            Prop::FreePval("a letter or digit IdentifierClass leaves out")
        }
        G::SpaceSeparator => Prop::FreePval("a space"),
        G::MathSymbol | G::CurrencySymbol | G::ModifierSymbol | G::OtherSymbol => Prop::FreePval("a symbol"),
        G::ConnectorPunctuation
        | G::DashPunctuation
        | G::ClosePunctuation
        | G::FinalPunctuation
        | G::InitialPunctuation
        | G::OtherPunctuation
        | G::OpenPunctuation => Prop::FreePval("punctuation"),
        _ => Prop::Disallowed("of a category neither class allows"),
    }
}

fn script(c: char) -> Script {
    CodePointMapData::<Script>::new().get(c)
}

fn virama(c: char) -> bool {
    CodePointMapData::<CanonicalCombiningClass>::new().get(c) == CanonicalCombiningClass::Virama
}

/// RFC 5892 A.1 and A.2. ZWNJ's second branch (a joining-type context)
/// is not read: a ZWNJ is valid after a virama only.
fn context_j(cps: &[char], i: usize) -> bool {
    i > 0 && virama(cps[i - 1])
}

/// RFC 5892 A.3-A.9.
fn context_o(cps: &[char], i: usize) -> bool {
    let c = cps[i] as u32;
    match c {
        // MIDDLE DOT: between two l's.
        0x00B7 => i > 0 && i + 1 < cps.len() && cps[i - 1] == 'l' && cps[i + 1] == 'l',
        // GREEK LOWER NUMERAL SIGN: followed by Greek.
        0x0375 => cps.get(i + 1).is_some_and(|&n| script(n) == Script::Greek),
        // HEBREW GERESH, GERSHAYIM: after Hebrew.
        0x05F3 | 0x05F4 => i > 0 && script(cps[i - 1]) == Script::Hebrew,
        // KATAKANA MIDDLE DOT: some Hiragana, Katakana or Han in the string.
        0x30FB => cps
            .iter()
            .any(|&n| n != '\u{30FB}' && matches!(script(n), Script::Hiragana | Script::Katakana | Script::Han)),
        // ARABIC-INDIC DIGITS: none of the extended ones beside, and back.
        0x0660..=0x0669 => !cps.iter().any(|&n| ('\u{06F0}'..='\u{06F9}').contains(&n)),
        0x06F0..=0x06F9 => !cps.iter().any(|&n| ('\u{0660}'..='\u{0669}').contains(&n)),
        _ => false,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nfc_composes_and_nfkc_also_folds_compatibility_forms() {
        assert_eq!(normalize(Form::Nfc, "e\u{301}"), "\u{e9}");
        assert_eq!(normalize(Form::Nfc, "\u{fb01}"), "\u{fb01}");
        assert_eq!(normalize(Form::Nfkc, "\u{fb01}"), "fi");
        assert_eq!(normalize(Form::Nfc, "juliet"), "juliet");
    }

    #[test]
    fn letters_digits_and_ascii_are_valid_in_both_classes() {
        for s in ["juliet", "\u{df}tra\u{df}e", "\u{43c}\u{438}\u{440}", "\u{6728}", "a.b-c_d+e!"] {
            assert_eq!(precis_check(Class::Identifier, s), None, "{s}");
            assert_eq!(precis_check(Class::Freeform, s), None, "{s}");
        }
    }

    #[test]
    fn symbols_spaces_and_compatibility_forms_are_freeform_only() {
        for s in ["\u{2603}", "a b", "\u{fb01}", "\u{2163}", "\u{bf}"] {
            assert!(precis_check(Class::Identifier, s).is_some(), "{s}");
            assert_eq!(precis_check(Class::Freeform, s), None, "{s}");
        }
        assert_eq!(precis_check(Class::Identifier, "x\u{2603}").unwrap(), "U+2603 is a symbol");
    }

    #[test]
    fn controls_ignorables_unassigned_and_old_jamo_are_refused_in_both() {
        for s in ["\u{7}", "a\u{ad}b", "\u{fdd0}", "\u{e0001}", "\u{378}", "\u{1100}", "\u{640}"] {
            assert!(precis_check(Class::Identifier, s).is_some(), "{s:?}");
            assert!(precis_check(Class::Freeform, s).is_some(), "{s:?}");
        }
    }

    #[test]
    fn the_contextual_rules_hold_their_context() {
        assert_eq!(precis_check(Class::Identifier, "l\u{b7}l"), None);
        assert!(precis_check(Class::Identifier, "a\u{b7}b").is_some());
        assert!(precis_check(Class::Identifier, "\u{b7}").is_some());
        assert_eq!(precis_check(Class::Identifier, "\u{375}\u{3b1}"), None);
        assert!(precis_check(Class::Identifier, "\u{375}a").is_some());
        assert_eq!(precis_check(Class::Identifier, "\u{5d0}\u{5f3}"), None);
        assert!(precis_check(Class::Identifier, "a\u{5f3}").is_some());
        assert_eq!(precis_check(Class::Identifier, "\u{30a2}\u{30fb}"), None);
        assert!(precis_check(Class::Identifier, "a\u{30fb}").is_some());
        assert_eq!(precis_check(Class::Identifier, "\u{661}\u{662}"), None);
        assert!(precis_check(Class::Identifier, "\u{661}\u{6f2}").is_some());
        // A joiner after a virama (Devanagari) and without one.
        assert_eq!(precis_check(Class::Identifier, "\u{915}\u{94d}\u{200d}"), None);
        assert!(precis_check(Class::Freeform, "a\u{200d}b").is_some());
        assert!(precis_check(Class::Freeform, "\u{200c}").is_some());
    }

    // Contacts with special characters (2026-11-25): what the parts of the
    // addresses and names a roster may hold get from the two classes.

    #[test]
    fn xep0106_escaped_localparts_are_printable_ascii_valid_in_both_classes() {
        for s in [
            "john\\20doe",
            "a\\22b",
            "at\\26t",
            "o\\27brien",
            "a\\2fb",
            "c\\3apath",
            "\\3ctag\\3e",
            "bob\\40example.org",
            "back\\5cslash",
        ] {
            assert_eq!(precis_check(Class::Identifier, s), None, "{s}");
            assert_eq!(precis_check(Class::Freeform, s), None, "{s}");
        }
    }

    #[test]
    fn cyrillic_cjk_and_rtl_letters_are_valid_and_emoji_is_freeform_only() {
        let names = ["\u{438}\u{432}\u{430}\u{43d}", "\u{674e}\u{5c0f}\u{9f8d}", "\u{632}\u{64a}\u{62f}", "\u{5e9}\u{5dc}\u{5d5}\u{5dd}"];
        for s in names {
            assert_eq!(precis_check(Class::Identifier, s), None, "{s}");
            assert_eq!(precis_check(Class::Freeform, s), None, "{s}");
        }
        assert_eq!(precis_check(Class::Identifier, "\u{1f600}smile").unwrap(), "U+1F600 is a symbol");
        assert_eq!(precis_check(Class::Freeform, "\u{1f600}smile"), None);
    }

    #[test]
    fn a_space_at_either_end_is_freeform_only() {
        // The report's 'username@jabber.fr ' has its space in the domain,
        // which a host refuses before asking; in a localpart or a resource
        // a space is IdentifierClass's to refuse and FreeformClass's to take.
        for s in ["username ", " username", "user name"] {
            assert_eq!(precis_check(Class::Identifier, s).unwrap(), "U+0020 is a space", "{s:?}");
            assert_eq!(precis_check(Class::Freeform, s), None, "{s:?}");
        }
    }

    #[test]
    fn zero_width_bidi_controls_and_line_breaks_are_refused_in_both() {
        // ZWSP, LRM, RLO, PDF, word joiner, BOM; then NUL, tab, LF, CR, DEL.
        for s in [
            "a\u{200b}b",
            "a\u{200e}b",
            "\u{202e}evil",
            "evil\u{202c}",
            "a\u{2060}b",
            "\u{feff}a",
            "a\u{0}b",
            "a\tb",
            "two\nlines",
            "a\rb",
            "a\u{7f}",
        ] {
            assert!(precis_check(Class::Identifier, s).is_some(), "{s:?}");
            assert!(precis_check(Class::Freeform, s).is_some(), "{s:?}");
        }
        assert_eq!(
            precis_check(Class::Freeform, "\u{202e}evil").unwrap(),
            "U+202E is a default-ignorable code point or a noncharacter"
        );
        assert_eq!(precis_check(Class::Freeform, "two\nlines").unwrap(), "U+000A is a control character");
    }

    #[test]
    fn decomposed_names_compose_and_fullwidth_forms_fold_only_under_nfkc() {
        // A Cyrillic short i written as i + breve, an a-umlaut written as a
        // + diaeresis: one code point each after NFC.
        assert_eq!(normalize(Form::Nfc, "\u{438}\u{306}"), "\u{439}");
        assert_eq!(normalize(Form::Nfc, "A\u{308}nne"), "\u{c4}nne");
        assert_eq!(normalize(Form::Nfc, "\u{ff21}nne"), "\u{ff21}nne");
        assert_eq!(normalize(Form::Nfkc, "\u{ff21}nne"), "Anne");
        // Already composed text, emoji and markup are left alone.
        for s in ["\u{674e}\u{5c0f}\u{9f8d}", "\u{1f600}", "<b>&amp;</b>"] {
            assert_eq!(normalize(Form::Nfc, s), s);
        }
    }
}
