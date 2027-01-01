//! Apps that speak Wayland: their windows, their pop-ups, and who draws their title bars.

const std = @import("std");

const tile = @import("tile.zig");

const Area = tile.Area;
const Window = @import("window.zig").Window;

const wl = @import("wayland").server.wl;
const wlr = @import("wlroots");

const server = &@import("server.zig").server;

const gpa = std.heap.c_allocator;

/// What each xdg surface's `data` points at.
const Owner = union(enum) {

    toplevel: *Toplevel,
    popup: *Popup,

    fn of(surface: *wlr.XdgSurface) ?*Owner {

        return @ptrCast(@alignCast(surface.data));

    }

};

pub const Toplevel = struct {

    toplevel: *wlr.XdgToplevel,
    owner: Owner,

    /// Set while the app shows it.
    window: ?*Window = null,

    /// How the app and compositor agreed on a title bar, by whichever protocol the app speaks.
    decoration: ?*wlr.XdgToplevelDecorationV1 = null,
    titled_by_kde: bool = false,

    /// The last size asked of the app that it has yet to draw.
    waiting: ?u32 = null,

    commit: wl.Listener(*wlr.Surface) = .init(onCommit),
    map: wl.Listener(void) = .init(onMap),
    unmap: wl.Listener(void) = .init(onUnmap),
    destroy: wl.Listener(void) = .init(onDestroy),

    request_move: wl.Listener(*wlr.XdgToplevel.event.Move) = .init(onMove),
    request_resize: wl.Listener(*wlr.XdgToplevel.event.Resize) = .init(onResize),
    request_maximize: wl.Listener(void) = .init(onMaximize),
    request_fullscreen: wl.Listener(void) = .init(onFullscreen),
    request_minimize: wl.Listener(void) = .init(onMinimize),
    set_title: wl.Listener(void) = .init(onTitle),

    pub fn create(toplevel: *wlr.XdgToplevel) !void {

        const self = try gpa.create(Toplevel);

        self.* = .{

            .toplevel = toplevel,
            .owner = .{ .toplevel = self },

        };

        toplevel.base.data = &self.owner;

        const surface = toplevel.base.surface;

        surface.events.commit.add(&self.commit);
        surface.events.map.add(&self.map);
        surface.events.unmap.add(&self.unmap);

        toplevel.events.destroy.add(&self.destroy);
        toplevel.events.request_move.add(&self.request_move);
        toplevel.events.request_resize.add(&self.request_resize);
        toplevel.events.request_maximize.add(&self.request_maximize);
        toplevel.events.request_fullscreen.add(&self.request_fullscreen);
        toplevel.events.request_minimize.add(&self.request_minimize);
        toplevel.events.set_title.add(&self.set_title);

    }

    pub fn from(toplevel: *wlr.XdgToplevel) ?*Toplevel {

        return (Owner.of(toplevel.base) orelse return null).toplevel;

    }

    /// Whether the compositor draws its title bar.
    pub fn titled(self: *const Toplevel) bool {

        if (self.decoration) |decoration| return decoration.requested_mode != .client_side;

        return self.titled_by_kde;

    }

    /// Asks for content the size of `area`.
    pub fn request(self: *Toplevel, area: Area) void {

        self.waiting = self.toplevel.setSize(area.width, area.height);

    }

    /// Whether the app has drawn the last size asked of it.
    pub fn settled(self: *const Toplevel) bool {

        return self.waiting == null;

    }

    pub fn tellState(self: *Toplevel, to: tile.Tile, fullscreen: bool) void {

        _ = self.toplevel.setMaximized(to == .full);
        _ = self.toplevel.setFullscreen(fullscreen);

        _ = self.toplevel.setTiled(switch (to) {

            .free => .{},
            .full => .{ .top = true, .bottom = true, .left = true, .right = true },
            .left => .{ .top = true, .bottom = true, .left = true },
            .right => .{ .top = true, .bottom = true, .right = true },
            .top_left => .{ .top = true, .left = true },
            .top_right => .{ .top = true, .right = true },
            .bottom_left => .{ .bottom = true, .left = true },
            .bottom_right => .{ .bottom = true, .right = true },

        });

    }

    /// Takes up a change in who draws the title bar.
    fn retitle(self: *Toplevel) void {

        if (self.decoration) |decoration| {

            if (self.toplevel.base.initialized) _ = decoration.setMode(if (self.titled()) .server_side else .client_side);

        }

        const window = self.window orelse return;

        window.reshape();
        window.settle();

    }

    fn onCommit(listener: *wl.Listener(*wlr.Surface), _: *wlr.Surface) void {

        const self: *Toplevel = @fieldParentPtr("commit", listener);
        const base = self.toplevel.base;

        if (base.initial_commit) {

            // The app picks its own size, told how much room there is.
            if (server.focusedOutput()) |output| {

                const work = output.work();

                _ = self.toplevel.setBounds(work.width, work.height);

            }

            _ = self.toplevel.setWmCapabilities(.{ .maximize = true, .fullscreen = true, .minimize = true });
            _ = self.toplevel.setSize(0, 0);
            self.retitle();

            return;

        }

        if (self.waiting) |serial| {

            // Serials wrap, so compare by distance.
            if (@as(i32, @bitCast(base.current.configure_serial -% serial)) >= 0) self.waiting = null;

        }

        if (self.window) |window| window.committed();

    }

    fn onMap(listener: *wl.Listener(void)) void {

        const self: *Toplevel = @fieldParentPtr("map", listener);
        const surface = self.toplevel.base;

        // The wish may have come before there was a window to hang it on.
        self.titled_by_kde = KdeDecoration.grants(surface.surface);

        const window = Window.create(.{ .wayland = self }, surface.surface) catch {

            self.toplevel.sendClose();
            return;

        };

        // The scene lays the content out on each commit, which ours must come after.
        self.commit.link.remove();
        surface.surface.events.commit.add(&self.commit);

        self.window = window;
        window.open(surface.geometry.width, surface.geometry.height, self.toplevel.requested.fullscreen, self.toplevel.requested.maximized);

    }

    fn onUnmap(listener: *wl.Listener(void)) void {

        const self: *Toplevel = @fieldParentPtr("unmap", listener);

        if (self.window) |window| {

            self.window = null;
            window.close();

        }

    }

    fn onDestroy(listener: *wl.Listener(void)) void {

        const self: *Toplevel = @fieldParentPtr("destroy", listener);

        inline for (.{

            "commit",
            "map",
            "unmap",
            "destroy",
            "request_move",
            "request_resize",
            "request_maximize",
            "request_fullscreen",
            "request_minimize",
            "set_title",

        }) |name| @field(self, name).link.remove();

        self.toplevel.base.data = null;
        gpa.destroy(self);

    }

    fn onMove(listener: *wl.Listener(*wlr.XdgToplevel.event.Move), _: *wlr.XdgToplevel.event.Move) void {

        const self: *Toplevel = @fieldParentPtr("request_move", listener);

        if (self.window) |window| server.pointer.askMove(window);

    }

    fn onResize(listener: *wl.Listener(*wlr.XdgToplevel.event.Resize), event: *wlr.XdgToplevel.event.Resize) void {

        const self: *Toplevel = @fieldParentPtr("request_resize", listener);

        if (self.window) |window| server.pointer.askResize(window, event.edges);

    }

    fn onMaximize(listener: *wl.Listener(void)) void {

        const self: *Toplevel = @fieldParentPtr("request_maximize", listener);

        if (self.window) |window| window.snap(if (self.toplevel.requested.maximized) .full else .free);

        self.answer();

    }

    fn onFullscreen(listener: *wl.Listener(void)) void {

        const self: *Toplevel = @fieldParentPtr("request_fullscreen", listener);

        if (self.window) |window| window.setFullscreen(self.toplevel.requested.fullscreen);

        self.answer();

    }

    fn onMinimize(listener: *wl.Listener(void)) void {

        const self: *Toplevel = @fieldParentPtr("request_minimize", listener);

        if (self.window) |window| window.setMinimized(self.toplevel.requested.minimized);

    }

    /// Apps wait for an answer to a request, even one that changes nothing.
    fn answer(self: *Toplevel) void {

        if (self.toplevel.base.initialized) _ = self.toplevel.base.scheduleConfigure();

    }

    fn onTitle(listener: *wl.Listener(void)) void {

        const self: *Toplevel = @fieldParentPtr("set_title", listener);
        const window = self.window orelse return;

        window.frame.label.set(window.title());
        window.redraw();

    }

};

