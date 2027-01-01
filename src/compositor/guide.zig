//! The outline that shows where a dragged window would snap.

const std = @import("std");

const fx = @import("scenefx.zig");
const motion = @import("motion.zig");
const theme = @import("theme.zig");
const tile = @import("tile.zig");

const Area = tile.Area;
const Look = motion.Look;
const Quartz = @import("quartz.zig").Quartz;
const Window = @import("window.zig").Window;

const wlr = @import("wlroots");

const server = &@import("server.zig").server;

/// How far inside its zone the outline lies.
const inset = 8;

pub const Guide = struct {

    tree: *wlr.SceneTree,
    quartz: Quartz,
    border: *wlr.SceneRect,

    zone: ?Area = null,
    look: Look = std.mem.zeroes(Look),
    transition: ?motion.Transition = null,

    pub fn create(parent: *wlr.SceneTree) !Guide {

        const tree = try parent.createSceneTree();
        errdefer tree.node.destroy();

        tree.node.setEnabled(false);

        return .{

            .tree = tree,
            .quartz = try Quartz.create(tree),
            .border = try tree.createSceneRect(1, 1, &theme.guide_border),

        };

    }

    /// Shows `zone` under `window`, growing out of the window or out of the last zone shown; null hides it.
    pub fn aim(self: *Guide, window: *Window, zone: ?Area) void {

        if (std.meta.eql(zone, self.zone)) return;

        const from = if (self.look.opacity > 0) self.look else window.look.faded(0);

        self.zone = zone;
        self.tree.node.placeBelow(&window.frame.tree.node);
        self.tree.node.setEnabled(true);

        self.transition = .{

            .from = from,
            .to = if (zone) |area| lookOf(area.grown(-inset)) else from.faded(0),
            .start = server.now(),
            .length = motion.guide,

        };

        server.wake();

    }

    /// Hides it at once, as the window takes its place.
    pub fn clear(self: *Guide) void {

        self.zone = null;
        self.transition = null;
        self.look.opacity = 0;
        self.tree.node.setEnabled(false);

    }

    pub fn animate(self: *Guide, now: i64) bool {

        const change = self.transition orelse return false;

        self.arrange(change.look(change.to.?, now));

        if (!change.done(now)) return true;

        self.transition = null;
        if (self.zone == null) self.clear();

        return false;

    }

    fn arrange(self: *Guide, look: Look) void {

        const width: i32 = @intFromFloat(@max(@round(look.width), 3));
        const height: i32 = @intFromFloat(@max(@round(look.height), 3));

        self.look = look;
        self.tree.node.setPosition(@intFromFloat(@round(look.x)), @intFromFloat(@round(look.y)));
        self.quartz.arrange(width, height, .all(theme.radius), theme.guide, look.opacity);

        self.border.setSize(width, height);
        self.border.setColor(&theme.shade(theme.guide_border, look.opacity));
        fx.setRectCorners(self.border, .all(theme.radius));

        fx.setRectHole(self.border, .{

            .area = .{

                .x = theme.border,
                .y = theme.border,
                .width = width - 2 * theme.border,
                .height = height - 2 * theme.border,

            },
            .corners = .all(theme.radius - theme.border),

        });

    }

};

fn lookOf(area: Area) Look {

    return .{

        .x = tile.float(area.x),
        .y = tile.float(area.y),
        .width = tile.float(area.width),
        .height = tile.float(area.height),

    };

}
