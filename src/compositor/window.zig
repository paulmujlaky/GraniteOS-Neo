//! An app window: its frame and content, where it rests, and how it gets there.

const std = @import("std");

const content = @import("content.zig");
const fx = @import("scenefx.zig");
const motion = @import("motion.zig");
const theme = @import("theme.zig");
const tile = @import("tile.zig");

const Area = tile.Area;
const Frame = @import("frame.zig").Frame;
const Look = motion.Look;
const Output = @import("output.zig").Output;
const Tile = tile.Tile;
const Toplevel = @import("wayland.zig").Toplevel;
const Transition = motion.Transition;
const Workspace = @import("workspaces.zig").Workspace;
const X11Window = @import("x11.zig").X11Window;

const pixman = @import("pixman");
const wlr = @import("wlroots");

const server = &@import("server.zig").server;

const gpa = std.heap.c_allocator;

/// No window shrinks below this, so that its title bar keeps room for its controls.
const least_width = 160;
const least_height = 80;

/// How far a window must stay inside the displays, so that it can be dragged back.
const reach = 48;

/// Larger sizes than this are an app's mistake, or its way to say that it has no limit.
const most = 32767;

/// The app's side of a window.
pub const App = union(enum) {

    wayland: *Toplevel,
    x11: *X11Window,

};

