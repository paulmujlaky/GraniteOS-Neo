//! Apps that speak X11, through Xwayland.

const std = @import("std");

const tile = @import("tile.zig");

const Area = tile.Area;
const Window = @import("window.zig").Window;

const wl = @import("wayland").server.wl;
const wlr = @import("wlroots");

const server = &@import("server.zig").server;

const gpa = std.heap.c_allocator;

pub const X11Window = struct {

    surface: *wlr.XwaylandSurface,

    /// Set while the app shows it as a window.
    window: ?*Window = null,

    /// Set while the app shows it as a menu or tooltip, which it places itself.
    overlay: ?*wlr.SceneTree = null,

    associate: wl.Listener(void) = .init(onAssociate),
    dissociate: wl.Listener(void) = .init(onDissociate),
    destroy: wl.Listener(void) = .init(onDestroy),

    commit: wl.Listener(*wlr.Surface) = .init(onCommit),
    map: wl.Listener(void) = .init(onMap),
    unmap: wl.Listener(void) = .init(onUnmap),

    request_configure: wl.Listener(*wlr.XwaylandSurface.event.Configure) = .init(onConfigure),
    request_move: wl.Listener(void) = .init(onMove),
    request_resize: wl.Listener(*wlr.XwaylandSurface.event.Resize) = .init(onResize),
    request_maximize: wl.Listener(void) = .init(onMaximize),
    request_fullscreen: wl.Listener(void) = .init(onFullscreen),
    request_minimize: wl.Listener(*wlr.XwaylandSurface.event.Minimize) = .init(onMinimize),
    request_activate: wl.Listener(void) = .init(onActivate),

    set_title: wl.Listener(void) = .init(onTitle),
    set_decorations: wl.Listener(void) = .init(onDecorations),
    set_geometry: wl.Listener(void) = .init(onGeometry),
    set_override_redirect: wl.Listener(void) = .init(onOverrideRedirect),

    pub fn create(surface: *wlr.XwaylandSurface) !void {

        const self = try gpa.create(X11Window);

        self.* = .{ .surface = surface };
        surface.data = self;

        inline for (lasting) |name| @field(surface.events, name).add(&@field(self, name));

    }

    /// Events heard for as long as the X11 window exists.
    const lasting = .{

        "associate",
        "dissociate",
        "destroy",
        "request_configure",
        "request_move",
        "request_resize",
        "request_maximize",
        "request_fullscreen",
        "request_minimize",
        "request_activate",
        "set_title",
        "set_decorations",
        "set_geometry",
        "set_override_redirect",

    };

    pub fn from(surface: *wlr.XwaylandSurface) ?*X11Window {

        return @ptrCast(@alignCast(surface.data));

    }

    /// Whether the compositor draws its title bar.
    pub fn titled(self: *const X11Window) bool {

        const wish = self.surface.decorations;

        return !wish.no_border and !wish.no_title;

    }

    /// Puts its content at `area`.
    pub fn place(self: *X11Window, area: Area) void {

        self.surface.configure(

            std.math.lossyCast(i16, area.x),
            std.math.lossyCast(i16, area.y),
            std.math.lossyCast(u16, @max(area.width, 1)),
            std.math.lossyCast(u16, @max(area.height, 1)),

        );

    }

    /// Whether the app has drawn itself at the size of `area`.
    pub fn settled(self: *const X11Window, area: Area) bool {

        const state = &self.surface.surface.?.current;

        // A size the app was not asked for is one it chose, which a free window takes.
        if (self.surface.width != area.width or self.surface.height != area.height) return true;

        return state.width == area.width and state.height == area.height;

    }

    fn onAssociate(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("associate", listener);
        const surface = self.surface.surface.?;

        surface.events.commit.add(&self.commit);
        surface.events.map.add(&self.map);
        surface.events.unmap.add(&self.unmap);

    }

    fn onDissociate(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("dissociate", listener);

        self.commit.link.remove();
        self.map.link.remove();
        self.unmap.link.remove();

    }

    fn onDestroy(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("destroy", listener);

        inline for (lasting) |name| @field(self, name).link.remove();

        self.surface.data = null;
        gpa.destroy(self);

    }

    fn onCommit(listener: *wl.Listener(*wlr.Surface), _: *wlr.Surface) void {

        const self: *X11Window = @fieldParentPtr("commit", listener);

        if (self.window) |window| window.committed();

    }

    fn onMap(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("map", listener);

        self.show() catch self.surface.close();

    }

    fn show(self: *X11Window) !void {

        const surface = self.surface;
        const main = surface.surface.?;

        if (surface.override_redirect) {

            const tree = try server.overlays.createSceneSubsurfaceTree(main);

            tree.node.setPosition(surface.x, surface.y);
            self.overlay = tree;

            if (surface.overrideRedirectWantsFocus()) server.seat.borrow(main);

            return;

        }

        const window = try Window.create(.{ .x11 = self }, main);

        // The scene lays the content out on each commit, which ours must come after.
        self.commit.link.remove();
        main.events.commit.add(&self.commit);

        self.window = window;
        window.open(surface.width, surface.height, surface.fullscreen, surface.maximized_horz and surface.maximized_vert);

    }

    fn onUnmap(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("unmap", listener);

        self.hide();

    }

    fn hide(self: *X11Window) void {

        if (self.overlay) |tree| {

            self.overlay = null;
            tree.node.destroy();
            server.seat.giveBack(self.surface.surface.?);

        }

        if (self.window) |window| {

            self.window = null;
            window.close();

        }

    }

    fn onConfigure(_: *wl.Listener(*wlr.XwaylandSurface.event.Configure), event: *wlr.XwaylandSurface.event.Configure) void {

        const self = from(event.surface).?;

        // Before it shows, and for menus, the app may be wherever it likes.
        const window = self.window orelse return self.surface.configure(event.x, event.y, event.width, event.height);

        const area = window.inner();

        // After that it may only change the size of a free window.
        if (window.tile != .free or window.fullscreen) return self.place(area);

        self.place(.{

            .x = area.x,
            .y = area.y,
            .width = event.width,
            .height = event.height,

        });

    }

    fn onMove(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("request_move", listener);

        if (self.window) |window| server.pointer.askMove(window);

    }

    fn onResize(listener: *wl.Listener(*wlr.XwaylandSurface.event.Resize), event: *wlr.XwaylandSurface.event.Resize) void {

        const self: *X11Window = @fieldParentPtr("request_resize", listener);

        if (self.window) |window| server.pointer.askResize(window, @bitCast(event.edges));

    }

    fn onMaximize(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("request_maximize", listener);

        if (self.window) |window| window.snap(if (self.surface.maximized_horz and self.surface.maximized_vert) .full else .free);

    }

    fn onFullscreen(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("request_fullscreen", listener);

        if (self.window) |window| window.setFullscreen(self.surface.fullscreen);

    }

    fn onMinimize(listener: *wl.Listener(*wlr.XwaylandSurface.event.Minimize), event: *wlr.XwaylandSurface.event.Minimize) void {

        const self: *X11Window = @fieldParentPtr("request_minimize", listener);

        if (self.window) |window| window.setMinimized(event.minimize);

    }

    fn onActivate(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("request_activate", listener);

        // X11 has no proof that the user asked, so another app may not take over, only the one already in use.
        const window = self.window orelse return;
        const focused = server.seat.focused orelse return server.reveal(window);

        if (focused.app == .x11 and focused.app.x11.surface.pid == self.surface.pid) server.reveal(window);

    }

    fn onTitle(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("set_title", listener);
        const window = self.window orelse return;

        window.frame.label.set(window.title());
        window.redraw();

    }

    fn onDecorations(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("set_decorations", listener);
        const window = self.window orelse return;

        window.reshape();
        window.settle();

    }

    fn onGeometry(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("set_geometry", listener);

        if (self.overlay) |tree| tree.node.setPosition(self.surface.x, self.surface.y);

    }

    fn onOverrideRedirect(listener: *wl.Listener(void)) void {

        const self: *X11Window = @fieldParentPtr("set_override_redirect", listener);

        // A window that turns into a menu, or back, comes in again as the other.
        if (self.window == null and self.overlay == null) return;

        self.hide();
        self.show() catch self.surface.close();

    }

};
