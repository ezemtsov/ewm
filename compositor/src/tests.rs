use proptest::prelude::*;
use wayland_client::Proxy;

use super::*;
use crate::idle::SEPIA_FADE_DURATION;
use crate::layout::strip;
use crate::testing::{
    HEAD_A, HEAD_B, PROP_HEADS, add_prop_outputs, frame_with_entry, frame_with_width, nz,
    order_from_keys, placement, proptest_cases, set_sorted_output_order,
};
use crate::{FocusSource, Notify};

#[cfg(feature = "screencast")]
#[test]
fn layout_entry_window_title_uses_workspace_and_entry_name() {
    let named = LayoutEntry::emacs_window(nz(1), "*scratch*".to_string(), 0, 0, 100, 100);
    assert_eq!(
        layout_entry_window_title("eDP-1", "2", &named, "ignored"),
        "eDP-1 | 2 | *scratch*"
    );

    let unnamed = LayoutEntry::emacs_window(nz(2), String::new(), 0, 0, 100, 100);
    assert_eq!(
        layout_entry_window_title("HDMI-A-1", "1", &unnamed, "fallback"),
        "HDMI-A-1 | 1 | fallback"
    );
}

#[test]
fn new_toplevel_is_configured_to_its_output() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.add_output(HEAD_A, 1280, 720);
    fix.add_output(HEAD_B, 1920, 1080);

    let mut client = fix.new_client().unwrap();
    fix.roundtrip(&mut client);
    fix.open_toplevel_unmapped(&mut client, "settings", None);

    assert_eq!(fix.configured(&mut client), vec![(1280, 720)]);
}

#[test]
fn reenabled_output_returns_to_its_slot() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.add_output(HEAD_A, 1280, 720);
    fix.add_output(HEAD_B, 1920, 1080);
    let slots = |fix: &testing::Fixture| {
        let ewm = fix.ewm_ref();
        [HEAD_A, HEAD_B].map(|name| {
            ewm.connected_output(name)
                .and_then(|output| ewm.layout.output_rect(&output))
                .map(|geo| geo.loc.x)
        })
    };
    assert_eq!(slots(&fix), [Some(0), Some(1280)]);

    for (enabled, expected) in [(false, [None, Some(0)]), (true, [Some(0), Some(1280)])] {
        fix.ewm().output_config.insert(
            HEAD_A.to_string(),
            OutputConfig {
                enabled,
                ..Default::default()
            },
        );
        fix.apply_output_config(HEAD_A);
        assert_eq!(slots(&fix), expected);
    }
}

/// GTK 3 keeps the objects of a withdrawn global and writes their events into freed memory.
#[test]
fn re_enabled_output_speaks_only_through_its_new_global() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.add_output(HEAD_A, 1280, 720);
    fix.add_output(HEAD_B, 1920, 1080);
    let mut client = fix.new_client().unwrap();
    fix.roundtrip(&mut client);
    let output_id = |client: &testing::TestClient| client.state.outputs[HEAD_B].id().protocol_id();
    let configure = |fix: &mut testing::Fixture, name: &str, config: OutputConfig| {
        fix.ewm().output_config.insert(name.to_string(), config);
        fix.apply_output_config(name);
    };
    let old = output_id(&client);

    configure(
        &mut fix,
        HEAD_B,
        OutputConfig {
            enabled: false,
            ..Default::default()
        },
    );
    fix.roundtrip(&mut client);
    client.state.output_events.clear();

    configure(&mut fix, HEAD_B, OutputConfig::default());
    fix.roundtrip(&mut client);
    // A narrower HEAD_A moves HEAD_B, which is announced again.
    configure(
        &mut fix,
        HEAD_A,
        OutputConfig {
            scale: Some(2.0),
            ..Default::default()
        },
    );
    fix.roundtrip(&mut client);

    let new = output_id(&client);
    let events = &client.state.output_events;
    assert!(events.iter().all(|(id, _)| *id != old), "{events:?}");
    for event in ["geometry", "mode", "done"] {
        assert!(events.contains(&(new, event)), "{event}");
    }
}