pub const Window = struct {

    app: App,
    frame: Frame,
    surfaces: *wlr.SceneTree,
    popups: *wlr.SceneTree,

    workspace: *Workspace,
    output: ?*Output = null,

    /// The display it was on before that was unplugged, to return to.
    home: ?[:0]u8 = null,

    minimized: bool = false,
    fullscreen: bool = false,
    tile: Tile = .free,

    /// The frame at rest, and what it goes back to from a tile or fullscreen.
    area: Area = .{},
    restore: Area = .{},

    /// The edges that hold still while the window is resized by the opposite ones.
    right: ?i32 = null,
    bottom: ?i32 = null,

    /// How it looks now, and the change under way.
    look: Look = std.mem.zeroes(Look),
    transition: ?Transition = null,

    /// Gone once the change under way ends.
    leaving: bool = false,

    /// Adds the window of an app that has just shown its first picture.
    pub fn create(app: App, surface: *wlr.Surface) !*Window {

        const self = try gpa.create(Window);
        errdefer gpa.destroy(self);

        var frame = try Frame.create(server.windows);
        errdefer frame.destroy();

        self.* = .{

            .app = app,
            .frame = frame,
            .surfaces = try frame.tree.createSceneSubsurfaceTree(surface),
            .popups = try frame.tree.createSceneTree(),
            .workspace = server.workspaces.current,

        };

        try server.stack.append(gpa, self);
        errdefer _ = server.stack.pop();

        try server.recent.append(gpa, self);

        self.workspace.windows += 1;

        return self;

    }

    /// Shows the window for the first time, with content of `width` by `height`.
    pub fn open(self: *Window, width: i32, height: i32, fullscreen: bool, maximized: bool) void {

        const above = self.parent();

        if (above) |owner| self.join(owner.workspace);

        self.output = if (above) |owner| owner.output else server.focusedOutput();

        self.reshape();
        self.frame.label.set(self.title());

        const size = self.frame.insets().around(.{ .width = bounded(width), .height = bounded(height) });
        self.area = self.spot(size, above);
        self.restore = self.area;

        if (self.output) |output| self.frame.scale = output.wlr_output.scale;

        if (self.area.width != size.width or self.area.height != size.height) self.request(self.area) else self.place();

        if (fullscreen) self.setFullscreen(true) else if (maximized) self.snap(.full);

        server.workspaces.tidy();

        if (self.visible()) {

            self.begin(self.rest().zoomed(motion.open_scale).faded(0), null, motion.open);
            server.seat.focus(self);

        } else self.updateVisible();

    }

    /// Removes the window, leaving a picture of it to fade out.
    pub fn close(self: *Window) void {

        const seen = self.visible() and !self.leaving;

        server.pointer.forget(self);
        server.seat.forget(self);
        self.remove();

        if (seen) {

            server.leave(self) catch self.frame.destroy();

        } else self.frame.destroy();

        if (self.home) |name| gpa.free(name);
        gpa.destroy(self);

        server.workspaces.tidy();
        server.seat.refocus();

    }

    fn remove(self: *Window) void {

        self.workspace.windows -= 1;

        for ([_]*std.ArrayList(*Window){ &server.stack, &server.recent }) |list| {

            _ = list.orderedRemove(std.mem.indexOfScalar(*Window, list.items, self).?);

        }

    }

    // What the app says of itself.

    pub fn title(self: *const Window) ?[*:0]const u8 {

        return switch (self.app) {

            .wayland => |app| app.toplevel.title,
            .x11 => |app| app.surface.title,

        };

    }

    /// The window this one is a dialog of.
    pub fn parent(self: *const Window) ?*Window {

        return switch (self.app) {

            .wayland => |app| (Toplevel.from(app.toplevel.parent orelse return null) orelse return null).window,
            .x11 => |app| (X11Window.from(app.surface.parent orelse return null) orelse return null).window,

        };

    }

    pub fn mainSurface(self: *const Window) *wlr.Surface {

        return switch (self.app) {

            .wayland => |app| app.toplevel.base.surface,
            .x11 => |app| app.surface.surface.?,

        };

    }

    /// The part of the app's surfaces that is the window, without shadows the app may draw.
    fn picture(self: *const Window) wlr.Box {

        switch (self.app) {

            .wayland => |app| {

                const geometry = &app.toplevel.base.geometry;

                return .{

                    .x = std.math.clamp(geometry.x, -most, most),
                    .y = std.math.clamp(geometry.y, -most, most),
                    .width = bounded(geometry.width),
                    .height = bounded(geometry.height),

                };

            },
            .x11 => {

                const state = &self.mainSurface().current;

                return .{

                    .x = 0,
                    .y = 0,
                    .width = bounded(state.width),
                    .height = bounded(state.height),

                };

            },

        }

    }

    const Limits = struct {

        min_width: i32 = 0,
        min_height: i32 = 0,

        /// 0 for no limit.
        max_width: i32 = 0,
        max_height: i32 = 0,

        fn fixed(self: Limits) bool {

            return self.max_width > 0 and self.max_height > 0 and self.min_width == self.max_width and self.min_height == self.max_height;

        }

    };

    fn limits(self: *const Window) Limits {

        return switch (self.app) {

            .wayland => |app| .{

                .min_width = bounded(app.toplevel.current.min_width),
                .min_height = bounded(app.toplevel.current.min_height),
                .max_width = bounded(app.toplevel.current.max_width),
                .max_height = bounded(app.toplevel.current.max_height),

            },
            .x11 => |app| if (app.surface.size_hints) |hints| .{

                .min_width = bounded(hints.min_width),
                .min_height = bounded(hints.min_height),
                .max_width = bounded(hints.max_width),
                .max_height = bounded(hints.max_height),

            } else .{},

        };

    }

    /// Whether the app has caught up with the last size asked of it.
    fn settled(self: *const Window) bool {

        return switch (self.app) {

            .wayland => |app| app.settled(),
            .x11 => |app| app.settled(self.inner()),

        };

    }

    // Where it is.

    /// The content's area at rest.
    pub fn inner(self: *const Window) Area {

        return self.frame.insets().inside(self.area);

    }

    pub fn visible(self: *const Window) bool {

        return !self.minimized and self.workspace == server.workspaces.current;

    }

    /// The first place for a window of `size`: centred on its parent or display, and a step down and right of any window already there.
    fn spot(self: *const Window, size: Area, owner: ?*Window) Area {

        const output = self.output orelse return size;
        const work = output.work();
        const around = if (owner) |window| window.area else work;

        var area = (Area{

            .x = around.x + @divFloor(around.width - size.width, 2),
            .y = around.y + @divFloor(around.height - size.height, 2),
            .width = size.width,
            .height = size.height,

        }).within(work);

        if (owner != null) return area;

        var moved = true;

        while (moved) {

            moved = false;

            for (server.stack.items) |other| {

                if (other == self or !other.visible() or other.area.x != area.x or other.area.y != area.y) continue;

                const next = (Area{

                    .x = area.x + theme.title,
                    .y = area.y + theme.title,
                    .width = area.width,
                    .height = area.height,

                }).within(work);

                if (next.x == area.x and next.y == area.y) return area;

                // Both must move, or a stack at the edge would be searched for ever.
                if (next.x == area.x or next.y == area.y) return next;

                area = next;
                moved = true;

            }

        }

        return area;

    }

    /// Takes `area` and asks the app to fill it.
    fn request(self: *Window, area: Area) void {

        self.area = area;
        self.right = null;
        self.bottom = null;

        self.place();

        if (self.app == .wayland) self.app.wayland.request(self.inner());

    }

    /// Tells an X11 app where it is, which Wayland apps never learn.
    fn place(self: *Window) void {

        if (self.app == .x11) self.app.x11.place(self.inner());

    }

    /// Moves the frame's corner to a point while the pointer drags it.
    pub fn drag(self: *Window, x: i32, y: i32) void {

        self.area.x = x;
        self.area.y = y;
        self.right = null;
        self.bottom = null;

        if (self.transition == null) self.arrange(self.rest());

    }

    /// Ends a drag: the window belongs to the display its middle is on.
    pub fn drop(self: *Window) void {

        const area = self.area;
        const x = tile.float(area.x) + tile.float(area.width) / 2;
        const y = tile.float(area.y) + tile.float(area.height) / 2;

        if (server.outputAt(x, y) orelse server.outputAt(server.pointer.cursor.x, server.pointer.cursor.y)) |output| self.setOutput(output);

        self.forgetHome();
        self.place();

    }

    /// Asks for the size of `area` while the pointer drags `edges`. The window follows once the app has drawn it.
    pub fn stretch(self: *Window, area: Area, edges: wlr.Edges) void {

        const limit = self.limits();
        const insets = self.frame.insets();
        const extra_width = insets.left + insets.right;
        const extra_height = insets.top + insets.bottom;

        var wanted = area;

        wanted.width = @max(area.width, least_width, limit.min_width + extra_width);
        wanted.height = @max(area.height, least_height, limit.min_height + extra_height);

        if (limit.max_width > 0) wanted.width = @min(wanted.width, limit.max_width + extra_width);
        if (limit.max_height > 0) wanted.height = @min(wanted.height, limit.max_height + extra_height);

        self.right = if (edges.left) area.right() else null;
        self.bottom = if (edges.top) area.bottom() else null;

        if (self.right) |right| wanted.x = right - wanted.width;
        if (self.bottom) |bottom| wanted.y = bottom - wanted.height;

        const size = insets.inside(wanted);

        switch (self.app) {

            .wayland => |app| _ = app.toplevel.setSize(size.width, size.height),
            .x11 => |app| app.place(size),

        }

    }

    pub fn canResize(self: *const Window) bool {

        return !self.fullscreen and !self.frame.shape.fixed;

    }

    /// Fills part of its display, or goes back to its own size.
    pub fn snap(self: *Window, to: Tile) void {

        if (self.fullscreen or self.tile == to or self.frame.shape.fixed) return;

        const output = self.output orelse return;

        server.pointer.letGo(self);

        if (self.tile == .free) self.restore = self.area;

        self.tile = to;
        self.reshape();
        self.tellState();

        self.request(if (to == .free) self.restore.within(output.work()) else to.zone(output.work()));
        self.glide();

    }

    /// Goes back to its own size at a corner of the pointer's choosing, as a drag pulls it out of a tile.
    pub fn tear(self: *Window, x: i32, y: i32) void {

        self.restore.x = x;
        self.restore.y = y;

        self.tile = .free;
        self.reshape();
        self.tellState();

        self.request(self.restore);
        self.begin(self.look, null, motion.resize);

    }

    /// Treats a tiled window as free where it is, as when the pointer resizes it.
    pub fn loosen(self: *Window) void {

        if (self.tile == .free) return;

        self.tile = .free;
        self.reshape();
        self.tellState();

    }

    pub fn setFullscreen(self: *Window, on: bool) void {

        if (self.fullscreen == on) return;

        const output = self.output orelse return;

        server.pointer.letGo(self);

        if (on and self.tile == .free) self.restore = self.area;

        self.fullscreen = on;
        self.reshape();
        self.tellState();

        self.request(if (on) output.area() else if (self.tile == .free) self.restore.within(output.work()) else self.tile.zone(output.work()));
        self.glide();

        if (on) self.raise();

    }

    pub fn setMinimized(self: *Window, on: bool) void {

        if (self.minimized == on) return;

        const away = self.tucked();

        self.minimized = on;
        if (self.app == .x11) self.app.x11.surface.setMinimized(on);

        if (on) {

            if (self.workspace == server.workspaces.current) self.depart(away, motion.minimize) else self.updateVisible();
            server.seat.refocus();

        } else if (self.visible()) {

            self.begin(if (self.leaving) self.look else away, null, motion.minimize);

        }

    }

    /// How it looks once minimized: shrunk into the middle of its display's bottom edge, where the dock will be.
    fn tucked(self: *const Window) Look {

        const display = if (self.output) |output| output.area() else self.area;
        const middle = display.x + @divFloor(display.width, 2);

        return self.rest().shrunk(motion.minimize_scale, tile.float(middle), tile.float(display.bottom())).faded(0);

    }

    /// Moves to the display beside its own, keeping its tile.
    pub fn cross(self: *Window, to: *Output, as: Tile) void {

        const from = self.output orelse return;
        const look = self.look;
        const old = from.work();
        const new = to.work();

        server.pointer.letGo(self);

        self.shift(new.x - old.x, new.y - old.y);
        self.setOutput(to);
        self.forgetHome();

        if (as != .free and !self.frame.shape.fixed) {

            self.tile = as;
            self.reshape();
            self.tellState();

        }

        self.settle();
        self.look = look;
        self.glide();

    }

    /// Moves it, and everywhere it may go back to, by this much.
    pub fn shift(self: *Window, x: i32, y: i32) void {

        self.area.x += x;
        self.area.y += y;
        self.restore.x += x;
        self.restore.y += y;

        if (self.right) |*right| right.* += x;
        if (self.bottom) |*bottom| bottom.* += y;

    }

    /// Takes its place again after displays or their sizes change.
    pub fn settle(self: *Window) void {

        const output = self.output orelse return;

        self.frame.scale = output.wlr_output.scale;

        if (self.fullscreen) {

            self.request(output.area());

        } else if (self.tile != .free) {

            self.request(self.tile.zone(output.work()));

        } else {

            const work = output.work();
            const bounds = work.grown(-reach);
            const lost = self.area.right() < bounds.x or self.area.x > bounds.right() or self.area.y < work.y or self.area.y > bounds.bottom();

            if (lost or self.area.width > work.width or self.area.height > work.height) self.request(self.area.within(work)) else self.place();

        }

        self.arrange(self.rest());

    }

    pub fn setOutput(self: *Window, output: ?*Output) void {

        if (self.output == output) return;

        self.output = output;

        if (output) |display| self.frame.scale = display.wlr_output.scale;
        if (self.transition == null) self.arrange(self.rest());

    }

    pub fn forgetHome(self: *Window) void {

        if (self.home) |name| gpa.free(name);
        self.home = null;

    }

    /// Moves to `workspace` with its dialogs, without showing or hiding it.
    pub fn join(self: *Window, workspace: *Workspace) void {

        if (self.workspace != workspace) {

            self.workspace.windows -= 1;
            workspace.windows += 1;
            self.workspace = workspace;

        }

        for (server.stack.items) |other| {

            if (other.parent() == self) other.join(workspace);

        }

    }

    /// Brings it above other windows, with its dialogs above it.
    pub fn raise(self: *Window) void {

        self.frame.tree.node.raiseToTop();

        const at = std.mem.indexOfScalar(*Window, server.stack.items, self).?;

        _ = server.stack.orderedRemove(at);
        server.stack.appendAssumeCapacity(self);

        if (self.app == .x11) self.app.x11.surface.restack(null, .above);

        // Raising changes the order, so find the dialogs one at a time, in the order they were.
        var left = server.stack.items.len - 1;
        var index: usize = 0;

        while (left > 0) : (left -= 1) {

            const other = server.stack.items[index];

            if (other.parent() == self) other.raise() else index += 1;

        }

    }

    // How it looks.

    /// The app's surfaces changed.
    pub fn committed(self: *Window) void {

        // A free window is as large as its app draws it.
        if (self.tile == .free and !self.fullscreen and self.settled()) {

            const shown = self.picture();
            const size = self.frame.insets().around(.{ .width = shown.width, .height = shown.height });

            if (size.width != self.area.width or size.height != self.area.height) {

                self.area.width = size.width;
                self.area.height = size.height;

                if (self.right) |right| self.area.x = right - size.width;
                if (self.bottom) |bottom| self.area.y = bottom - size.height;

            }

        }

        const fixed = self.limits().fixed();

        if (fixed != self.frame.shape.fixed) self.reshape();

        self.arrange(if (self.transition) |change| change.look(self.rest(), server.now()) else self.rest());

    }

    /// Works out its frame again after its state changes.
    pub fn reshape(self: *Window) void {

        const titled = switch (self.app) {

            .wayland => |app| app.titled(),
            .x11 => |app| app.titled(),

        };

        // X11 apps without a title bar are often splash screens or games, which mean to be plain rectangles.
        const plain = self.app == .x11 and !titled;

        self.frame.shape = .{

            .titled = titled,
            .rounded = !plain and self.tile == .free,
            .shadowed = !plain and self.tile != .full,
            .active = server.seat.focused == self,
            .fixed = self.limits().fixed(),
            .fullscreen = self.fullscreen,

        };

    }

    pub fn setActive(self: *Window, active: bool) void {

        self.frame.shape.active = active;

        switch (self.app) {

            .wayland => |app| _ = app.toplevel.setActivated(active),
            .x11 => |app| app.surface.activate(active),

        }

        self.redraw();

    }

    pub fn setHot(self: *Window, control: ?@import("frame.zig").Control) void {

        if (self.frame.hot == control) return;

        self.frame.hot = control;
        self.redraw();

    }

    pub fn redraw(self: *Window) void {

        self.arrange(self.look);

    }

    fn tellState(self: *Window) void {

        switch (self.app) {

            .wayland => |app| app.tellState(self.tile, self.fullscreen),
            .x11 => |app| {

                app.surface.setMaximized(self.tile == .full, self.tile == .full);
                app.surface.setFullscreen(self.fullscreen);

            },

        }

    }

    pub fn rest(self: *const Window) Look {

        return .{

            .x = tile.float(self.area.x),
            .y = tile.float(self.area.y),
            .width = tile.float(self.area.width),
            .height = tile.float(self.area.height),

        };

    }

    /// Moves to rest from how it looks now, if anyone can see it.
    fn glide(self: *Window) void {

        if (self.visible()) self.begin(self.look, null, motion.resize) else self.updateVisible();

    }

    /// Starts moving to `to`, or to rest, from `from`.
    pub fn begin(self: *Window, from: Look, to: ?Look, length: i64) void {

        self.leaving = false;

        self.transition = .{

            .from = from,
            .to = to,
            .start = server.now(),
            .length = length,

        };

        self.frame.tree.node.setEnabled(true);
        self.suspendApp(false);
        self.arrange(from);

        server.wake();

    }

    /// Leaves the screen by way of `to`.
    pub fn depart(self: *Window, to: Look, length: i64) void {

        server.pointer.letGo(self);

        self.begin(self.look, to, length);
        self.leaving = true;

    }

    /// Whether nothing behind it can show, now that it is fullscreen.
    pub fn fillsDisplay(self: *const Window) bool {

        if (!self.fullscreen or self.transition != null) return false;

        const shown = self.picture();
        if (shown.width != self.area.width or shown.height != self.area.height) return false;

        var box = pixman.Box32{

            .x1 = shown.x,
            .y1 = shown.y,
            .x2 = shown.x + shown.width,
            .y2 = shown.y + shown.height,

        };

        return self.mainSurface().opaque_region.containsRectangle(&box) == .in;

    }

    /// Shows or hides it at once.
    pub fn updateVisible(self: *Window) void {

        self.transition = null;
        self.leaving = false;

        self.frame.tree.node.setEnabled(self.visible());
        self.suspendApp(!self.visible());
        self.arrange(self.rest());

    }

    /// Tells the app whether anyone can see it, so that it may stop drawing.
    fn suspendApp(self: *Window, hidden: bool) void {

        if (self.app == .wayland) _ = self.app.wayland.toplevel.setSuspended(hidden);

    }

    /// Moves the change under way on to `now`; true while there is more to come.
    pub fn animate(self: *Window, now: i64) bool {

        const change = self.transition orelse return false;

        if (!change.done(now)) {

            self.arrange(change.look(self.rest(), now));
            return true;

        }

        self.updateVisible();

        return false;

    }

    fn arrange(self: *Window, look: Look) void {

        self.look = look;
        self.frame.arrange(look);

        const shown = self.picture();
        if (shown.width <= 0 or shown.height <= 0) return;

        const insets = self.frame.insets();
        const space = insets.inside(self.area);
        const settled_now = self.settled();

        // Once the app has caught up, its content keeps its own size, cut to the frame. Until then it is stretched to fill it.
        const clip = wlr.Box{

            .x = shown.x,
            .y = shown.y,
            .width = if (settled_now) @min(shown.width, space.width) else shown.width,
            .height = if (settled_now) @min(shown.height, space.height) else shown.height,

        };

        const wide = look.width - tile.float(insets.left + insets.right);
        const tall = look.height - tile.float(insets.top + insets.bottom);

        const left = scaled(insets.left, look.scale);
        const top = scaled(insets.top, look.scale);

        if (self.app == .wayland) self.surfaces.node.subsurfaceTreeSetClip(&clip);

        content.arrange(self.surfaces, left, top, .{

            .clip = clip,
            .across = look.scale * @max(wide, 1) / tile.float(if (settled_now) space.width else clip.width),
            .down = look.scale * @max(tall, 1) / tile.float(if (settled_now) space.height else clip.height),
            .opacity = look.opacity,
            .corners = self.corners(look.scale),

        });

        self.popups.node.setPosition(left, top);

    }

    /// What the frame cuts from the corners of its content.
    pub fn corners(self: *const Window, scale: f64) fx.Corners {

        const radius = self.frame.radius();

        if (!self.frame.shape.titled) return .all(scaled(radius, scale));

        const curve = fx.Corners.clamp(scaled(radius - theme.border, scale));

        return .{

            .bottom_right = curve,
            .bottom_left = curve,

        };

    }

};

