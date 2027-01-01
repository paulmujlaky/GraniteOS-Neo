//! Quartz, the frosted material: what lies behind a surface, softened under a graphite tint.

const fx = @import("scenefx.zig");
const theme = @import("theme.zig");

const wlr = @import("wlroots");

/// How what lies behind is softened, for every Quartz surface.
const passes = 3;
const radius = 6;
const noise = 0.01;
const brightness = 1.0;
const contrast = 1.0;
const saturation = 1.15;

pub fn init(scene: *wlr.Scene) void {

    fx.setBlur(scene, passes, radius, noise, brightness, contrast, saturation);

}

pub const Quartz = struct {

    blur: *fx.Blur,
    tint: *wlr.SceneRect,

    /// Adds a sheet to `parent`, above what is already there.
    pub fn create(parent: *wlr.SceneTree) !Quartz {

        const blur = try fx.Blur.create(parent);
        errdefer blur.node.destroy();

        return .{

            .blur = blur,
            .tint = try parent.createSceneRect(1, 1, &.{ 0, 0, 0, 0 }),

        };

    }

    pub fn setEnabled(self: Quartz, enabled: bool) void {

        self.blur.node.setEnabled(enabled);
        self.tint.node.setEnabled(enabled);

    }

    /// Lays the sheet out as `width` by `height`, tinted by `color` and faded by `opacity`.
    pub fn arrange(self: Quartz, width: i32, height: i32, corners: fx.Corners, color: theme.Color, opacity: f64) void {

        self.blur.setSize(width, height);
        self.blur.setCorners(corners);
        self.blur.setAlpha(@floatCast(opacity));

        self.tint.setSize(width, height);
        fx.setRectCorners(self.tint, corners);
        self.tint.setColor(&theme.shade(color, opacity));

    }

};
