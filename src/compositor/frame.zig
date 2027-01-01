//! What surrounds a window's content: its shadow, its Quartz sheet, and, unless the app draws its own, a title bar and border.

const std = @import("std");

const fx = @import("scenefx.zig");
const motion = @import("motion.zig");
const picture = @import("picture.zig");
const theme = @import("theme.zig");
const tile = @import("tile.zig");

const Quartz = @import("quartz.zig").Quartz;

const wlr = @import("wlroots");

const Area = tile.Area;

/// The controls at the right of a title bar, from the edge inwards.
pub const Control = enum {

    close,
    maximize,
    minimize,

};

const controls = std.enums.values(Control);

/// How the frame is drawn.
pub const Shape = struct {

    /// With a title bar and border.
    titled: bool = false,

    rounded: bool = false,
    shadowed: bool = false,
    active: bool = false,

    /// Cannot be resized, so it has no maximize control.
    fixed: bool = false,

    /// Covers the whole display, over black.
    fullscreen: bool = false,

    /// Whether a fullscreen app leaves none of the black behind it in sight.
    filled: bool = false,

};

/// How far the frame reaches past the content on each side.
pub const Insets = struct {

    left: i32 = 0,
    right: i32 = 0,
    top: i32 = 0,
    bottom: i32 = 0,

    pub fn of(titled: bool) Insets {

        return if (titled) .{

            .left = theme.border,
            .right = theme.border,
            .top = theme.title,
            .bottom = theme.border,

        } else .{};

    }

    pub fn inside(self: Insets, area: Area) Area {

        return .{

            .x = area.x + self.left,
            .y = area.y + self.top,
            .width = @max(area.width - self.left - self.right, 1),
            .height = @max(area.height - self.top - self.bottom, 1),

        };

    }

    pub fn around(self: Insets, area: Area) Area {

        return .{

            .x = area.x - self.left,
            .y = area.y - self.top,
            .width = area.width + self.left + self.right,
            .height = area.height + self.top + self.bottom,

        };

    }

};

