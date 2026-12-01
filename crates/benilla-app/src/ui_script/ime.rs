//! The window's input method follows the keyboard focus: on while a visible EditBox holds it, so a
//! player can compose Chinese, Japanese or Korean into the chat box, off otherwise, so a held
//! movement key never goes to a composition.
//!
//! Deviation: 1.12.1's window is ANSI (`RegisterClassExA`, `DefWindowProcA`) and composes no text
//! of its own; the commit itself is a record ([`super::Record::Text`]).

use benilla_ui::script::UiScript;
use bevy::prelude::*;
use bevy::window::PrimaryWindow;

/// Turns the window's IME on and off with the EditBox focus, and seats the candidate window at the
/// focused box's bottom-left each time the focus moves to a box.
pub(super) fn follow_edit_focus(
    script: Option<NonSend<UiScript>>,
    mut window: Query<&mut Window, With<PrimaryWindow>>,
    mut seated: Local<Option<String>>,
) {
    let Ok(mut window) = window.single_mut() else {
        return;
    };
    let focused = script
        .as_deref()
        .filter(|s| s.has_keyboard_focus())
        .and_then(UiScript::focused_editbox_name);
    let on = focused.is_some();
    if window.ime_enabled != on {
        window.ime_enabled = on;
    }
    if *seated == focused {
        return;
    }
    if let (Some(script), Some(name)) = (script.as_deref(), focused.as_deref()) {
        if let Some(at) = box_corner(script, name, window.height()) {
            window.ime_position = at;
        }
    }
    *seated = focused;
}

/// The box's bottom-left in window pixels from the top-left: its frame units times its effective
/// scale are UI units of the 768-high screen.
fn box_corner(script: &UiScript, name: &str, window_h: f32) -> Option<Vec2> {
    let (left, bottom, scale) = script
        .eval::<(Option<f32>, Option<f32>, Option<f32>)>(&format!(
            "local f = getglobal({name:?}) if not f then return end \
             return f:GetLeft(), f:GetBottom(), f:GetEffectiveScale()"
        ))
        .ok()?;
    let (left, bottom, scale) = (left?, bottom?, scale?);
    let px = window_h / 768.0;
    Some(Vec2::new(left * scale * px, window_h - bottom * scale * px))
}