/// A menu or other pop-up, drawn over the window or pop-up it belongs to.
pub const Popup = struct {

    popup: *wlr.XdgPopup,
    owner: Owner,
    tree: *wlr.SceneTree,

    /// The window at the root of its chain of pop-ups.
    window: *Window,

    commit: wl.Listener(*wlr.Surface) = .init(onCommit),
    reposition: wl.Listener(void) = .init(onReposition),
    destroy: wl.Listener(void) = .init(onDestroy),

    pub fn create(popup: *wlr.XdgPopup) !void {

        const base = wlr.XdgSurface.tryFromWlrSurface(popup.parent orelse return) orelse return;
        const parent = Owner.of(base) orelse return;

        const window = switch (parent.*) {

            .toplevel => |toplevel| toplevel.window orelse return,
            .popup => |other| other.window,

        };

        const self = try gpa.create(Popup);
        errdefer gpa.destroy(self);

        self.* = .{

            .popup = popup,
            .owner = .{ .popup = self },
            .window = window,
            .tree = try (switch (parent.*) {

                .toplevel => window.popups,
                .popup => |other| other.tree,

            }).createSceneXdgSurface(popup.base),

        };

        popup.base.data = &self.owner;

        popup.base.surface.events.commit.add(&self.commit);
        popup.events.reposition.add(&self.reposition);
        popup.events.destroy.add(&self.destroy);

    }

    /// Keeps it on its window's display.
    fn unconstrain(self: *Popup) void {

        const output = self.window.output orelse {

            // The app waits for an answer, display or not.
            _ = self.popup.base.scheduleConfigure();
            return;

        };

        const work = output.work();
        const inner = self.window.inner();

        self.popup.unconstrainFromBox(&.{

            .x = work.x - inner.x,
            .y = work.y - inner.y,
            .width = work.width,
            .height = work.height,

        });

    }

    fn onCommit(listener: *wl.Listener(*wlr.Surface), _: *wlr.Surface) void {

        const self: *Popup = @fieldParentPtr("commit", listener);

        if (self.popup.base.initial_commit) self.unconstrain();

    }

    fn onReposition(listener: *wl.Listener(void)) void {

        const self: *Popup = @fieldParentPtr("reposition", listener);

        self.unconstrain();

    }

    fn onDestroy(listener: *wl.Listener(void)) void {

        const self: *Popup = @fieldParentPtr("destroy", listener);

        self.commit.link.remove();
        self.reposition.link.remove();
        self.destroy.link.remove();

        self.popup.base.data = null;
        gpa.destroy(self);

    }

};