#[test]
fn new_toplevel_skips_focused_floating_frame_for_tiled_host() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.add_output(HEAD_A, 1600, 900);

    fix.tile(HEAD_A, vec![frame_with_width(100, 800.0)]);

    let floating_entry_id = nz(3001);
    let floating_entry_surface_id = 9000;
    fix.float(
        HEAD_A,
        vec![frame_with_entry(
            200,
            floating_entry_id,
            floating_entry_surface_id,
        )],
    );
    fix.ewm()
        .set_focus_entry(floating_entry_id, FocusSource::Test, Notify::None);

    assert_eq!(fix.ewm_ref().focused_frame_id(), Some(200));
    assert_eq!(fix.ewm_ref().focused_entry_id(), Some(floating_entry_id));
    assert_eq!(
        fix.ewm_ref().focused_surface_id(),
        Some(floating_entry_surface_id)
    );

    fix.enable_event_capture();
    let mut client = fix.new_client().unwrap();
    fix.roundtrip(&mut client);
    let toplevel = fix.open_toplevel(&mut client, "app", Size::from((240, 160)));
    let app_surface_id = fix.find_surface_id(&client, &toplevel.surface).unwrap();
    let placement = fix
        .drain_events()
        .into_iter()
        .find_map(|event| match event {
            Event::Mapped {
                id,
                frame_surface_id,
                ..
            } if id == app_surface_id => frame_surface_id,
            _ => None,
        });

    // Frame 200 is floating and focused, but a new surface must land on the
    // tiled frame (100), not clobber the floating overlay.
    assert_eq!(placement, Some(100));
}

fn output_names(outputs: &[OutputInfo]) -> Vec<String> {
    outputs.iter().map(|output| output.name.clone()).collect()
}

#[test]
fn output_reports_track_backend_lifecycle() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.add_output(HEAD_A, 1600, 900);
    fix.add_output(HEAD_B, 1280, 720);

    assert_eq!(
        output_names(&fix.output_info_list()),
        vec![HEAD_A.to_string(), HEAD_B.to_string()]
    );

    fix.ewm().output_config.insert(
        HEAD_A.to_string(),
        OutputConfig {
            position: Some((320, 40)),
            scale: Some(1.5),
            ..Default::default()
        },
    );
    fix.apply_output_config(HEAD_A);

    let outputs = fix.output_info_list();
    let output = outputs.iter().find(|output| output.name == HEAD_A).unwrap();
    assert_eq!((output.x, output.y), (320, 40));
    assert!((output.scale - backend::closest_representable_scale(1.5)).abs() < f64::EPSILON);

    fix.remove_output(HEAD_B);

    assert_eq!(
        output_names(&fix.output_info_list()),
        vec![HEAD_A.to_string()]
    );
}

fn filler(id: u64) -> strip::Frame {
    let mut frame = frame_with_width(id, 800.0);
    frame.owner = strip::Owner::Compositor;
    frame
}

#[test]
fn removing_an_output_retires_its_unused_fillers() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.add_output(HEAD_A, 1600, 900);
    fix.add_output(HEAD_B, 1280, 720);
    let mut named = filler(102);
    named.workspace_name = Some("dev".into());
    fix.tile(
        HEAD_B,
        vec![frame_with_width(100, 800.0), filler(101), named],
    );
    fix.ewm()
        .set_focus_frame(101, FocusSource::Test, Notify::None);

    fix.enable_event_capture();
    fix.remove_output(HEAD_B);

    let events = fix.drain_events();
    // The output goes first, then the frames it took with it.
    let order: Vec<&Event> = events
        .iter()
        .filter(|event| {
            matches!(
                event,
                Event::OutputDisconnected { .. } | Event::Close { .. }
            )
        })
        .collect();
    assert!(matches!(
        order.as_slice(),
        [Event::OutputDisconnected { name }, Event::Close { id: 101 }] if name == HEAD_B
    ));
    assert_eq!(fix.ewm_ref().layout.frame_output(100), Some(HEAD_A));
    // A name claims a filler, so it migrates like the user's frames.
    assert_eq!(fix.ewm_ref().layout.frame_output(102), Some(HEAD_A));
    assert!(!fix.ewm_ref().layout.has_frame(101));
    // Focus left the dropped filler for the frame that did move.
    assert_eq!(fix.ewm_ref().focused_frame_id(), Some(100));

    // A redock adopts nothing it was asked to delete.
    fix.add_output(HEAD_B, 1280, 720);
    assert!(!fix.ewm_ref().layout.has_frame(101));
}

