//! Everything the compositor holds, and how windows, workspaces, and displays act on one another.

const std = @import("std");

const fx = @import("scenefx.zig");
const motion = @import("motion.zig");
const quartz = @import("quartz.zig");
const tile = @import("tile.zig");

const Arrow = tile.Arrow;
const Decoration = @import("wayland.zig").Decoration;
const Ghost = @import("window.zig").Ghost;
const KdeDecoration = @import("wayland.zig").KdeDecoration;
const Output = @import("output.zig").Output;
const Pointer = @import("pointer.zig").Pointer;
const Popup = @import("wayland.zig").Popup;
const Seat = @import("seat.zig").Seat;
const Toplevel = @import("wayland.zig").Toplevel;
const Window = @import("window.zig").Window;
const Workspaces = @import("workspaces.zig").Workspaces;
const X11Window = @import("x11.zig").X11Window;

const wl = @import("wayland").server.wl;
const wlr = @import("wlroots");

const gpa = std.heap.c_allocator;
const log = std.log.scoped(.server);

/// The one compositor. It never moves, since listeners point into it.
pub var server: Server = undefined;

pub const Server = struct {

    wl_server: *wl.Server,
    session: ?*wlr.Session,
    backend: *wlr.Backend,
    renderer: *wlr.Renderer,
    allocator: *wlr.Allocator,
    compositor: *wlr.Compositor,

    scene: *wlr.Scene,
    scene_layout: *wlr.SceneOutputLayout,
    layout: *wlr.OutputLayout,

    /// Layers of the scene, from the bottom up.
    desktop: *wlr.SceneTree,
    windows: *wlr.SceneTree,
    overlays: *wlr.SceneTree,

    outputs: std.ArrayList(*Output) = .empty,
    workspaces: Workspaces,

    /// Every window from the bottom up, and from the last used back.
    stack: std.ArrayList(*Window) = .empty,
    recent: std.ArrayList(*Window) = .empty,
    ghosts: std.ArrayList(Ghost) = .empty,

    seat: Seat = undefined,
    pointer: Pointer = undefined,

    xwayland: ?*wlr.Xwayland = null,
    output_manager: *wlr.OutputManagerV1,
    security: *wlr.SecurityContextManagerV1,
    kde_decorations: *KdeDecoration.Manager,

    /// Run once started, and again on Ctrl+Alt+T, until there is a shell.
    command: ?[*:0]const u8 = null,

    /// A new renderer is on its way, after the last one was lost.
    rebuilding: bool = false,

    lost: wl.Listener(void) = .init(onLost),
    new_output: wl.Listener(*wlr.Output) = .init(onOutput),
    layout_change: wl.Listener(*wlr.OutputLayout) = .init(onLayoutChange),
    output_apply: wl.Listener(*wlr.OutputConfigurationV1) = .init(onOutputApply),
    output_test: wl.Listener(*wlr.OutputConfigurationV1) = .init(onOutputTest),

    new_toplevel: wl.Listener(*wlr.XdgToplevel) = .init(onToplevel),
    new_popup: wl.Listener(*wlr.XdgPopup) = .init(onPopup),
    new_decoration: wl.Listener(*wlr.XdgToplevelDecorationV1) = .init(onDecoration),
    new_kde_decoration: wl.Listener(*KdeDecoration.Wish) = .init(onKdeDecoration),
    request_activate: wl.Listener(*wlr.XdgActivationV1.event.RequestActivate) = .init(onActivate),

    x11_ready: wl.Listener(void) = .init(onX11Ready),
    new_x11_surface: wl.Listener(*wlr.XwaylandSurface) = .init(onX11Surface),

    pub fn init(self: *Server) !void {

        const wl_server = try wl.Server.create();
        errdefer wl_server.destroy();

        var session: ?*wlr.Session = null;

        const backend = try wlr.Backend.autocreate(wl_server.getEventLoop(), &session);
        const renderer = try fx.createRenderer(backend);
        const scene = try wlr.Scene.create();
        const layout = try wlr.OutputLayout.create(wl_server);

        quartz.init(scene);
        scene.restack_xwayland_surfaces = true;

        // Quartz blurs what lies behind it, which the scene must then draw even where a window hides it.
        scene.private.calculate_visibility = false;

        self.* = .{

            .wl_server = wl_server,
            .session = session,
            .backend = backend,
            .renderer = renderer,
            .allocator = try wlr.Allocator.autocreate(backend, renderer),
            .compositor = try wlr.Compositor.create(wl_server, 6, renderer),
            .scene = scene,
            .scene_layout = try scene.attachOutputLayout(layout),
            .layout = layout,
            .desktop = try scene.tree.createSceneTree(),
            .windows = try scene.tree.createSceneTree(),
            .overlays = try scene.tree.createSceneTree(),
            .workspaces = try Workspaces.init(gpa),
            .output_manager = try wlr.OutputManagerV1.create(wl_server),
            .security = try wlr.SecurityContextManagerV1.create(wl_server),
            .kde_decorations = try KdeDecoration.Manager.create(wl_server),

        };

        try self.offerProtocols();

        const shell = try wlr.XdgShell.create(wl_server, 6);
        const decorations = try wlr.XdgDecorationManagerV1.create(wl_server);
        const activation = try wlr.XdgActivationV1.create(wl_server);

        shell.events.new_toplevel.add(&self.new_toplevel);
        shell.events.new_popup.add(&self.new_popup);
        decorations.events.new_toplevel_decoration.add(&self.new_decoration);
        self.kde_decorations.events.new_decoration.add(&self.new_kde_decoration);
        activation.events.request_activate.add(&self.request_activate);

        renderer.events.lost.add(&self.lost);
        backend.events.new_output.add(&self.new_output);
        layout.events.change.add(&self.layout_change);
        self.output_manager.events.apply.add(&self.output_apply);
        self.output_manager.events.@"test".add(&self.output_test);

        try self.seat.init();
        try self.pointer.init();

        wl_server.setGlobalFilter(*Server, allows, self);

        // X11 apps are worth doing without, if Xwayland will not start.
        self.xwayland = wlr.Xwayland.create(wl_server, self.compositor, true) catch null;

        if (self.xwayland) |xwayland| {

            xwayland.events.ready.add(&self.x11_ready);
            xwayland.events.new_surface.add(&self.new_x11_surface);

        } else log.err("no Xwayland, so X11 apps will not run", .{});

    }

    /// Offers the protocols that need nothing more from us.
    fn offerProtocols(self: *Server) !void {

        const wl_server = self.wl_server;

        try self.renderer.initWlShm(wl_server);

        if (self.renderer.getTextureFormats(@intFromEnum(wlr.BufferCap.dmabuf)) != null) {

            const dmabuf = try wlr.LinuxDmabufV1.createWithRenderer(wl_server, 5, self.renderer);

            trustBuffers(dmabuf);
            self.scene.setLinuxDmabufV1(dmabuf);

        }

        // NVIDIA's driver needs explicit sync to draw without tearing between frames.
        if (self.renderer.features.timeline and self.backend.features.timeline) {

            _ = wlr.LinuxDrmSyncobjManagerV1.create(wl_server, 1, self.renderer.getDrmFd());

        }

        _ = try wlr.Subcompositor.create(wl_server);
        _ = try wlr.DataDeviceManager.create(wl_server);
        _ = try wlr.PrimarySelectionDeviceManagerV1.create(wl_server);
        _ = try wlr.Viewporter.create(wl_server);
        _ = try wlr.FractionalScaleManagerV1.create(wl_server, 1);
        _ = try wlr.SinglePixelBufferManagerV1.create(wl_server);
        _ = try wlr.Presentation.create(wl_server, self.backend, 2);
        _ = try wlr.XdgOutputManagerV1.create(wl_server, self.layout);

    }

    pub fn deinit(self: *Server) void {

        if (self.xwayland) |xwayland| {

            self.x11_ready.link.remove();
            self.new_x11_surface.link.remove();
            xwayland.destroy();

        }

        self.wl_server.destroyClients();

        inline for (.{

            "lost",
            "new_output",
            "layout_change",
            "output_apply",
            "output_test",
            "new_toplevel",
            "new_popup",
            "new_decoration",
            "new_kde_decoration",
            "request_activate",

        }) |name| @field(self, name).link.remove();

        self.seat.deinit();

        // Displays look for the pointer as they go.
        self.backend.destroy();
        self.pointer.deinit();

        self.scene.tree.node.destroy();
        self.allocator.destroy();
        self.renderer.destroy();
        self.wl_server.destroy();

    }

    /// Hides controls over the whole desktop from sandboxed apps.
    fn allows(client: *const wl.Client, global: *const wl.Global, self: *Server) bool {

        if (global != self.output_manager.global and global != self.security.global) return true;

        return self.security.lookupClient(client) == null;

    }

    // Time.

    pub fn clock(_: *const Server) std.posix.timespec {

        var time: std.posix.timespec = undefined;
        _ = std.c.clock_gettime(.MONOTONIC, &time);

        return time;

    }

    /// Milliseconds on a clock that only runs forwards.
    pub fn now(self: *const Server) i64 {

        const time = self.clock();

        return time.sec * 1000 + @divFloor(time.nsec, 1_000_000);

    }

    /// Has every display draw again, for a change that begins now.
    pub fn wake(self: *Server) void {

        for (self.outputs.items) |output| output.wlr_output.scheduleFrame();

    }

    /// Moves everything in motion on to this moment.
    pub fn animate(self: *Server) void {

        const time = self.now();

        var moving = self.pointer.guide.animate(time);
        var moved = false;

        for (self.stack.items) |window| {

            moved = moved or window.transition != null;
            if (window.animate(time)) moving = true;

        }

        var index = self.ghosts.items.len;

        while (index > 0) {

            index -= 1;

            if (self.ghosts.items[index].animate(time)) moving = true else _ = self.ghosts.swapRemove(index);

        }

        if (moved) self.pointer.refresh();
        if (moving) self.wake();

    }

    /// Fades out the last picture of a window that is closing.
    pub fn leave(self: *Server, window: *Window) !void {

        try self.ghosts.ensureUnusedCapacity(gpa, 1);
        self.ghosts.appendAssumeCapacity(try Ghost.of(window));

        self.wake();

    }

    // Windows.

    pub fn askClose(_: *Server, window: *Window) void {

        switch (window.app) {

            .wayland => |app| app.toplevel.sendClose(),
            .x11 => |app| app.surface.close(),

        }

    }

    /// Does what Super and an arrow key ask of `window`.
    pub fn step(self: *Server, window: *Window, arrow: Arrow) void {

        if (window.fullscreen) return;

        switch (window.tile.step(arrow)) {

            .tile => |to| window.snap(to),
            .cross => |to| if (self.outputBeside(window.output, arrow)) |output| window.cross(output, to),
            .minimize => window.setMinimized(true),

        }

    }

    /// Shows `window` and gives it the keyboard, wherever it is.
    pub fn reveal(self: *Server, window: *Window) void {

        if (window.workspace != self.workspaces.current) {

            const from = self.workspaces.index(self.workspaces.current);
            const to = self.workspaces.index(window.workspace);

            self.switchWorkspace(@as(isize, @intCast(to)) - @as(isize, @intCast(from)), false);

        }

        window.setMinimized(false);
        self.seat.focus(window);

    }

    /// Goes `offset` workspaces along, taking the window in use with `carry`.
    pub fn switchWorkspace(self: *Server, offset: isize, carry: bool) void {

        const old = self.workspaces.current;
        const new = self.workspaces.neighbour(offset) orelse return;

        if (new == old) return;

        const slide: f64 = if (offset > 0) motion.slide else -motion.slide;

        if (carry) if (self.seat.focused) |window| {

            // A dialog brings the window it belongs to.
            var root = window;
            while (root.parent()) |owner| root = owner;

            root.join(new);

        };

        self.workspaces.current = new;

        for (self.stack.items) |window| {

            if (window.minimized) continue;

            if (window.workspace == old) {

                window.depart(window.look.moved(-slide, 0).faded(0), motion.workspace);

            } else if (window.workspace == new and (window.leaving or !window.frame.tree.node.enabled)) {

                window.begin(if (window.leaving) window.look else window.rest().moved(slide, 0).faded(0), null, motion.workspace);

            }

        }

        self.workspaces.tidy();
        self.seat.refocus();

    }

    // Displays.

    pub fn outputAt(self: *Server, x: f64, y: f64) ?*Output {

        return Output.from(self.layout.outputAt(x, y) orelse return null);

    }

    /// The display in use: the one with the pointer, or any at all.
    pub fn focusedOutput(self: *Server) ?*Output {

        if (self.outputAt(self.pointer.cursor.x, self.pointer.cursor.y)) |output| return output;

        for (self.outputs.items) |output| {

            if (output.placed) return output;

        }

        return null;

    }

    pub fn outputBeside(self: *Server, output: ?*Output, arrow: Arrow) ?*Output {

        const from = output orelse return null;
        const area = from.area();

        const next = self.layout.adjacentOutput(switch (arrow) {

            .left => .left,
            .right => .right,
            .up => .up,
            .down => .down,

        }, from.wlr_output, tile.float(area.x + @divFloor(area.width, 2)), tile.float(area.y + @divFloor(area.height, 2)));

        return Output.from(next orelse return null);

    }

    /// The fullscreen window in view on `output`, if it is the one in front there.
    pub fn fullscreenOn(self: *Server, output: *Output) ?*Window {

        var index = self.stack.items.len;

        while (index > 0) {

            index -= 1;

            const window = self.stack.items[index];

            if (window.output == output and window.visible()) return if (window.fullscreen) window else null;

        }

        return null;

    }

    fn onOutput(_: *wl.Listener(*wlr.Output), wlr_output: *wlr.Output) void {

        Output.create(wlr_output) catch |err| log.err("could not use display {s}: {t}", .{ wlr_output.name, err });

    }

    fn onLayoutChange(listener: *wl.Listener(*wlr.OutputLayout), _: *wlr.OutputLayout) void {

        const self: *Server = @fieldParentPtr("layout_change", listener);

        for (self.outputs.items) |output| {

            if (output.placed) output.refit();

        }

        for (self.stack.items) |window| {

            const output = window.output orelse continue;

            if (output.placed) window.settle();

        }

        self.publishOutputs() catch log.err("no memory to describe the displays", .{});

    }

    /// Tells display settings how things stand.
    fn publishOutputs(self: *Server) !void {

        const configuration = try wlr.OutputConfigurationV1.create();
        errdefer configuration.destroy();

        for (self.outputs.items) |output| {

            const head = try wlr.OutputConfigurationV1.Head.create(configuration, output.wlr_output);

            if (!output.placed) continue;

            const area = output.area();

            head.state.x = area.x;
            head.state.y = area.y;

        }

        self.output_manager.setConfiguration(configuration);

    }

    fn onOutputTest(listener: *wl.Listener(*wlr.OutputConfigurationV1), configuration: *wlr.OutputConfigurationV1) void {

        const self: *Server = @fieldParentPtr("output_test", listener);

        self.configureOutputs(configuration, false);

    }

    fn onOutputApply(listener: *wl.Listener(*wlr.OutputConfigurationV1), configuration: *wlr.OutputConfigurationV1) void {

        const self: *Server = @fieldParentPtr("output_apply", listener);

        self.configureOutputs(configuration, true);

    }

    fn configureOutputs(self: *Server, configuration: *wlr.OutputConfigurationV1, apply: bool) void {

        defer configuration.destroy();

        const states = configuration.buildState() catch return configuration.sendFailed();

        defer {

            for (states) |*state| state.base.finish();
            std.c.free(states.ptr);

        }

        const works = if (apply) self.backend.commit(states) else self.backend.@"test"(states);

        if (!works) return configuration.sendFailed();

        if (apply) {

            var heads = configuration.heads.iterator(.forward);

            while (heads.next()) |head| {

                const output = Output.from(head.state.output) orelse continue;

                if (!head.state.enabled) {

                    output.remove();
                    continue;

                }

                // A display coming back on has no place of its own yet, and settings then ask for the corner.
                const taken = !output.placed and self.outputAt(tile.float(head.state.x), tile.float(head.state.y)) != null;

                output.add(if (taken) null else .{ head.state.x, head.state.y }) catch log.err("no memory to place {s}", .{output.wlr_output.name});

            }

            // Scale alone does not change the layout's mind about where things are.
            onLayoutChange(&self.layout_change, self.layout);

        }

        configuration.sendSucceeded();

    }

    /// The graphics driver reset, as it may on waking from suspend.
    fn onLost(listener: *wl.Listener(void)) void {

        const self: *Server = @fieldParentPtr("lost", listener);

        if (self.rebuilding) return;

        log.warn("the graphics driver reset", .{});

        // The old renderer is still in the middle of telling us, so it cannot go yet.
        _ = self.wl_server.getEventLoop().addIdle(*Server, rebuild, self) catch return log.err("no memory to start drawing again", .{});

        self.rebuilding = true;

    }

    /// Replaces the renderer and everything made with it.
    fn rebuild(self: *Server) void {

        self.rebuilding = false;

        const renderer = fx.createRenderer(self.backend) catch return log.err("could not start drawing again", .{});

        const allocator = wlr.Allocator.autocreate(self.backend, renderer) catch {

            renderer.destroy();
            return log.err("could not start drawing again", .{});

        };

        const old_renderer = self.renderer;
        const old_allocator = self.allocator;

        self.lost.link.remove();
        renderer.events.lost.add(&self.lost);

        self.renderer = renderer;
        self.allocator = allocator;
        self.compositor.setRenderer(renderer);

        for (self.outputs.items) |output| {

            if (!output.wlr_output.initRender(allocator, renderer)) log.err("could not draw on {s} again", .{output.wlr_output.name});

        }

        old_allocator.destroy();
        old_renderer.destroy();

        self.wake();

    }

    // Apps.

    fn onToplevel(_: *wl.Listener(*wlr.XdgToplevel), toplevel: *wlr.XdgToplevel) void {

        Toplevel.create(toplevel) catch toplevel.base.resource.postNoMemory();

    }

    fn onPopup(_: *wl.Listener(*wlr.XdgPopup), popup: *wlr.XdgPopup) void {

        Popup.create(popup) catch popup.resource.postNoMemory();

    }

    fn onDecoration(_: *wl.Listener(*wlr.XdgToplevelDecorationV1), decoration: *wlr.XdgToplevelDecorationV1) void {

        Decoration.create(decoration) catch decoration.resource.postNoMemory();

    }

    fn onKdeDecoration(_: *wl.Listener(*KdeDecoration.Wish), decoration: *KdeDecoration.Wish) void {

        KdeDecoration.create(decoration) catch decoration.resource.postNoMemory();

    }

    /// Brings an app forward if the token it shows came from a click or key press in another app.
    fn onActivate(listener: *wl.Listener(*wlr.XdgActivationV1.event.RequestActivate), event: *wlr.XdgActivationV1.event.RequestActivate) void {

        const self: *Server = @fieldParentPtr("request_activate", listener);

        if (event.token.seat == null) return;

        const surface = wlr.XdgSurface.tryFromWlrSurface(event.surface) orelse return;
        if (surface.role != .toplevel) return;

        const toplevel = Toplevel.from(surface.role_data.toplevel orelse return) orelse return;

        if (toplevel.window) |window| self.reveal(window);

    }

    fn onX11Ready(listener: *wl.Listener(void)) void {

        const self: *Server = @fieldParentPtr("x11_ready", listener);
        const xwayland = self.xwayland orelse return;

        xwayland.setSeat(self.seat.wlr_seat);

        // What X11 apps show until they choose a cursor of their own.
        self.pointer.images.load(1) catch return;

        const cursor = self.pointer.images.getXcursor("default", 1) orelse return;
        const image = cursor.images[0];

        xwayland.setCursor(image.getBuffer(), @intCast(image.hotspot_x), @intCast(image.hotspot_y));

    }

    fn onX11Surface(_: *wl.Listener(*wlr.XwaylandSurface), surface: *wlr.XwaylandSurface) void {

        X11Window.create(surface) catch log.err("no memory for an X11 window", .{});

    }

    /// Runs the command given at the start, apart from the compositor.
    pub fn runCommand(self: *const Server) void {

        const command = self.command orelse return;

        run(&.{ "/bin/sh", "-c", command, null });

    }

    /// Runs a program that outlives nothing and is waited for by nobody.
    pub fn run(arguments: [*:null]const ?[*:0]const u8) void {

        const child = std.c.fork();

        if (child < 0) return log.err("could not start a program", .{});

        if (child > 0) {

            _ = std.c.waitpid(child, null, 0);
            return;

        }

        // A second fork leaves the program to the system to clean up after.
        if (std.c.fork() != 0) std.c._exit(0);

        // The event loop blocks the signals it handles, which programs would inherit.
        var none: std.c.sigset_t = undefined;
        _ = std.c.sigemptyset(&none);
        _ = std.c.sigprocmask(std.c.SIG.SETMASK, &none, null);

        ignorePipes(false);

        _ = std.c.setsid();
        _ = execvp(arguments[0].?, arguments);

        std.c._exit(127);

    }

    /// Keeps writing to an app that has gone away, as when it pastes, from ending the program.
    pub fn ignorePipes(ignore: bool) void {

        std.posix.sigaction(.PIPE, &.{

            .handler = .{ .handler = if (ignore) std.posix.SIG.IGN else std.posix.SIG.DFL },
            .mask = std.posix.sigemptyset(),
            .flags = 0,

        }, null);

    }

};

extern "c" fn execvp(file: [*:0]const u8, arguments: [*:null]const ?[*:0]const u8) c_int;

const TrustCallback = *const fn (attributes: *wlr.DmabufAttributes, data: ?*anyopaque) callconv(.c) bool;

extern fn wlr_linux_dmabuf_v1_set_check_dmabuf_callback(dmabuf: *wlr.LinuxDmabufV1, callback: TrustCallback, data: ?*anyopaque) void;

/// Drops the test wlroots makes of each app's graphics buffer. VMware's driver fails the test's clean-up, not the buffer, and the app would
/// be cut off for it. The renderer still refuses any buffer it cannot use. https://gitlab.freedesktop.org/wlroots/wlroots/-/issues/4071
fn trustBuffers(dmabuf: *wlr.LinuxDmabufV1) void {

    wlr_linux_dmabuf_v1_set_check_dmabuf_callback(dmabuf, struct {

        fn trust(_: *wlr.DmabufAttributes, _: ?*anyopaque) callconv(.c) bool {

            return true;

        }

    }.trust, null);

}
