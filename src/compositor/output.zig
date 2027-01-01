//! A display: its mode and scale, where it sits beside the others, and when it draws.

const std = @import("std");

const motion = @import("motion.zig");
const theme = @import("theme.zig");
const tile = @import("tile.zig");

const Area = tile.Area;

const wl = @import("wayland").server.wl;
const wlr = @import("wlroots");

const server = &@import("server.zig").server;

const gpa = std.heap.c_allocator;
const log = std.log.scoped(.output);

/// Dots per inch that suit a scale of 1, and the range scales are picked from, in quarters.
const plain_density = 110;
const most_scale = 3;

pub const Output = struct {

    wlr_output: *wlr.Output,
    scene_output: *wlr.SceneOutput,

    /// The bare desktop behind every window.
    backdrop: *wlr.SceneRect,

    /// Where it last was in the layout, which moves its windows along with it.
    spot: ?Area = null,

    /// Part of the layout, rather than switched off.
    placed: bool = false,

    /// Variable refresh failed on this display, so it is not tried again.
    fixed_rate: bool = false,

    frame: wl.Listener(*wlr.Output) = .init(onFrame),
    request_state: wl.Listener(*wlr.Output.event.RequestState) = .init(onRequestState),
    destroy: wl.Listener(*wlr.Output) = .init(onDestroy),

    pub fn create(wlr_output: *wlr.Output) !void {

        if (!wlr_output.initRender(server.allocator, server.renderer)) return error.RenderInitFailed;

        start(wlr_output);

        const self = try gpa.create(Output);
        errdefer gpa.destroy(self);

        const scene_output = try server.scene.createSceneOutput(wlr_output);
        errdefer scene_output.destroy();

        self.* = .{

            .wlr_output = wlr_output,
            .scene_output = scene_output,
            .backdrop = try server.desktop.createSceneRect(1, 1, &theme.desktop),

        };

        errdefer self.backdrop.node.destroy();

        try server.outputs.append(gpa, self);

        wlr_output.data = self;
        wlr_output.events.frame.add(&self.frame);
        wlr_output.events.request_state.add(&self.request_state);
        wlr_output.events.destroy.add(&self.destroy);

        self.add(null) catch log.err("no memory to place {s}", .{wlr_output.name});

    }

    pub fn from(wlr_output: *wlr.Output) ?*Output {

        return @ptrCast(@alignCast(wlr_output.data));

    }

    /// Switches a new display on, with its native resolution at the highest rate that works.
    fn start(wlr_output: *wlr.Output) void {

        const native = wlr_output.preferredMode();

        var fastest = native;

        if (native) |mode| {

            var modes = wlr_output.modes.iterator(.forward);

            while (modes.next()) |other| {

                if (other.width == mode.width and other.height == mode.height and other.refresh > fastest.?.refresh) fastest = other;

            }

        }

        for ([_]?*wlr.Output.Mode{ fastest, native }) |mode| {

            var state = wlr.Output.State.init();
            defer state.finish();

            state.setEnabled(true);

            if (mode) |choice| {

                state.setMode(choice);
                state.setScale(scaleOf(choice.width, choice.height, wlr_output.phys_width, wlr_output.phys_height));

            }

            if (wlr_output.commitState(&state)) return;

        }

        // It stays off until it is configured by hand.
        log.err("no working mode for {s}", .{wlr_output.name});

    }

    /// Places it in the layout, after the others unless `at` says where.
    pub fn add(self: *Output, at: ?struct { i32, i32 }) !void {

        if (!self.wlr_output.enabled) return;

        const fresh = !self.placed;
        self.placed = true;

        const spot = if (at) |point| try server.layout.add(self.wlr_output, point[0], point[1]) else try server.layout.addAuto(self.wlr_output);

        // A display already placed keeps its viewport, which follows the layout by itself.
        if (fresh) server.scene_layout.addOutput(spot, self.scene_output);
        if (fresh) self.welcome();

    }

    /// Takes it out of the layout, moving its windows to another display.
    pub fn remove(self: *Output) void {

        if (!self.placed) return;

        self.placed = false;

        const old = self.area();

        self.spot = null;
        server.layout.remove(self.wlr_output);

        const next = server.focusedOutput();

        for (server.stack.items) |window| {

            if (window.output != self) continue;

            if (window.home == null) window.home = gpa.dupeSentinel(u8, std.mem.span(self.wlr_output.name), 0) catch null;

            shift(window, old, if (next) |output| output.area() else old);
            window.setOutput(next);
            window.settle();

        }

    }

    /// Brings back the windows that were on this display before, and any left without one.
    fn welcome(self: *Output) void {

        for (server.stack.items) |window| {

            const ours = if (window.home) |name| std.mem.eql(u8, name, std.mem.span(self.wlr_output.name)) else false;

            if (!ours and window.output != null) continue;

            if (window.output) |output| shift(window, output.area(), self.area());

            if (ours) window.forgetHome();

            window.setOutput(self);
            window.settle();

        }

    }

    /// Keeps a window where it was relative to its display.
    fn shift(window: *@import("window.zig").Window, from_area: Area, to_area: Area) void {

        window.shift(to_area.x - from_area.x, to_area.y - from_area.y);

    }

    /// Where it is in the layout.
    pub fn area(self: *const Output) Area {

        var box: wlr.Box = undefined;
        server.layout.getBox(self.wlr_output, &box);

        return .{

            .x = box.x,
            .y = box.y,
            .width = box.width,
            .height = box.height,

        };

    }

    /// The part windows may fill. The shell will keep some of it for the top bar.
    pub fn work(self: *const Output) Area {

        return self.area();

    }

    /// Follows the layout after it changes.
    pub fn refit(self: *Output) void {

        const whole = self.area();

        if (self.spot) |old| for (server.stack.items) |window| {

            if (window.output == self) shift(window, old, whole);

        };

        self.spot = whole;

        self.backdrop.node.setPosition(whole.x, whole.y);
        self.backdrop.setSize(@max(whole.width, 1), @max(whole.height, 1));

    }

    /// Lets the refresh rate follow a fullscreen app, and holds it steady otherwise, since some displays flicker when it varies.
    fn setRate(self: *Output) void {

        const output = self.wlr_output;

        if (!output.adaptive_sync_supported or self.fixed_rate) return;

        const wanted = server.fullscreenOn(self) != null;

        if (wanted == (output.adaptive_sync_status == .enabled)) return;

        var state = wlr.Output.State.init();
        defer state.finish();

        state.setAdaptiveSyncEnabled(wanted);

        if (output.testState(&state) and output.commitState(&state)) return;

        log.warn("variable refresh failed on {s}", .{output.name});
        self.fixed_rate = true;

    }

    /// Leaves out what a fullscreen app hides, so that its frames may go straight to the display.
    fn skipHidden(self: *Output) void {

        const front = server.fullscreenOn(self);
        const alone = if (front) |window| window.fillsDisplay() else false;

        if (front) |window| if (window.frame.shape.filled != alone) {

            window.frame.shape.filled = alone;
            window.redraw();

        };

        self.backdrop.node.setEnabled(!alone);

        for (server.stack.items) |window| {

            if (window.output != self or window.transition != null or !window.visible()) continue;

            window.frame.tree.node.setEnabled(window == front or !alone);

        }

    }

    fn onFrame(listener: *wl.Listener(*wlr.Output), _: *wlr.Output) void {

        const self: *Output = @fieldParentPtr("frame", listener);

        server.animate();
        self.setRate();
        self.skipHidden();

        _ = self.scene_output.commit(null);

        var when = server.clock();
        self.scene_output.sendFrameDone(&when);

    }

    fn onRequestState(listener: *wl.Listener(*wlr.Output.event.RequestState), event: *wlr.Output.event.RequestState) void {

        const self: *Output = @fieldParentPtr("request_state", listener);

        _ = self.wlr_output.commitState(event.state);

    }

    fn onDestroy(listener: *wl.Listener(*wlr.Output), _: *wlr.Output) void {

        const self: *Output = @fieldParentPtr("destroy", listener);

        _ = server.outputs.orderedRemove(std.mem.indexOfScalar(*Output, server.outputs.items, self).?);

        self.remove();

        self.frame.link.remove();
        self.request_state.link.remove();
        self.destroy.link.remove();

        self.backdrop.node.destroy();
        self.wlr_output.data = null;

        gpa.destroy(self);

    }

};

/// The scale that makes things a comfortable size on a display of `width` by `height` pixels and `across` by `down` millimetres.
fn scaleOf(width: i32, height: i32, across: i32, down: i32) f32 {

    // Virtual displays and projectors give no size, or one that is only a ratio.
    if (across < 100 or down < 60) return 1;

    const pixels = std.math.hypot(tile.float(width), tile.float(height));
    const inches = std.math.hypot(tile.float(across), tile.float(down)) / 25.4;
    const quarters = @round(pixels / inches / plain_density * 4);

    return @floatCast(std.math.clamp(quarters / 4, 1, most_scale));

}