pub const Frame = struct {

    /// Holds the frame and the content, with its origin at the frame's top left corner.
    tree: *wlr.SceneTree,

    shadow: *fx.Shadow,
    quartz: Quartz,
    border: *wlr.SceneRect,

    /// The title bar, hidden for apps that draw their own.
    bar: *wlr.SceneTree,
    pane: *wlr.SceneRect,
    label: Label,
    lights: [controls.len]*wlr.SceneRect,
    icons: [controls.len]*wlr.SceneBuffer,

    shape: Shape = .{},

    /// The scale of the display the frame is on, for which its text, icons, and shadow are drawn.
    scale: f32 = 1,

    /// The control that lights up under the pointer.
    hot: ?Control = null,

    drawn: ?struct { f32, bool, ?Control } = null,

    pub fn create(parent: *wlr.SceneTree) !Frame {

        const tree = try parent.createSceneTree();
        errdefer tree.node.destroy();

        tree.node.setEnabled(false);

        const shadow = try fx.Shadow.create(tree);
        const quartz = try Quartz.create(tree);
        const border = try tree.createSceneRect(1, 1, &theme.border_idle);
        const bar = try tree.createSceneTree();

        var frame = Frame{

            .tree = tree,
            .shadow = shadow,
            .quartz = quartz,
            .border = border,
            .bar = bar,
            .pane = try bar.createSceneRect(1, 1, &theme.shade(theme.pane, 1)),
            .label = undefined,
            .lights = undefined,
            .icons = undefined,

        };

        frame.label = .{ .node = try bar.createSceneBuffer(null) };

        for (&frame.lights, &frame.icons) |*light, *icon| {

            light.* = try bar.createSceneRect(1, 1, &theme.hover);
            icon.* = try bar.createSceneBuffer(null);

        }

        return frame;

    }

    pub fn destroy(self: *Frame) void {

        self.label.deinit();
        self.tree.node.destroy();

    }

    pub fn insets(self: *const Frame) Insets {

        return .of(self.shape.titled and !self.shape.fullscreen);

    }

    /// The radius of the frame's corners before scaling.
    pub fn radius(self: *const Frame) i32 {

        return if (self.shape.rounded and !self.shape.fullscreen) theme.radius else 0;

    }

    /// Lays the frame out as it looks now.
    pub fn arrange(self: *Frame, look: motion.Look) void {

        const width = scaled(look.width, look.scale);
        const height = scaled(look.height, look.scale);
        const curve = scaled(@floatFromInt(self.radius()), look.scale);
        const shape = self.shape;
        const titled = shape.titled and !shape.fullscreen;

        self.tree.node.setPosition(@intFromFloat(@round(look.x)), @intFromFloat(@round(look.y)));

        self.shadow.node.setEnabled(shape.shadowed and !shape.fullscreen);
        self.quartz.blur.node.setEnabled(titled);
        self.quartz.tint.node.setEnabled(titled or shape.fullscreen and !shape.filled);
        self.border.node.setEnabled(titled);
        self.bar.node.setEnabled(titled);

        if (shape.shadowed and !shape.fullscreen) self.shade(width, height, curve, look);

        self.quartz.arrange(width, height, .all(curve), if (shape.fullscreen) theme.black else theme.quartz, look.opacity);

        if (!titled) return;

        self.border.setSize(width, height);
        self.border.setColor(&theme.shade(if (shape.active) theme.border_active else theme.border_idle, look.opacity));
        fx.setRectCorners(self.border, .all(curve));

        fx.setRectHole(self.border, .{

            .area = .{

                .x = theme.border,
                .y = theme.border,
                .width = @max(width - 2 * theme.border, 1),
                .height = @max(height - 2 * theme.border, 1),

            },
            .corners = .all(curve - theme.border),

        });

        self.arrangeBar(width, curve, look);

    }

    fn shade(self: *Frame, width: i32, height: i32, curve: i32, look: motion.Look) void {

        const spread: i32 = @max(scaled(theme.shadow_spread, look.scale), 1);
        const drop = scaled(theme.shadow_drop, look.scale);

        self.shadow.node.setPosition(-spread, drop - spread);
        self.shadow.setSize(width + 2 * spread, height + 2 * spread);
        self.shadow.setRadius(curve);
        self.shadow.setColor(&shadowOf(self.shape.active, look.opacity));

        // SceneFX scales everything but the softness.
        self.shadow.setSigma(@as(f32, @floatFromInt(spread)) * self.scale);

        // Nothing shows under the window itself, which may be translucent.
        self.shadow.setHole(.{

            .area = .{

                .x = spread,
                .y = spread - drop,
                .width = width,
                .height = height,

            },
            .corners = .all(curve),

        });

    }

    fn arrangeBar(self: *Frame, width: i32, curve: i32, look: motion.Look) void {

        const tall = scaled(theme.title, look.scale) - theme.border;
        const slot = scaled(theme.control, look.scale);
        const size = scaled(theme.icon, look.scale);

        self.redraw(look);

        self.pane.node.setPosition(theme.border, theme.border);
        self.pane.setSize(@max(width - 2 * theme.border, 1), @max(tall, 1));
        self.pane.setColor(&theme.shade(theme.pane, look.opacity));
        fx.setRectCorners(self.pane, .top(curve - theme.border));

        var right = width - theme.border;

        for (controls, self.lights, self.icons) |control, light, icon| {

            const shown = self.shows(control);

            light.node.setEnabled(shown and self.hot == control);
            icon.node.setEnabled(shown);

            if (!shown) continue;

            right -= slot;

            light.node.setPosition(right, theme.border);
            light.setSize(@max(slot, 1), @max(tall, 1));
            light.setColor(&theme.shade(if (control == .close) theme.danger else theme.hover, look.opacity));
            if (control == .close) fx.setRectCorners(light, .{ .top_right = @intCast(@max(curve - theme.border, 0)) });

            icon.node.setPosition(right + @divFloor(slot - size, 2), theme.border + @divFloor(tall - size, 2));
            icon.setDestSize(@max(size, 1), @max(size, 1));
            icon.setOpacity(@floatCast(look.opacity));

        }

        const title = self.label.node;
        const high = scaled(@floatFromInt(self.label.height), look.scale);

        title.node.setPosition(scaled(theme.spacing, look.scale), theme.border + @divFloor(tall - high, 2));
        title.setDestSize(@max(scaled(@floatFromInt(self.label.width), look.scale), 1), @max(high, 1));
        title.setOpacity(@floatCast(look.opacity));

    }

    /// Draws the title and icons again if anything they depend on changed.
    fn redraw(self: *Frame, look: motion.Look) void {

        const color = if (self.shape.active) theme.text else theme.muted;
        const key = .{ self.scale, self.shape.active, self.hot };
        const fresh = self.drawn == null or !std.meta.eql(self.drawn.?, key);

        if (fresh) {

            for (controls, self.icons) |control, icon| {

                const drawing = picture.icon(switch (control) {

                    .close => .close,
                    .maximize => .maximize,
                    .minimize => .minimize,

                }, if (self.hot == control) theme.text else color, self.scale) catch continue;

                icon.setBuffer(drawing.buffer);
                drawing.buffer.drop();

            }

            self.drawn = key;

        }

        const room = @as(i32, @intFromFloat(look.width)) - 2 * theme.spacing - theme.control * @as(i32, if (self.shape.fixed) 2 else 3);

        self.label.draw(color, self.scale, @max(room, 1));

    }

    fn shows(self: *const Frame, control: Control) bool {

        return control != .maximize or !self.shape.fixed;

    }

    /// The control at a point of the frame, if the point is on one.
    pub fn controlAt(self: *const Frame, area: Area, x: f64, y: f64) ?Control {

        if (!self.shape.titled or self.shape.fullscreen) return null;
        if (y < tile.float(area.y) or y >= tile.float(area.y + theme.title)) return null;

        var right = area.right() - theme.border;

        for (controls) |control| {

            if (!self.shows(control)) continue;

            right -= theme.control;

            // The border beside the last control belongs to it, so that the screen's corner closes a maximized window.
            if (x >= tile.float(right) and x < tile.float(if (control == .close) area.right() else right + theme.control)) return control;

        }

        return null;

    }

};