/// An app's wish about its title bar, through the standard protocol. It is granted either way; apps that say nothing get Neo's.
pub const Decoration = struct {

    decoration: *wlr.XdgToplevelDecorationV1,

    request_mode: wl.Listener(*wlr.XdgToplevelDecorationV1) = .init(onMode),
    destroy: wl.Listener(*wlr.XdgToplevelDecorationV1) = .init(onDestroy),

    pub fn create(decoration: *wlr.XdgToplevelDecorationV1) !void {

        const self = try gpa.create(Decoration);

        self.* = .{ .decoration = decoration };

        decoration.events.request_mode.add(&self.request_mode);
        decoration.events.destroy.add(&self.destroy);

        if (Toplevel.from(decoration.toplevel)) |toplevel| {

            toplevel.decoration = decoration;
            toplevel.retitle();

        }

    }

    fn onMode(_: *wl.Listener(*wlr.XdgToplevelDecorationV1), decoration: *wlr.XdgToplevelDecorationV1) void {

        if (Toplevel.from(decoration.toplevel)) |toplevel| toplevel.retitle();

    }

    fn onDestroy(listener: *wl.Listener(*wlr.XdgToplevelDecorationV1), decoration: *wlr.XdgToplevelDecorationV1) void {

        const self: *Decoration = @fieldParentPtr("destroy", listener);

        if (Toplevel.from(decoration.toplevel)) |toplevel| {

            toplevel.decoration = null;
            toplevel.retitle();

        }

        self.request_mode.link.remove();
        self.destroy.link.remove();

        gpa.destroy(self);

    }

};