#[test]
fn re_enabling_a_disabled_output_asks_emacs_for_a_new_filler() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.add_output(HEAD_A, 1600, 900);
    fix.add_output(HEAD_B, 1280, 720);
    fix.tile(HEAD_A, vec![frame_with_width(100, 800.0)]);
    fix.tile(HEAD_B, vec![filler(101)]);
    fix.ewm().output_config.insert(
        HEAD_B.to_string(),
        OutputConfig {
            enabled: false,
            ..Default::default()
        },
    );
    fix.enable_event_capture();
    fix.apply_output_config(HEAD_B);
    let events = fix.drain_events();
    assert!(
        events
            .iter()
            .any(|event| matches!(event, Event::Close { id: 101 }))
    );
    assert!(
        !events
            .iter()
            .any(|event| matches!(event, Event::OutputsComplete))
    );

    fix.ewm()
        .output_config
        .insert(HEAD_B.to_string(), OutputConfig::default());
    fix.apply_output_config(HEAD_B);
    let events = fix.drain_events();
    assert!(!fix.ewm_ref().layout.has_frame(101));
    assert!(
        events
            .iter()
            .any(|event| matches!(event, Event::OutputsComplete))
    );

    // A plain config change does not ask again.
    fix.ewm().output_config.insert(
        HEAD_B.to_string(),
        OutputConfig {
            scale: Some(2.0),
            ..Default::default()
        },
    );
    fix.apply_output_config(HEAD_B);
    let events = fix.drain_events();
    assert!(
        !events
            .iter()
            .any(|event| matches!(event, Event::OutputsComplete))
    );
}

/// Emacs cannot make a frame without one, so the last filler parks and comes back.
#[test]
fn disabling_the_only_output_keeps_its_last_filler() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.add_output(HEAD_A, 1600, 900);
    fix.tile(HEAD_A, vec![filler(101)]);
    fix.ewm().output_config.insert(
        HEAD_A.to_string(),
        OutputConfig {
            enabled: false,
            ..Default::default()
        },
    );
    fix.enable_event_capture();
    fix.apply_output_config(HEAD_A);
    assert!(
        !fix.drain_events()
            .iter()
            .any(|event| matches!(event, Event::Close { .. }))
    );
    assert!(fix.ewm_ref().layout.is_homeless(101));

    fix.ewm()
        .output_config
        .insert(HEAD_A.to_string(), OutputConfig::default());
    fix.apply_output_config(HEAD_A);
    assert_eq!(fix.ewm_ref().layout.frame_output(101), Some(HEAD_A));
}

/// Lisp places a frame before any output maps, the first output to map adopts it.
#[test]
fn placing_a_frame_before_any_output_parks_it() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.ewm().set_emacs_pid(std::process::id());
    let mut client = fix.new_client().unwrap();
    fix.roundtrip(&mut client);
    fix.enable_event_capture();
    let (_toplevel, id) = fix.open_frame(&mut client, placement(HEAD_A), Size::from((400, 300)));
    assert!(fix.ewm_ref().layout.is_homeless(id));
    assert!(
        fix.drain_events()
            .iter()
            .any(|event| matches!(event, Event::FrameHidden { id: hidden } if *hidden == id))
    );
    fix.add_output(HEAD_A, 1600, 900);
    assert_eq!(fix.ewm_ref().layout.frame_output(id), Some(HEAD_A));
}

