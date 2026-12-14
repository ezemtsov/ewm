//! Key binding matching over every pair of modifier sets.

use ewm_core::{InterceptDispatch, InterceptedKey, Modifier, Modifiers, Trigger};
use smithay::input::keyboard::keysyms;

const NON_UPPERCASE: [u32; 5] = [
    keysyms::KEY_a,
    keysyms::KEY_x,
    keysyms::KEY_1,
    keysyms::KEY_7,
    keysyms::KEY_semicolon,
];

const SHIFT: usize = Modifier::Shift as usize;

const SHIFTED_PAIRS: [(u32, u32); 2] = [
    (keysyms::KEY_semicolon, keysyms::KEY_colon),
    (keysyms::KEY_7, keysyms::KEY_ampersand),
];

fn modifier_sets() -> impl Iterator<Item = Modifiers> {
    (0u8..64).map(|bits| Modifiers(std::array::from_fn(|i| bits >> i & 1 != 0)))
}

/// Every (required, actual) pair of modifier sets.
fn pairs() -> impl Iterator<Item = (Modifiers, Modifiers)> {
    modifier_sets().flat_map(|required| modifier_sets().map(move |actual| (required, actual)))
}

fn intercepted(keysym: u32, mods: Modifiers) -> InterceptedKey {
    InterceptedKey {
        trigger: Trigger::Keysym(keysym),
        key: format!("key-{keysym}"),
        mods,
        allow_fullscreen: false,
        dispatch: InterceptDispatch::Keyboard,
        repeat: false,
        surface: None,
    }
}

fn match_ignoring_shift(left: Modifiers, mut right: Modifiers) -> bool {
    right.0[SHIFT] = left.0[SHIFT];
    left == right
}

#[test]
fn raw_non_uppercase_keysym_requires_exact_modifiers() {
    for keysym in NON_UPPERCASE {
        for (required, actual) in pairs() {
            assert_eq!(
                intercepted(keysym, required).matches(keysym, keysym, &actual),
                required == actual,
                "{keysym:#x} {required:?} {actual:?}"
            );
        }
    }
}

#[test]
fn uppercase_letter_matches_lowercase_binding_and_ignores_shift() {
    for letter in 0..26 {
        let raw = keysyms::KEY_A + letter;
        for (required, actual) in pairs() {
            assert_eq!(
                intercepted(keysyms::KEY_a + letter, required).matches(raw, raw, &actual),
                match_ignoring_shift(required, actual),
                "{raw:#x} {required:?} {actual:?}"
            );
        }
    }
}

#[test]
fn mismatched_raw_keysym_rejects_without_modified_match() {
    for target in 0..26 {
        for offset in 1..26 {
            let raw = keysyms::KEY_a + (target + offset) % 26;
            for (required, actual) in pairs() {
                assert!(
                    !intercepted(keysyms::KEY_a + target, required).matches(raw, raw, &actual),
                    "{target} {offset} {required:?} {actual:?}"
                );
            }
        }
    }
}

#[test]
fn shifted_modified_keysym_fallback_ignores_shift_only() {
    for (raw, modified) in SHIFTED_PAIRS {
        for (required, actual) in pairs() {
            assert_eq!(
                intercepted(modified, required).matches(raw, modified, &actual),
                match_ignoring_shift(required, actual),
                "{raw:#x} {required:?} {actual:?}"
            );
        }
    }
}

#[test]
fn raw_match_still_requires_shift_when_modified_differs() {
    for (raw, modified) in SHIFTED_PAIRS {
        for required in modifier_sets() {
            let mut actual = required;
            actual.0[SHIFT] = !required.0[SHIFT];
            assert!(
                !intercepted(raw, required).matches(raw, modified, &actual),
                "{raw:#x} {required:?}"
            );
        }
    }
}