/// A window's title.
const Label = struct {

    node: *wlr.SceneBuffer,
    text: ?[:0]u8 = null,

    width: i32 = 0,
    height: i32 = 0,

    /// What the title was last drawn for.
    drawn: ?struct { color: theme.Color, scale: f32, room: i32, cut: bool } = null,

    const gpa = std.heap.c_allocator;

    fn deinit(self: *Label) void {

        if (self.text) |text| gpa.free(text);
        self.text = null;

    }

    pub fn set(self: *Label, title: ?[*:0]const u8) void {

        self.deinit();
        self.drawn = null;
        self.text = gpa.dupeSentinel(u8, std.mem.span(title orelse ""), 0) catch null;

    }

    fn draw(self: *Label, color: theme.Color, scale: f32, room: i32) void {

        const text = self.text orelse "";

        if (self.drawn) |drawn| {

            const fits = if (drawn.cut) drawn.room == room else self.width <= room;

            if (fits and drawn.scale == scale and std.meta.eql(drawn.color, color)) return;

        }

        if (text.len == 0) {

            self.node.setBuffer(null);

        } else {

            const drawing = picture.text(text, color, scale, room) catch return;

            self.node.setBuffer(drawing.buffer);
            drawing.buffer.drop();

            self.width = drawing.width;
            self.height = drawing.height;

            self.drawn = .{

                .color = color,
                .scale = scale,
                .room = room,
                .cut = drawing.cut,

            };

        }

    }

};

fn shadowOf(active: bool, opacity: f64) theme.Color {

    return theme.shade(if (active) theme.shadow_active else theme.shadow_idle, opacity);

}

pub fn scaled(length: f64, scale: f64) i32 {

    return @intFromFloat(@round(length * scale));

}