/// A frame not drawn yet shows no windows, Lisp declares them at its default size.
#[test]
fn a_frame_not_drawn_shows_no_windows() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.ewm().set_emacs_pid(std::process::id());
    fix.add_output(HEAD_A, 1600, 900);
    let mut client = fix.new_client().unwrap();
    fix.roundtrip(&mut client);
    let toplevel = fix.open_toplevel_unmapped(&mut client, "frame", None);
    let id = fix.find_surface_id(&client, &toplevel.surface).unwrap();
    fix.place_frame(id, placement(HEAD_A));
    let windows = |fix: &mut testing::Fixture| {
        fix.tile(
            HEAD_A,
            vec![testing::frame_with_entry(id, testing::nz(7), 0)],
        );
        fix.ewm_ref().layout.entry_locations().count()
    };
    assert_eq!(windows(&mut fix), 0);
    fix.roundtrip(&mut client);
    fix.map_toplevel(&mut client, &toplevel, Size::from((400, 300)));
    assert_eq!(windows(&mut fix), 1);
}

#[test]
fn cursor_config_change_queues_pointer_output_redraw() {
    let mut fix = testing::Fixture::new().unwrap();
    fix.add_output(HEAD_A, 1600, 900);
    fix.add_output(HEAD_B, 1280, 720);
    fix.warp_pointer(10.0, 10.0);
    for state in fix.ewm().output_state.values_mut() {
        state.redraw_state = RedrawState::Idle;
    }

    fix.patch_config(|config| config.cursor.theme = Some("ConfiguredCursorTheme".into()));

    let redraws = fix
        .ewm_ref()
        .output_state
        .iter()
        .filter(|(_, state)| state.redraw_state.is_render_queued())
        .map(|(output, _)| output.name())
        .collect::<Vec<_>>();
    assert_eq!(redraws, vec![HEAD_A.to_string()]);
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(proptest_cases(64)))]

    #[test]
    fn surface_output_name_prefers_focus_then_sorted_output_order(
        order_keys in any::<[u8; 4]>(),
        membership in 1u8..16,
        focused_idx in 0usize..=4,
    ) {
        let mut fix = testing::Fixture::new().unwrap();
        add_prop_outputs(&mut fix);
        let order = order_from_keys(&order_keys);
        set_sorted_output_order(&mut fix, &order);

        let mut client = fix.new_client().unwrap();
        fix.roundtrip(&mut client);
        let surface_id = fix.open_toplevel_id(&mut client, "prop", Size::from((400, 400)));
        let selected = PROP_HEADS
            .iter()
            .enumerate()
            .filter_map(|(idx, name)| ((membership & (1 << idx)) != 0).then_some(*name))
            .collect::<Vec<_>>();
        fix.ewm().surfaces.get_mut(&surface_id).unwrap().outputs =
            selected.iter().map(|name| (*name).to_string()).collect();

        for (idx, name) in PROP_HEADS.iter().enumerate() {
            if selected.contains(name) {
                let mut strip = strip::Strip::new(animation::Clock::default());
                let frame = frame_with_entry(
                    2_000 + idx as u64,
                    nz(3_000 + idx as u64),
                    surface_id,
                );
                strip.push_frame(frame);
                fix.install_strip(name, strip);
            }
        }

        let focused = if focused_idx < PROP_HEADS.len() {
            let name = PROP_HEADS[focused_idx];
            selected.contains(&name).then_some(name)
        } else {
            None
        };
        if focused.is_some() {
            fix.ewm()
                .set_focus_frame(2_000 + focused_idx as u64, FocusSource::Test, Notify::None);
        }
        // The first installed strip holds the keyboard until a frame is focused.
        let focused = focused.or_else(|| selected.first().copied());

        let ordered = order
            .iter()
            .map(|idx| PROP_HEADS[*idx])
            .find(|name| selected.contains(name));

        prop_assert_eq!(
            fix.ewm_ref()
                .surface_monitor(surface_id)
                .map(|monitor| monitor.name()),
            focused
        );
        prop_assert_eq!(
            fix.ewm_ref()
                .layout_entry_for_surface(surface_id, |_| true)
                .map(|location| location.monitor.name()),
            ordered,
        );
        prop_assert_eq!(
            fix.ewm_ref()
                .frame_entry_for_surface(surface_id)
                .map(|(id, _)| id),
            focused.map(|name| {
                2_000 + PROP_HEADS.iter().position(|candidate| candidate == &name).unwrap() as u64
            }),
        );
    }

    #[test]
    fn lock_focus_output_prefers_cursor_then_sorted_output_order(
        order_keys in any::<[u8; 4]>(),
        cursor_idx in 0usize..4,
    ) {
        let mut fix = testing::Fixture::new().unwrap();
        add_prop_outputs(&mut fix);
        let order = order_from_keys(&order_keys);
        set_sorted_output_order(&mut fix, &order);

        let cursor_name = PROP_HEADS[cursor_idx];
        let cursor_output = fix.ewm_ref().find_mapped_output(cursor_name).unwrap();
        let cursor_geo = fix.ewm_ref().space.output_geometry(&cursor_output).unwrap();
        let cursor_center = crate::utils::center(cursor_geo).to_f64();
        fix.warp_pointer(cursor_center.x, cursor_center.y);
        prop_assert_eq!(
            fix.ewm_ref().lock_surface_output().map(|output| output.name()),
            Some(cursor_name.to_string()),
        );

        fix.warp_pointer(-10_000.0, -10_000.0);
        prop_assert_eq!(
            fix.ewm_ref().lock_surface_output().map(|output| output.name()),
            Some(PROP_HEADS[order[0]].to_string()),
        );
    }
}

