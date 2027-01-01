//! The pointer: what is under it, what it drags, and which app hears of it.

const std = @import("std");

const tile = @import("tile.zig");

const Area = tile.Area;
const Control = @import("frame.zig").Control;
const Guide = @import("guide.zig").Guide;
const Tile = tile.Tile;
const Window = @import("window.zig").Window;

const pixman = @import("pixman");
const wl = @import("wayland").server.wl;
const wlr = @import("wlroots");

const server = &@import("server.zig").server;

const gpa = std.heap.c_allocator;

/// The invisible band outside a window that takes its edges, and how far the band reaches inside.
const grip = 8;
const hold = 3;

/// How far along an edge from a corner the band takes both edges.
const corner = 20;

/// How far the pointer goes before it pulls a window out of its tile.
const slack = 8;

/// Most milliseconds between the clicks of a double-click.
const double_click = 400;

const button_left = 0x110;

const cursor_size = 24;

/// A part of a window.
const Part = union(enum) {

    content,
    title,
    control: Control,
    edge: wlr.Edges,

};

const Hit = struct {

    window: ?*Window = null,
    part: Part = .content,

    /// The app's surface there, and the point on it.
    surface: ?*wlr.Surface = null,
    x: f64 = 0,
    y: f64 = 0,

};

/// What a held button is doing to a window.
const Grab = union(enum) {

    none,

    /// Dragging it by a point this far from its corner.
    move: struct {

        window: *Window,
        x: f64,
        y: f64,

        /// Where the pointer was when it took hold.
        start_x: f64,
        start_y: f64,
        aim: Tile = .free,

    },

    resize: struct {

        window: *Window,
        edges: wlr.Edges,
        origin: Area,
        start_x: f64,
        start_y: f64,

    },

    /// Holding a title bar control, which acts on release.
    press: struct {

        window: *Window,
        control: Control,

    },

    /// Holding a button in an app, which then hears of the pointer wherever it goes. The point is the app's origin.
    app: struct {

        surface: *wlr.Surface,
        x: f64,
        y: f64,

    },

    fn of(self: Grab) ?*Window {

        return switch (self) {

            .none, .app => null,
            inline else => |held| held.window,

        };

    }

};

