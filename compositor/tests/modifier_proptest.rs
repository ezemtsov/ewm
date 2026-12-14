//! The Emacs modifiers of a keyboard, against the rules of the X backend of Emacs
//! applied to the keys a generated keymap gives each modifier.

use ewm_core::testing::proptest_cases;
use ewm_core::{Modifier, Modifiers};
use proptest::prelude::*;
use smithay::input::keyboard::xkb;

const SHIFT: xkb::ModMask = 1;
const LOCK: xkb::ModMask = 1 << 1;
const CONTROL: xkb::ModMask = 1 << 2;
const MOD1: xkb::ModMask = 1 << 3;
const MOD4: xkb::ModMask = 1 << 6;
/// The modifier of its own a Hyper key on no real modifier gets, as stock keymaps give it.
const OWN: xkb::ModMask = 0x4000;

const VIRTUAL: [&str; 4] = ["Alt", "Meta", "Super", "Hyper"];

/// The real modifiers, as a mask, whose keys carry each of `VIRTUAL`.
#[derive(Debug, Clone, Copy)]
struct Carriers {
    real: [xkb::ModMask; 4],
    /// A Hyper key on no real modifier.
    own_hyper: bool,
    /// Whether a modifier no key carries is declared at all.
    declare_unused: bool,
}

fn arb_carriers() -> impl Strategy<Value = Carriers> {
    let real = prop::array::uniform4((0u32..32).prop_map(|mods| mods << 3));
    (real, any::<bool>(), any::<bool>()).prop_map(|(real, own_hyper, declare_unused)| Carriers {
        real,
        own_hyper: own_hyper && real[3] == 0,
        declare_unused,
    })
}

impl Carriers {
    fn keymap(&self) -> xkb::Keymap {
        let used = |v: usize| self.real[v] != 0 || (v == 3 && self.own_hyper);
        let (mut codes, mut symbols, mut interprets) =
            (String::new(), String::new(), String::new());
        let mut declared = Vec::new();
        let mut map = [const { Vec::new() }; 5];
        for (v, name) in VIRTUAL.iter().enumerate() {
            if !used(v) && !self.declare_unused {
                continue;
            }
            declared.push(match (v, self.own_hyper) {
                (3, true) => format!("{name} = {OWN:#x}"),
                _ => name.to_string(),
            });
            interprets += &format!(
                "interpret {name}_L {{ virtualModifier = {name}; action = SetMods(modifiers = modMapMods); }};\n"
            );
            // One key on no real modifier, and one for each real modifier that carries it.
            let mut key = |n: usize| {
                let key = format!("<K{v}{n}>");
                codes += &format!("{key} = {};\n", 100 + v * 8 + n);
                symbols += &format!("key {key} {{ [ {name}_L ] }};\n");
                key
            };
            if used(v) {
                key(5);
            }
            for (real, keys) in map.iter_mut().enumerate() {
                if self.real[v] & (MOD1 << real) != 0 {
                    keys.push(key(real));
                }
            }
        }
        for (real, keys) in map.iter().enumerate().filter(|(_, keys)| !keys.is_empty()) {
            symbols += &format!("modifier_map Mod{} {{ {} }};\n", real + 1, keys.join(", "));
        }
        let declared = match declared.is_empty() {
            true => String::new(),
            false => format!("virtual_modifiers {};", declared.join(", ")),
        };
        let text = format!(
            r#"xkb_keymap {{
                xkb_keycodes {{ <AC01> = 38; {codes} }};
                xkb_types {{ {declared} type "ONE_LEVEL" {{ modifiers = none; map[None] = 1; }}; }};
                xkb_compat {{ {declared} {interprets} }};
                xkb_symbols {{ key <AC01> {{ [ a ] }}; {symbols} }};
            }};"#
        );
        let context = xkb::Context::new(xkb::CONTEXT_NO_FLAGS);
        let (format, flags) = (xkb::KEYMAP_FORMAT_TEXT_V1, xkb::KEYMAP_COMPILE_NO_FLAGS);
        xkb::Keymap::new_from_string(&context, text, format, flags).expect("a keymap")
    }

    /// The modifiers that mean each `Modifier`, in its order, as Emacs reads the keys.
    fn masks(&self) -> [xkb::ModMask; 6] {
        let [alt, meta, super_, hyper] = self.real;
        let hyper = if self.own_hyper { OWN } else { hyper };
        // Without Meta keys the Alt keys are meta, and Mod1 and Mod4 stand in for no keys.
        let meta = [meta, alt, MOD1]
            .into_iter()
            .find(|&mask| mask != 0)
            .unwrap();
        let super_ = if super_ != 0 { super_ } else { MOD4 };
        // A modifier both alt and meta is meta, both hyper and super is super.
        [CONTROL, meta, SHIFT, super_, hyper & !super_, alt & !meta]
    }
}

fn state(keymap: &xkb::Keymap, depressed: u32, latched: u32, locked: u32) -> xkb::State {
    let mut state = xkb::State::new(keymap);
    state.update_mask(depressed, latched, locked, 0, 0, 0);
    state
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(proptest_cases(256)))]

    /// A modifier is held when any modifier that means it is, held down, latched or locked,
    /// and Lock means none.
    #[test]
    fn emacs_reads_the_modifiers_of_the_keys(
        carriers in arb_carriers(),
        held in (0u32..256, any::<bool>()).prop_map(|(real, own)| real | if own { OWN } else { 0 }),
        component in 0usize..3,
    ) {
        let keymap = carriers.keymap();
        let mut parts = [0; 3];
        parts[component] = held;
        let read = Modifiers::from_xkb(&state(&keymap, parts[0], parts[1], parts[2]));
        prop_assert_eq!(read, Modifiers(carriers.masks().map(|mask| held & mask != 0)));
    }

    /// A chord presses the lowest modifier that means each of its own in place of the Emacs
    /// modifiers held or latched, the others staying, or nothing when no key carries one.
    #[test]
    fn a_chord_presses_its_modifiers_for_the_held_ones(
        carriers in arb_carriers(),
        chord in any::<[bool; 6]>(),
        depressed in 0u32..256,
        latched in 0u32..256,
    ) {
        let masks = carriers.masks();
        let all = masks.iter().fold(0, |all, mask| all | mask);
        let wanted = masks.iter().zip(chord).filter(|(_, wanted)| *wanted);
        let lowest = wanted.map(|(mask, _)| (*mask != 0).then(|| mask & mask.wrapping_neg()));
        let expected = lowest
            .collect::<Option<Vec<_>>>()
            .map(|lowest| lowest.iter().fold((depressed | latched) & !all, |all, bit| all | bit));
        let state = state(&carriers.keymap(), depressed, latched, 0);
        prop_assert_eq!(Modifiers(chord).depressed_in(&state), expected);
        // Lock is no Emacs modifier, and what a chord presses reads as the chord at least.
        if let Some(pressed) = expected {
            prop_assert_eq!(pressed & LOCK, (depressed | latched) & LOCK);
            let read = Modifiers::from_xkb(&self::state(&carriers.keymap(), pressed, 0, 0));
            for name in [Modifier::Control, Modifier::Meta, Modifier::Shift, Modifier::Super] {
                prop_assert!(!chord[name as usize] || read.has(name));
            }
        }
    }
}