#[derive(Debug, Clone, Copy)]
enum Step {
    Show,
    Hide,
    Activate,
    Expire,
}

fn step() -> impl Strategy<Value = Step> {
    prop_oneof![
        Just(Step::Show),
        Just(Step::Hide),
        Just(Step::Activate),
        Just(Step::Expire),
    ]
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(proptest_cases(64)))]

    #[test]
    fn activation_asks_emacs_only_for_a_hidden_surface(
        steps in prop::collection::vec(step(), 1..12),
    ) {
        let mut fix = testing::Fixture::new().unwrap();
        fix.add_output(HEAD_A, 1600, 900);
        fix.tile(HEAD_A, vec![frame_with_width(100, 800.0)]);

        let mut client = fix.new_client().unwrap();
        fix.roundtrip(&mut client);
        let id = fix.open_toplevel_id(&mut client, "dialog", Size::from((400, 300)));
        fix.enable_event_capture();

        // A pending grant is fresh (Some(true)) or stale (Some(false)).
        let (mut placed, mut shown) = (false, false);
        let mut pending: Option<bool> = None;
        for step in steps {
            match step {
                Step::Show => {
                    fix.float(HEAD_A, vec![frame_with_entry(200, nz(3001), id)]);
                    placed = true;
                    shown = true;
                    if pending == Some(true) {
                        prop_assert_eq!(fix.focused_surface_id(), Some(id));
                    }
                    pending = None;
                }
                Step::Hide => {
                    fix.float(HEAD_A, vec![frame_with_width(200, 400.0)]);
                    shown = false;
                    if pending == Some(false) {
                        pending = None;
                    }
                }
                Step::Activate => {
                    fix.ewm().activate_or_defer_surface(id, FocusSource::Test);
                    if shown {
                        prop_assert_eq!(fix.focused_surface_id(), Some(id));
                    }
                    pending = (!shown).then_some(true);
                }
                Step::Expire => {
                    let surface = fix.ewm().surfaces.get_mut(&id).unwrap();
                    if surface.pending_activation.is_some() {
                        surface.pending_activation =
                            Some(Instant::now() - XDG_ACTIVATION_TOKEN_TIMEOUT);
                        pending = Some(false);
                    }
                }
            }
            let asked = fix
                .drain_events()
                .iter()
                .any(|event| matches!(event, Event::ActivateSurface { .. }));
            prop_assert_eq!(asked, matches!(step, Step::Activate) && placed && !shown);
            prop_assert_eq!(fix.ewm_ref().pending_activations().eq([id]), pending.is_some());
        }
    }
}

