//! The graphite look of what the compositor draws itself: title bars, borders, shadows, and the desktop behind every window.

/// Red, green, blue, and alpha, each from 0 to 1.
pub const Color = [4]f32;

pub const desktop = solid(0x0c0c0c);
pub const black = solid(0x000000);

/// Behind an app's content, where the app leaves it bare.
pub const background = solid(0x141414);

/// The tint over Quartz, which softens what lies behind it.
pub const quartz = tint(0x141414, 0.75);

/// A light tint that marks out title bars.
pub const pane = tint(0xffffff, 0.03);

/// The outline of the focused window, and of the others.
pub const border_active = solid(0x333333);
pub const border_idle = solid(0x2c2c2c);

pub const text = solid(0xe8e8e8);
pub const muted = solid(0x8c8c8c);

/// Behind a title bar control under the pointer.
pub const hover = solid(0x2a2a2a);
pub const danger = solid(0xe5534b);

/// Where a dragged window would snap.
pub const guide = tint(0xffffff, 0.06);
pub const guide_border = tint(0xffffff, 0.16);

pub const shadow_active = tint(0x000000, 0.45);
pub const shadow_idle = tint(0x000000, 0.3);

/// How far a shadow spreads past its window, and how far it drops.
pub const shadow_spread = 28;
pub const shadow_drop = 6;

pub const radius = 12;
pub const border = 1;

/// Height of a title bar, its top border included.
pub const title = 34;

/// Width of each title bar control, and the size of its icon.
pub const control = 40;
pub const icon = 16;

/// Room before the title.
pub const spacing = 12;

pub const font = "Nimbus Sans, Noto Sans, sans-serif";
pub const font_size = 13;

/// An opaque colour from 0xRRGGBB.
pub fn solid(comptime rgb: u24) Color {

    return tint(rgb, 1);

}

/// A colour from 0xRRGGBB and an opacity, not premultiplied.
pub fn tint(comptime rgb: u24, comptime opacity: f32) Color {

    return .{

        @as(f32, @floatFromInt(rgb >> 16)) / 255,
        @as(f32, @floatFromInt(rgb >> 8 & 0xff)) / 255,
        @as(f32, @floatFromInt(rgb & 0xff)) / 255,
        opacity,

    };

}

/// `color` faded by `opacity` and premultiplied, as the scene takes colours.
pub fn shade(color: Color, opacity: f64) Color {

    const alpha = color[3] * @as(f32, @floatCast(opacity));

    return .{ color[0] * alpha, color[1] * alpha, color[2] * alpha, alpha };

}