/// The same wish through KDE's older protocol, which is the one GTK speaks. GTK apps with a header bar of their own keep it.
pub const KdeDecoration = struct {

    decoration: *Wish,

    mode: wl.Listener(*Wish) = .init(onMode),
    destroy: wl.Listener(*Wish) = .init(onDestroy),

    const server_side = 2;

    pub const Manager = extern struct {

        global: *wl.Global,
        resources: wl.list.Link,
        decorations: wl.list.Head(Wish, .link),
        default_mode: u32,

        events: extern struct {

            new_decoration: wl.Signal(*Wish),
            destroy: wl.Signal(void),

        },

        extern fn wlr_server_decoration_manager_create(server: *wl.Server) ?*Manager;
        extern fn wlr_server_decoration_manager_set_default_mode(manager: *Manager, mode: u32) void;

        pub fn create(wl_server: *wl.Server) !*Manager {

            const manager = wlr_server_decoration_manager_create(wl_server) orelse return error.OutOfMemory;

            wlr_server_decoration_manager_set_default_mode(manager, server_side);

            return manager;

        }

    };

    pub const Wish = extern struct {

        resource: *wl.Resource,
        surface: *wlr.Surface,
        link: wl.list.Link,
        mode: u32,

        events: extern struct {

            destroy: wl.Signal(*Wish),
            mode: wl.Signal(*Wish),

        },

    };

    pub fn create(decoration: *Wish) !void {

        const self = try gpa.create(KdeDecoration);

        self.* = .{ .decoration = decoration };

        decoration.events.mode.add(&self.mode);
        decoration.events.destroy.add(&self.destroy);

        apply(decoration, decoration.mode == server_side);

    }

    /// Whether the app behind `surface` has asked for a title bar.
    fn grants(surface: *wlr.Surface) bool {

        var wishes = server.kde_decorations.decorations.iterator(.forward);

        while (wishes.next()) |wish| {

            if (wish.surface == surface) return wish.mode == server_side;

        }

        return false;

    }

    fn apply(decoration: *Wish, titled: bool) void {

        const surface = wlr.XdgSurface.tryFromWlrSurface(decoration.surface) orelse return;
        const owner = Owner.of(surface) orelse return;

        switch (owner.*) {

            .toplevel => |toplevel| if (toplevel.titled_by_kde != titled) {

                toplevel.titled_by_kde = titled;
                toplevel.retitle();

            },
            .popup => {},

        }

    }

    fn onMode(_: *wl.Listener(*Wish), decoration: *Wish) void {

        apply(decoration, decoration.mode == server_side);

    }

    fn onDestroy(listener: *wl.Listener(*Wish), decoration: *Wish) void {

        const self: *KdeDecoration = @fieldParentPtr("destroy", listener);

        apply(decoration, false);

        self.mode.link.remove();
        self.destroy.link.remove();

        gpa.destroy(self);

    }

};