#[test]
fn mapped_asks_to_select_for_a_token_or_a_focused_parent() {
    for parented in [false, true] {
        for parent_focused in [false, true] {
            for fullscreen in [false, true] {
                for token in [false, true] {
                    let mut fix = testing::Fixture::new().unwrap();
                    fix.add_output(HEAD_A, 1600, 900);
                    let mut client = fix.new_client().unwrap();
                    fix.roundtrip(&mut client);
                    let parent = fix.open_toplevel(&mut client, "parent", Size::from((400, 300)));
                    let parent_id = fix.find_surface_id(&client, &parent.surface).unwrap();
                    let other_id =
                        fix.open_toplevel_id(&mut client, "other", Size::from((400, 300)));
                    fix.tile(
                        HEAD_A,
                        vec![
                            frame_with_entry(100, nz(3001), parent_id),
                            frame_with_entry(300, nz(3003), other_id),
                        ],
                    );
                    let focused = if parent_focused { nz(3001) } else { nz(3003) };
                    fix.ewm()
                        .set_focus_entry(focused, FocusSource::Test, Notify::None);
                    if fullscreen {
                        fix.set_fullscreen(focused, true);
                    }

                    let dialog = fix.open_toplevel_unmapped(
                        &mut client,
                        "dialog",
                        parented.then_some(&parent),
                    );
                    let id = fix.find_surface_id(&client, &dialog.surface).unwrap();
                    if token {
                        fix.ewm().activate_or_defer_surface(id, FocusSource::Test);
                    }
                    fix.enable_event_capture();
                    fix.map_toplevel(&mut client, &dialog, Size::from((200, 100)));

                    let activate = fix.drain_events().iter().find_map(|event| match event {
                        Event::Mapped {
                            id: mapped,
                            activate,
                            ..
                        } if *mapped == id => Some(*activate),
                        _ => None,
                    });
                    let expected = token
                        || if parented {
                            parent_focused
                        } else {
                            !fullscreen
                        };
                    assert_eq!(
                        activate,
                        Some(expected),
                        "parented={parented} parent_focused={parent_focused} fullscreen={fullscreen} token={token}"
                    );
                }
            }
        }
    }
}

#[test]
fn surface_request_helpers_queue_expected_events() {
    use smithay::wayland::seat::WaylandFocus as _;

    let mut fix = testing::Fixture::new().unwrap();
    let mut client = fix.new_client().unwrap();
    fix.roundtrip(&mut client);
    fix.add_output(HEAD_A, 1600, 900);

    let toplevel = fix.open_toplevel(&mut client, "requests", Size::from((400, 400)));
    let surface_id = fix.find_surface_id(&client, &toplevel.surface).unwrap();
    fix.tile(HEAD_A, vec![frame_with_entry(100, nz(3001), surface_id)]);

    let server_surface = fix
        .ewm_ref()
        .window(surface_id)
        .and_then(|window| window.wl_surface())
        .unwrap()
        .into_owned();

    fix.enable_event_capture();
    fix.ewm()
        .queue_minimize_request_for_surface(&server_surface);
    fix.ewm()
        .queue_maximize_request_for_surface(&server_surface);
    fix.ewm()
        .queue_unmaximize_request_for_surface(&server_surface);

    let events = fix.drain_events();
    assert_eq!(events.len(), 3);
    assert!(matches!(&events[0], Event::Minimize { id } if *id == surface_id));
    assert!(matches!(&events[1], Event::MaximizeRequest { id } if *id == surface_id));
    assert!(matches!(&events[2], Event::UnmaximizeRequest { id } if *id == surface_id));
}