pub const Pointer = struct {

    cursor: *wlr.Cursor,
    images: *wlr.XcursorManager,
    guide: Guide,

    relative: *wlr.RelativePointerManagerV1,
    constraints: *wlr.PointerConstraintsV1,

    grab: Grab = .none,

    /// The window whose title bar control is lit.
    hot: ?*Window = null,

    /// Whether the cursor's image is ours rather than an app's.
    ours: bool = false,

    /// The last press on a title bar, to spot a double-click.
    clicked: ?*Window = null,
    clicked_at: u32 = 0,

    /// The app's hold on the pointer that is in force, as games take.
    constraint: ?*Constraint = null,

    motion: wl.Listener(*wlr.Pointer.event.Motion) = .init(onMotion),
    motion_absolute: wl.Listener(*wlr.Pointer.event.MotionAbsolute) = .init(onMotionAbsolute),
    button: wl.Listener(*wlr.Pointer.event.Button) = .init(onButton),
    axis: wl.Listener(*wlr.Pointer.event.Axis) = .init(onAxis),
    frame: wl.Listener(*wlr.Cursor) = .init(onFrame),
    new_constraint: wl.Listener(*wlr.PointerConstraintV1) = .init(onConstraint),

    pub fn init(self: *Pointer) !void {

        const cursor = try wlr.Cursor.create();

        cursor.attachOutputLayout(server.layout);

        self.* = .{

            .cursor = cursor,
            .images = try wlr.XcursorManager.create(null, cursor_size),
            .guide = try Guide.create(server.windows),
            .relative = try wlr.RelativePointerManagerV1.create(server.wl_server),
            .constraints = try wlr.PointerConstraintsV1.create(server.wl_server),

        };

        cursor.events.motion.add(&self.motion);
        cursor.events.motion_absolute.add(&self.motion_absolute);
        cursor.events.button.add(&self.button);
        cursor.events.axis.add(&self.axis);
        cursor.events.frame.add(&self.frame);

        self.constraints.events.new_constraint.add(&self.new_constraint);

        self.show("default");

    }

    pub fn deinit(self: *Pointer) void {

        inline for (.{ "motion", "motion_absolute", "button", "axis", "frame", "new_constraint" }) |name| @field(self, name).link.remove();

        self.cursor.destroy();
        self.images.destroy();

    }

    /// Lets go of a window that is going away.
    pub fn forget(self: *Pointer, window: *Window) void {

        if (self.grab.of() == window) {

            self.grab = .none;
            self.guide.clear();

        }

        if (self.hot == window) self.hot = null;
        if (self.clicked == window) self.clicked = null;

    }

    /// Ends a drag of `window` that something else has overtaken, such as a shortcut.
    pub fn letGo(self: *Pointer, window: *Window) void {

        if (self.grab != .move and self.grab != .resize or self.grab.of() != window) return;

        if (self.grab == .resize and window.app == .wayland) _ = window.app.wayland.toplevel.setResizing(false);

        self.grab = .none;
        self.guide.clear();

    }

    fn show(self: *Pointer, name: [*:0]const u8) void {

        self.ours = true;
        self.cursor.setXcursor(self.images, name);

    }

    /// Finds what is at a point, from the top down.
    fn at(x: f64, y: f64) Hit {

        if (surfaceAt(server.overlays, x, y)) |found| return found;

        var index = server.stack.items.len;

        while (index > 0) {

            index -= 1;

            const window = server.stack.items[index];

            if (!window.visible()) continue;

            if (surfaceAt(window.popups, x, y)) |found| {

                var hit = found;

                hit.window = window;
                return hit;

            }

            if (partAt(window, x, y)) |part| {

                var hit = Hit{};

                if (part == .content) hit = surfaceAt(window.surfaces, x, y) orelse .{};

                hit.window = window;
                hit.part = part;

                return hit;

            }

        }

        return .{};

    }

    fn surfaceAt(tree: *wlr.SceneTree, x: f64, y: f64) ?Hit {

        var hit = Hit{};

        const node = tree.node.at(x, y, &hit.x, &hit.y) orelse return null;
        if (node.type != .buffer) return null;

        hit.surface = (wlr.SceneSurface.tryFromBuffer(wlr.SceneBuffer.fromNode(node)) orelse return null).surface;

        return hit;

    }

    fn partAt(window: *const Window, x: f64, y: f64) ?Part {

        const area = window.area;

        if (window.frame.controlAt(area, x, y)) |control| return .{ .control = control };

        const sizable = window.canResize() and window.tile == .free;

        if (!(if (sizable) area.grown(grip) else area).contains(x, y)) return null;

        if (sizable) {

            // Apps that draw their own frame keep what is inside it.
            const reach: i32 = if (window.frame.shape.titled) hold else 0;

            if (!area.grown(-reach).contains(x, y)) return .{ .edge = edgesAt(area, reach, x, y) };

        }

        return if (window.inner().contains(x, y)) .content else .title;

    }

    /// The edges held at a point of the band; near a corner, both.
    fn edgesAt(area: Area, reach: i32, x: f64, y: f64) wlr.Edges {

        const inner = area.grown(-reach);

        var edges = wlr.Edges{

            .left = x < tile.float(inner.x),
            .right = x >= tile.float(inner.right()),
            .top = y < tile.float(inner.y),
            .bottom = y >= tile.float(inner.bottom()),

        };

        if (edges.left or edges.right) {

            edges.top = y < tile.float(area.y + corner);
            edges.bottom = !edges.top and y >= tile.float(area.bottom() - corner);

        } else {

            edges.left = x < tile.float(area.x + corner);
            edges.right = !edges.left and x >= tile.float(area.right() - corner);

        }

        return edges;

    }

    // Motion.

    fn onMotion(listener: *wl.Listener(*wlr.Pointer.event.Motion), event: *wlr.Pointer.event.Motion) void {

        const self: *Pointer = @fieldParentPtr("motion", listener);

        self.relative.sendRelativeMotion(server.seat.wlr_seat, @as(u64, event.time_msec) * 1000, event.delta_x, event.delta_y, event.unaccel_dx, event.unaccel_dy);

        var x = event.delta_x;
        var y = event.delta_y;

        if (!self.allow(&x, &y)) return;

        self.cursor.move(event.device, x, y);
        self.moved(event.time_msec);

    }

    fn onMotionAbsolute(listener: *wl.Listener(*wlr.Pointer.event.MotionAbsolute), event: *wlr.Pointer.event.MotionAbsolute) void {

        const self: *Pointer = @fieldParentPtr("motion_absolute", listener);

        var x: f64 = undefined;
        var y: f64 = undefined;
        self.cursor.absoluteToLayoutCoords(event.device, event.x, event.y, &x, &y);

        x -= self.cursor.x;
        y -= self.cursor.y;

        // Virtual machines send positions where games expect movement.
        self.relative.sendRelativeMotion(server.seat.wlr_seat, @as(u64, event.time_msec) * 1000, x, y, x, y);

        if (!self.allow(&x, &y)) return;

        self.cursor.move(event.device, x, y);
        self.moved(event.time_msec);

    }

    /// Cuts a movement short where an app confines the pointer; false when the app has locked it in place.
    fn allow(self: *Pointer, x: *f64, y: *f64) bool {

        const held = (self.constraint orelse return true).constraint;
        const state = &server.seat.wlr_seat.pointer_state;

        if (self.grab != .none and self.grab != .app) return true;
        if (state.focused_surface != held.surface) return true;
        if (held.type == .locked) return false;

        var to_x: f64 = undefined;
        var to_y: f64 = undefined;

        if (wlr.region.confine(&held.region, state.sx, state.sy, state.sx + x.*, state.sy + y.*, &to_x, &to_y)) {

            x.* = to_x - state.sx;
            y.* = to_y - state.sy;

        }

        return true;

    }

    fn moved(self: *Pointer, time: u32) void {

        const x = self.cursor.x;
        const y = self.cursor.y;

        switch (self.grab) {

            .move => self.follow(),
            .resize => |held| {

                const across: i32 = @intFromFloat(x - held.start_x);
                const down: i32 = @intFromFloat(y - held.start_y);

                var area = held.origin;

                if (held.edges.left) {

                    area.x += across;
                    area.width -= across;

                }

                if (held.edges.top) {

                    area.y += down;
                    area.height -= down;

                }

                if (held.edges.right) area.width += across;
                if (held.edges.bottom) area.height += down;

                held.window.stretch(area, held.edges);

            },
            .press => |held| held.window.setHot(if (onControl(held.window, held.control, x, y)) held.control else null),
            .app => |held| {

                const seat = server.seat.wlr_seat;

                if (seat.drag == null and seat.pointer_state.focused_surface == held.surface) {

                    seat.pointerNotifyMotion(time, x - held.x, y - held.y);

                } else self.pass(time);

            },
            .none => self.pass(time),

        }

        server.seat.moveDragIcon();

    }

    /// Lights up what is under the pointer, and tells the app there.
    fn pass(self: *Pointer, time: u32) void {

        const seat = server.seat.wlr_seat;
        const x = self.cursor.x;
        const y = self.cursor.y;
        const hit = at(x, y);

        self.light(hit);

        if (hit.surface) |surface| {

            // The app sets its own image as the pointer enters.
            if (seat.pointer_state.focused_surface != surface) self.ours = false;

            seat.pointerNotifyEnter(surface, hit.x, hit.y);
            seat.pointerNotifyMotion(time, hit.x, hit.y);

        } else {

            seat.pointerNotifyClearFocus();

            self.show(switch (hit.part) {

                .edge => |edges| nameOf(edges),
                else => "default",

            });

        }

        self.constrain();

    }

    fn light(self: *Pointer, hit: Hit) void {

        const control: ?Control = if (hit.part == .control) hit.part.control else null;
        const window = if (control != null) hit.window else null;

        if (self.hot) |old| if (old != window) old.setHot(null);
        if (window) |new| new.setHot(control);

        self.hot = window;

    }

    /// Looks again at what is under the pointer, after windows rather than the pointer moved.
    pub fn refresh(self: *Pointer) void {

        if (self.grab == .none) self.pass(@truncate(@as(u64, @intCast(server.now()))));

    }

    fn onControl(window: *const Window, control: Control, x: f64, y: f64) bool {

        return window.frame.controlAt(window.area, x, y) == control;

    }

    // Buttons.

    fn onButton(listener: *wl.Listener(*wlr.Pointer.event.Button), event: *wlr.Pointer.event.Button) void {

        const self: *Pointer = @fieldParentPtr("button", listener);

        if (event.state == .pressed) self.press(event) else self.release(event);

    }

    fn press(self: *Pointer, event: *wlr.Pointer.event.Button) void {

        const seat = server.seat.wlr_seat;

        // Another button during a grab goes nowhere new.
        if (self.grab != .none) {

            if (self.grab == .app) _ = seat.pointerNotifyButton(event.time_msec, event.button, event.state);
            return;

        }

        const hit = at(self.cursor.x, self.cursor.y);

        // A press outside an app's menus closes them, before the keyboard goes elsewhere.
        if (seat.pointerHasGrab() and (hit.surface == null or hit.window != server.seat.focused)) seat.pointerEndGrab();

        if (hit.window) |window| server.seat.focus(window);

        if (hit.surface) |surface| {

            self.grab = .{

                .app = .{

                    .surface = surface,
                    .x = self.cursor.x - hit.x,
                    .y = self.cursor.y - hit.y,

                },

            };

            _ = seat.pointerNotifyButton(event.time_msec, event.button, event.state);
            return;

        }

        const window = hit.window orelse return;

        if (event.button != button_left) return;

        switch (hit.part) {

            .content => {},
            .control => |control| self.grab = .{ .press = .{ .window = window, .control = control } },
            .edge => |edges| self.startResize(window, edges),
            .title => {

                if (self.clicked == window and event.time_msec -% self.clicked_at < double_click) {

                    self.clicked = null;
                    window.snap(if (window.tile == .full) .free else .full);

                    return;

                }

                self.clicked = window;
                self.clicked_at = event.time_msec;
                self.startMove(window);

            },

        }

    }

    fn release(self: *Pointer, event: *wlr.Pointer.event.Button) void {

        const seat = server.seat.wlr_seat;
        const grab = self.grab;

        switch (grab) {

            .app => {

                _ = seat.pointerNotifyButton(event.time_msec, event.button, event.state);
                if (seat.pointer_state.button_count > 0) return;

            },
            .none => {

                // An app may still wait for a release whose press it heard.
                _ = seat.pointerNotifyButton(event.time_msec, event.button, event.state);

            },
            else => if (event.button != button_left) return,

        }

        self.grab = .none;

        switch (grab) {

            .move => |held| {

                held.window.drop();

                if (held.aim != .free) {

                    // The guide showed on the pointer's display, which need not be the one under most of the window.
                    if (server.outputAt(self.cursor.x, self.cursor.y)) |output| held.window.setOutput(output);

                    held.window.snap(held.aim);
                    self.guide.clear();

                }

            },
            .resize => |held| {

                if (held.window.app == .wayland) _ = held.window.app.wayland.toplevel.setResizing(false);
                held.window.forgetHome();

            },
            .press => |held| if (onControl(held.window, held.control, self.cursor.x, self.cursor.y)) switch (held.control) {

                .close => server.askClose(held.window),
                .maximize => held.window.snap(if (held.window.tile == .full) .free else .full),
                .minimize => held.window.setMinimized(true),

            },
            .app, .none => {},

        }

        self.pass(event.time_msec);

    }

    // Dragging windows.

    /// An app asks for a drag of its window, as its own title bar does.
    pub fn askMove(self: *Pointer, window: *Window) void {

        if (self.heldBy(window)) self.startMove(window);

    }

    pub fn askResize(self: *Pointer, window: *Window, edges: wlr.Edges) void {

        if (self.heldBy(window)) self.startResize(window, edges);

    }

    /// Whether a button went down in `window` and is still held.
    fn heldBy(self: *const Pointer, window: *const Window) bool {

        if (self.grab != .app) return false;

        // The surface may be gone by now, and during drag and drop the button belongs to that.
        const surface = server.seat.wlr_seat.pointer_state.focused_surface orelse return false;

        return surface == self.grab.app.surface and surface.getRootSurface() == window.mainSurface();

    }

    fn startMove(self: *Pointer, window: *Window) void {

        if (window.fullscreen) return;

        self.leaveApp();

        self.grab = .{

            .move = .{

                .window = window,
                .x = self.cursor.x - tile.float(window.area.x),
                .y = self.cursor.y - tile.float(window.area.y),
                .start_x = self.cursor.x,
                .start_y = self.cursor.y,

            },

        };

    }

    fn startResize(self: *Pointer, window: *Window, edges: wlr.Edges) void {

        if (!window.canResize()) return;

        self.leaveApp();
        window.loosen();

        if (window.app == .wayland) _ = window.app.wayland.toplevel.setResizing(true);

        self.grab = .{

            .resize = .{

                .window = window,
                .edges = edges,
                .origin = window.area,
                .start_x = self.cursor.x,
                .start_y = self.cursor.y,

            },

        };

        self.show(nameOf(edges));

    }

    /// Takes the pointer from the app under it for the length of a drag.
    fn leaveApp(self: *Pointer) void {

        server.seat.wlr_seat.pointerNotifyClearFocus();
        self.show("default");

    }

    /// Moves the dragged window along with the pointer.
    fn follow(self: *Pointer) void {

        const held = &self.grab.move;
        const window = held.window;
        const x = self.cursor.x;
        const y = self.cursor.y;

        if (window.tile != .free) {

            if (@abs(x - held.start_x) + @abs(y - held.start_y) < slack) return;

            // It goes back to its own size under the pointer, held at the same place along its title bar.
            const ratio = held.x / tile.float(window.area.width);

            held.x = ratio * tile.float(window.restore.width);
            window.tear(@intFromFloat(@round(x - held.x)), @intFromFloat(@round(y - held.y)));

        }

        const output = server.outputAt(x, y);

        // The title bar stays below the top of the display, where it can be reached.
        const top = if (output) |display| tile.float(display.work().y) else -std.math.inf(f64);

        window.drag(@intFromFloat(@round(x - held.x)), @intFromFloat(@round(@max(y - held.y, top))));

        const display = output orelse return;

        held.aim = if (window.frame.shape.fixed) .free else tile.aim(display.area(), x, y);
        self.guide.aim(window, if (held.aim == .free) null else held.aim.zone(display.work()));

    }

    // The rest.

    fn onAxis(_: *wl.Listener(*wlr.Pointer.event.Axis), event: *wlr.Pointer.event.Axis) void {

        server.seat.wlr_seat.pointerNotifyAxis(event.time_msec, event.orientation, event.delta, event.delta_discrete, event.source, event.relative_direction);

    }

    fn onFrame(_: *wl.Listener(*wlr.Cursor), _: *wlr.Cursor) void {

        server.seat.wlr_seat.pointerNotifyFrame();

    }

    /// Shows the image an app asks for, unless the pointer is not its own just now.
    pub fn wear(self: *Pointer, client: *wlr.Seat.Client) bool {

        return !self.ours and client == server.seat.wlr_seat.pointer_state.focused_client;

    }

    fn onConstraint(listener: *wl.Listener(*wlr.PointerConstraintV1), constraint: *wlr.PointerConstraintV1) void {

        const self: *Pointer = @fieldParentPtr("new_constraint", listener);

        Constraint.create(constraint) catch return;
        self.constrain();

    }

    /// Puts in force the hold of the app that has both the pointer and the keyboard, and ends any other.
    pub fn constrain(self: *Pointer) void {

        const seat = server.seat.wlr_seat;

        const wanted: ?*Constraint = found: {

            const surface = seat.pointer_state.focused_surface orelse break :found null;

            if (seat.keyboard_state.focused_surface != surface) break :found null;

            const constraint = self.constraints.constraintForSurface(surface, seat) orelse break :found null;

            break :found @ptrCast(@alignCast(constraint.data));

        };

        if (wanted == self.constraint) return;

        const old = self.constraint;
        self.constraint = wanted;

        // This may destroy the old one.
        if (old) |constraint| constraint.constraint.sendDeactivated();
        if (wanted) |constraint| constraint.constraint.sendActivated();

    }

};

const Constraint = struct {

    constraint: *wlr.PointerConstraintV1,
    destroy: wl.Listener(*wlr.PointerConstraintV1) = .init(onDestroy),

    fn create(constraint: *wlr.PointerConstraintV1) !void {

        const self = try gpa.create(Constraint);

        self.* = .{ .constraint = constraint };

        constraint.data = self;
        constraint.events.destroy.add(&self.destroy);

    }

    fn onDestroy(listener: *wl.Listener(*wlr.PointerConstraintV1), _: *wlr.PointerConstraintV1) void {

        const self: *Constraint = @fieldParentPtr("destroy", listener);

        if (server.pointer.constraint == self) server.pointer.constraint = null;

        self.destroy.link.remove();
        gpa.destroy(self);

    }

};

/// The cursor for dragging `edges`.
fn nameOf(edges: wlr.Edges) [*:0]const u8 {

    if (edges.top) return if (edges.left) "nw-resize" else if (edges.right) "ne-resize" else "n-resize";
    if (edges.bottom) return if (edges.left) "sw-resize" else if (edges.right) "se-resize" else "s-resize";
    if (edges.left) return "w-resize";
    if (edges.right) return "e-resize";

    return "default";

}