/// A closed window's last picture, on its way out.
pub const Ghost = struct {

    frame: Frame,
    still: content.Still,
    clip: wlr.Box,
    corners: fx.Corners,
    transition: Transition,

    /// Takes over the frame of `window`.
    pub fn of(window: *Window) !Ghost {

        const tree = window.frame.tree;
        const look = window.look;
        const space = window.inner();
        const insets = window.frame.insets();

        // Unmapping has already hidden the surfaces.
        window.surfaces.node.setEnabled(true);

        // The picture is taken of the window at rest.
        if (window.transition != null) window.arrange(window.rest());

        const still = try content.Still.take(tree, window.surfaces);

        window.surfaces.node.destroy();
        window.popups.node.destroy();

        return .{

            .frame = window.frame,
            .still = still,
            .clip = .{

                .x = insets.left,
                .y = insets.top,
                .width = space.width,
                .height = space.height,

            },
            .corners = window.corners(1),
            .transition = .{

                .from = look,
                .to = look.zoomed(motion.close_scale).faded(0),
                .start = server.now(),
                .length = motion.close,

            },

        };

    }

    /// Moves it on to `now`; false once it is gone.
    pub fn animate(self: *Ghost, now: i64) bool {

        if (self.transition.done(now)) {

            self.still.deinit();
            self.frame.destroy();

            return false;

        }

        const look = self.transition.look(self.transition.from, now);
        const insets = self.frame.insets();

        self.frame.arrange(look);

        self.still.arrange(scaled(insets.left, look.scale), scaled(insets.top, look.scale), .{

            .clip = self.clip,
            .across = look.scale,
            .down = look.scale,
            .opacity = look.opacity,
            .corners = self.corners,

        });

        return true;

    }

};

fn scaled(length: i32, scale: f64) i32 {

    return @import("frame.zig").scaled(tile.float(length), scale);

}

/// A length from an app, brought into a range that is safe to reckon with.
fn bounded(length: i32) i32 {

    return std.math.clamp(length, 0, most);

}