#[test]
fn system_bell_forwards_toplevel_id() {
    let mut fix = testing::Fixture::new().unwrap();
    let mut client = fix.new_client().unwrap();
    fix.roundtrip(&mut client);
    fix.add_output(HEAD_A, 1600, 900);

    let toplevel = fix.open_toplevel(&mut client, "bell", Size::from((400, 400)));
    let surface_id = fix.find_surface_id(&client, &toplevel.surface).unwrap();

    fix.enable_event_capture();
    client.ring_bell(Some(&toplevel.surface));
    client.ring_bell(None);
    fix.roundtrip(&mut client);

    let events = fix.drain_events();
    assert_eq!(events.len(), 2);
    assert!(matches!(&events[0], Event::Bell { id: Some(id) } if *id == surface_id));
    assert!(matches!(&events[1], Event::Bell { id: None }));
}

#[test]
fn title_updates_wait_for_a_flush_unless_focused_or_closing() {
    let mut fix = testing::Fixture::new().unwrap();
    let mut client = fix.new_client().unwrap();
    fix.roundtrip(&mut client);
    fix.add_output(HEAD_A, 1600, 900);
    let background = fix.open_toplevel_id(&mut client, "background", Size::from((400, 400)));
    let focused = fix.open_toplevel_id(&mut client, "focused", Size::from((400, 400)));
    fix.tile(HEAD_A, vec![frame_with_entry(100, nz(1), focused)]);
    fix.ewm()
        .set_focus_entry(nz(1), FocusSource::Test, Notify::None);
    fix.enable_event_capture();
    let retitle = |fix: &mut testing::Fixture, id, title: &str| {
        fix.ewm()
            .queue_title_update(id, "app".to_string(), title.to_string(), false, false);
    };

    retitle(&mut fix, background, "one");
    retitle(&mut fix, background, "two");
    retitle(&mut fix, focused, "now");
    let events = fix.drain_events();
    assert!(
        matches!(&events[..], [Event::Title { id, title, .. }] if *id == focused && title == "now"),
        "{events:?}"
    );

    fix.ewm().flush_pending_title_events();
    let events = fix.drain_events();
    assert!(
        matches!(&events[..], [Event::Title { id, title, .. }] if *id == background && title == "two"),
        "{events:?}"
    );

    retitle(&mut fix, background, "final");
    fix.ewm().handle_toplevel_destroyed_by_id(background);
    let events = fix.drain_events();
    assert!(
        matches!(&events[..], [Event::Title { id, title, .. }, Event::Close { id: closed }]
            if *id == background && title == "final" && *closed == background),
        "{events:?}"
    );
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(proptest_cases(64)))]

    /// The sepia tint fades from wherever it is toward the latest target, never past it, and
    /// rests on it once the fade has had its full duration.
    #[test]
    fn sepia_fades_to_its_target(steps in prop::collection::vec((any::<bool>(), 0u64..200), 1..20)) {
        let mut fix = testing::Fixture::new().unwrap();
        let clock = fix.ewm().animations_clock.clone();
        let mut now = Duration::from_secs(1);
        clock.freeze(now);
        let mut since_change = Duration::MAX;
        let mut tinted = false;
        for (sepia, wait_ms) in steps {
            let before = fix.ewm_ref().sepia_amount();
            if tinted != sepia {
                tinted = sepia;
                since_change = Duration::ZERO;
            }
            fix.ewm().set_sepia(sepia);
            prop_assert_eq!(fix.ewm_ref().sepia_amount(), before);

            let wait = Duration::from_millis(wait_ms);
            now += wait;
            clock.set(now);
            since_change = since_change.saturating_add(wait);
            let target = if sepia { 1. } else { 0. };
            let amount = fix.ewm_ref().sepia_amount();
            prop_assert!((0.0..=1.0).contains(&amount));
            prop_assert!((target - amount).abs() <= (target - before).abs() + 1e-9);
            if since_change >= SEPIA_FADE_DURATION {
                prop_assert_eq!(amount, target);
            }
        }
    }
}
